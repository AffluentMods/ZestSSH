import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_native/screen.dart' show ScreenClosed;
import 'package:zest_native/screen_testing.dart';
// The messages a played server reads and says are not in the package's barrel.
// ignore: implementation_imports
import 'package:zest_ssh_core/src/message/msg_channel.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/features/logon_actions/logon_actions.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/features/orchards/record/local_record.dart';
import 'package:zestssh/features/orchards/record/orchard_record.dart';
import 'package:zestssh/features/orchards/sessionlogs/team_session_logs.dart';
import 'package:zestssh/features/orchards/sync/crate_placement.dart';
import 'package:zestssh/features/screens/host/zest_host_connect.dart';
import 'package:zestssh/features/screens/host/zest_host_waiting.dart';
import 'package:zestssh/features/screens/model/screen_options.dart';
import 'package:zestssh/features/screens/session/screen_clipboard.dart' show screenClipboardOn;
import 'package:zestssh/features/screens/session/screen_errors.dart';
import 'package:zestssh/features/screens/session/screen_shell_service.dart';
import 'package:zestssh/features/screens/session/screen_team_rules.dart';
import 'package:zestssh/features/teams/crypto/account_keys.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/broadcast_provider.dart';
import 'package:zestssh/providers/connection_providers.dart' show ConnectionCrudNotifier;
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/identity_secret_store.dart';
import 'package:zestssh/services/known_hosts_service.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/ui/widgets/connection_lost_view.dart' show dropSaid;

import '../../../packages/zest_ssh_core/test/src/played_server.dart';
import '../../helpers/record_commits.dart';

