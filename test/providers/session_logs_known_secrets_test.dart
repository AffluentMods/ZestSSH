// What the app itself knows to be secret in a session stays out of the
// session's logs, its team's and the person's own file, where the host
// prints it back: a saved password typed with "Type a saved password" at a
// prompt that shows what is typed (sudo did not ask this time), and the
// password the session signed in with, typed again by hand at such a prompt.
//
// The sessions are the app's own, started the way the app starts them. The
// first is over a shell the test plays, which shows what is typed as a shell
// at its prompt does; the second signs in to a host played on the loopback
// address with a saved password. The team's log is a real one: sealed, sent
// to a server the test plays, and read back as an owner reads it.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/features/orchards/orchard_service.dart';
import 'package:zestssh/features/orchards/sessionlogs/team_session_logs.dart';
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/features/orchards/sync/crate_sync_engine.dart';
import 'package:zestssh/features/session_logs/session_log_secrets.dart';
import 'package:zestssh/features/teams/crypto/account_keys.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/known_hosts_service.dart';
import 'package:zestssh/services/session_log_service.dart';
import 'package:zestssh/services/ssh_service.dart';

import '../../packages/zest_ssh_core/test/src/played_listener.dart';
import '../../packages/zest_ssh_core/test/src/played_server.dart';
import '../features/orchards/fake_crate_server.dart';
import '../features/sharing/share_fakes.dart' show until;
import '../helpers/played_sign_in.dart';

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

/// The shell of a session the test plays: it shows what is typed, as a shell
/// at its prompt does, and prints what the test has it print.
class _Host extends ShellService {
  final _out = StreamController<Uint8List>.broadcast();
  final _state = StreamController<bool>.broadcast();
  bool _connected = false;

  /// The host prints [text].
  void prints(String text) => _out.add(Uint8List.fromList(utf8.encode(text)));

  @override
  Future<void> connect() async {
    _connected = true;
    _state.add(true);
  }

  @override
  Future<void> disconnect() async {
    if (!_connected) return;
    _connected = false;
    _state.add(false);
  }

  @override
  Stream<Uint8List> get stdout => _out.stream;

  @override
  Stream<Uint8List> get stderr => const Stream.empty();

  @override
  void write(Uint8List data) => _out.add(Uint8List.fromList([
        for (final b in data)
          if (b == 0x0d) ...[0x0d, 0x0a] else b,
      ]));

  @override
  void resize(int width, int height) {}

  @override
  bool get isConnected => _connected;

  @override
  Stream<bool> get connectionState => _state.stream;

  @override
  bool get exitedCleanly => false;

  @override
  bool get isEncryptedSsh => true;
}

class _MemoryStorage implements OrchardDatabaseStorage {
  final dbs = <String, AppDatabase>{};

  @override
  Future<bool> exists(String orchardId) async => dbs.containsKey(orchardId);

  @override
  Future<AppDatabase> open(String orchardId, String keyHex) async =>
      dbs[orchardId] ??= AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true);

  @override
  Future<void> delete(String orchardId) async => dbs.remove(orchardId);

  @override
  Future<List<String>> list() async => dbs.keys.toList();
}

