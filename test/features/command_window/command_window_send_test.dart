// The command window (5.0) with the app's own sessions: what it sends goes to
// the targets it picks, line by line, each with its Enter, through the way
// typing goes, and nowhere else; the questions are asked once; a session that
// is not connected, or closes on the way, is left out and said.
//
// Every session here is the app's own, started the way the app does it,
// against a host on this machine (a TCP server reached with the Telnet shell,
// so no SSH server is needed): what a host is sent is read off its socket.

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
import 'package:zestssh/providers/broadcast_provider.dart';
import 'package:zestssh/providers/command_history_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';

import '../sharing/share_fakes.dart' show until;

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  void set(bool locked) => state = locked;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The mark [flush] sends straight to a host to know that everything sent
/// before it has arrived.
const _mark = 0x1e;

class _Host {
  _Host(this.socket);

  final Socket socket;
  final received = <int>[];
  int marks = 0;
  int expected = 0;

  /// It shows what is typed, as a shell at its prompt does.
  bool echo = true;

  void take(List<int> data) {
    final typed = <int>[];
    for (final b in data) {
      if (b == _mark) {
        marks++;
      } else {
        typed.add(b);
      }
    }
    received.addAll(typed);
    if (echo && typed.isNotEmpty) {
      socket.add([
        for (final b in typed)
          if (b == 0x0d) ...[0x0d, 0x0a] else b,
      ]);
    }
  }

  String get got => utf8.decode(received, allowMalformed: true);

  void clear() => received.clear();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late _Lock lock;
  late ProviderContainer container;
  late AppDatabase db;
  late ServerSocket server;
  late WorkTabsNotifier tabs;
  final hosts = <_Host>[];
  final hostOf = <String, _Host>{};

  /// The risky command questions asked: the command and the hosts named.
  final risky = <(String, List<String>)>[];
  bool? riskyAnswer = true;

