// "Type a saved password" (5.0) with the app's own sessions: the password is
// typed into the host the way a person's keys go, with Enter or without, and
// is marked secret all the way: command history, the line a broadcast asks
// about, the command window's history and a broadcast to other terminals never
// see it; the transcript gets only what the host prints. Telnet, a shell that
// is not SSH, recording mode and the app's lock refuse it.
//
// Every session here is the app's own, started the way the app does it: the
// SSH ones over a shell the test plays (what the host is sent is read off it,
// and it shows what is typed where a shell at its prompt does), the Telnet one
// over a TCP server on this machine.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/command_window/command_window.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/providers/broadcast_provider.dart';
import 'package:zestssh/providers/command_history_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/session_transcript_service.dart';
import 'package:zestssh/services/ssh_service.dart';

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

/// No networks are set up here: a host is reached as it is saved.
class _AsSaved implements ConnectionResolver {
  @override
  Future<ResolvedConnection> resolve(String hostId) async => throw StateError('no networks here');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The shell of a session the test plays: what it is sent is kept, and it
/// shows what is typed, as a shell at its prompt does, unless [echo] is off
/// (a password prompt). An SSH connection as far as the sessions can tell,
/// unless [ssh] is false (a stand-in for a shell that is not SSH: a local
/// shell, serial).
class _Host extends ShellService {
  _Host({this.ssh = true});

  final bool ssh;
  bool echo = true;
  final sent = <int>[];
  final _out = StreamController<Uint8List>.broadcast();
  final _state = StreamController<bool>.broadcast();
  bool _connected = false;

  String get got => utf8.decode(sent, allowMalformed: true);