const _owner = 'owner-1';
const _typed = 'hunter2-Xq9';
const _signedInWith = 'correct-horse-battery';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  late ProviderContainer container;
  late AppDatabase tree;
  late Directory logs;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({'identity_password_id-deploy': _signedInWith});
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    L10nGlobal.update(en);
    TeamSessionLogs.reset();
    logs = Directory.systemTemp.createTempSync('zestssh_known_secrets_');
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
      connectionResolverProvider.overrideWithValue(_AsSaved()),
    ]);
    container.read(databaseSessionProvider.notifier).seed(tree);
    container.read(workTabsProvider);
    // The person's own session log is on, into a folder of the test's.
    container.read(sessionLogEnabledProvider.notifier).state = true;
    container.read(sessionLogDirectoryProvider.notifier).state = logs.path;
  });

  tearDown(() async {
    await Future<void>.delayed(const Duration(milliseconds: 40));
    container.dispose();
    await SessionLogService.endAll();
    TeamSessionLogs.reset();
    await tree.close();
    try {
      logs.deleteSync(recursive: true);
    } catch (_) {}
  });

  ActiveSessionsNotifier sessions() => container.read(activeSessionsProvider.notifier);
  SessionState? stateOf(String id) => container.read(activeSessionsProvider)[id];

  Future<void> host(String id, {required String address, int port = 22, String? key}) =>
      tree.into(tree.connections).insert(ConnectionsCompanion.insert(
            id: id,
            label: id,
            host: address,
            port: Value(port),
            identityId: Value(key),
            createdAt: DateTime(2026, 11, 26),
            updatedAt: DateTime(2026, 11, 26),
          ));

  /// Waits until the session [id]'s screen shows [text] somewhere.
  Future<void> shows(String id, String text) => until(() {
        final buffer = stateOf(id)?.session?.terminal.buffer;
        if (buffer == null) return false;
        for (var i = 0; i < buffer.lines.length; i++) {
          if (buffer.lines[i].toString().contains(text)) return true;
        }
        return false;
      }, what: '"$text" on screen');

  test('a saved password typed where the host shows what is typed: neither the team\'s log nor the person\'s own '
      'file holds it', () async {
    // A team whose vault logs sessions, and its log for this session.
    FlutterSecureStorage.setMockInitialValues({});
    final keys = await AccountKeys.generate();
    final cloud = FakeCrateServer(accountUid: _owner);
    await cloud.publish(_owner, keys, email: '$_owner@example.com');
    final storage = _MemoryStorage();
    final service = OrchardService(
      server: cloud.as(_owner),
      databases: OrchardDatabasesNotifier(OrchardDatabaseKeys(const FlutterSecureStorage()), storage: storage),
      author: () async => CrateAuthor(uid: _owner, keys: keys),
    );
    addTearDown(() async {
      for (final db in storage.dbs.values) {
        await db.close();
      }
    });
    final team = await service.createOrchard('Acme', firstCrateName: 'Production', memberRoleName: 'Member');
    final vault = cloud.recordOf(team).roles.values.single.crates.keys.single;
    await service.setCrateSessionLogs(team, vault, true);

    await host('web-01', address: '192.168.10.21');
    final shell = _Host();
    sessions().debugShellFor = (_) => shell;
    final id = sessions().startSession((await tree.connectionsDao.getById('web-01'))!)!;
    await until(() => stateOf(id)?.status == SessionStatus.connected, what: 'the session');
    expect(SessionLogService.isLogging(id), isTrue);
    TeamSessionLogs.expect(id);
    TeamSessionLogs.started(
        id,
        await service.startTeamSessionLog(team, vault,
            label: 'web-01', host: '192.168.10.21', port: 22, user: 'deploy',
            flushEvery: const Duration(hours: 1), flushAtBytes: 1 << 20));
    expect(TeamSessionLogs.isLogged(id), isTrue);

    // sudo's ticket was still good, so the shell is at its own prompt, which
    // shows what is typed: the password is printed back, and run as a
    // command when Enter follows it.
    shell.prints('deploy@web-01:~\$ sudo systemctl restart app\r\ndeploy@web-01:~\$ ');
    await shows(id, 'restart app');
    expect(sessions().typeSecret(id, _typed), isNull);
    await shows(id, _typed);
    shell.prints('-bash: $_typed: command not found\r\ndeploy@web-01:~\$ ');
    await shows(id, 'command not found');
    // And once more without the Enter: the person clears the line.
    expect(sessions().typeSecret(id, _typed, enter: false), isNull);
    await shows(id, '\$ $_typed');
    shell.prints('^C\r\ndeploy@web-01:~\$ exit\r\n');
    await shows(id, 'exit');
    await Future<void>.delayed(const Duration(milliseconds: 40));

    final file = SessionLogService.pathOf(id)!;
    await sessions().endSession(id);
    await until(() => !SessionLogService.isLogging(id) && !TeamSessionLogs.isLogged(id), what: 'the logs to end');
    await until(() => cloud.sessionLogRows[vault]?.single.closed ?? false, what: "the team's log to close");
    // (The file is whole once its log has forgotten what it left out.)
    await until(() => SessionLogService.secretsKept == 0, what: 'the file to be closed');

    final own = File(file).readAsStringSync();
    expect(own, contains('sudo systemctl restart app'));
    expect(own, isNot(contains(_typed)), reason: "the person's own log file");
    expect(own, contains('-bash: [redacted]: command not found'));
    expect(own, contains('\$ [redacted]^C'));

    final entry = (await service.teamSessionLogs(team, vault)).entries.single;
    final text = (await service.teamSessionLogText(team, vault, entry)).text;
    expect(text, contains('sudo systemctl restart app'));
    expect(text, isNot(contains(_typed)), reason: "the team's log");
    expect(text, contains('-bash: [redacted]: command not found'));
    expect(text, contains('\$ [redacted]^C'));

    // With the last log ended, neither keeps the value any longer.
    expect((TeamSessionLogs.secretsKept, SessionLogService.secretsKept), (0, 0));
  });

  test('the password a session signed in with, typed again by hand where the host shows it: the session\'s logs '
      'leave it out; a session that is not logged keeps nothing of it', () async {
    await tree.into(tree.identities).insert(IdentitiesCompanion.insert(
          id: 'id-deploy',
          label: 'deploy',
          username: 'deploy',
          authMethod: 'password',
          createdAt: DateTime(2026, 11, 26),
        ));
    final hostKey = PlayedHostKey.ed25519();

    /// A host played on the loopback address and saved as [name], whose key
    /// this device trusts. It takes one connection.
    Future<PlayedListener> played(String name) async {
      final listener = await PlayedListener.bind();
      addTearDown(listener.close);
      await KnownHostsService(tree.knownHostsDao)
          .trustHost(listener.host, listener.port, SSHHostKey(type: hostKey.algorithm, bytes: hostKey.blob));
      await host(name, address: listener.host, port: listener.port, key: 'id-deploy');
      return listener;
    }

    final first = await played('web-02');
    final second = await played('web-03');
    bool over(String id) =>
        stateOf(id)?.status == SessionStatus.error || stateOf(id)?.status == SessionStatus.disconnected;

    /// Signs the session [id] in with the saved password and gives it a
    /// shell; the channel the host prints on.
    Future<(PlayedServer, PlayedChannel)> signIn(String id, PlayedListener listener) async {
      final server = PlayedServer(line: await listener.line(), hostKey: hostKey);
      await server.greet();
      final played = PlayedSignIn(ways: ['password'], password: _signedInWith);
      expect(await played.play(server, over: () => over(id)), isTrue, reason: '${stateOf(id)?.connectionLog}');
      expect(played.seen, ['password:$_signedInWith']);
      final channel = await server.confirmChannel();
      expect((await channel.nextRequest()).requestType, 'pty-req');
      server.send([channel.success]);
      expect((await channel.nextRequest()).requestType, 'shell');
      server.send([channel.success]);
      await until(() => stateOf(id)?.status == SessionStatus.connected || over(id), what: 'the session');
      expect(stateOf(id)?.status, SessionStatus.connected, reason: '${stateOf(id)?.errorMessage}');
      return (server, channel);
    }

    final id = sessions().startSession((await tree.connectionsDao.getById('web-02'))!)!;
    final (server, channel) = await signIn(id, first);
    expect(SessionLogService.isLogging(id), isTrue);
    expect(SessionLogService.secretsKept, 1, reason: 'told what the session signed in with');
    // Typed by hand at a prompt that shows what is typed, in two pieces.
    server.send([channel.data('deploy@web-02:~\$ ${_signedInWith.substring(0, 9)}')]);
    await shows(id, _signedInWith.substring(0, 9));
    server.send([channel.data('${_signedInWith.substring(9)}\r\n-bash: $_signedInWith: command not found\r\n')]);
    await shows(id, 'command not found');
    await Future<void>.delayed(const Duration(milliseconds: 40));
    final file = SessionLogService.pathOf(id)!;
    await sessions().endSession(id);
    await until(() => !SessionLogService.isLogging(id) && SessionLogService.secretsKept == 0, what: 'the log to end');
    final own = File(file).readAsStringSync();
    expect(own, isNot(contains(_signedInWith)));
    expect(own, contains('deploy@web-02:~\$ [redacted]\n-bash: [redacted]: command not found'));
    expect(SessionLogService.secretsKept, 0);

    // With no log of either kind, nothing of the sign-in is kept anywhere.
    container.read(sessionLogEnabledProvider.notifier).state = false;
    final unlogged = sessions().startSession((await tree.connectionsDao.getById('web-03'))!)!;
    await signIn(unlogged, second);
    expect(SessionLogService.isLogging(unlogged), isFalse);
    expect((TeamSessionLogs.secretsKept, SessionLogService.secretsKept), (0, 0));
    await sessions().endSession(unlogged);
  });

  test('what a sign-in resolves is noted for the session it is for, across what it waits for, and for nothing else',
      () async {
    final noted = <String>{};
    await collectingSignInSecrets(noted, () async {
      noteSignInSecret('first-password');
      await Future<void>.delayed(const Duration(milliseconds: 1));
      // (As deep in the sign-in as it likes: a jump host's, a question answered.)
      await Future<void>(() => noteSignInSecret('a passphrase'));
      noteSignInSecret(null);
      noteSignInSecret('');
    });
    expect(noted, {'first-password', 'a passphrase'});
    // A sign-in that is no session's (a test of a host, a monitor): nowhere.
    noteSignInSecret('nobody-collects');
    expect(noted, hasLength(2));
  });
}