  /// The Telnet questions asked: the hosts named.
  final plaintext = <List<String>>[];
  bool? plaintextAnswer = true;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((socket) {
      final host = _Host(socket);
      hosts.add(host);
      socket.listen(host.take, onError: (Object _) {});
    });
    db = AppDatabase.forTesting(NativeDatabase.memory());
    risky.clear();
    plaintext.clear();
    riskyAnswer = true;
    plaintextAnswer = true;
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      isAppLockedProvider.overrideWith((ref) => lock = _Lock()),
      broadcastConfirmProvider.overrideWithValue((command, matches, names, _) async {
        expect(matches, isNotEmpty, reason: 'a question says why it is asked');
        risky.add((command, names));
        return riskyAnswer;
      }),
      commandWindowPlaintextConfirmProvider.overrideWithValue((names) async {
        plaintext.add(names);
        return plaintextAnswer;
      }),
    ]);
    container.read(databaseSessionProvider.notifier).seed(db);
    tabs = container.read(workTabsProvider.notifier);
    final at = DateTime(2026, 11, 23);
    for (var i = 1; i <= 4; i++) {
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: 'h$i',
            label: 'web-0$i',
            host: '127.0.0.1',
            port: Value(server.port),
            protocol: const Value('telnet'),
            createdAt: at,
            updatedAt: at,
          ));
    }
  });

  tearDown(() async {
    container.dispose();
    for (final h in hosts) {
      h.socket.destroy();
    }
    hosts.clear();
    hostOf.clear();
    await server.close();
    await db.close();
  });

  Map<String, SessionState> sessions() => container.read(activeSessionsProvider);
  ActiveSessionsNotifier notifier() => container.read(activeSessionsProvider.notifier);
  Terminal term(String id) => sessions()[id]!.session!.terminal;
  String got(String id) => hostOf[id]!.got;

  Future<String> open(String host) async {
    final connection = (await db.connectionsDao.getById(host))!;
    await Future<void>.delayed(const Duration(milliseconds: 3));
    final before = hosts.length;
    final id = notifier().startSession(connection);
    await until(
      () => sessions()[id]?.status == SessionStatus.connected && hosts.length > before,
      what: 'the session to $host',
    );
    hostOf[id] = hosts[before];
    return id;
  }

  Future<void> flush() async {
    for (final e in hostOf.entries) {
      final s = sessions()[e.key];
      if (s == null || s.status != SessionStatus.connected) continue;
      s.session!.shell.write(Uint8List.fromList([_mark]));
      e.value.expected++;
    }
    await until(() => hostOf.values.every((h) => h.marks >= h.expected), what: 'the hosts to read');
  }

  /// Three sessions in one tab and a fourth in a tab of its own, nothing sent
  /// to their hosts yet.
  Future<(String, String, String, String, String)> four() async {
    final a = await open('h1');
    final b = await open('h2');
    final c = await open('h3');
    final d = await open('h4');
    final tab = tabs.tabContaining(a)!.id;
    for (final id in [b, c]) {
      tabs.mergeTabs(tabs.tabContaining(id)!.id, tab);
    }
    tabs.setActiveTab(tab);
    await flush();
    for (final h in hosts) {
      h.clear();
    }
    return (a, b, c, d, tab);
  }

  List<String> targetsOf(CommandWindowTarget target, String front, String tabId) => commandWindowTargetIds(
        target: target,
        front: front,
        tab: container.read(workTabsProvider).tabs.firstWhere((t) => t.id == tabId),
        sessions: sessions(),
      );

  Future<CommandWindowSendResult> send(
    String text,
    List<String> targets, {
    int delayMs = 0,
    Future<void> Function(Duration)? wait,
  }) async {
    final result = await sendFromCommandWindow(
      container.read,
      text: text,
      targets: targets,
      delayMs: delayMs,
      wait: wait,
    );
    await flush();
    return result;
  }

  group('Each target kind gets one line and several, each with its Enter', () {
    test('this session: only the one in front', () async {
      final (a, b, c, d, tab) = await four();
      final targets = targetsOf(CommandWindowTarget.thisSession, b, tab);
      expect(targets, [b]);
      final one = await send('uptime', targets);
      expect(one.sent, [b]);
      await send('cd /srv\nls -la\r\nexit\n', targets);
      expect(got(b), 'uptime\rcd /srv\rls -la\rexit\r');
      for (final id in [a, c, d]) {
        expect(got(id), '', reason: 'the host of $id');
      }
    });

    test('every session in this tab: its panes, not another tab', () async {
      final (a, b, c, d, tab) = await four();
      final targets = targetsOf(const CommandWindowTarget(CommandWindowTargetKind.tab), a, tab);
      expect(targets, unorderedEquals([a, b, c]));
      await send('uptime', targets);
      await send('one\ntwo', targets);
      for (final id in [a, b, c]) {
        expect(got(id), 'uptime\rone\rtwo\r', reason: 'the host of $id');
      }
      expect(got(d), '');
    });

    test('every connected session', () async {
      final (a, b, c, d, tab) = await four();
      final targets = targetsOf(const CommandWindowTarget(CommandWindowTargetKind.connected), a, tab);
      expect(targets, unorderedEquals([a, b, c, d]));
      await send('df -h\nfree -m', targets);
      for (final id in [a, b, c, d]) {
        expect(got(id), 'df -h\rfree -m\r', reason: 'the host of $id');
      }
    });

    test('the ones chosen', () async {
      final (a, b, c, d, tab) = await four();
      final targets = targetsOf(CommandWindowTarget(CommandWindowTargetKind.chosen, {a, d}), b, tab);
      expect(targets, unorderedEquals([a, d]));
      await send('whoami', targets);
      await send('id\nhostname', targets);
      expect(got(a), 'whoami\rid\rhostname\r');
      expect(got(d), 'whoami\rid\rhostname\r');
      expect(got(b), '');
      expect(got(c), '');
    });

    test('a tab that broadcasts does not pass it on: the window picks its own targets', () async {
      final (a, b, c, _, tab) = await four();
      expect(container.read(broadcastModeProvider.notifier).startTab(tab), isTrue);
      await send('uptime', [a]);
      expect(got(a), 'uptime\r');
      expect(got(b), '');
      expect(got(c), '');
      // What the person types there goes on being broadcast as ever.
      term(a).textInput('w');
      await flush();
      expect(got(b), 'w');
    });

    test('it goes the way typing goes: the line is followed and history keeps it', () async {
      await container.read(commandHistoryEnabledProvider.notifier).set(true);
      final (a, b, _, _, _) = await four();
      await send('uptime\nwhoami', [a]);
      List<CommandHistoryEntry> rows = const [];
      for (var i = 0; i < 400 && rows.length < 2; i++) {
        rows = await db.select(db.commandHistory).get();
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(rows.map((e) => (e.command, e.connectionId)), unorderedEquals([('uptime', 'h1'), ('whoami', 'h1')]));

      // A line that is not echoed (a password at a hidden prompt) is entered
      // all the same, after a moment, and history keeps nothing of it.
      hostOf[b]!.echo = false;
      final hidden = await sendFromCommandWindow(container.read,
          text: 'hunter2', targets: [b], echoWait: const Duration(milliseconds: 50));
      await flush();
      expect(hidden.sent, [b]);
      expect(got(b), 'hunter2\r');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      final after = await db.select(db.commandHistory).get();
      expect(after.map((e) => e.command), isNot(contains('hunter2')));
      // The window's own history is told so, and keeps none of it either.
      expect(hidden.shown, isFalse, reason: 'the line never showed where it was typed');
      final shown = await sendFromCommandWindow(container.read, text: 'uptime', targets: [a]);
      expect(shown.shown, isTrue);
    });

    test('what it typed is part of the line the session follows: a broadcast asks about it', () async {
      final (a, b, _, _, tab) = await four();
      container.read(dangerousCommandProtectionProvider.notifier).state = true;
      expect(container.read(broadcastModeProvider.notifier).startTab(tab), isTrue);
      // Typed live into b alone (no Enter yet): not passed on.
      expect(notifier().typeAsPerson(b, const TypedText('rm -rf ')), isTrue);
      await flush();
      expect(got(a), '');
      expect(got(b), 'rm -rf ');
      // The rest typed into a, and broadcast: the line Enter runs on b is b's own.
      riskyAnswer = false;
      term(a).textInput('/');
      term(a).keyInput(TerminalKey.enter);
      await until(() => risky.isNotEmpty, what: 'the question');
      expect(risky.single.$1, 'rm -rf /');
    });
  });

  group('Pacing', () {
    test('the wait chosen goes between two lines, not before the first nor after the last', () async {
      final (a, _, _, _, _) = await four();
      final waits = <Duration>[];
      await send('one\ntwo\nthree', [a], delayMs: 500, wait: (d) async => waits.add(d));
      expect(waits, [const Duration(milliseconds: 500), const Duration(milliseconds: 500)]);
      expect(got(a), 'one\rtwo\rthree\r');
    });

    test('no wait, none asked for; and the next line waits for it', () async {
      final (a, _, _, _, _) = await four();
      var waited = 0;
      await send('one\ntwo', [a], wait: (d) async => waited++);
      expect(waited, 0);
      hostOf[a]!.clear();
      final gate = Completer<void>();
      final sending = sendFromCommandWindow(container.read,
          text: 'first\nsecond', targets: [a], delayMs: 1000, wait: (_) => gate.future);
      await until(() => got(a) == 'first\r', what: 'the first line');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await flush();
      expect(got(a), 'first\r', reason: 'the second line waits');
      gate.complete();
      await sending;
      await flush();
      expect(got(a), 'first\rsecond\r');
    });

    test('the delay is this device\'s choice, kept', () async {
      expect(container.read(commandWindowDelayProvider), 0);
      container.read(commandWindowDelayProvider.notifier).set(100);
      expect(container.read(sharedPreferencesProvider).getInt(CommandWindowDelayNotifier.kDelayKey), 100);
      container.read(commandWindowDelayProvider.notifier).set(250);
      expect(container.read(commandWindowDelayProvider), 100, reason: 'only none, 100 ms, 500 ms and 1 s');
    });
  });

  group('Sessions that are not there', () {
    test('nothing goes to one that is not connected, and it is said', () async {
      final (a, _, _, _, _) = await four();
      final result = await send('uptime', [a, 'gone-session']);
      expect(result.sent, [a]);
      expect(result.notConnected, ['gone-session']);
      expect(got(a), 'uptime\r');
    });

    test('one that closes between two lines gets no more, and is said; the others get them all', () async {
      final (a, b, _, _, _) = await four();
      final gate = Completer<void>();
      final sending = sendFromCommandWindow(container.read,
          text: 'one\ntwo\nthree', targets: [a, b], delayMs: 100, wait: (_) => gate.future);
      await until(() => got(b) == 'one\r', what: 'the first line');
      final name = sessions()[b]!.connectionLabel;
      notifier().endSession(b);
      await until(() => sessions()[b]?.status != SessionStatus.connected, what: 'the session to end');
      expect((name.isNotEmpty, sessions()[b]?.connectionLabel), (true, name), reason: 'its tab keeps its name while it goes');
      gate.complete();
      final result = await sending;
      await flush();
      expect(result.sent, [a]);
      expect(result.closed, [b]);
      expect(got(a), 'one\rtwo\rthree\r');
      expect(got(b), 'one\r');
    });
  });

  // The lines went on being typed under the lock screen once ZestSSH locked
  // partway (found in a review).
  test('ZestSSH locks while the lines go: no line after it is sent, and the result says how many went', () async {
    final (a, b, _, _, _) = await four();
    container.read(isAppLockedProvider);
    final gate = Completer<void>();
    final sending = sendFromCommandWindow(container.read,
        text: 'one\ntwo\nthree', targets: [a, b], delayMs: 1000, wait: (_) => gate.future);
    await until(() => got(a) == 'one\r' && got(b) == 'one\r', what: 'the first line');
    lock.set(true);
    gate.complete();
    final result = await sending;
    await flush();
    expect(got(a), 'one\r');
    expect(got(b), 'one\r');
    expect(result.stoppedLockedAfter, 1);
    expect(result.lineCount, 3);
    expect(result.anySent, isTrue);
    lock.set(false);
    expect((await send('uptime', [a])).stoppedLockedAfter, isNull);
  });

  group('Questions', () {
    test('a risky command is asked about once, naming every target; no sends nothing', () async {
      final (a, b, _, _, _) = await four();
      container.read(dangerousCommandProtectionProvider.notifier).state = true;
      riskyAnswer = false;
      final result = await send('cd /\nrm -rf /', [a, b]);
      expect(result.cancelled, isTrue);
      expect(risky, hasLength(1));
      expect(risky.single.$1, contains('rm -rf /'));
      expect(risky.single.$2, ['web-01', 'web-02']);
      expect(got(a), '');
      expect(got(b), '');

      riskyAnswer = true;
      final sent = await send('rm -rf /', [a, b]);
      expect(sent.sent, [a, b]);
      expect(risky, hasLength(2));
      expect(got(a), 'rm -rf /\r');
    });

    test('nothing is asked for what is not risky, nor with the protection off', () async {
      final (a, _, _, _, _) = await four();
      container.read(dangerousCommandProtectionProvider.notifier).state = true;
      await send('ls -la', [a]);
      container.read(dangerousCommandProtectionProvider.notifier).state = false;
      await send('rm -rf /', [a]);
      expect(risky, isEmpty);
      expect(got(a), 'ls -la\rrm -rf /\r');
    });

    test('a Telnet target gets the unencrypted question, once, naming them; no leaves them out', () async {
      final (a, b, _, _, _) = await four();
      expect(notifier().isTelnet(a), isTrue);
      plaintextAnswer = false;
      final result = await send('uptime', [a, b]);
      expect(plaintext, [
        ['web-01', 'web-02'],
      ]);
      expect(result.plaintextDeclined, [a, b]);
      expect(result.anySent, isFalse);
      expect(got(a), '');

      plaintextAnswer = true;
      await send('uptime', [a, b]);
      expect(plaintext, hasLength(2));
      expect(got(a), 'uptime\r');
      expect(got(b), 'uptime\r');
    });

    test('the Telnet question comes before the risky one, and a no there asks nothing more', () async {
      final (a, _, _, _, _) = await four();
      container.read(dangerousCommandProtectionProvider.notifier).state = true;
      plaintextAnswer = false;
      await send('rm -rf /', [a]);
      expect(plaintext, hasLength(1));
      expect(risky, isEmpty);
    });
  });

  group('History', () {
    test('the last 50, the last first, each once; kept on the device', () async {
      final history = container.read(commandWindowHistoryProvider.notifier);
      for (var i = 0; i < 55; i++) {
        history.add('echo $i');
      }
      history.add('echo 52');
      final kept = container.read(commandWindowHistoryProvider);
      expect(kept, hasLength(CommandWindowHistoryNotifier.kMax));
      expect(kept.first, 'echo 52');
      expect(kept.where((t) => t == 'echo 52'), hasLength(1));
      expect(kept[1], 'echo 54');
      expect(
        container.read(sharedPreferencesProvider).getStringList(CommandWindowHistoryNotifier.kHistoryKey),
        kept,
      );
    });

    test('Clear history forgets it all, on the device too', () async {
      final history = container.read(commandWindowHistoryProvider.notifier);
      history.add('df -h');
      expect(container.read(commandWindowHistoryProvider), ['df -h']);
      history.clear();
      expect(container.read(commandWindowHistoryProvider), isEmpty);
      expect(container.read(sharedPreferencesProvider).getStringList(CommandWindowHistoryNotifier.kHistoryKey), isNull);
    });

    test('nothing is kept while recording mode is on', () async {
      final history = container.read(commandWindowHistoryProvider.notifier);
      container.read(recordingModeProvider.notifier).state = true;
      history.add('ssh-keygen -p');
      expect(container.read(commandWindowHistoryProvider), isEmpty);
      expect(container.read(sharedPreferencesProvider).getStringList(CommandWindowHistoryNotifier.kHistoryKey), isNull);
      container.read(recordingModeProvider.notifier).state = false;
      history.add('uptime');
      expect(container.read(commandWindowHistoryProvider), ['uptime']);
    });

    test('a text that looks like it carries a secret, or that did not show where it was typed, is never kept',
        () async {
      final history = container.read(commandWindowHistoryProvider.notifier);
      String? kept() =>
          container.read(sharedPreferencesProvider).getStringList(CommandWindowHistoryNotifier.kHistoryKey)?.join('|');
      // The test command history uses: a secret in a command's own words.
      history.add('export TOKEN=abc');
      history.add('mysql -u demo -phunter2');
      history.add('uptime\ncurl -u deploy:hunter2 https://192.168.10.5/');
      expect(container.read(commandWindowHistoryProvider), isEmpty);
      expect(kept(), isNull);
      // Typed at a prompt that hides it (a password answered on many sessions).
      history.add('hunter2', shown: false);
      expect(container.read(commandWindowHistoryProvider), isEmpty);
      expect(kept(), isNull);
      history.add('uptime');
      expect(kept(), 'uptime');
    });
  });

  test('lines: a line end at the very end is the last line\'s Enter', () {
    expect(commandWindowLines('ls'), ['ls']);
    expect(commandWindowLines('a\nb\n'), ['a', 'b']);
    expect(commandWindowLines('a\r\n\r\nb'), ['a', '', 'b']);
    expect(commandWindowLines('\n'), ['']);
  });
}