  void clear() => sent.clear();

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
  bool get isEncryptedSsh => ssh;
}

const _secret = 'hunter2-Xq9';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late ProviderContainer container;
  late AppDatabase db;
  late ServerSocket telnetServer;
  late _Lock lock;
  final hostOf = <String, _Host>{};
  final telnetGot = <int>[];

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    telnetGot.clear();
    telnetServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    telnetServer.listen((socket) => socket.listen(telnetGot.addAll, onError: (Object _) {}));
    db = AppDatabase.forTesting(NativeDatabase.memory());
    lock = _Lock();
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      isAppLockedProvider.overrideWith((ref) => lock),
      connectionResolverProvider.overrideWithValue(_AsSaved()),
    ]);
    container.read(databaseSessionProvider.notifier).seed(db);
    // The tabs follow the sessions from the start.
    container.read(workTabsProvider);
    final at = DateTime(2026, 11, 23);
    for (final (id, label, protocol, port) in [
      ('h1', 'web-01', 'ssh', 22),
      ('h2', 'web-02', 'ssh', 22),
      ('h-serial', 'console', 'ssh', 22),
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
    // The SSH hosts are played; the Telnet one is a real Telnet connection.
    container.read(activeSessionsProvider.notifier).debugShellFor = (connection) {
      if (connection.protocol == 'telnet') return null;
      return _Host(ssh: connection.id != 'h-serial');
    };
  });

  tearDown(() async {
    // What the hosts printed last is drawn before the sessions go.
    for (final h in hostOf.values) {
      h.echo = false;
    }
    await Future<void>.delayed(const Duration(milliseconds: 40));
    SessionTranscriptService.forgetAll();
    container.dispose();
    hostOf.clear();
    await telnetServer.close();
    await db.close();
  });

  Map<String, SessionState> sessions() => container.read(activeSessionsProvider);
  ActiveSessionsNotifier notifier() => container.read(activeSessionsProvider.notifier);
  Terminal term(String id) => sessions()[id]!.session!.terminal;
  String got(String id) => hostOf[id]!.got;

  Future<String> open(String host) async {
    final connection = (await db.connectionsDao.getById(host))!;
    await Future<void>.delayed(const Duration(milliseconds: 3));
    final id = notifier().startSession(connection)!;
    await until(() => sessions()[id]?.status == SessionStatus.connected, what: 'the session to $host');
    final shell = sessions()[id]!.session!.shell;
    if (shell is _Host) hostOf[id] = shell;
    return id;
  }

  /// Waits until the session [id]'s screen shows [text] at the end of the
  /// cursor's line.
  Future<void> shows(String id, String text) =>
      until(() => notifier().cursorLine(id)?.trimRight().endsWith(text) ?? false, what: '"$text" on screen');

  Future<List<String>> historyCommands() async => [for (final e in await db.select(db.commandHistory).get()) e.command];

  group('It types the password', () {
    test('then Enter, by default', () async {
      final a = await open('h1');
      expect(notifier().typeSecret(a, _secret), isNull);
      expect(got(a), '$_secret\r');
    });

    test('without Enter where that is asked for', () async {
      final a = await open('h1');
      expect(notifier().typeSecret(a, _secret, enter: false), isNull);
      expect(got(a), _secret);
      // The person presses Enter themselves.
      term(a).keyInput(TerminalKey.enter);
      expect(got(a), '$_secret\r');
    });

    test('a password with a line end or a control key in it is not typed: it would be keys there', () async {
      final a = await open('h1');
      expect(notifier().typeSecret(a, 'one\ntwo'), TypeSecretRefusal.unusable);
      expect(notifier().typeSecret(a, 'one\x03'), TypeSecretRefusal.unusable);
      expect(notifier().typeSecret(a, ''), TypeSecretRefusal.unusable);
      expect(got(a), '');
    });
  });

  group('Nothing of ours keeps or passes it on', () {
    test('command history: not even where the host shows what is typed', () async {
      await container.read(commandHistoryEnabledProvider.notifier).set(true);
      final a = await open('h1');
      // What the person types is kept, as ever (so history is listening here).
      term(a).textInput('uptime');
      await shows(a, 'uptime');
      term(a).keyInput(TerminalKey.enter);
      List<String> kept = const [];
      for (var i = 0; i < 400 && kept.isEmpty; i++) {
        kept = await historyCommands();
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(kept, ['uptime']);

      // The password typed where the host shows it (the wrong place), and the
      // person's own Enter after it once it is on screen: no command.
      expect(notifier().typeSecret(a, _secret, enter: false), isNull);
      await shows(a, _secret);
      expect(notifier().debugCapturedLine(a)?.text, isNot(contains(_secret)));
      term(a).keyInput(TerminalKey.enter);
      // And with the Enter of its own, at the next prompt.
      expect(notifier().typeSecret(a, _secret), isNull);
      // A command after it is kept again.
      term(a).textInput('whoami');
      await shows(a, 'whoami');
      term(a).keyInput(TerminalKey.enter);
      for (var i = 0; i < 400 && kept.length < 2; i++) {
        kept = await historyCommands();
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));
      kept = await historyCommands();
      expect(kept, unorderedEquals(['uptime', 'whoami']));
      expect(kept.any((c) => c.contains(_secret)), isFalse);
    });

    test('the typed line (what a broadcast asks about) holds none of it', () async {
      final a = await open('h1');
      term(a).textInput('su -');
      term(a).keyInput(TerminalKey.enter);
      expect(notifier().typeSecret(a, _secret, enter: false), isNull);
      final line = notifier().debugTypedLine(a)!;
      expect(line.text, isNot(contains(_secret)));
      expect(line.text, isEmpty);
      expect(line.followed, isFalse, reason: 'what the line is now only the screen knows');
      term(a).keyInput(TerminalKey.enter);
      // The next line is followed again, from its start.
      term(a).textInput('id');
      expect(notifier().debugTypedLine(a), (text: 'id', followed: true));
    });

    test("the command window's history never has it", () async {
      final a = await open('h1');
      expect(notifier().typeSecret(a, _secret), isNull);
      expect(container.read(commandWindowHistoryProvider), isEmpty);
      expect(
        container.read(sharedPreferencesProvider).getStringList(CommandWindowHistoryNotifier.kHistoryKey),
        isNull,
      );
    });

    test('a tab that broadcasts does not pass it on', () async {
      final a = await open('h1');
      final b = await open('h2');
      final tabs = container.read(workTabsProvider.notifier);
      final tab = tabs.tabContaining(a)!.id;
      tabs.mergeTabs(tabs.tabContaining(b)!.id, tab);
      expect(container.read(broadcastModeProvider.notifier).startTab(tab), isTrue);
      // What the person types in a goes to b as well (the broadcast is on).
      term(a).textInput('sudo -v');
      term(a).keyInput(TerminalKey.enter);
      expect(got(b), 'sudo -v\r');
      hostOf[b]!.clear();

      expect(notifier().typeSecret(a, _secret), isNull);
      expect(got(a), endsWith('$_secret\r'));
      expect(got(b), '', reason: 'the password, and its Enter, went to a alone');
    });

    test('at a prompt that does not show it, the transcript and the log hold none of it', () async {
      final a = await open('h1');
      SessionTranscriptService.startRecording(a, 'web-01');
      final host = hostOf[a]!;
      host.echo = false;
      host.prints('[sudo] password for deploy: ');
      await shows(a, 'password for deploy:');
      expect(notifier().typeSecret(a, _secret), isNull);
      expect(got(a), '$_secret\r');
      host.prints('\r\nok\r\n');
      await until(() => SessionTranscriptService.exportAsText(a).contains('ok'), what: 'the transcript');
      final transcript = SessionTranscriptService.exportAsText(a);
      expect(transcript, contains('password for deploy'));
      expect(transcript, isNot(contains(_secret)));
      expect(sessions()[a]!.connectionLog.join('\n'), isNot(contains(_secret)));
      expect(term(a).buffer.getText(), isNot(contains(_secret)));
    });
  });

  group('Where it is refused, nothing is typed', () {
    test('Telnet: it would cross the network as it is', () async {
      final t = await open('h-telnet');
      expect(notifier().isTelnet(t), isTrue);
      expect(notifier().typeSecretRefusal(t), TypeSecretRefusal.telnet);
      expect(notifier().typeSecret(t, _secret), TypeSecretRefusal.telnet);
      // Something typed by the person reaches the host, so the password would have.
      term(t).textInput('x');
      await until(() => telnetGot.contains(0x78), what: 'the Telnet host to read');
      expect(utf8.decode(telnetGot, allowMalformed: true), isNot(contains('hunter2')));
    });

    test('a shell that is not SSH (a local shell, serial)', () async {
      final s = await open('h-serial');
      expect(sessions()[s]!.speaksSsh, isFalse);
      expect(notifier().typeSecret(s, _secret), TypeSecretRefusal.notSsh);
      expect(got(s), '');
    });

    test('recording mode, and the app locked', () async {
      final a = await open('h1');
      container.read(recordingModeProvider.notifier).state = true;
      expect(notifier().typeSecretRefusal(a), TypeSecretRefusal.recording);
      expect(notifier().typeSecret(a, _secret), TypeSecretRefusal.recording);
      container.read(recordingModeProvider.notifier).state = false;
      lock.set(true);
      expect(notifier().typeSecret(a, _secret), TypeSecretRefusal.locked);
      lock.set(false);
      expect(got(a), '');
      expect(notifier().typeSecretRefusal(a), isNull);
    });

    test('a session that is not connected', () async {
      final a = await open('h1');
      notifier().endSession(a);
      await until(() => sessions()[a]?.status != SessionStatus.connected, what: 'the session to end');
      expect(notifier().typeSecret(a, _secret), TypeSecretRefusal.notConnected);
      expect(notifier().typeSecret('no-such-session', _secret), TypeSecretRefusal.notConnected);
      expect(got(a), '');
    });
  });
}
