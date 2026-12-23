// The command window's box (5.0): docked under a computer's terminals and in
// a phone's sheet; its targets, Send and Ctrl+Enter, the wait between lines,
// typing live, the questions, and Up and Down through what was sent.
//
// The sessions are stand-ins with real terminals: what the window types into
// each comes out of its terminal as it would go to its host, and is echoed
// back onto the terminal, as a shell at its prompt does.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/command_window/command_window.dart';
import 'package:zestssh/features/command_window/command_window_panel.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/services/telnet_service.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart' show debugTopSnackBarOnPhone;

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  void set(Map<String, SessionState> s) => state = s;
}

class _Shell extends ShellService {
  @override
  Future<void> connect() async {}
  @override
  Future<void> disconnect() async {}
  @override
  Stream<Uint8List> get stdout => const Stream.empty();
  @override
  Stream<Uint8List> get stderr => const Stream.empty();
  @override
  void write(Uint8List data) {}
  @override
  void resize(int width, int height) {}
  @override
  bool get isConnected => true;
  @override
  Stream<bool> get connectionState => const Stream.empty();
  @override
  bool get exitedCleanly => false;
  @override
  bool get isEncryptedSsh => true;
}

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  late SharedPreferences prefs;

  /// What each session's terminal sent, as its host would get it.
  final sent = <String, StringBuffer>{};

  /// The risky command questions: the command and the names.
  final risky = <(String, List<String>)>[];
  bool? riskyAnswer = true;

  /// The Telnet questions: the names.
  final plaintext = <List<String>>[];
  bool? plaintextAnswer = true;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    // A notice as a card in the window, where a test sees it.
    debugTopSnackBarOnPhone = true;
    sent.clear();
    risky.clear();
    plaintext.clear();
    riskyAnswer = true;
    plaintextAnswer = true;
  });

  tearDown(() => debugTopSnackBarOnPhone = null);

  SessionState session(String id, String label, {ShellService? shell, SessionStatus status = SessionStatus.connected}) {
    final terminal = Terminal();
    final out = sent.putIfAbsent(id, StringBuffer.new);
    terminal.onOutput = (data) {
      out.write(data);
      // The shell's echo.
      terminal.write(data.replaceAll('\r', '\r\n'));
    };
    return SessionState(
      status: status,
      connectionId: 'c-$id',
      connectionLabel: label,
      host: '10.50.0.1',
      port: 22,
      username: 'deploy',
      session: TerminalSession(
        id: id,
        connectionId: 'c-$id',
        terminal: terminal,
        shell: shell ?? _Shell(),
        startedAt: DateTime(2026, 11, 23, 9),
      ),
    );
  }

  String got(String id) => sent[id]?.toString() ?? '';

  /// s1 and s2 in one tab (in front), s3 in a tab of its own; [telnet] makes
  /// s1 a Telnet session.
  Future<(ProviderContainer, String)> pump(
    WidgetTester tester, {
    bool telnet = false,
    bool guard = false,
    bool phone = false,
  }) async {
    tester.view.physicalSize = phone ? const Size(390, 844) : const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      activeSessionsProvider.overrideWith(_Sessions.new),
      dangerousCommandProtectionProvider.overrideWith((ref) => guard),
      broadcastConfirmProvider.overrideWithValue((command, matches, names, _) async {
        risky.add((command, names));
        return riskyAnswer;
      }),
      commandWindowPlaintextConfirmProvider.overrideWithValue((names) async {
        plaintext.add(names);
        return plaintextAnswer;
      }),
    ]);
    addTearDown(container.dispose);
    container.read(workTabsProvider);
    (container.read(activeSessionsProvider.notifier) as _Sessions).set({
      's1': session('s1', 'web-01', shell: telnet ? TelnetService(host: '10.50.0.11') : null),
      's2': session('s2', 'web-02'),
      's3': session('s3', 'db-01'),
    });
    final tabs = container.read(workTabsProvider.notifier);
    final tab = tabs.tabContaining('s1')!.id;
    tabs.mergeTabs(tabs.tabContaining('s2')!.id, tab);
    tabs.setActiveTab(tab);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: phone
              ? Builder(
                  builder: (context) => Center(
                    child: TextButton(
                      key: const ValueKey('open'),
                      onPressed: () => showCommandWindowSheet(context, sessionId: 's1'),
                      child: const Text('open'),
                    ),
                  ),
                )
              : Column(
                  children: [
                    const Expanded(child: SizedBox.expand()),
                    CommandWindowPanel(sessionId: 's1', scopeId: tab, tabId: tab, onClose: () {}),
                  ],
                ),
        ),
      ),
    ));
    await tester.pump();
    return (container, tab);
  }

  final field = find.byKey(const ValueKey('command-window-field'));

  Future<void> tapSend(WidgetTester tester) async {
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('command-window-send')));
    // Each line waits for its echo, which is there at once here.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> pick(WidgetTester tester, String menu, String item) async {
    await tester.tap(find.byKey(ValueKey(menu)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('command-window-item-$item')));
    await tester.pumpAndSettle();
  }

  group('Docked under the terminals', () {
    testWidgets('one line to this session, with Send', (tester) async {
      await pump(tester);
      expect(find.text(l10n.commandWindowTitle), findsOneWidget);
      expect(find.text(l10n.commandWindowTargetSession), findsOneWidget);
      await tester.enterText(field, 'uptime');
      await tapSend(tester);
      expect(got('s1'), 'uptime\r');
      expect(got('s2'), '');
      expect(got('s3'), '');
      expect(tester.widget<TextField>(field).controller!.text, '', reason: 'the box is ready for the next');
    });

    testWidgets('several lines with Ctrl+Enter, to every session in this tab', (tester) async {
      await pump(tester);
      await pick(tester, 'command-window-target', 'tab');
      expect(find.text(l10n.commandWindowTargetTab), findsOneWidget);
      await tester.enterText(field, 'cd /srv\nls');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(got('s1'), 'cd /srv\rls\r');
      expect(got('s2'), 'cd /srv\rls\r');
      expect(got('s3'), '');
    });

    testWidgets('every connected session, and Choose', (tester) async {
      final (c, tab) = await pump(tester);
      await pick(tester, 'command-window-target', 'connected');
      await tester.enterText(field, 'date');
      await tapSend(tester);
      for (final id in ['s1', 's2', 's3']) {
        expect(got(id), 'date\r', reason: id);
      }

      await pick(tester, 'command-window-target', 'choose');
      expect(find.text(l10n.commandWindowChooseTitle), findsOneWidget);
      // All ticked to begin with (the target before); s3 alone is kept.
      await tester.tap(find.byKey(const ValueKey('command-window-choose-s1')));
      await tester.tap(find.byKey(const ValueKey('command-window-choose-s2')));
      await tester.pump();
      await tester.tap(find.text(l10n.done));
      await tester.pumpAndSettle();
      expect(find.text(l10n.commandWindowTargetChosen), findsOneWidget);
      expect(c.read(commandWindowTargetsProvider)[tab], const CommandWindowTarget(CommandWindowTargetKind.chosen, {'s3'}));
      await tester.enterText(field, 'whoami');
      await tapSend(tester);
      expect(got('s3'), 'date\rwhoami\r');
      expect(got('s1'), 'date\r');
    });

    testWidgets('the target is remembered for each tab', (tester) async {
      final (c, tab) = await pump(tester);
      await pick(tester, 'command-window-target', 'tab');
      expect(c.read(commandWindowTargetsProvider)[tab]?.kind, CommandWindowTargetKind.tab);
      expect(c.read(commandWindowTargetsProvider)['another-tab'], isNull);
    });

    testWidgets('the wait between lines', (tester) async {
      final (c, _) = await pump(tester);
      await pick(tester, 'command-window-menu', 'delay-500');
      expect(c.read(commandWindowDelayProvider), 500);
      await tester.enterText(field, 'one\ntwo');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('command-window-send')));
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 20));
      expect(got('s1'), 'one\r');
      await tester.pump(const Duration(milliseconds: 300));
      expect(got('s1'), 'one\r', reason: 'half a second between the two');
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(got('s1'), 'one\rtwo\r');
    });

    testWidgets('nothing to send to: said, and nothing typed', (tester) async {
      final (c, _) = await pump(tester);
      (c.read(activeSessionsProvider.notifier) as _Sessions).set({
        's1': session('s1', 'web-01', status: SessionStatus.disconnected),
      });
      await tester.pump();
      await tester.enterText(field, 'uptime');
      await tapSend(tester);
      expect(find.text(l10n.commandWindowNoTargets), findsOneWidget);
      expect(got('s1'), '');
      // (The notice goes by itself.)
      await tester.pump(const Duration(seconds: 20));
      await tester.pumpAndSettle();
    });
  });

  group('Sending each key at once', () {
    testWidgets('keys go as they are typed: text, Backspace, Ctrl+C, Esc, Enter', (tester) async {
      await pump(tester);
      await pick(tester, 'command-window-menu', 'live');
      expect(find.text(l10n.commandWindowLiveOn), findsOneWidget);
      expect(find.byKey(const ValueKey('command-window-send')), findsNothing);
      await tester.enterText(field, 'vi');
      expect(got('s1'), 'vi');
      await tester.enterText(field, 'v');
      expect(got('s1'), 'vi\x7f');
      await tester.enterText(field, 'vim');
      expect(got('s1'), 'vi\x7fim');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(got('s1'), 'vi\x7fim\r');
      expect(tester.widget<TextField>(field).controller!.text, '');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(got('s1'), 'vi\x7fim\r\x1b\x03');
      // The keys a phone's keyboard lacks.
      await tester.tap(find.byKey(const ValueKey('command-window-key-esc')));
      await tester.tap(find.byKey(const ValueKey('command-window-key-ctrl-c')));
      await tester.pump();
      expect(got('s1'), 'vi\x7fim\r\x1b\x03\x1b\x03');
      // A phone keyboard's Enter is a line end in the box: the line is entered.
      await tester.enterText(field, 'pwd\n');
      await tester.pump();
      expect(got('s1'), 'vi\x7fim\r\x1b\x03\x1b\x03pwd\r');
      expect(tester.widget<TextField>(field).controller!.text, '');
      expect(got('s2'), '', reason: 'this session only');
    });

    testWidgets('a risky line is asked about at its Enter; no clears it there', (tester) async {
      await pump(tester, guard: true);
      await pick(tester, 'command-window-target', 'tab');
      await pick(tester, 'command-window-menu', 'live');
      riskyAnswer = false;
      await tester.enterText(field, 'rm -rf /');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(risky.single.$1, 'rm -rf /');
      expect(risky.single.$2, ['web-01', 'web-02']);
      expect(got('s1'), 'rm -rf /\x15', reason: 'Ctrl+U, and no Enter');
      expect(got('s2'), 'rm -rf /\x15');
    });

    testWidgets('a Telnet session is asked about when it starts, and left out on a no', (tester) async {
      await pump(tester, telnet: true);
      await pick(tester, 'command-window-target', 'tab');
      plaintextAnswer = false;
      await pick(tester, 'command-window-menu', 'live');
      expect(plaintext, [
        ['web-01'],
      ]);
      await tester.enterText(field, 'ls');
      expect(got('s1'), '');
      expect(got('s2'), 'ls');
    });
  });

  group('Questions before a send', () {
    testWidgets('a risky command is asked about once, naming the targets; no sends nothing', (tester) async {
      await pump(tester, guard: true);
      await pick(tester, 'command-window-target', 'tab');
      riskyAnswer = false;
      await tester.enterText(field, 'mkfs.ext4 /dev/sdb1');
      await tapSend(tester);
      expect(risky, hasLength(1));
      expect(risky.single.$1, 'mkfs.ext4 /dev/sdb1');
      expect(risky.single.$2, ['web-01', 'web-02']);
      expect(got('s1'), '');
      expect(got('s2'), '');
      expect(tester.widget<TextField>(field).controller!.text, 'mkfs.ext4 /dev/sdb1', reason: 'kept, to fix');
    });

    testWidgets('a Telnet target gets the unencrypted question', (tester) async {
      await pump(tester, telnet: true);
      await tester.enterText(field, 'uptime');
      await tapSend(tester);
      expect(plaintext, [
        ['web-01'],
      ]);
      expect(got('s1'), 'uptime\r');
    });
  });

  group('History', () {
    testWidgets('Up and Down on the first and last line; Clear history', (tester) async {
      final (c, _) = await pump(tester);
      for (final text in ['one', 'two']) {
        await tester.enterText(field, text);
        await tapSend(tester);
      }
      expect(c.read(commandWindowHistoryProvider), ['two', 'one']);
      String text() => tester.widget<TextField>(field).controller!.text;
      await tester.enterText(field, 'draft');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      expect(text(), 'two');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      expect(text(), 'one');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      expect(text(), 'one', reason: 'nothing older');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      expect(text(), 'two');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      expect(text(), 'draft', reason: 'back to what was being written');

      // Not from a middle line: there the arrows move in the text.
      tester.testTextInput.updateEditingValue(
          const TextEditingValue(text: 'a\nb\nc', selection: TextSelection.collapsed(offset: 3)));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      expect(text(), 'a\nb\nc');

      // The list, and a pick from it.
      await pick(tester, 'command-window-menu', 'history');
      expect(find.text(l10n.commandWindowHistoryNote), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('command-window-history-1')));
      await tester.pumpAndSettle();
      expect(text(), 'one');

      await pick(tester, 'command-window-menu', 'clear');
      expect(c.read(commandWindowHistoryProvider), isEmpty);
      expect(find.text(l10n.commandWindowHistoryCleared), findsOneWidget);
      expect(prefs.getStringList(CommandWindowHistoryNotifier.kHistoryKey), isNull);
      // (The notice goes by itself.)
      await tester.pump(const Duration(seconds: 20));
      await tester.pumpAndSettle();
    });

    testWidgets('nothing is kept, or shown, while recording mode is on', (tester) async {
      final (c, _) = await pump(tester);
      c.read(commandWindowHistoryProvider.notifier).add('kept before');
      c.read(recordingModeProvider.notifier).state = true;
      await tester.enterText(field, 'export TOKEN=abc');
      await tapSend(tester);
      expect(got('s1'), 'export TOKEN=abc\r');
      expect(c.read(commandWindowHistoryProvider), ['kept before']);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      expect(tester.widget<TextField>(field).controller!.text, '', reason: 'not shown on a screen others see');
      await pick(tester, 'command-window-menu', 'history');
      expect(find.text(l10n.commandWindowHistoryOff), findsOneWidget);
      expect(find.text('kept before'), findsNothing);
    });
  });

  testWidgets('On a phone: a sheet with the box, its targets (no tab) and Send across', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await pump(tester, phone: true);
    await tester.tap(find.byKey(const ValueKey('open')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('zest-sheet')), findsOneWidget);
    expect(find.byKey(const ValueKey('command-window-sheet')), findsOneWidget);
    expect(find.text(l10n.commandWindowLinesHint), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('command-window-target')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('command-window-item-tab')), findsNothing, reason: 'a phone has no tabs');
    expect(find.byKey(const ValueKey('command-window-item-connected')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('command-window-item-session')));
    await tester.pumpAndSettle();
    await tester.enterText(field, 'sudo apt update\nsudo apt upgrade -y');
    await tester.pump();
    final send = find.byKey(const ValueKey('command-window-send'));
    expect(tester.getSize(send).width, greaterThan(300), reason: 'across the sheet, in reach of a thumb');
    await tapSend(tester);
    expect(got('s1'), 'sudo apt update\rsudo apt upgrade -y\r');
    await tester.tap(find.byKey(const ValueKey('command-window-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('command-window-sheet')), findsNothing);
  });

  testWidgets('what was written and not sent is there when the window opens again, and only in memory',
      (tester) async {
    final (container, tab) = await pump(tester);
    Widget window(bool open) => UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: open
                  ? CommandWindowPanel(sessionId: 's1', scopeId: tab, tabId: tab, onClose: () {})
                  : const SizedBox(),
            ),
          ),
        );
    String text() => tester.widget<TextField>(field).controller!.text;

    await tester.enterText(field, 'export TOKEN=made-up');
    await tester.pumpWidget(window(false));
    expect([for (final k in prefs.getKeys()) '${prefs.get(k)}'].where((v) => v.contains('made-up')), isEmpty);
    await tester.pumpWidget(window(true));
    await tester.pump();
    expect(text(), 'export TOKEN=made-up');

    // Sent, it is a draft no more.
    await tapSend(tester);
    expect(got('s1'), contains('made-up'));
    await tester.pumpWidget(window(false));
    await tester.pumpWidget(window(true));
    await tester.pump();
    expect(text(), isEmpty);

    // On a screen others see, nothing kept is shown.
    await tester.enterText(field, 'whoami');
    await tester.pumpWidget(window(false));
    container.read(recordingModeProvider.notifier).state = true;
    await tester.pumpWidget(window(true));
    await tester.pump();
    expect(text(), isEmpty);
    container.read(recordingModeProvider.notifier).state = false;
  });
}
