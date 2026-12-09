import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/core/theme/group_color.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/connect_as.dart';
import 'package:zestssh/features/hosts/host_sign_ins.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/features/networks/models/network.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/known_hosts_service.dart';
import 'package:zestssh/services/ssh_service.dart' show SSHHostKey;

/// A host's other sign-ins with users of their own (5.4) through the app's
/// own sign-in, against a real SSH server: a session opened from a "Connect
/// as" entry signs in as that entry's user with that entry's key, whatever
/// the key's own user and the host's are; the same key twice with two users;
/// an entry that names none signs in as its key's; an entry stands above a
/// network rule; and one the host no longer has is not opened as the
/// default.
///
/// One key is used for every sign-in here, saved under two names: with the
/// user the server takes, and with a user it does not ("nobody"). Whether a
/// session connects therefore says which user name was sent.
///
/// The server is the WSL test sshd on 127.0.0.1:2299 (tool/test_sshd.sh
/// starts it); `client_ed25519` signs in as the user the tests run as. Skips
/// itself when the server is not there. Override the location with
/// ZESTSSH_TEST_SSHD_HOST / _PORT / _USER / _DIR.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final sshHost = env['ZESTSSH_TEST_SSHD_HOST'] ?? '127.0.0.1';
  final sshPort = int.tryParse(env['ZESTSSH_TEST_SSHD_PORT'] ?? '') ?? 2299;
  final user = env['ZESTSSH_TEST_SSHD_USER'] ?? env['USERNAME'] ?? env['USER'] ?? '';
  final dir = env['ZESTSSH_TEST_SSHD_DIR'] ?? '//wsl.localhost/Ubuntu/home/$user/zestssh-sshd-test';
  final en = lookupAppLocalizations(const Locale('en'));
  var up = false;
  String? keyPem;
  SSHHostKey? hostKey;
  late AppDatabase tree;
  late ProviderContainer container;

  setUpAll(() async {
    try {
      final file = File('$dir/client_ed25519');
      if (!file.existsSync()) return;
      keyPem = file.readAsStringSync();
      // The server's host key, as a person approves it once.
      final client = SSHClient(
        await SSHSocket.connect(sshHost, sshPort, timeout: const Duration(seconds: 2)),
        username: user,
        identities: SSHKeyPair.fromPem(keyPem!),
        onVerifyHostKey: (type, bytes) {
          hostKey = SSHHostKey(type: type, bytes: Uint8List.fromList(bytes));
          return true;
        },
      );
      await client.authenticated.timeout(const Duration(seconds: 20));
      client.close();
      up = true;
    } catch (_) {
      up = false;
    }
  });

  /// The app with two keys that are one key file: `id-right`, whose user the
  /// server takes, and `id-wrong`, whose user ("nobody") it does not.
  Future<void> start(ConnectionResolver resolver) async {
    FlutterSecureStorage.setMockInitialValues({
      'identity_key_id-right': keyPem!,
      'identity_key_id-wrong': keyPem!,
    });
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    L10nGlobal.update(en);
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
      connectionResolverProvider.overrideWithValue(resolver),
    ]);
    container.read(databaseSessionProvider.notifier).seed(tree);
    final at = DateTime(2026, 12, 7);
    for (final (id, username) in [('id-right', user), ('id-wrong', 'nobody')]) {
      await tree.into(tree.identities).insert(IdentitiesCompanion.insert(
            id: id,
            label: id,
            username: username,
            authMethod: 'publicKey',
            createdAt: at,
          ));
    }
    await KnownHostsService(tree.knownHostsDao).trustHost(sshHost, sshPort, hostKey!);
  }

  Future<Connection> host(String id, {required String key, String? username, String? via}) async {
    final at = DateTime(2026, 12, 7);
    await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: id,
          label: id,
          host: sshHost,
          port: Value(sshPort),
          identityId: Value(key),
          username: Value(username),
          connectViaId: Value(via),
          createdAt: at,
          updatedAt: at,
        ));
    return (await tree.connectionsDao.getById(id))!;
  }

  tearDown(() async {
    if (!up) return;
    container.dispose();
    await tree.close();
  });

  ActiveSessionsNotifier sessions() => container.read(activeSessionsProvider.notifier);
  SessionState? stateOf(String id) => container.read(activeSessionsProvider)[id];

  Future<SessionState> settled(String id) async {
    final clock = Stopwatch()..start();
    while (stateOf(id)?.status != SessionStatus.connected && stateOf(id)?.status != SessionStatus.error) {
      if (clock.elapsed > const Duration(seconds: 40)) fail('waited for the session: ${stateOf(id)?.connectionLog}');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    return stateOf(id)!;
  }

  Future<void> expectSignedInAs(String id, String who) async {
    final state = await settled(id);
    expect(state.status, SessionStatus.connected, reason: '${state.connectionLog}');
    expect(state.username, who);
    await sessions().endSession(id);
  }

  Future<SessionState> expectRefused(String id) async {
    final state = await settled(id);
    expect(state.status, SessionStatus.error, reason: 'the server takes no such user: ${state.connectionLog}');
    await sessions().endSession(id);
    return state;
  }

  bool skip() {
    if (!up) markTestSkipped('no test sshd at $sshHost:$sshPort');
    return !up;
  }

  test('a session opened from a Connect as entry signs in as that entry\'s user, with that entry\'s key: the '
      'key\'s own user is another, and so is the host\'s', () async {
    if (skip()) return;
    await start(_AsSaved());
    // The default sign-in is refused (nobody), and the key's own user is refused (nobody): only the user the
    // entry names makes it connect.
    final web = await host('h-web', key: 'id-wrong', username: 'nobody');
    await tree.hostAccountsDao.setOtherSignIns('h-web', [HostSignIn('id-wrong', user)]);
    final entry = (await hostAccountChoicesIn(tree, 'h-web')).single;
    expect(entry.username, user);
    expect(entry.id, HostSignIn('id-wrong', user).token);
    final id = sessions().startSession(web, asAccount: entry.id);
    expect(sessions().accountOf(id), entry.id, reason: 'what opening it again signs in with');
    await expectSignedInAs(id, user);
    // And the plain connect is the default still.
    await expectRefused(sessions().startSession(web));
  });

  test('the entry\'s user is the one sent, not its key\'s: an entry that names a user the server does not take is '
      'refused though its key would sign in', () async {
    if (skip()) return;
    await start(_AsSaved());
    final web = await host('h-web', key: 'id-right');
    await tree.hostAccountsDao.setOtherSignIns('h-web', const [HostSignIn('id-right', 'nobody')]);
    await expectRefused(sessions().startSession(web, asAccount: const HostSignIn('id-right', 'nobody').token));
    await expectSignedInAs(sessions().startSession(web), user);
  });

  test('the same key on a host twice with two users: each entry signs in as its own', () async {
    if (skip()) return;
    await start(_AsSaved());
    final web = await host('h-web', key: 'id-right', username: 'nobody');
    await tree.hostAccountsDao
        .setOtherSignIns('h-web', [HostSignIn('id-wrong', user), const HostSignIn('id-wrong', 'nobody2')]);
    final entries = await hostAccountChoicesIn(tree, 'h-web');
    expect([for (final e in entries) e.username], [user, 'nobody2']);
    await expectSignedInAs(sessions().startSession(web, asAccount: entries[0].id), user);
    await expectRefused(sessions().startSession(web, asAccount: entries[1].id));
  });

  test('an entry that names no user signs in as its key\'s own, never as the user the host names: the default\'s '
      'key as its own user beside the default', () async {
    if (skip()) return;
    await start(_AsSaved());
    final web = await host('h-web', key: 'id-right', username: 'nobody');
    await tree.hostAccountsDao.setOtherSignIns('h-web', const [HostSignIn('id-right')]);
    final entry = (await hostAccountChoicesIn(tree, 'h-web')).single;
    expect((entry.id, entry.username), ('id-right', user));
    await expectSignedInAs(sessions().startSession(web, asAccount: entry.id), user);
    await expectRefused(sessions().startSession(web));
  });

  test("an entry's user stands above a network rule's user name, as a chosen account always did", () async {
    if (skip()) return;
    await start(_OnTheOfficeNetwork(sshHost, sshPort, ruleUser: 'nobody'));
    final web = await host('h-web', key: 'id-right');
    await tree.hostAccountsDao.setOtherSignIns('h-web', [HostSignIn('id-wrong', user)]);
    await expectSignedInAs(sessions().startSession(web, asAccount: HostSignIn('id-wrong', user).token), user);
  });

  test('a session asked to sign in as an entry the host no longer has is not opened as the default instead',
      () async {
    if (skip()) return;
    await start(_AsSaved());
    final web = await host('h-web', key: 'id-right');
    await tree.hostAccountsDao.setOtherSignIns('h-web', [HostSignIn('id-wrong', user)]);
    // The entry's user was changed since: the one asked for is gone.
    await tree.hostAccountsDao.setOtherSignIns('h-web', const [HostSignIn('id-wrong', 'other')]);
    final state = await settled(sessions().startSession(web, asAccount: HostSignIn('id-wrong', user).token));
    expect(state.status, SessionStatus.error);
    expect(state.errorMessage ?? state.connectionLog.join('\n'), contains(en.sessionAccountGone.substring(0, 40)));
  });

  /// What the session says now: its failure and its log.
  String said(String id) => '${stateOf(id)?.errorMessage ?? ''}\n${(stateOf(id)?.connectionLog ?? const []).join('\n')}';
  final gone = en.sessionAccountGone.substring(0, 40);

  Future<void> until(bool Function() check, String what, {int seconds = 40}) async {
    final clock = Stopwatch()..start();
    while (!check()) {
      if (clock.elapsed > Duration(seconds: seconds)) fail('waited for $what: ${stateOf('?')}');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  test('a session opened as another sign-in, whose sign-in is taken off the host while its connection is down, is '
      'not connected again as the default by itself: it says the sign-in is gone, and so does Reconnect', () async {
    if (skip()) return;
    await start(_AsSaved());
    // The default sign-in would connect: were it used in place of the one that is gone, the session would be
    // connected again.
    final web = await host('h-web', key: 'id-right');
    final entry = HostSignIn('id-wrong', user);
    await tree.hostAccountsDao.setOtherSignIns('h-web', [entry]);
    final id = sessions().startSession(web, asAccount: entry.token);
    expect((await settled(id)).status, SessionStatus.connected);

    await tree.hostAccountsDao.setOtherSignIns('h-web', const []);
    // The server's process for this connection, ended as a host that goes down ends it.
    sessions().sendInput(id, Uint8List.fromList(utf8.encode('kill -KILL \$PPID\n')), atStart: true);
    await until(() => stateOf(id)?.status != SessionStatus.connected, 'the drop');
    await until(() => said(id).contains(gone), 'the try that connects it again to say the sign-in is gone');
    await until(() => stateOf(id)?.isReconnecting == false, 'the tries to stop');
    expect(stateOf(id)?.status, isNot(SessionStatus.connected));
    expect(sessions().accountOf(id), entry.token, reason: 'the session is still that sign-in\'s');
    final log = stateOf(id)!.connectionLog.length;
    await Future<void>.delayed(const Duration(seconds: 4));
    expect(stateOf(id)?.status, isNot(SessionStatus.connected), reason: 'no later try connects it as the default');
    expect(stateOf(id)?.isReconnecting, isFalse, reason: 'nor is one waiting: trying again cannot help');
    expect(stateOf(id)!.connectionLog.skip(log).where((l) => l.contains('Authenticated')), isEmpty);

    // Reconnect, asked for by the person: the same answer, and still nothing as the default.
    sessions().reconnectNow(id);
    await until(() => stateOf(id)?.isReconnecting == true || said(id).contains(gone), 'the try asked for');
    await until(() => stateOf(id)?.isReconnecting == false, 'the try asked for to end');
    expect(stateOf(id)?.status, isNot(SessionStatus.connected));
    expect(said(id), contains(gone));
    expect(sessions().accountOf(id), entry.token);
    await sessions().endSession(id);
  });

  test('a session asked to sign in with a token that cannot be read (a control character in its user, a user too '
      'long) is not opened as the default: the sign-in is gone', () async {
    if (skip()) return;
    await start(_AsSaved());
    // The default sign-in would connect, and the tokens name its key.
    final web = await host('h-web', key: 'id-right');
    for (final token in ['id-right\nno\u0007body', 'id-right\n${'a' * 256}', 'id-right\n', '\n$user']) {
      final id = sessions().startSession(web, asAccount: token);
      final state = await settled(id);
      expect(state.status, SessionStatus.error, reason: 'opened with ${token.length} characters of token');
      expect('${state.errorMessage}\n${state.connectionLog.join('\n')}', contains(gone));
      await sessions().endSession(id);
    }
    await expectSignedInAs(sessions().startSession(web), user);
  });
}

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// No networks are set up: a host is reached as it is saved.
class _AsSaved implements ConnectionResolver {
  @override
  Future<ResolvedConnection> resolve(String hostId) async => throw StateError('no networks here');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The device is on a network that has a rule for the host: its address as
/// saved, its own key, and [ruleUser] as its user name (null: the rule names
/// none).
class _OnTheOfficeNetwork implements ConnectionResolver {
  _OnTheOfficeNetwork(this.host, this.port, {required this.ruleUser});

  final String host;
  final int port;
  final String? ruleUser;

  @override
  Future<ResolvedConnection> resolve(String hostId) async => ResolvedConnection(
        hostId: hostId,
        network: const Network(
          id: 'n-office',
          name: 'Office',
          color: GroupColor.blue,
          icon: LucideIcons.globe,
          triggers: [AlwaysTrigger()],
          isFallback: false,
        ),
        address: host,
        port: port,
        username: ruleUser ?? '',
        ruleUsername: ruleUser,
        identityKeyId: 'id-wrong',
        jumpChain: const [],
        bringUpVpnHostId: null,
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
