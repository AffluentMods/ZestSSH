// Logon actions (5.0) in the app's own sessions: as a session connects (and
// connects again) its host's steps run against what the host prints, type as
// the person would, and a saved password the way "Type a saved password"
// types one. Actions that arrived from somewhere else ask once per device,
// and again after a change; written here, they run without a question. A
// saved password never reaches history, the session's log, the strip's Copy
// details or the activity log; over Telnet only where the host's tick allows
// it. Nothing runs while the app is locked, nor in recording mode where a
// password would be typed.
//
// The SSH hosts are played by the test (what they are sent is read off them);
// the Telnet one is a TCP server on this machine.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/activity/activity_log.dart';
import 'package:zestssh/features/logon_actions/logon_actions.dart';
import 'package:zestssh/features/logon_actions/logon_actions_strip.dart';
import 'package:zestssh/features/logon_actions/logon_run.dart';
import 'package:zestssh/features/logon_actions/logon_session.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/l10n/generated/app_localizations_en.dart';
import 'package:zestssh/providers/command_history_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/identity_secret_store.dart';
import 'package:zestssh/services/local_program_failure.dart' show LocalProgramTrust;
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/utils/error_report.dart';
import 'package:zestssh/utils/logger.dart';

import '../sharing/share_fakes.dart' show until;

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  void set(bool on) => state = on;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AsSaved implements ConnectionResolver {
  @override
  Future<ResolvedConnection> resolve(String hostId) async => throw StateError('no networks here');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A host the test plays: what it is sent is kept; it shows what is typed
/// unless [echo] is off (a password prompt).
class _Host extends ShellService {
  bool echo = true;
  final sent = <int>[];
  final _out = StreamController<Uint8List>.broadcast();
  final _state = StreamController<bool>.broadcast();
  bool _connected = false;

  String get got => utf8.decode(sent, allowMalformed: true);

  void prints(String text) => _out.add(Uint8List.fromList(utf8.encode(text)));

  /// The connection drops.
  void drops() {
    _connected = false;
    _state.add(false);
  }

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
  void write(Uint8List data) {
    sent.addAll(data);
    if (echo) {
      _out.add(Uint8List.fromList([
        for (final b in data)
          if (b == 0x0d) ...[0x0d, 0x0a] else b,
      ]));
    }
  }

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

const _secret = 'hunter2-Lq7';

/// The device's secure storage, whose reads wait for [gate] where there is
/// one: a saved password's read that takes its time.
class _GatedStorage extends FlutterSecureStorage {
  _GatedStorage();

  Completer<void>? gate;
  var reads = 0;

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    reads++;
    await gate?.future;
    return super.read(
        key: key,
        iOptions: iOptions,
        aOptions: aOptions,
        lOptions: lOptions,
        webOptions: webOptions,
        mOptions: mOptions,
        wOptions: wOptions);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late ProviderContainer container;
  late AppDatabase db;
  late ServerSocket telnetServer;
  late _Lock lock;
  late SharedPreferences prefs;
  late _GatedStorage storage;
  final telnetGot = <int>[];
  final telnetSockets = <Socket>[];
  var asked = 0;
  var answer = true;

  const login = LogonActions(steps: [
    LogonStep.wait('login:'),
    LogonStep.send('admin'),
    LogonStep.wait('Password:'),
    LogonStep.password('console admin'),
    LogonStep.wait(r'[$#] $', regex: true),
    LogonStep.send('uptime'),
  ]);

  Future<void> setActions(String hostId, LogonActions actions, {bool agreed = false}) async {
    await (db.update(db.connections)..where((c) => c.id.equals(hostId)))
        .write(ConnectionsCompanion(logonActions: Value(actions.encode())));
    if (agreed) await LocalProgramTrust(prefs).agree(logonActionsTrustKey(hostId), actions.fingerprint);
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    prefs = await SharedPreferences.getInstance();
    asked = 0;
    answer = true;
    telnetGot.clear();
    telnetSockets.clear();
    telnetServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    telnetServer.listen((socket) {
      telnetSockets.add(socket);
      socket.listen(telnetGot.addAll, onError: (Object _) {});
    });
    db = AppDatabase.forTesting(NativeDatabase.memory());
    lock = _Lock();
    storage = _GatedStorage();
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      secureStorageProvider.overrideWithValue(storage),
      isProProvider.overrideWith((ref) => _Pro()),
      isAppLockedProvider.overrideWith((ref) => lock),
      connectionResolverProvider.overrideWithValue(_AsSaved()),
      logonActionsConfirmProvider.overrideWithValue((label, actions, {required telnet}) async {
        asked++;
        return answer;
      }),
    ]);
    container.read(databaseSessionProvider.notifier).seed(db);
    container.read(workTabsProvider);
    final at = DateTime(2026, 11, 24);
    for (final (id, label, protocol, port) in [
      ('h1', 'console-01', 'ssh', 22),
      ('h-telnet', 'switch-01', 'telnet', telnetServer.port),
    ]) {
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: id,
            label: label,
            host: '127.0.0.1',
            port: Value(port),
            protocol: Value(protocol),
            createdAt: at,
            updatedAt: at,
          ));
    }
    // The saved password the steps type, by its key's name.
    final keys = IdentityCrudNotifier(
        db.identitiesDao, IdentitySecretStore.forDatabase(db, const FlutterSecureStorage()), db.connectionsDao);
    await keys.create(label: 'console admin', username: 'admin', authMethod: 'password', password: _secret);
    container.read(activeSessionsProvider.notifier).debugShellFor =
        (connection) => connection.protocol == 'telnet' ? null : _Host();
  });

  tearDown(() async {
    await Future<void>.delayed(const Duration(milliseconds: 40));
    container.dispose();
    for (final s in telnetSockets) {
      s.destroy();
    }
    await telnetServer.close();
    await db.close();
  });

  Map<String, SessionState> sessions() => container.read(activeSessionsProvider);
  ActiveSessionsNotifier notifier() => container.read(activeSessionsProvider.notifier);
  _Host host(String id) => sessions()[id]!.session!.shell as _Host;
  LogonRunView? view(String id) => container.read(logonRunViewProvider(id));

  Future<String> open(String hostId) async {
    final connection = (await db.connectionsDao.getById(hostId))!;
    await Future<void>.delayed(const Duration(milliseconds: 3));
    final id = notifier().startSession(connection)!;
    await until(() => sessions()[id]?.status == SessionStatus.connected, what: 'the session to $hostId');
    return id;
  }

  Future<List<ActivityLogEntry>> activity() => db.select(db.activityLog).get();

  test('written here, the steps run in order against output in pieces, type the saved password, then what the host '
      'types as it starts; none of the password is kept anywhere', () async {
    await container.read(commandHistoryEnabledProvider.notifier).set(true);
    await setActions('h1', login, agreed: true);
    await (db.update(db.connections)..where((c) => c.id.equals('h1')))
        .write(const ConnectionsCompanion(startupCommand: Value('tmux attach')));
    final a = await open('h1');
    final h = host(a);
    await until(() => view(a)?.phase == LogonRunPhase.waiting, what: 'the first wait');
    expect(view(a)!.step!.text, 'login:');
    expect(h.got, '', reason: 'nothing before its prompt, the startup command neither');

    h.prints('Welcome\r\nlog');
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(h.got, '');
    h.prints('in: ');
    await until(() => h.got == 'admin\r', what: 'the login typed');
    h.echo = false;
    h.prints('\r\nPass');
    h.prints('word: ');
    await until(() => h.got == 'admin\r$_secret\r', what: 'the password typed');
    h.echo = true;
    h.prints('\r\nconsole-01 \$ ');
    await until(() => h.got.contains('uptime\r'), what: 'the command after the prompt');
    await until(() => view(a)?.phase == LogonRunPhase.done, what: 'done');
    // Only now the host's own startup command.
    await until(() => h.got.endsWith('tmux attach\r'), what: 'the startup command after the steps');
    expect(h.got, 'admin\r$_secret\ruptime\rtmux attach\r');
    expect(asked, 0, reason: 'written on this device: no question');

    // The password: in no history, no session log, no activity log.
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final history = [for (final e in await db.select(db.commandHistory).get()) e.command];
    expect(history.any((c) => c.contains(_secret)), isFalse);
    expect(sessions()[a]!.connectionLog.join('\n'), isNot(contains(_secret)));
    expect(AppLogger.recent(500).join('\n'), isNot(contains(_secret)));
    var logged = <ActivityLogEntry>[];
    for (var i = 0; i < 400 && logged.isEmpty; i++) {
      logged = await activity();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final entry = logged.singleWhere((e) => e.actor == ActivityActor.logonActions.key);
    expect(entry.hostId, 'h1');
    expect(entry.outcome, 'ok');
    expect(entry.detail, isNull, reason: 'never what it typed');
    expect('${entry.toJson()}', isNot(contains(_secret)));
  });

  test('a wait that times out stops the rest, the strip says so with its code, and Copy details holds no password',
      () async {
    await setActions(
        'h1',
        const LogonActions(steps: [
          LogonStep.password('console admin', enter: true),
          LogonStep.wait('Last login', timeoutSeconds: 1),
          LogonStep.send('uptime'),
        ]),
        agreed: true);
    final a = await open('h1');
    final h = host(a);
    await until(() => view(a)?.phase == LogonRunPhase.stopped, what: 'the timeout', turns: 6000);
    expect(h.got, '$_secret\r');
    final v = view(a)!;
    expect(v.reason, LogonStopReason.timeout);
    final l10n = AppLocalizationsEn();
    final said = logonStripText(l10n, v);
    expect(said, "Stopped: 'Last login' did not come in 1 s (ZS-1021)");
    expect(v.code, ErrorCodes.logonWaitTimedOut);
    final details = ErrorReport.build(what: said, where: 'Logon actions', details: v.details());
    expect(details, contains('ZS-1021'));
    expect(details, isNot(contains(_secret)));
    expect(details, isNot(contains('console admin')));
    var logged = <ActivityLogEntry>[];
    for (var i = 0; i < 400 && logged.isEmpty; i++) {
      logged = await activity();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(logged.single.outcome, 'failed');
    expect(logged.single.actor, 'logon_actions');
  });

  test('actions that arrived ask once on this device; an edit asks again; a no runs nothing', () async {
    await setActions('h1', login);
    answer = false;
    final a = await open('h1');
    await until(() => view(a)?.phase == LogonRunPhase.stopped, what: 'the answer');
    expect(asked, 1);
    expect(view(a)!.reason, LogonStopReason.declined);
    host(a).prints('login: ');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(host(a).got, '', reason: 'nothing typed after a no');
    notifier().endSession(a);

    answer = true;
    final b = await open('h1');
    await until(() => view(b)?.phase == LogonRunPhase.waiting, what: 'the run after a yes');
    expect(asked, 2);
    notifier().endSession(b);

    final c = await open('h1');
    await until(() => view(c)?.phase == LogonRunPhase.waiting, what: 'the run');
    expect(asked, 2, reason: 'agreed to on this device already');
    notifier().endSession(c);

    // Changed somewhere else (a sync): asked again.
    await setActions('h1', login.copyWith(steps: [...login.steps, const LogonStep.send('id')]));
    final d = await open('h1');
    await until(() => view(d)?.phase == LogonRunPhase.waiting, what: 'the run after the change');
    expect(asked, 3);
  });

  test('nothing runs while the app is locked, nor in recording mode where a password would be typed', () async {
    await setActions('h1', login, agreed: true);
    container.read(recordingModeProvider.notifier).state = true;
    final a = await open('h1');
    await until(() => view(a)?.phase == LogonRunPhase.stopped, what: 'recording mode');
    expect(view(a)!.reason, LogonStopReason.recording);
    host(a).prints('login: ');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(host(a).got, '');
    container.read(recordingModeProvider.notifier).state = false;
    notifier().endSession(a);

    // Text only: recording mode lets it run.
    await setActions('h1', const LogonActions(steps: [LogonStep.wait('login:'), LogonStep.send('guest')]),
        agreed: true);
    container.read(recordingModeProvider.notifier).state = true;
    final b = await open('h1');
    host(b).prints('login: ');
    await until(() => host(b).got == 'guest\r', what: 'text typed in recording mode');
    container.read(recordingModeProvider.notifier).state = false;
    notifier().endSession(b);

    // Locked as it connects: nothing runs.
    lock.set(true);
    final c = await open('h1');
    await until(() => view(c)?.phase == LogonRunPhase.stopped, what: 'the lock');
    expect(view(c)!.reason, LogonStopReason.locked);
    host(c).prints('login: ');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(host(c).got, '');
  });

  // Stop, or the session ending, while the saved password was being read
  // did not stop it being typed (found in a review).
  test('Stop pressed while the saved password is read: it is not typed', () async {
    await setActions('h1', const LogonActions(steps: [LogonStep.password('console admin', enter: true)]), agreed: true);
    storage.gate = Completer<void>();
    final a = await open('h1');
    await until(() => storage.reads > 0, what: 'the password being read');
    notifier().stopLogonActions(a);
    storage.gate!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(host(a).got, isNot(contains(_secret)));
    expect(host(a).got, '');
  });

  test('connected again, they run again', () async {
    await setActions('h1', const LogonActions(steps: [LogonStep.wait('login:'), LogonStep.send('admin')]),
        agreed: true);
    final a = await open('h1');
    host(a).prints('login: ');
    await until(() => host(a).got == 'admin\r', what: 'the first run');
    host(a).drops();
    await until(() => sessions()[a]?.status != SessionStatus.connected, what: 'the drop');
    expect(view(a), isNull, reason: 'the strip goes with the connection');
    notifier().reconnectNow(a);
    await until(() => sessions()[a]?.status == SessionStatus.connected, what: 'connected again');
    final again = host(a);
    expect(again.got, '');
    again.prints('login: ');
    await until(() => again.got == 'admin\r', what: 'the second run');
  });

  group('Telnet', () {
    test('a saved password is not typed over it unless the host allows it', () async {
      await setActions('h-telnet', const LogonActions(steps: [LogonStep.password('console admin')]), agreed: true);
      final t = await open('h-telnet');
      await until(() => view(t)?.phase == LogonRunPhase.stopped, what: 'the refusal');
      expect(view(t)!.reason, LogonStopReason.password);
      expect(view(t)!.password, LogonPasswordTyped.telnet);
      expect(view(t)!.code, ErrorCodes.logonPasswordNotTyped);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(utf8.decode(telnetGot, allowMalformed: true), isNot(contains(_secret)));
    });

    test('with the tick, it is typed', () async {
      await setActions('h-telnet',
          const LogonActions(steps: [LogonStep.password('console admin')], passwordsOverTelnet: true),
          agreed: true);
      final t = await open('h-telnet');
      await until(() => view(t)?.phase == LogonRunPhase.done, what: 'done');
      await until(() => utf8.decode(telnetGot, allowMalformed: true).contains(_secret), what: 'the password');
    });
  });
}