/// A remote screen's session (4.0) as the app keeps it:
/// its carrier SSH host signed in to with no terminal (a server played by
/// the test, under the app's own SSH), the channel to the VNC server through
/// it (direct-tcpip, or direct-streamlocal with `~` read from the host), and
/// the screen engine played by FakeScreenNative.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = lookupAppLocalizations(const Locale('en'));
  late AppDatabase tree;
  late ProviderContainer container;
  late FakeScreenNative engine;
  late PlayedServer server;
  late List<String> dialled;
  late List<HostKeyVerification> asked;
  late bool pro;

  Future<void> start({bool isPro = true, bool team = false, FlutterSecureStorage? storage}) async {
    pro = isPro;
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    L10nGlobal.update(en);
    tree = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: team);
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro(pro)),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
      connectionResolverProvider.overrideWithValue(_AsSaved()),
      if (storage != null) secureStorageProvider.overrideWithValue(storage),
    ]);
    container.read(databaseSessionProvider.notifier).seed(tree);
    container.read(autoReconnectEnabledProvider.notifier).state = true;
    engine = FakeScreenNative();
    container.read(activeSessionsProvider.notifier).debugScreenNative = engine;
    server = PlayedServer();
    dialled = [];
    SshService.debugOpenSocket = (host, port, timeout) async {
      dialled.add('$host:$port');
      return server.socket;
    };
    // Every key and certificate question is answered yes, and kept.
    asked = [];
    container.listen<List<HostKeyVerification>>(hostKeyVerificationQueueProvider, (_, queue) {
      for (final v in queue) {
        if (asked.contains(v)) continue;
        asked.add(v);
        scheduleMicrotask(() => container.read(hostKeyVerificationQueueProvider.notifier).resolve(v, true));
      }
    });
  }

  tearDown(() async {
    SshService.debugOpenSocket = null;
    ActiveSessionsNotifier.debugReconnectDelay = null;
    container.dispose();
    await tree.close();
  });

  ActiveSessionsNotifier sessions() => container.read(activeSessionsProvider.notifier);
  SessionState? stateOf(String id) => container.read(activeSessionsProvider)[id];

  Future<void> until(bool Function() check, String what) async {
    final clock = Stopwatch()..start();
    while (!check()) {
      if (clock.elapsed > const Duration(seconds: 20)) fail('waited for $what');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<String> key(String label, {required String username, String? password}) =>
      IdentityCrudNotifier(tree.identitiesDao, IdentitySecretStore.forDatabase(tree, const FlutterSecureStorage()),
              tree.connectionsDao)
          .create(label: label, username: username, authMethod: 'password', password: password);

  final at = DateTime(2026, 11, 8);
  Future<void> host(String id, String label, String address,
      {String protocol = 'ssh', int port = 22, String? via, String? keyId, String? options}) async {
    await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: id,
          label: label,
          host: address,
          port: Value(port),
          protocol: Value(protocol),
          connectViaId: Value(via),
          identityId: Value(keyId),
          screenOptions: Value(options),
          createdAt: at,
          updatedAt: at,
        ));
  }

  /// The carrier gw (deploy's password) and the screen desk behind it at
  /// [address]:5900, with the VNC password in its key (or none).
  Future<void> carrierAndScreen({String address = 'localhost', String? options, bool screenKey = true}) async {
    await host('h-gw', 'gw', 'gw.example.com', keyId: await key('deploy', username: 'deploy', password: 'ssh-pass'));
    await host('s-desk', 'desk', address,
        protocol: 'vnc',
        port: 5900,
        via: 'h-gw',
        options: options,
        keyId: screenKey ? await key('desk vnc', username: 'alex', password: 'vnc-pass') : null);
  }

  Future<String> open(String id) async => sessions().startSession((await tree.connectionsDao.getById(id))!);

  /// The channel the session asks the carrier for: its open message, and
  /// the played channel once given.
  Future<(SSH_Message_Channel_Open, PlayedChannel)> channelAsked() async {
    final channel = await server.confirmChannel();
    return (channel.asked, channel);
  }

  /// The carrier refuses the next channel with [code].
  Future<SSH_Message_Channel_Open> refuseChannel(int code) async {
    final open = SSH_Message_Channel_Open.decode(await server.next(SSH_Message_Channel_Open.messageId));
    server.send([
      SSH_Message_Channel_Open_Failure(recipientChannel: open.senderChannel, reasonCode: code, description: 'refused')
          .encode(),
    ]);
    return open;
  }

  test('a screen through its carrier: signed in to the SSH host with no terminal, a direct-tcpip channel to '
      'localhost:5900, the engine given the key\'s VNC password inside its start request, and the session counted; '
      'broadcast and snippets pass it over, and nothing typed goes into it', () async {
    await start(isPro: false);
    await carrierAndScreen();
    engine.onOpen = (s) => s.connect(name: 'desk', width: 1920, height: 1080, security: 'VncAuth');
    final id = await open('s-desk');
    expect(sessions().isScreen(id), isTrue);
    await server.letIn();
    final (open1, channel) = await channelAsked();
    expect(open1.channelType, 'direct-tcpip');
    expect((open1.host, open1.port), ('localhost', 5900));
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the screen to connect');
    expect(dialled, ['gw.example.com:22']);

    final shell = stateOf(id)!.session!.shell as ScreenShellService;
    expect(shell.isEncryptedSsh, isTrue);
    expect(shell.connectedInfo!.width, 1920);
    final engineSide = engine.sessions.single;
    expect(engineSide.request['password'], 'vnc-pass');
    expect(engineSide.request['require_tls'], isFalse);
    // The server's bytes reach the engine, and the engine's reach the server.
    server.send([channel.data('RFB 003.008\n')]);
    await until(() => engineSide.fed.length > 0, 'the bytes to reach the engine');
    expect(utf8.decode(engineSide.fed.toBytes()), 'RFB 003.008\n');

    // No terminal and no shell was asked for on the carrier: no request on any channel.
    expect(await server.sent(SSH_Message_Channel_Request.messageId), isFalse);
    // Live as a session, passed over by a broadcast, and nothing typed goes in.
    expect(
        container
            .read(activeSessionsProvider)
            .values
            .where((s) => s.status == SessionStatus.connected || s.status == SessionStatus.connecting)
            .length,
        1);
    expect(container.read(broadcastAwayProvider), contains(id));
    expect(container.read(screenSessionsProvider), {id});
    expect(sessions().sendInput(id, Uint8List.fromList(utf8.encode('ls\n'))), isFalse);
    // The log says what happened, never a password.
    final log = stateOf(id)!.connectionLog.join('\n');
    expect(log, contains('screen: Connected (VncAuth)'));
    expect(log, isNot(contains('vnc-pass')));
    expect(log, isNot(contains('ssh-pass')));

    await sessions().endSession(id);
    expect(engineSide.closed, isTrue);
    expect(sessions().isScreen(id), isFalse);
  });

  test('closing a screen returns once its carrier SSH connection is closed, not a moment before', () async {
    await start();
    await carrierAndScreen();
    engine.onOpen = (s) => s.connect();
    final id = await open('s-desk');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the screen to connect');
    final shell = stateOf(id)!.session!.shell as ScreenShellService;
    final carrier = shell.carrier!;
    expect(carrier.isConnected, isTrue);
    await shell.disconnect();
    expect(engine.sessions.single.closed, isTrue);
    expect(carrier.isConnected, isFalse, reason: 'disconnect completed before the carrier was closed');
    await sessions().endSession(id);
  });

  test('a Unix socket under ~/ is read once from the carrier (printf %s "\$HOME") and opened with '
      'direct-streamlocal', () async {
    await start();
    await carrierAndScreen(options: '{"v":1,"target":"unix","socket":"~/.vnc/zest.sock"}');
    engine.onOpen = (s) => s.connect();
    final id = await open('s-desk');
    await server.letIn();
    final exec = await server.confirmChannel();
    final ask = await exec.nextRequest();
    expect(ask.requestType, 'exec');
    expect(ask.command, contains(r'printf %s "$HOME"'));
    server.send([exec.success, exec.data('/home/alex'), exec.exitStatus(0), exec.eof, exec.close]);
    final (open1, _) = await channelAsked();
    expect(open1.channelType, 'direct-streamlocal@openssh.com');
    expect(open1.socketPath, '/home/alex/.vnc/zest.sock');
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the screen to connect');
    await sessions().endSession(id);
  });

  test('the carrier refuses forwarding: ZS-1802, and no try by itself; nothing listens: ZS-1801; no socket: '
      'ZS-1806', () async {
    await start();
    await carrierAndScreen();
    final id = await open('s-desk');
    await server.letIn();
    await refuseChannel(SSH_Message_Channel_Open_Failure.codeAdministrativelyProhibited);
    await until(() => stateOf(id)?.status == SessionStatus.error, 'the screen to fail');
    expect(stateOf(id)!.errorMessage, allOf(contains('gw does not allow a remote screen'), contains('ZS-1802')));
    expect(engine.sessions, isEmpty, reason: 'the engine is never started without a channel');

    const nothing = ScreenFailure(ScreenFailureKind.nothingAnswers, 'x', carrier: 'gw', address: 'localhost:5900');
    expect(screenFailureText(en, nothing), allOf(contains('localhost:5900 on gw'), endsWith('(ZS-1801)')));
    expect(reconnectCannotHelp(nothing), isFalse, reason: 'a server that is starting may be there next time');
    const socket = ScreenFailure(ScreenFailureKind.socketMissing, 'x', carrier: 'gw', address: '/run/vnc.sock');
    expect(screenFailureText(en, socket), endsWith('(ZS-1806)'));
    expect(reconnectCannotHelp(const ScreenFailure(ScreenFailureKind.forwardingRefused, 'x')), isTrue);
  });

  test('nothing listens at the address: ZS-1801 with the address and the carrier', () async {
    await start();
    await carrierAndScreen();
    final id = await open('s-desk');
    await server.letIn();
    await refuseChannel(SSH_Message_Channel_Open_Failure.codeConnectFailed);
    await until(() => stateOf(id)?.status == SessionStatus.error, 'the screen to fail');
    expect(stateOf(id)!.errorMessage, allOf(contains('localhost:5900 on gw'), contains('ZS-1801')));
  });

  /// The password saved with the key [keyId].
  Future<String?> savedPassword(String keyId) =>
      IdentityCrudNotifier(tree.identitiesDao, IdentitySecretStore.forDatabase(tree, const FlutterSecureStorage()),
              tree.connectionsDao)
          .getPassword(keyId);

  /// Answers the question asked now with [answer], and returns the question.
  Future<PasswordPromptRequest> answerNext(String what, PasswordPromptResult answer) async {
    await until(() => container.read(passwordPromptProvider) != null, what);
    final q = container.read(passwordPromptProvider)!;
    container.read(passwordPromptProvider.notifier).state = null;
    q.completer.complete(answer);
    return q;
  }

  test('the VNC server refuses the saved password: asked again, "Save" ticked, and the saved one replaced only once '
      'the server takes the new one', () async {
    await start();
    await carrierAndScreen();
    final keyId = (await tree.connectionsDao.getById('s-desk'))!.identityId!;
    var tries = 0;
    engine.onOpen = (s) {
      tries++;
      if (tries < 3) {
        s.closeWith('auth', 'authentication failed');
      } else {
        s.connect(name: 'desk');
      }
    };
    final id = await open('s-desk');
    await server.letIn();
    await channelAsked();
    // The saved one refused: asked again, its save ticked (it replaces the saved one).
    final first = await answerNext('the password to be asked for again',
        const PasswordPromptResult(password: 'still-wrong', saveToIdentity: true));
    expect((first.askUsername, first.offerSave, first.saveByDefault), (false, true, true));
    expect(first.errorHint, en.screenPasswordAgain);
    expect(engine.sessions.first.request['password'], 'vnc-pass');
    await channelAsked();
    // Refused too: the saved one is kept.
    await until(() => container.read(passwordPromptProvider) != null, 'the password to be asked a third time');
    expect(await savedPassword(keyId), 'vnc-pass', reason: 'a password the server refused is never saved');
    await answerNext('the third question', const PasswordPromptResult(password: 'new-pass', saveToIdentity: true));
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the screen to connect');
    expect(engine.sessions.last.request['password'], 'new-pass');
    expect(await savedPassword(keyId), 'new-pass', reason: 'taken by the server, it replaces the saved one');
    expect((await tree.connectionsDao.getById('s-desk'))!.identityId, keyId, reason: 'the same key, no new one');
  });

  // A key another host signs in with keeps its password: "Save" is not ticked by itself, and what the
  // server takes is kept as a new key of this host alone. (It replaced the shared key's password, so one
  // VNC server's refusal changed the password every other host of that key signs in with.)
  test('a refused saved password of a key other hosts use: "Save" not ticked, and a new key of this host kept '
      'while the shared one stays', () async {
    await start();
    await carrierAndScreen();
    final keyId = (await tree.connectionsDao.getById('s-desk'))!.identityId!;
    final at = DateTime(2026, 11, 26);
    await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: 'other-host',
          label: 'other-host',
          host: '192.168.10.40',
          identityId: Value(keyId),
          createdAt: at,
          updatedAt: at,
        ));
    var tries = 0;
    engine.onOpen = (s) => ++tries == 1 ? s.closeWith('auth', 'authentication failed') : s.connect(name: 'desk');
    final id = await open('s-desk');
    await server.letIn();
    await channelAsked();
    final q = await answerNext('the password to be asked for again',
        const PasswordPromptResult(password: 'desk-only', saveToIdentity: true));
    expect((q.offerSave, q.saveByDefault), (true, false));
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the screen to connect');
    for (var i = 0; i < 100 && (await tree.connectionsDao.getById('s-desk'))!.identityId == keyId; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(await savedPassword(keyId), 'vnc-pass', reason: 'the shared key is unchanged');
    final own = (await tree.connectionsDao.getById('s-desk'))!.identityId!;
    expect(await savedPassword(own), 'desk-only');
    expect((await tree.connectionsDao.getById('other-host'))!.identityId, keyId);
  });

  // Every other way another host can name the key keeps its password too: one of its other accounts
  // ("Connect as"), its key on one network, its RD Gateway's sign-in, its proxy's sign-in (its own, or
  // on one network), a logon action that types the key's password. (Only hosts whose default key it
  // was and network rules were looked at, so the question came with "Save" ticked and the password
  // typed for this screen replaced the one those other hosts sign in with.)
  final namedElsewhere = <String, Future<void> Function(String keyId)>{
    "another host's other account": (keyId) async {
      await host('other-host', 'other-host', '192.168.10.40');
      await tree.hostAccountsDao.setOtherAccounts('other-host', [keyId]);
    },
    "another host's key on one network": (keyId) async {
      await host('other-host', 'other-host', '192.168.10.40');
      await tree.into(tree.hostNetworkOverrides).insert(HostNetworkOverridesCompanion.insert(
          id: 'r1', connectionId: 'other-host', networkId: 'office', identityId: Value(keyId), createdAt: at, updatedAt: at));
    },
    "another host's RD Gateway sign-in": (keyId) async {
      await host('other-pc', 'other-pc', '192.168.10.41',
          protocol: 'rdp',
          port: 3389,
          options: ScreenOptions.forNewHost
              .copyWith(gateway: ScreenGateway(host: 'rdg.example.test', keyId: keyId))
              .encode());
    },
    "another host's proxy sign-in": (keyId) async {
      await host('other-host', 'other-host', '192.168.10.40');
      await (tree.update(tree.connections)..where((c) => c.id.equals('other-host'))).write(ConnectionsCompanion(
          proxy: Value(ProxySetting(kind: ProxyKind.socks5, host: '192.168.10.9', port: 1080, identityId: keyId).encode())));
    },
    "another host's proxy sign-in on one network": (keyId) async {
      await host('other-host', 'other-host', '192.168.10.40');
      await tree.into(tree.hostNetworkOverrides).insert(HostNetworkOverridesCompanion.insert(
          id: 'r1',
          connectionId: 'other-host',
          networkId: 'office',
          proxy: Value(ProxySetting(kind: ProxyKind.http, host: '192.168.10.9', port: 3128, identityId: keyId).encode()),
          createdAt: at,
          updatedAt: at));
    },
    "another host's logon action that types its password": (keyId) async {
      await host('other-host', 'other-host', '192.168.10.40');
      await (tree.update(tree.connections)..where((c) => c.id.equals('other-host'))).write(ConnectionsCompanion(
          logonActions: Value(
              const LogonActions(steps: [LogonStep.wait('Password:'), LogonStep.password('desk vnc')]).encode())));
    },
  };
  for (final MapEntry(key: how, value: name) in namedElsewhere.entries) {
    test('a refused saved password of a key that is $how: "Save" not ticked, and a new key of this host kept while '
        'the shared one stays', () async {
      await start();
      await carrierAndScreen();
      final keyId = (await tree.connectionsDao.getById('s-desk'))!.identityId!;
      await name(keyId);
      var tries = 0;
      engine.onOpen = (s) => ++tries == 1 ? s.closeWith('auth', 'authentication failed') : s.connect(name: 'desk');
      final id = await open('s-desk');
      await server.letIn();
      await channelAsked();
      final q = await answerNext('the password to be asked for again',
          const PasswordPromptResult(password: 'desk-only', saveToIdentity: true));
      expect((q.offerSave, q.saveByDefault), (true, false), reason: how);
      await channelAsked();
      await until(() => stateOf(id)?.status == SessionStatus.connected, 'the screen to connect');
      for (var i = 0; i < 100 && (await tree.connectionsDao.getById('s-desk'))!.identityId == keyId; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(await savedPassword(keyId), 'vnc-pass', reason: 'the shared key is unchanged');
      final own = (await tree.connectionsDao.getById('s-desk'))!.identityId!;
      expect(own, isNot(keyId));
      expect(await savedPassword(own), 'desk-only');
    });
  }

  test('a saved password refused and typed again without "Save": it signs in, and the saved one stays', () async {
    await start();
    await carrierAndScreen();
    final keyId = (await tree.connectionsDao.getById('s-desk'))!.identityId!;
    var tries = 0;
    engine.onOpen = (s) => ++tries == 1 ? s.closeWith('auth', 'authentication failed') : s.connect(name: 'desk');
    final id = await open('s-desk');
    await server.letIn();
    await channelAsked();
    await answerNext('the password to be asked for again', const PasswordPromptResult(password: 'typed-once'));
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the screen to connect');
    expect(await savedPassword(keyId), 'vnc-pass');
  });

  test('a VeNCrypt certificate on first use: asked as a screen\'s, through which SSH host, kept for the carrier\'s '
      'route only, and the second connection pinned to it', () async {
    await start();
    await carrierAndScreen();
    final der = Uint8List.fromList(List.generate(64, (i) => i));
    const sha = 'ab' '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd';
    engine.onOpen = (s) {
      if (s.request['tls_pin'] == null) {
        s.closeWith('certificate', 'the certificate is not the trusted one',
            extra: {'sha256': sha, 'der': base64Encode(der), 'subject': 'CN=desk'});
      } else {
        s.connect(security: 'VeNCrypt');
      }
    };
    final id = await open('s-desk');
    await server.letIn();
    await channelAsked();
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the screen to connect');
    final question = asked.singleWhere((v) => v.certificate);
    expect(question.screen, isTrue);
    expect(question.via, 'gw');
    expect((question.host, question.port), ('localhost', 5900));
    expect(engine.sessions.last.request['tls_pin'], sha);
    final known = KnownHostsService(tree.knownHostsDao);
    expect(await known.pinnedCertificate('localhost', 5900, viaScope: 'gw.example.com:22'), sha);
    expect(await known.pinnedCertificate('localhost', 5900), isNull, reason: 'kept for this route only');
    await sessions().endSession(id);
  });

  test('a free account: the hop to the carrier is free, while the carrier\'s own jump host is gated as always '
      '(it is dialled directly, with the notice)', () async {
    await start(isPro: false);
    await host('h-bastion', 'bastion', 'bastion.example.com',
        keyId: await key('ops', username: 'ops', password: 'ssh-pass'));
    await carrierAndScreen();
    await (tree.update(tree.connections)..where((c) => c.id.equals('h-gw')))
        .write(const ConnectionsCompanion(connectViaId: Value('h-bastion')));
    engine.onOpen = (s) => s.connect();
    final id = await open('s-desk');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the screen to connect');
    expect(dialled, ['gw.example.com:22'], reason: 'the carrier is reached, its own jump gated off');
    expect(stateOf(id)!.connectionLog.join('\n'), contains('Jump host routing needs Squeezed'));
    await sessions().endSession(id);
  });

  // Found in a security review: a screen whose carrier was deleted
  // used to lose it (clearConnectViaReferences) and be dialled directly at
  // its address as the carrier saw it.
  test('a screen whose carrier is deleted keeps pointing at it and is refused (ZS-1808), never dialled directly; '
      "an SSH host's jump host is still cleared", () async {
    await start();
    await carrierAndScreen(address: '10.0.0.5');
    await host('h-web', 'web', 'web.example.com', via: 'h-gw');
    await ConnectionCrudNotifier(tree.connectionsDao, tree.portForwardRulesDao, tree.connectionTagsDao).delete('h-gw');
    expect((await tree.connectionsDao.getById('s-desk'))!.connectViaId, 'h-gw', reason: 'not turned into a direct screen');
    expect((await tree.connectionsDao.getById('h-web'))!.connectViaId, isNull, reason: 'a jump host, cleared as before');

    final id = await open('s-desk');
    await until(() => stateOf(id)?.status == SessionStatus.error, 'the screen to be refused');
    expect(stateOf(id)!.errorMessage, allOf(contains('is not here any more'), contains('ZS-1808')));
    expect(dialled, isEmpty, reason: 'neither the carrier nor 10.0.0.5');
    expect(engine.sessions, isEmpty);
    const gone = ScreenFailure(ScreenFailureKind.carrierGone, 'its SSH host (h-gw) is not in its space');
    expect(gone.code?.code, 'ZS-1808');
    expect(gone.reconnectCannotHelp, isTrue);
  });

  // 4.0: an RDP host opens through the same bridge as a VNC
  // screen, and the engine is told it is RDP (never spoken VNC to: the VNC
  // engine would offer the host's key in VNC's own way).
  Future<void> carrierAndRdp({String keyUser = 'alex', String? options, bool withKey = true}) async {
    await host('h-gw', 'gw', 'gw.example.com', keyId: await key('deploy', username: 'deploy', password: 'ssh-pass'));
    await host('r-pc', 'office-pc', 'localhost',
        protocol: 'rdp',
        port: 3389,
        via: 'h-gw',
        options: options,
        keyId: withKey ? await key('pc', username: keyUser, password: 'win-pass') : null);
  }

  test('review: an RDP password change preserves another host’s alternate account', () async {
    await start();
    await carrierAndRdp();
    final keyId = (await tree.connectionsDao.getById('r-pc'))!.identityId!;
    await host('other-host', 'other host', 'other.example.test');
    await tree.hostAccountsDao.setOtherAccounts('other-host', [keyId]);
    expect(await tree.hostAccountsDao.otherAccountsOf('other-host'), [keyId]);
    var tries = 0;
    engine.onOpen = (s) => ++tries == 1 ? s.closeWith('auth', 'sign-in refused') : s.connect(name: 'pc');
    final id = await open('r-pc');
    await server.letIn();
    await channelAsked();
    final question = await answerNext('the password prompt',
        const PasswordPromptResult(password: 'replacement', saveToIdentity: true));
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'RDP sign-in');
    expect((question.saveByDefault, await savedPassword(keyId)), (false, 'win-pass'),
        reason: 'the other host still uses this identity as an alternate account');
  });

  test('review: a failed optional account save keeps an accepted RDP session open', () async {
    await start();
    await carrierAndRdp(withKey: false);
    await tree.customStatement("CREATE TRIGGER review_write_failure BEFORE INSERT ON identities "
        "BEGIN SELECT RAISE(ABORT, 'fixture refuses local writes'); END");
    var accepted = false;
    engine.onOpen = (s) {
      accepted = true;
      s.connect(name: 'office-pc');
    };
    final id = await open('r-pc');
    await server.letIn();
    await answerNext('the account prompt',
        const PasswordPromptResult(password: 'fixture-password', username: 'demo', saveToIdentity: true));
    await channelAsked();
    await until(() => {SessionStatus.connected, SessionStatus.error}.contains(stateOf(id)?.status), 'RDP outcome');
    expect(accepted, isTrue);
    expect(stateOf(id)?.status, SessionStatus.connected, reason: 'the remote accepted the account');
  });

  test('an RDP host that asks for three displays: the engine is told three, each the size a session starts at, '
      'side by side; a host with one tells none', () async {
    await start();
    await carrierAndRdp(options: const ScreenOptions(displays: 3).encode());
    engine.onOpen = (s) => s.connect(name: 'office-pc');
    final id = await open('r-pc');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the RDP host to connect');
    final request = engine.sessions.single.request;
    expect(request['displays'], [
      {'x': 0, 'y': 0, 'width': 1280, 'height': 800, 'primary': true},
      {'x': 1280, 'y': 0, 'width': 1280, 'height': 800},
      {'x': 2560, 'y': 0, 'width': 1280, 'height': 800},
    ]);
    expect(request.containsKey('width'), isFalse, reason: 'the displays say the size');
  });

  test('an RDP host with a text size: the engine is told it, for the one display or for each of several', () async {
    await start();
    await carrierAndRdp(options: const ScreenOptions(textScale: 150).encode());
    engine.onOpen = (s) => s.connect(name: 'office-pc');
    final id = await open('r-pc');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the RDP host to connect');
    final request = engine.sessions.single.request;
    expect(request['scale'], 150);
    expect(request.containsKey('displays'), isFalse);
  });

  test('an RDP host with a text size and two displays: each display carries it', () async {
    await start();
    await carrierAndRdp(options: const ScreenOptions(textScale: 200, displays: 2).encode());
    engine.onOpen = (s) => s.connect(name: 'office-pc');
    final id = await open('r-pc');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the RDP host to connect');
    expect(engine.sessions.single.request['displays'], [
      {'x': 0, 'y': 0, 'width': 1280, 'height': 800, 'scale': 200, 'primary': true},
      {'x': 1280, 'y': 0, 'width': 1280, 'height': 800, 'scale': 200},
    ]);
  });

  test("an RDP host plays the remote's sound on a computer unless its person turned it off; silent until a view "
      'says it is seen', () async {
    await start();
    await carrierAndRdp();
    engine.onOpen = (s) => s.connect(name: 'office-pc');
    var id = await open('r-pc');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the RDP host to connect');
    expect(engine.sessions.single.request['rdp_sound'], 'off', reason: 'asked for, and silent at the start');
    expect(engine.sessions.single.sounds, isEmpty, reason: 'no view has said it is seen');
    await sessions().endSession(id);
  });

  test("an RDP host whose person turned the remote's sound off: the server is told there is none here", () async {
    await start();
    await carrierAndRdp(options: const ScreenOptions(sound: false).encode());
    engine.onOpen = (s) => s.connect(name: 'office-pc');
    final id = await open('r-pc');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the RDP host to connect');
    expect(engine.sessions.single.request.containsKey('rdp_sound'), isFalse);
    await sessions().endSession(id);
  });

  test('an RDP host whose person turned relative mouse on: the engine is told to ask the server for it', () async {
    await start();
    await carrierAndRdp(options: const ScreenOptions(relativeMouse: true).encode());
    engine.onOpen = (s) => s.connect(name: 'office-pc');
    final id = await open('r-pc');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the RDP host to connect');
    expect(engine.sessions.single.request['rdp_relative_mouse'], isTrue);
  });

  test('an RDP host through its carrier: a direct-tcpip channel to localhost:3389, and the engine told RDP with NLA, '
      "the account with its domain apart, and the server's name", () async {
    await start();
    await carrierAndRdp(keyUser: r'CORP\alex');
    engine.onOpen = (s) => s.connect(name: 'office-pc');
    final id = await open('r-pc');
    expect(sessions().isScreen(id), isTrue);
    await server.letIn();
    final (open1, _) = await channelAsked();
    expect(open1.channelType, 'direct-tcpip');
    expect((open1.host, open1.port), ('localhost', 3389));
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the RDP host to connect');
    expect(dialled, ['gw.example.com:22']);
    final request = engine.sessions.single.request;
    expect(request['kind'], 'rdp');
    expect(request['username'], 'alex');
    expect(request['domain'], 'CORP');
    expect(request['password'], 'win-pass');
    // A host of the person's own: the session has the clipboard's channel, shared once a view
    // of it says so.
    expect(request['rdp_clipboard'], 'off');
    // Graphics left at Auto: the pipeline, without H.264.
    expect((request['rdp_graphics'], request['rdp_h264']), ('gfx', 'off'));
    expect(request['rdp_nla'], isTrue);
    expect(request['server_name'], 'localhost');
    expect(request['rdp_graphics'], 'gfx');
    expect(request['rdp_h264'], 'off');
    expect(request.containsKey('encodings'), isFalse, reason: "VNC's");
    expect(request.containsKey('displays'), isFalse, reason: 'one display: the request of before');
    expect(request.containsKey('rdp_relative_mouse'), isFalse, reason: 'not asked for unless the host says so');
    expect(request.containsKey('scale'), isFalse, reason: 'no text size said: the remote keeps its own');
    expect(stateOf(id)!.connectionLog.join('\n'), contains('Connected (RDP, NLA)'));
    expect(stateOf(id)!.connectionLog.join('\n'), isNot(contains('win-pass')));
    await sessions().endSession(id);
  });

  test("a team's log of an RDP session says RDP, how it connected and the account of its key that signed in; "
      'never a password, and no word of VNC', () async {
    TeamSessionLogs.reset();
    addTearDown(TeamSessionLogs.reset);
    await start();
    await carrierAndRdp(keyUser: r'CORP\alex');
    engine.onOpen = (s) => s.connect(name: 'office-pc');
    final id = await open('r-pc');
    // (As a session of a vault that logs sessions is, before anything of it is shown.)
    TeamSessionLogs.expect(id);
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the RDP host to connect');
    final shell = stateOf(id)!.session!.shell as ScreenShellService;
    expect((shell.keyAccount, shell.signedInAs), (r'CORP\alex', r'CORP\alex'));
    final log = TeamSessionLogs.debugWaiting(id)!;
    expect(log.split('\n').take(3), [
      '[remote screen (RDP): who, the host, the account and when are logged; the picture, keys and clipboard are not]',
      '[remote screen: connected through its SSH host]',
      r'[remote screen: signed in as CORP\alex]',
    ]);
    expect(log, isNot(contains('win-pass')));
    expect(log, isNot(contains('VNC')));
    await sessions().endSession(id);
  });

  test('an RDP session without NLA names no account in its team\'s log: the server\'s own sign-in screen knows who, '
      'not the app', () async {
    TeamSessionLogs.reset();
    addTearDown(TeamSessionLogs.reset);
    await start();
    await carrierAndRdp(options: const ScreenOptions(nla: false).encode());
    engine.onOpen = (s) => s.connect(name: 'office-pc');
    final id = await open('r-pc');
    TeamSessionLogs.expect(id);
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the RDP host to connect');
    final shell = stateOf(id)!.session!.shell as ScreenShellService;
    expect((shell.keyAccount, shell.signedInAs), (null, null));
    final log = TeamSessionLogs.debugWaiting(id)!;
    expect(log, contains('[remote screen (RDP):'));
    expect(log, isNot(contains('signed in as')));
    await sessions().endSession(id);
  });

  test('an RDP host that signs in without NLA: the engine is told so and given no password; its graphics choice goes '
      'with it', () async {
    await start();
    await carrierAndRdp(options: '{"v":1,"nla":false,"graphics":"basic"}');
    engine.onOpen = (s) => s.connect(name: 'office-pc');
    final id = await open('r-pc');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the RDP host to connect');
    final request = engine.sessions.single.request;
    expect(request['kind'], 'rdp');
    expect(request['rdp_nla'], isFalse);
    expect(request.containsKey('password'), isFalse, reason: 'the server shows its own sign-in screen');
    expect(request['username'], 'alex', reason: 'the name alone');
    expect(request['rdp_graphics'], 'bitmap');
    expect(stateOf(id)!.connectionLog.join('\n'), contains('Connected (RDP, without NLA)'));
    await sessions().endSession(id);
  });

  test('an RDP host whose server has no NLA says so, with the switch to turn on and ZS-1813; the engine is asked once',
      () async {
    await start();
    await carrierAndRdp();
    engine.onOpen = (s) => s.closeWith('protocol', 'connection request: negotiation failure', extra: {'detail': 'nla_missing'});
    final id = await open('r-pc');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.error, 'the RDP host to be refused');
    expect(stateOf(id)!.errorMessage,
        allOf(contains('no Network Level Authentication'), contains('Sign in without NLA'), contains('ZS-1813')));
    expect(engine.sessions, hasLength(1), reason: 'not tried again by itself');
  });

  test('an RDP host set to sign in without NLA whose server insists on it says ZS-1814', () async {
    await start();
    await carrierAndRdp(options: '{"v":1,"nla":false}');
    engine.onOpen = (s) => s.closeWith('protocol', 'connection request: negotiation failure', extra: {'detail': 'nla_required'});
    final id = await open('r-pc');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.error, 'the RDP host to be refused');
    expect(stateOf(id)!.errorMessage, allOf(contains('Turn off'), contains('Sign in without NLA'), contains('ZS-1814')));
    expect(engine.sessions.single.request.containsKey('password'), isFalse);
  });

  test('an RDP session its server ends says why where the ended session is shown, with its code where it has one; '
      'it is not connected again by itself, and a new connection forgets the reason', () async {
    await start();
    ActiveSessionsNotifier.debugReconnectDelay = const Duration(hours: 1);
    await carrierAndRdp();
    engine.onOpen = (s) => s.connect(name: 'office-pc');

    Future<String> endedWith(String? detail, String message) async {
      final id = await open('r-pc');
      await server.letIn();
      await channelAsked();
      await until(() => stateOf(id)?.status == SessionStatus.connected, 'the RDP host to connect');
      expect(sessions().isRdpScreen(id), isTrue);
      expect(sessions().screenEndOf(id), isNull);
      engine.sessions.last.closeWith('server_closed', message, extra: {'detail': ?detail});
      await until(() => stateOf(id)?.status == SessionStatus.disconnected, 'the RDP session to end');
      expect(stateOf(id)!.isReconnecting, isFalse);
      return id;
    }

    // Idle too long: the app's own sentence, no code (nothing is wrong on this side).
    final idle = await endedWith('idle', 'the server ended the session: [Protocol independent error] idle');
    expect(sessions().screenEndOf(idle)?.kind, ScreenFailureKind.rdpEnded);
    expect(dropSaid(en, stateOf(idle)!, 'office-pc', screenEnd: sessions().screenEndOf(idle)).sentence,
        en.screenRdpEndedIdle);
    // Without the reason the same state says what any ended session says.
    expect(dropSaid(en, stateOf(idle)!, 'office-pc').sentence, en.sessionEndedByHost('office-pc'));
    await sessions().endSession(idle);
    expect(sessions().screenEndOf(idle), isNull);
    expect(sessions().isRdpScreen(idle), isFalse);

    // The account signed in elsewhere: its code, and never tried again by itself.
    server = PlayedServer();
    final taken = await endedWith('replaced', 'the server ended the session: another user connected');
    final said = dropSaid(en, stateOf(taken)!, 'office-pc', screenEnd: sessions().screenEndOf(taken)).sentence;
    expect(said, allOf(contains(en.screenRdpTakenOver), contains('ZS-1819')));
    await sessions().endSession(taken);

    // No reason given: nothing kept, and the ended session is said as any is.
    server = PlayedServer();
    final plain = await endedWith(null, 'the server ended the session: server initiated disconnect');
    expect(sessions().screenEndOf(plain), isNull);
    await sessions().endSession(plain);
  });

  test('a VNC screen is no RDP screen, and its end keeps no reason whatever the engine says with it', () async {
    await start();
    ActiveSessionsNotifier.debugReconnectDelay = const Duration(hours: 1);
    await carrierAndScreen();
    engine.onOpen = (s) => s.connect();
    final id = await open('s-desk');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the screen to connect');
    expect((sessions().isScreen(id), sessions().isRdpScreen(id)), (true, false));
    engine.sessions.single.closeWith('server_closed', 'the server closed the connection', extra: {'detail': 'idle'});
    await until(() => stateOf(id)?.status == SessionStatus.disconnected, 'the screen to end');
    expect(sessions().screenEndOf(id), isNull);
  });

  test('an RDP host that does not open keeps what its server said: nothing at its address names RDP, and a '
      'connection the server refuses for a reason it names says that reason', () async {
    await start();
    await carrierAndRdp();
    final id = await open('r-pc');
    await server.letIn();
    await refuseChannel(SSH_Message_Channel_Open_Failure.codeConnectFailed);
    await until(() => stateOf(id)?.status == SessionStatus.error, 'the RDP host to fail');
    expect(stateOf(id)!.errorMessage,
        allOf(contains('the RDP server is not running'), contains('localhost:3389 on gw'), contains('ZS-1801'), isNot(contains('VNC'))));
    await sessions().endSession(id);

    // The server ends the connection at once and says why (nobody may connect now): the reason,
    // not only "The server ended the session."
    server = PlayedServer();
    engine.onOpen = (s) => s.closeWith('server_closed', 'the server ended the session: denied', extra: {'detail': 'denied'});
    final id2 = await open('r-pc');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(id2)?.status == SessionStatus.error, 'the RDP host to be refused');
    expect(stateOf(id2)!.errorMessage, allOf(contains(en.screenRdpEndedDenied), isNot(contains(en.screenRdpServerEnded))));
  });

  test('an RDP host with NLA and no key, opened with nobody there, is stopped before anything is dialled', () async {
    await start();
    await carrierAndRdp(withKey: false);
    final id = sessions().startSession((await tree.connectionsDao.getById('r-pc'))!, unattended: true);
    await until(() => stateOf(id)?.status == SessionStatus.error, 'the RDP host to be stopped');
    expect(stateOf(id)!.errorMessage, contains('no key with a user name'));
    expect(dialled, isEmpty, reason: 'not even its carrier');
    expect(engine.sessions, isEmpty);
    expect(container.read(passwordPromptProvider), isNull, reason: 'nobody to ask');
  });

  test('an RDP host with NLA and no key asks for the account, user name and password together, before the engine '
      'is started; the name is taken apart as a key\'s is; refused, it is asked again with why', () async {
    await start();
    await carrierAndRdp(withKey: false);
    var tries = 0;
    engine.onOpen = (s) {
      tries++;
      if (tries == 1) {
        s.closeWith('auth', 'the server refused the sign-in');
      } else {
        s.connect(name: 'office-pc');
      }
    };
    final id = await open('r-pc');
    TeamSessionLogs.reset();
    addTearDown(TeamSessionLogs.reset);
    TeamSessionLogs.expect(id);
    await server.letIn();
    await until(() => container.read(passwordPromptProvider) != null, 'the account to be asked for');
    final first = container.read(passwordPromptProvider)!;
    expect((first.askUsername, first.username, first.offerSave, first.saveByDefault), (true, '', true, false));
    expect(first.errorHint, en.screenRdpAccountWhy);
    expect(engine.sessions, isEmpty, reason: 'nothing is sent before the account is known');
    container.read(passwordPromptProvider.notifier).state = null;
    first.completer.complete(const PasswordPromptResult(password: 'wrong-one', username: r' CORP\alex '));
    await channelAsked();
    await until(() => engine.sessions.length == 1, 'the first try');
    expect(engine.sessions.first.request['username'], 'alex');
    expect(engine.sessions.first.request['domain'], 'CORP');
    expect(engine.sessions.first.request['password'], 'wrong-one');

    // Refused: both are asked for again, saying so.
    await until(() => container.read(passwordPromptProvider) != null, 'the account to be asked for again');
    final again = container.read(passwordPromptProvider)!;
    expect((again.askUsername, again.errorHint), (true, en.screenRdpAccountAgain));
    container.read(passwordPromptProvider.notifier).state = null;
    again.completer.complete(const PasswordPromptResult(password: 'right-one', username: 'alex@corp.example'));
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the RDP host to connect');
    final request = engine.sessions.last.request;
    expect((request['username'], request['domain'], request['password']), ('alex@corp.example', null, 'right-one'));
    // Its team's log names the account the server let in, the one typed last, and neither password.
    final shell = stateOf(id)!.session!.shell as ScreenShellService;
    expect((shell.keyAccount, shell.signedInAs), (null, 'alex@corp.example'));
    final log = TeamSessionLogs.debugWaiting(id)!;
    expect(log, contains('[remote screen: signed in as alex@corp.example]'));
    expect(log, isNot(contains('CORP')), reason: 'the account that was refused is not said');
    expect(log, isNot(anyOf(contains('right-one'), contains('wrong-one'))));
  });

  test('an RDP host with no key: "Save for this host" keeps the account typed as a new key of the host once the '
      'server took it, and the next connect signs in with it without asking', () async {
    await start();
    await carrierAndRdp(withKey: false);
    engine.onOpen = (s) => s.connect(name: 'office-pc');
    final id = await open('r-pc');
    await server.letIn();
    await answerNext('the account to be asked for',
        const PasswordPromptResult(password: 'right-one', username: r'CORP\alex', saveToIdentity: true));
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the RDP host to connect');
    final keyId = (await tree.connectionsDao.getById('r-pc'))!.identityId;
    expect(keyId, isNotNull, reason: 'the host has a key now');
    final saved = (await tree.identitiesDao.getById(keyId!))!;
    expect((saved.username, saved.authMethod), (r'CORP\alex', 'password'));
    expect(await savedPassword(keyId), 'right-one');
    await sessions().endSession(id);

    server = PlayedServer();
    final again = await open('r-pc');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(again)?.status == SessionStatus.connected, 'the RDP host to connect again');
    final request = engine.sessions.last.request;
    expect((request['username'], request['domain'], request['password']), ('alex', 'CORP', 'right-one'));
    expect(container.read(passwordPromptProvider), isNull, reason: 'nothing asked');
  });

  // The save comes after the server took the sign-in. (Where it threw, it left the connection's own
  // try: the screen that had just connected was closed and the failure said as the connection's, and
  // a key with no password and no host could stay behind.)
  test("the sign-in the server took cannot be saved (this device's secure storage refuses the write): the screen "
      'stays connected, it is said with its details, and no key with no password is left behind', () async {
    final storage = _WritesMayFail();
    await start(storage: storage);
    await carrierAndRdp(withKey: false);
    engine.onOpen = (s) => s.connect(name: 'office-pc');
    final id = await open('r-pc');
    await server.letIn();
    storage.fail = true;
    await answerNext('the account to be asked for',
        const PasswordPromptResult(password: 'right-one', username: r'CORP\alex', saveToIdentity: true));
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected || stateOf(id)?.status == SessionStatus.error,
        'the RDP host to connect');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(stateOf(id)?.status, SessionStatus.connected, reason: 'the screen that connected is not closed');
    expect(engine.sessions.last.closed, isFalse);
    expect(storage.refused, greaterThan(0), reason: 'the write was tried and refused');
    expect((await tree.connectionsDao.getById('r-pc'))!.identityId, isNull, reason: 'nothing half saved');
    expect([for (final k in await tree.identitiesDao.getAll()) k.label], ['deploy'], reason: 'no key without its password');
    final said = container.read(notificationCenterProvider).history;
    expect(said, hasLength(1));
    expect(said.single.title, en.screenSignInNotSavedTitle('office-pc'));
    expect(said.single.body, en.screenSignInNotSavedBody);
    expect(said.single.details, allOf(isNotNull, contains('PlatformException'), isNot(contains('right-one'))));
  });

  test("a team's RDP host in a vault where this account may not change hosts: the account is asked for with no "
      'save offered', () async {
    await start(team: true);
    await _team(tree);
    await carrierAndRdp(withKey: false);
    const useOnlyCrate = '7b1e9c2d-0a4f-4e8b-9c3d-5f6a7b8c9d0e';
    await tree.customStatement(
        "INSERT INTO orchard_crates (crate_id, name, level, switches, key_generation) VALUES (?, 'Desks', 'use', ?, 1)",
        [useOnlyCrate, jsonEncode(switchList({CrateSwitches.connect}))]);
    await CratePlacement(tree).place('host', 'r-pc', useOnlyCrate);
    engine.onOpen = (s) => s.connect(name: 'office-pc');
    final id = await open('r-pc');
    await server.letIn();
    final q = await answerNext('the account to be asked for',
        const PasswordPromptResult(password: 'right-one', username: 'alex', saveToIdentity: true));
    expect((q.askUsername, q.offerSave), (true, false));
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the RDP host to connect');
    expect((await tree.connectionsDao.getById('r-pc'))!.identityId, isNull, reason: 'nothing kept');
  });

  test("an RDP host whose key has no saved password: the key's own question asks for it before anything is dialled, "
      'with no word of VNC; a sign-in the server refuses for a reason it names is not asked about again', () async {
    await start();
    await host('h-gw', 'gw', 'gw.example.com', keyId: await key('deploy', username: 'deploy', password: 'ssh-pass'));
    await host('r-pc', 'office-pc', 'localhost',
        protocol: 'rdp', port: 3389, via: 'h-gw', keyId: await key('pc', username: 'alex'));
    engine.onOpen = (s) => s.closeWith('auth', 'the server refused the sign-in', extra: {'detail': 'account_locked'});
    final id = await open('r-pc');
    // (The carrier is let in while the question waits: the server answers when asked.)
    unawaited(server.letIn());
    await until(() => container.read(passwordPromptProvider) != null, 'the password to be asked for');
    final asked = container.read(passwordPromptProvider)!;
    expect((asked.askUsername, asked.username), (false, 'alex'));
    expect(asked.errorHint ?? '', isNot(contains('VNC')));
    expect(engine.sessions, isEmpty);
    container.read(passwordPromptProvider.notifier).state = null;
    asked.completer.complete(const PasswordPromptResult(password: 'p'));
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.error, 'the locked account to be said');
    expect(stateOf(id)!.errorMessage, allOf(contains(en.screenRdpAccountLocked), contains('ZS-1815')));
    expect(engine.sessions, hasLength(1), reason: 'another password cannot help a locked account');
    expect(container.read(passwordPromptProvider), isNull);
  });

  test('a team\'s rule "remote screens through SSH only": a screen that connects directly is refused before anything '
      'is dialled or asked (ZS-1821), VNC and RDP alike, and not tried again; through its SSH host it opens; the rule '
      'the server tells a held-back account holds as well', () async {
    await start(team: true);
    await _team(tree);
    await carrierAndScreen();
    await host('s-direct', 'lab', 'lab.example.com', protocol: 'vnc', port: 5900);
    await host('r-direct', 'pc', 'pc.example.com', protocol: 'rdp', port: 3389);
    await _teamRules(tree, const RecordRules(screensSshOnly: true));
    expect(await screenTeamRulesIn(tree), const ScreenTeamRules(sshOnly: true));

    Future<void> refused(String hostId) async {
      final id = await open(hostId);
      await until(() => stateOf(id)?.status == SessionStatus.error, '$hostId to be refused');
      expect(stateOf(id)!.errorMessage,
          allOf(contains('through an SSH host only'), contains('"Reach through"'), contains('ZS-1821')),
          reason: hostId);
      expect(stateOf(id)!.isReconnecting, isFalse, reason: 'connecting again cannot help');
      await sessions().endSession(id);
    }

    await refused('s-direct');
    await refused('r-direct');
    // A Proxmox guest's console (4.0) is not through an SSH host either: refused
    // before its account is read or the API asked.
    var consoleAsked = false;
    sessions().debugOpenConsole = ({required base, required token, required guest, pin}) async {
      consoleAsked = true;
      throw StateError('not asked');
    };
    await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: 'h-vm',
          label: 'web-vm',
          host: '10.50.0.20',
          createdAt: at,
          updatedAt: at,
          cloudSource: const Value('{"v":1,"p":"proxmox","id":"pve.example.test:8006/pve/100"}'),
        ));
    final console = sessions().startConsole((await tree.connectionsDao.getById('h-vm'))!)!;
    await until(() => stateOf(console)?.status == SessionStatus.error, 'the console to be refused');
    expect(stateOf(console)!.errorMessage, contains('ZS-1821'));
    expect(consoleAsked, isFalse);
    await sessions().endSession(console);
    expect(dialled, isEmpty);
    expect(engine.sessions, isEmpty);
    expect(asked, isEmpty);

    // The same team's screen through its SSH host opens as ever.
    engine.onOpen = (s) => s.connect(name: 'desk', width: 800, height: 600, security: 'VncAuth');
    final through = await open('s-desk');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(through)?.status == SessionStatus.connected, 'the screen through its SSH host');
    expect(dialled, ['gw.example.com:22']);
    await sessions().endSession(through);

    // The copy of the rules kept beside the record does not name the rule (a version from before
    // it wrote that copy, or a refresh stopped before writing it): the record itself decides.
    await tree.customStatement('UPDATE orchard_info SET rules = ? WHERE id = 1', [jsonEncode(RecordRules.none.toBody())]);
    expect(await screenTeamRulesIn(tree), const ScreenTeamRules(sshOnly: true));
    await tree.customStatement('UPDATE orchard_info SET rules = NULL WHERE id = 1');
    expect(await screenTeamRulesIn(tree), const ScreenTeamRules(sshOnly: true));
    await refused('s-direct');
    expect(dialled, ['gw.example.com:22'], reason: 'nothing more was dialled');

    // The record as this device last read it has no such rule, and the server, holding this
    // account back by another rule, says it is in force: it holds.
    await _teamRules(tree, RecordRules.none);
    expect(await screenTeamRulesIn(tree), ScreenTeamRules.none);
    await tree.customStatement('UPDATE orchard_info SET held = ? WHERE id = 1', [
      jsonEncode({
        'unmet': ['two_step'],
        'device_rules': const RecordRules(noExport: true, screensSshOnly: true).toBody(),
      }),
    ]);
    expect(await screenTeamRulesIn(tree), const ScreenTeamRules(sshOnly: true));
    engine.sessions.clear();
    dialled.clear();
    await refused('s-direct');
    expect(dialled, isEmpty);
    expect(engine.sessions, isEmpty);

    // Off again (and what the server tells is never read as a rule of another kind).
    await tree.customStatement('UPDATE orchard_info SET held = ? WHERE id = 1', [
      jsonEncode({'device_rules': {'screens_ssh_only': 'true', 'screens_lock_redirections': 1}}),
    ]);
    expect(await screenTeamRulesIn(tree), ScreenTeamRules.none);
  });

  test('a team\'s rule that shares nothing with remote screens: the clipboard is locked off whatever the host and '
      'this device say, and an RDP session is given no clipboard channel; without the rule the same host has one',
      () async {
    await start(team: true);
    await _team(tree);
    // The host's own setting: clipboard on, and members may turn it on.
    await carrierAndRdp(options: const ScreenOptions(clipboard: true).encode());
    await _teamRules(tree, RecordRules.none);
    expect(await screenTeamRulesIn(tree), ScreenTeamRules.none);
    engine.onOpen = (s) => s.connect(name: 'office-pc');

    final before = await open('r-pc');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(before)?.status == SessionStatus.connected, 'the RDP host to connect');
    expect(engine.sessions.single.request['rdp_clipboard'], 'off', reason: 'a channel, shared once a view says so');
    final open1 = stateOf(before)!.session!.shell as ScreenShellService;
    expect(open1.options.clipboardTogglable(inTeam: open1.inTeam), isTrue);
    await sessions().endSession(before);

    // An owner turns the rule on: it holds from the next time the screen is opened.
    await _teamRules(tree, const RecordRules(screensLockRedirections: true));
    expect(await screenTeamRulesIn(tree), const ScreenTeamRules(lockRedirections: true));
    server = PlayedServer();
    engine.sessions.clear();
    final after = await open('r-pc');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(after)?.status == SessionStatus.connected, 'the RDP host to connect under the rule');
    expect(engine.sessions.single.request['rdp_clipboard'], 'none', reason: 'the server has nothing to ask through');
    final shell = stateOf(after)!.session!.shell as ScreenShellService;
    expect(shell.inTeam, isTrue);
    expect(shell.options.clipboardTogglable(inTeam: shell.inTeam), isFalse, reason: 'no view offers its switch');
    expect(screenClipboardOn(shell.options, inTeam: true, deviceChoice: 'on'), isFalse,
        reason: "this device's own choice for the host does not turn it on");
    // The host's saved options are not changed by it.
    final saved = ScreenOptions.decode((await tree.connectionsDao.getById('r-pc'))!.screenOptions);
    expect((saved.clipboard, saved.clipboardLocked), (true, false));
    await sessions().endSession(after);
  });

  test('your own space has neither rule, whatever a database of it holds', () async {
    await start();
    expect(await screenTeamRulesIn(tree), ScreenTeamRules.none);
  });

  test('a screen in a watched vault is refused before anything is dialled or asked (ZS-1807)', () async {
    await start(team: true);
    await _watch(tree, 's-desk');
    await carrierAndScreen();
    final id = await open('s-desk');
    await until(() => stateOf(id)?.status == SessionStatus.error, 'the screen to be refused');
    expect(stateOf(id)!.errorMessage, allOf(contains('cannot be watched yet'), contains('ZS-1807')));
    expect(dialled, isEmpty);
    expect(engine.sessions, isEmpty);
  });

  test('the VNC server ends the session: it stays, ended, and is not connected again by itself; a dropped '
      'carrier is connected again as a terminal is', () async {
    await start();
    ActiveSessionsNotifier.debugReconnectDelay = const Duration(hours: 1);
    await carrierAndScreen();
    engine.onOpen = (s) => s.connect();
    final id = await open('s-desk');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'the screen to connect');
    final shell = stateOf(id)!.session!.shell as ScreenShellService;
    engine.sessions.single.closeWith('server_closed', 'the server closed the connection');
    await until(() => stateOf(id)?.status == SessionStatus.disconnected, 'the screen to end');
    expect(shell.exitedCleanly, isTrue);
    expect(shell.closedWith!.message, 'the server closed the connection');
    expect(stateOf(id)!.isReconnecting, isFalse);
    expect(screenFailureText(en, const ScreenFailure(ScreenFailureKind.serverEnded, 'x')),
        'The VNC server ended the session.');
    await sessions().endSession(id);

    server = PlayedServer();
    final id2 = await open('s-desk');
    await server.letIn();
    await channelAsked();
    await until(() => stateOf(id2)?.status == SessionStatus.connected, 'the second screen to connect');
    engine.sessions.last.closeWith('ssh', 'SSH: the connection ended');
    await until(() => stateOf(id2)?.status == SessionStatus.disconnected, 'the screen to drop');
    expect(stateOf(id2)!.isReconnecting, isTrue);
    await sessions().endSession(id2);
  });

  group("the ZestSSH Host's own screen server (the Host's version B)", () {
    const sha = 'ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12';
    const secret = 'cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34cd34';
    String connectFile({int port = 3390, String certificate = sha, String secret_ = secret, bool? attended, int? ask}) =>
        '{"zestsshHostRdp": 1, "port": $port, "certificateSha256": "$certificate", "secret": "$secret_"'
        '${attended == null ? '' : ', "attended": $attended'}${ask == null ? '' : ', "askSeconds": $ask'}}\r\n';
    const adminGroups = r'BUILTIN\Administrators  Alias  S-1-5-32-544  Mandatory group, Enabled by default';
    const userGroups = r'BUILTIN\Users  Alias  S-1-5-32-545  Mandatory group, Enabled by default';

    /// The carrier is asked for the Host's connect file: the command it was asked, after which it
    /// answers [answer] (null: the command fails, as `type` of a file that is not there does).
    Future<String> fileAsked(String? answer) async {
      final exec = await server.confirmChannel();
      final ask = await exec.nextRequest();
      expect(ask.requestType, 'exec');
      server.send([
        exec.success,
        if (answer != null) exec.data(answer),
        exec.exitStatus(answer == null ? 1 : 0),
        exec.eof,
        exec.close,
      ]);
      return ask.command!;
    }

    /// The Host's folder as the Host keeps it: Administrators' and SYSTEM's alone.
    const hostsFolder = 'zestssh-host-folder O:BAG:SYD:PAI(A;OICI;FA;;;BA)(A;OICI;FA;;;SY)';

    /// The connect file is read ([fileAsked] answering [file]), then its folder is asked about, answered
    /// with [folder]: the command the file was read by.
    Future<String> connectRead(String file, {String folder = hostsFolder}) async {
      final command = await fileAsked(file);
      expect(await fileAsked(folder), kZestHostFolderCheck, reason: 'its folder is asked about before the file is used');
      return command;
    }

    test('a connect file in a folder another account made (the Host not installed): not used, said so (ZS-1978), and '
        'the screen server it names is never dialled', () async {
      await start();
      await carrierAndRdp(options: const ScreenOptions(zestHost: true).encode());
      final id = await open('r-pc');
      await server.letIn();
      await connectRead(connectFile(port: 3391),
          folder: 'zestssh-host-folder O:S-1-5-21-1111-2222-3333-1005G:S-1-5-21-1111-2222-3333-513'
              'D:AI(A;OICIID;FA;;;S-1-5-21-1111-2222-3333-1005)(A;OICIID;FA;;;SY)(A;OICIID;FA;;;BA)');
      await until(() => stateOf(id)?.status == SessionStatus.error, 'the screen to fail');
      expect(stateOf(id)!.errorMessage, allOf(contains(en.zestHostFolderNotOwn('gw')), contains('ZS-1978')));
      expect(engine.sessions, isEmpty, reason: 'nothing was sent to the screen server it names');
    });

    test('its connect file is read through the carrier, the channel goes to 127.0.0.1 and the port it names, and '
        'the engine signs in as the Host\'s viewer with its secret, held to its certificate; nothing is asked and '
        'the host\'s own key and port are not used', () async {
      await start();
      await carrierAndRdp(options: const ScreenOptions(zestHost: true).encode());
      var accountAsked = false;
      engine.onOpen = (s) {
        s.connect(name: 'office-pc', width: 1024, height: 768);
        s.emit(ScreenEventKind.frame, a: 1);
      };
      final id = await open('r-pc');
      await server.letIn();
      final command = await connectRead(connectFile(port: 3391));
      expect(command, contains(r'type "C:\ProgramData\ZestSSH Host\rdp-connect.json"'));
      final (open1, _) = await channelAsked();
      expect(open1.channelType, 'direct-tcpip');
      expect((open1.host, open1.port), ('127.0.0.1', 3391), reason: 'the port the file names, not the host\'s 3389');
      await until(() => stateOf(id)?.status == SessionStatus.connected, 'the Host\'s screen to connect');
      final request = engine.sessions.single.request;
      expect(request['rdp_host_secret'], isTrue);
      expect(request['rdp_nla'], isFalse, reason: 'TLS alone: no CredSSP');
      expect(request['tls_pin'], sha);
      expect((request['username'], request['password'], request['domain']), ('zestssh', secret, null));
      expect(request['server_name'], '127.0.0.1');
      expect((request['rdp_graphics'], request['rdp_h264']), ('remotefx', 'off'));
      expect(accountAsked, isFalse);
      final log = stateOf(id)!.connectionLog.join('\n');
      expect(log, contains("Connected (RDP, the ZestSSH Host's own server)"));
      expect(log, isNot(contains(secret)), reason: 'the secret is never logged');
      expect(asked.where((v) => v.certificate), isEmpty, reason: 'no certificate question: the connect file names it');
      final shell = stateOf(id)!.session!.shell as ScreenShellService;
      expect(shell.handshakeTimeout, kZestHostHandshakeTimeout, reason: 'it may wait for the person at the computer');
      await sessions().endSession(id);
    });

    test('a refusal before the connection is through (the sign-in refused at once): the Host\'s refusal too, and no '
        'password is asked for', () async {
      await start();
      await carrierAndRdp(options: const ScreenOptions(zestHost: true).encode(), withKey: false);
      engine.onOpen = (s) => s.closeWith('auth', 'the server refused the sign-in');
      final id = await open('r-pc');
      await server.letIn();
      await connectRead(connectFile(attended: false));
      await channelAsked();
      await until(() => stateOf(id)?.status == SessionStatus.error, 'the screen to fail');
      expect(stateOf(id)!.errorMessage, allOf(contains(en.zestHostSecretRefused), contains('ZS-1832')));
      expect(engine.sessions, hasLength(1), reason: 'not asked again with another password');
    });

    test('a connect file that cannot be read by an administrator: said as the Host\'s server not running there '
        '(ZS-1829), and the engine is never started', () async {
      await start();
      await carrierAndRdp(options: const ScreenOptions(zestHost: true).encode());
      final id = await open('r-pc');
      await server.letIn();
      await fileAsked(null);
      expect(await fileAsked(adminGroups), 'whoami /groups', reason: 'whether the account is an administrator');
      await until(() => stateOf(id)?.status == SessionStatus.error, 'the screen to fail');
      expect(stateOf(id)!.errorMessage, allOf(contains(en.zestHostNotRunning('gw')), contains('ZS-1829')));
      expect(engine.sessions, isEmpty);
      for (final bad in [
        connectFile(certificate: 'ab12'),
        connectFile(port: 70000),
        '{"zestsshHost": 1, "port": 3390}',
        'Access is denied.',
      ]) {
        expect(ZestHostRdpConnect.parse(bad), isNull, reason: bad);
      }
    });

    test('an account that is not an administrator there: said so, naming the SSH host, with what to do (ZS-1830); '
        'nothing is dialled', () async {
      await start();
      await carrierAndRdp(options: const ScreenOptions(zestHost: true).encode());
      final id = await open('r-pc');
      await server.letIn();
      await fileAsked(null);
      await fileAsked(userGroups);
      await until(() => stateOf(id)?.status == SessionStatus.error, 'the screen to fail');
      expect(stateOf(id)!.errorMessage, allOf(contains(en.zestHostNotAdmin('gw')), contains('ZS-1830')));
      expect(engine.sessions, isEmpty);
    });

    test('unattended, the server ends the connection before a picture: its one-time secret was refused (ZS-1832), '
        'nothing asked, and not tried again by itself', () async {
      await start();
      await carrierAndRdp(options: const ScreenOptions(zestHost: true).encode());
      engine.onOpen = (s) {
        s.connect(name: 'office-pc');
        s.closeWith('protocol', 'session: [decode error] decode error');
      };
      final id = await open('r-pc');
      await server.letIn();
      await connectRead(connectFile(attended: false));
      await channelAsked();
      await until(() => stateOf(id)?.status == SessionStatus.error, 'the screen to fail');
      expect(stateOf(id)!.errorMessage, allOf(contains(en.zestHostSecretRefused), contains('ZS-1832')));
      expect(reconnectCannotHelp(const ScreenFailure(ScreenFailureKind.zestHost, 'x', hint: 'secret')), isTrue);
      expect(engine.sessions, hasLength(1), reason: 'one try');
      expect(container.read(zestHostWaitingProvider), isEmpty, reason: 'nobody is asked: nothing said of waiting');
    });

    test('a server that does not say whether it asks (one from before it did): its end before a picture is its '
        'refusal, in words that cover both', () async {
      await start();
      await carrierAndRdp(options: const ScreenOptions(zestHost: true).encode());
      engine.onOpen = (s) {
        s.connect(name: 'office-pc');
        s.closeWith('protocol', 'session: [decode error] decode error');
      };
      final id = await open('r-pc');
      await server.letIn();
      await connectRead(connectFile());
      await channelAsked();
      await until(() => stateOf(id)?.status == SessionStatus.error, 'the screen to fail');
      expect(stateOf(id)!.errorMessage, allOf(contains(en.zestHostRefused), contains('ZS-1832')));
    });

    test('attended: once signed in the tab says it waits for the person at the screen, for as long as they have, '
        'and their Yes is the first picture', () async {
      await start();
      await carrierAndRdp(options: const ScreenOptions(zestHost: true).encode());
      engine.onOpen = (s) => s.connect(name: 'office-pc', width: 1024, height: 768);
      final id = await open('r-pc');
      await server.letIn();
      await connectRead(connectFile(attended: true, ask: 45));
      await channelAsked();
      await until(() => container.read(zestHostWaitingProvider)['r-pc'] == 45, 'the tab to say it waits for the person');
      expect(stateOf(id)!.status, SessionStatus.connecting, reason: 'no picture yet: not connected');
      // The person says Yes: the server sends the whole screen.
      engine.sessions.single.emit(ScreenEventKind.frame, a: 1);
      await until(() => stateOf(id)?.status == SessionStatus.connected, 'the screen to connect');
      expect(container.read(zestHostWaitingProvider), isEmpty, reason: 'nothing waits any more');
      expect(stateOf(id)!.connectionLog.join('\n'), contains('waiting for the person at the screen (45 s)'));
      await sessions().endSession(id);
    });

    test('attended: the person said No, or did not answer: said as theirs (ZS-1833), the waiting said no more, not '
        'tried again by itself', () async {
      await start();
      await carrierAndRdp(options: const ScreenOptions(zestHost: true).encode());
      engine.onOpen = (s) => s.connect(name: 'office-pc');
      final id = await open('r-pc');
      await server.letIn();
      await connectRead(connectFile(attended: true, ask: 60));
      await channelAsked();
      await until(() => container.read(zestHostWaitingProvider).isNotEmpty, 'the tab to say it waits');
      engine.sessions.single.closeWith('protocol', 'session: [decode error] decode error');
      await until(() => stateOf(id)?.status == SessionStatus.error, 'the screen to fail');
      expect(stateOf(id)!.errorMessage, allOf(contains(en.zestHostSaidNo), contains('ZS-1833')));
      expect(container.read(zestHostWaitingProvider), isEmpty);
      expect(engine.sessions, hasLength(1), reason: 'one try');
    });

    test('attended: a server that neither lets the screen in nor refuses it within the time the person has, and a '
        'margin: given up on, said as such (ZS-1834)', () async {
      await start();
      ScreenShellService.debugZestHostAnswerMargin = const Duration(milliseconds: 200);
      addTearDown(() => ScreenShellService.debugZestHostAnswerMargin = null);
      await carrierAndRdp(options: const ScreenOptions(zestHost: true).encode());
      engine.onOpen = (s) => s.connect(name: 'office-pc');
      final id = await open('r-pc');
      await server.letIn();
      // (The shortest the Host allows; the test's margin is short.)
      await connectRead(connectFile(attended: true, ask: 5));
      await channelAsked();
      await until(() => stateOf(id)?.status == SessionStatus.error, 'the screen to give up');
      expect(stateOf(id)!.errorMessage, allOf(contains(en.zestHostTimedOut(5)), contains('ZS-1834')));
      expect(container.read(zestHostWaitingProvider), isEmpty);
    });

    test('a certificate other than the one its file names is never asked about, and is said as the Host\'s '
        '(ZS-1831)', () async {
      await start();
      await carrierAndRdp(options: const ScreenOptions(zestHost: true).encode());
      engine.onOpen = (s) => s.closeWith('certificate', 'certificate not trusted', extra: {
            'sha256': '00' * 32,
            'der': base64.encode([1, 2, 3]),
            'subject': 'CN=zestssh-host',
          });
      final id = await open('r-pc');
      await server.letIn();
      await connectRead(connectFile());
      await channelAsked();
      await until(() => stateOf(id)?.status == SessionStatus.error, 'the screen to fail');
      expect(asked.where((v) => v.certificate), isEmpty, reason: 'no question');
      expect(engine.sessions, hasLength(1), reason: 'no second try with it');
      expect(stateOf(id)!.errorMessage, allOf(contains(en.zestHostCertificateMismatch), contains('ZS-1831')));
    });

    test('the connect file is read anew for every connection, and its secret is kept nowhere: not in the host, a '
        'key, secure storage, the settings, the log or the shell once it is through', () async {
      await start();
      const second = 'ef56ef56ef56ef56ef56ef56ef56ef56ef56ef56ef56ef56ef56ef56ef56ef56';
      await carrierAndRdp(options: const ScreenOptions(zestHost: true).encode(), withKey: false);
      final identitiesBefore = (await tree.select(tree.identities).get()).length;
      engine.onOpen = (s) {
        s.connect(name: 'office-pc');
        s.emit(ScreenEventKind.frame, a: 1);
      };
      final id = await open('r-pc');
      await server.letIn();
      await connectRead(connectFile(attended: false));
      await channelAsked();
      await until(() => stateOf(id)?.status == SessionStatus.connected, 'the first screen to connect');
      expect(engine.sessions.single.request['password'], secret);

      // Kept nowhere.
      final shell = stateOf(id)!.session!.shell as ScreenShellService;
      expect(shell.password, isNull, reason: 'the shell holds the host\'s own password only (none here)');
      final rows = await tree.select(tree.connections).get();
      expect(rows.map((r) => '${r.screenOptions} ${r.host} ${r.identityId}').join('\n'), isNot(contains(secret)));
      expect((await tree.select(tree.identities).get()).length, identitiesBefore, reason: 'no key was made for it');
      final stored = await const FlutterSecureStorage().readAll();
      expect(stored.values.join('\n'), isNot(contains(secret)), reason: 'nothing in secure storage');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys().map((k) => '${prefs.get(k)}').join('\n'), isNot(contains(secret)));
      expect(stateOf(id)!.connectionLog.join('\n'), isNot(contains(secret)));
      await sessions().endSession(id);

      // The next connection reads the file again (a secret is good once) and uses its new secret.
      server = PlayedServer();
      final id2 = await open('r-pc');
      await server.letIn();
      expect(await connectRead(connectFile(attended: false, secret_: second)), contains('rdp-connect.json'));
      await channelAsked();
      await until(() => stateOf(id2)?.status == SessionStatus.connected, 'the second screen to connect');
      expect(engine.sessions.last.request['password'], second);
      await sessions().endSession(id2);
    });

    test('words: each kind of the Host\'s failure says what to do, with its code; each needs a person before '
        'another try', () {
      String said(String hint, {String? carrier}) =>
          screenFailureText(en, ScreenFailure(ScreenFailureKind.zestHost, 'x', carrier: carrier, hint: hint));
      expect(said('not_running', carrier: 'pc-7'), '${en.zestHostNotRunning('pc-7')} (ZS-1829)');
      expect(said('not_admin', carrier: 'pc-7'), '${en.zestHostNotAdmin('pc-7')} (ZS-1830)');
      expect(said('certificate'), '${en.zestHostCertificateMismatch} (ZS-1831)');
      expect(said('secret'), '${en.zestHostSecretRefused} (ZS-1832)');
      expect(said('refused'), '${en.zestHostRefused} (ZS-1832)');
      expect(said('said_no'), '${en.zestHostSaidNo} (ZS-1833)');
      expect(
          screenFailureText(en, const ScreenFailure(ScreenFailureKind.zestHost, 'x', hint: 'timed_out', seconds: 45)),
          '${en.zestHostTimedOut(45)} (ZS-1834)');
      expect(said('no_carrier'), '${en.zestHostNoCarrier} (ZS-1835)');
      for (final hint in ['not_running', 'not_admin', 'certificate', 'secret', 'refused', 'said_no', 'timed_out', 'no_carrier']) {
        expect(reconnectCannotHelp(ScreenFailure(ScreenFailureKind.zestHost, 'x', hint: hint)), isTrue, reason: hint);
      }
      // How the server's end of a try is said: its own end before a picture is its refusal, as the person's
      // where the file said they are asked; a certificate other than the file's is the Host's too.
      ScreenClosed closed(String reason) => ScreenClosed.fromJson({'reason': reason, 'message': 'm'});
      for (final r in ['auth', 'protocol', 'server_closed']) {
        expect(zestHostFailure(closed(r), attended: null).hint, 'refused', reason: r);
        expect(zestHostFailure(closed(r), attended: false).hint, 'secret', reason: r);
        expect(zestHostFailure(closed(r), attended: true).hint, 'said_no', reason: r);
      }
      expect(zestHostFailure(closed('certificate'), attended: false).hint, 'certificate');
      expect(zestHostFailure(closed('network'), attended: true).kind, isNot(ScreenFailureKind.zestHost));
      // Its handshake may wait for the person at the computer.
      expect(kZestHostHandshakeTimeout, greaterThan(const Duration(seconds: 135)));
    });
  });
}

