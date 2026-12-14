// A session whose connect fails, or whose person cancels a question of its
// sign-in, lets go of what the try opened before it dialled: the session's
// own log file (opened before the connect, so that its first bytes are
// caught), the subscription to the shell's output, and with the last log
// the sign-in's passwords that the logs were told to leave out. All of it
// stayed: the log's file open until the app quit, and the passwords in
// memory with it, since they are forgotten only once no log is open.

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/features/session_logs/session_log_secrets.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/session_log_service.dart';
import 'package:zestssh/services/ssh_auth_prompts.dart';
import 'package:zestssh/services/ssh_service.dart';

const _signInPassword = 'a-made-up-sign-in-password';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase tree;
  late ProviderContainer container;
  late Directory logs;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    logs = Directory.systemTemp.createTempSync('zestssh_failed_connect_');
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
      connectionResolverProvider.overrideWithValue(_AsSaved()),
    ]);
    container.read(databaseSessionProvider.notifier).seed(tree);
    // The person's own session log is on, into a folder of the test's.
    container.read(sessionLogEnabledProvider.notifier).state = true;
    container.read(sessionLogDirectoryProvider.notifier).state = logs.path;
  });

  tearDown(() async {
    container.dispose();
    await SessionLogService.endAll();
    await tree.close();
    try {
      logs.deleteSync(recursive: true);
    } catch (_) {}
  });

  ActiveSessionsNotifier sessions() => container.read(activeSessionsProvider.notifier);
  SessionState? stateOf(String id) => container.read(activeSessionsProvider)[id];

  Future<void> until(bool Function() check, String what) async {
    final clock = Stopwatch()..start();
    while (!check()) {
      if (clock.elapsed > const Duration(seconds: 10)) fail('waited for $what');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  Future<Connection> host(String id) async {
    final at = DateTime(2026, 12, 1);
    await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: id,
          label: id,
          host: '192.0.2.40',
          port: const Value(23),
          protocol: const Value('telnet'),
          createdAt: at,
          updatedAt: at,
        ));
    return (await tree.connectionsDao.getById(id))!;
  }

  /// Starts a session to [hostId] whose shell fails its connect with
  /// [failure], after its sign-in resolved a password (as a saved one is).
  Future<(String, _Shell)> failing(String hostId, Object failure) async {
    final shell = _Shell(fails: failure);
    sessions().debugShellFor = (connection) {
      noteSignInSecret(_signInPassword);
      return shell;
    };
    final id = sessions().startSession(await host(hostId));
    // The log was opened before the connect, and told the password.
    await until(() => shell.connectAsked, 'the connect');
    return (id, shell);
  }

  test('a connect that fails closes the log it opened, lets go of the output, and keeps no password', () async {
    final (id, shell) = await failing('h-refused', const SocketException('Connection refused'));
    await until(() => container.read(connectionErrorProvider) != null, 'the failure told');
    expect(stateOf(id)!.status, SessionStatus.error, reason: 'shown as failed for its moment');
    expect(SessionLogService.isLogging(id), isFalse, reason: 'its log file is closed');
    expect(shell.outputWatched, isFalse, reason: "nothing listens to the failed shell's output");
    await until(() => SessionLogService.secretsKept == 0, 'the password forgotten');
  });

  test('a question of the sign-in that its person cancels: the same, and the session goes without an error',
      () async {
    for (final (hostId, Object cancel) in [
      ('h-cancel', ConnectionCancelledException()),
      ('h-2fa', const SshPromptCancelled()),
    ]) {
      final (id, shell) = await failing(hostId, cancel);
      await until(() => stateOf(id) == null, 'the session removed');
      expect(container.read(connectionErrorProvider), isNull, reason: hostId);
      expect(SessionLogService.isLogging(id), isFalse, reason: '$hostId: its log file is closed');
      expect(shell.outputWatched, isFalse, reason: hostId);
      await until(() => SessionLogService.secretsKept == 0, '$hostId: the password forgotten');
    }
  });

  test('a session that connects keeps its log and the password left out of it until it ends', () async {
    final shell = _Shell();
    sessions().debugShellFor = (connection) {
      noteSignInSecret(_signInPassword);
      return shell;
    };
    final id = sessions().startSession(await host('h-web'));
    await until(() => stateOf(id)?.status == SessionStatus.connected, 'connected');
    expect(SessionLogService.isLogging(id), isTrue);
    expect(SessionLogService.secretsKept, 1);
    expect(shell.outputWatched, isTrue);
    await sessions().endSession(id);
    expect(SessionLogService.isLogging(id), isFalse);
    await until(() => SessionLogService.secretsKept == 0, 'the password forgotten');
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

/// No networks are set up here: a host is reached as it is saved.
class _AsSaved implements ConnectionResolver {
  @override
  Future<ResolvedConnection> resolve(String hostId) async => throw StateError('no networks here');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A shell that connects, or fails its connect as it was told to.
class _Shell extends ShellService {
  _Shell({this.fails});

  final Object? fails;
  final _state = StreamController<bool>.broadcast();
  final _out = StreamController<Uint8List>.broadcast();
  bool _connected = false;
  bool connectAsked = false;

  /// Whether anything listens to its output.
  bool get outputWatched => _out.hasListener;

  @override
  Future<void> connect() async {
    connectAsked = true;
    final failure = fails;
    if (failure != null) throw failure;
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
  void write(Uint8List data) {}

  @override
  void resize(int width, int height) {}

  @override
  bool get isConnected => _connected;

  @override
  Stream<bool> get connectionState => _state.stream;

  @override
  bool get exitedCleanly => false;
}