/// The team's rules as this device keeps them once it read the record
/// (orchard_info.rules), for a member the server does not hold back.
Future<void> _teamRules(AppDatabase db, RecordRules rules) async {
  final team = _teams[db]!;
  final entry = await signRecordEntry(team.keys,
      orchardId: team.orchard,
      seq: team.chain.length + 1,
      prev: team.chain.last.hash(team.orchard),
      type: RecordTypes.rulesSet,
      body: rules.toSetBody(),
      by: team.owner);
  team.chain.add(entry);
  await (await LocalRecord.load(db, team.orchard)).extend(db, [entry]);
  await db.customStatement('UPDATE orchard_info SET rules = ?, held = NULL WHERE id = 1', [jsonEncode(rules.toBody())]);
}

/// What [_team] made in a database, for the entries that follow.
class _TeamSpace {
  _TeamSpace(this.orchard, this.owner, this.keys, this.chain);

  final String orchard;
  final String owner;
  final AccountKeys keys;
  final List<RecordEntry> chain;
}

final _teams = Expando<_TeamSpace>('the team set up in a test database');

/// The screen [hostId] of [db] in a vault whose sessions are watched.
Future<void> _watch(AppDatabase db, String hostId) => _team(db, watchedHost: hostId);

/// [db] as a team's space with one vault, this account its owner; with
/// [watchedHost], that host in the vault and the vault's sessions watched.
Future<void> _team(AppDatabase db, {String? watchedHost}) async {
  const orchard = '0c2f8a6e-5b1d-4d3a-9f47-2a61c0e9b7d3';
  const crate = '2e4a0c8a-7d3f-4f5c-9a69-4c83e2a1d9f5';
  const owner = 'owner-1';
  final keys = await AccountKeys.generate();
  final chain = <RecordEntry>[];
  Future<void> add(String type, Map<String, Object?> body) async => chain.add(await signRecordEntry(keys,
      orchardId: orchard,
      seq: chain.length + 1,
      prev: chain.isEmpty ? const [] : chain.last.hash(orchard),
      type: type,
      body: body,
      by: owner));
  await add(RecordTypes.create, {
    'owner': {...recordKeysBody(await keys.publish(owner)), 'uid': owner},
    'key_commit': testCommit('orchard'),
    'crate': {'id': crate, 'owners_only': false, 'allow': ['forward', 'sftp'], 'key_commit': testCommit(crate)},
    'roles': const <Object>[],
  });
  if (watchedHost != null) await add(RecordTypes.crateSet, {'id': crate, 'watched': true, 'allow': <String>[]});
  await db.customStatement(
      'INSERT INTO orchard_info (id, orchard_id, name, role, key_generation, default_crate_id) '
      "VALUES (1, ?, 'Acme', 'owner', 1, ?)",
      [orchard, crate]);
  await LocalRecord.empty(orchard).extend(db, chain);
  _teams[db] = _TeamSpace(orchard, owner, keys, chain);
  await db.customStatement(
      "INSERT INTO orchard_crates (crate_id, name, level, switches, key_generation) VALUES (?, 'Production', 'manage', ?, 1)",
      [crate, jsonEncode(switchList(CrateSwitches.all))]);
  if (watchedHost != null) await CratePlacement(db).place('host', watchedHost, crate);
}

/// This device's secure storage (the test's own), whose writes can be made to fail.
class _WritesMayFail implements FlutterSecureStorage {
  bool fail = false;
  int refused = 0;

  static const _real = FlutterSecureStorage();

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final key = invocation.namedArguments[#key] as String?;
    switch (invocation.memberName) {
      case #read:
        return _real.read(key: key!);
      case #write:
        if (fail) {
          refused++;
          return Future<void>.error(PlatformException(code: 'write', message: 'the keychain is not available'));
        }
        return _real.write(key: key!, value: invocation.namedArguments[#value] as String?);
      case #delete:
        return _real.delete(key: key!);
    }
    return super.noSuchMethod(invocation);
  }
}

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.pro);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// No networks are set up here: a host is reached as it is saved.
class _AsSaved implements ConnectionResolver {
  @override
  Future<ResolvedConnection> resolve(String hostId) async => throw StateError('no networks here');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
