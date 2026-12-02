// The ways into the command window (5.0): its key on a computer (rebound
// like the others), the session's menu, and on a phone the terminal's menu
// and a key at the end of the row of keys.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/command_window/command_window.dart';
import 'package:zestssh/features/command_window/command_window_panel.dart';
import 'package:zestssh/features/shortcuts/default_bindings.dart';
import 'package:zestssh/features/shortcuts/shortcut_action.dart';
import 'package:zestssh/features/shortcuts/shortcut_key.dart';
import 'package:zestssh/features/shortcuts/shortcut_words.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/shortcut_overrides_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/ui/screens/desktop/widgets/session_chrome.dart';
import 'package:zestssh/ui/screens/terminal/widgets/terminal_soft_keyboard.dart';
import 'package:zestssh/ui/screens/terminal/widgets/terminal_toolbar.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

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

SessionState _session(String id) => SessionState(
      status: SessionStatus.connected,
      connectionId: 'c-$id',
      connectionLabel: 'web-01',
      host: '10.50.0.11',
      port: 22,
      username: 'deploy',
      session: TerminalSession(
        id: id,
        connectionId: 'c-$id',
        terminal: Terminal(),
        shell: _Shell(),
        startedAt: DateTime(2026, 11, 23, 9),
      ),
    );

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  Future<ProviderContainer> pump(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      activeSessionsProvider.overrideWith(_Sessions.new),
    ]);
    addTearDown(container.dispose);
    container.read(workTabsProvider);
    (container.read(activeSessionsProvider.notifier) as _Sessions).set({'s1': _session('s1')});
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: Align(alignment: Alignment.topLeft, child: child)),
      ),
    ));
    await tester.pump();
    return container;
  }

  group('Its key', () {
    test('Ctrl+Shift+O, a terminal key, named in the app\'s words, and no other action\'s', () {
      final key = defaultShortcutBindings[ShortcutAction.commandWindow]!;
      expect(key, ShortcutKey(keyId: LogicalKeyboardKey.keyO.keyId, ctrl: true, shift: true));
      expect(ShortcutAction.commandWindow.category, ShortcutCategory.terminal);
      expect(shortcutName(l10n, ShortcutAction.commandWindow), l10n.commandWindowTitle);
      expect(shortcutHelp(l10n, ShortcutAction.commandWindow), l10n.shortcutHelpCommandWindow);
      final others = [
        for (final e in defaultShortcutBindings.entries)
          if (e.key != ShortcutAction.commandWindow && e.value == key) e.key,
      ];
      expect(others, isEmpty);
    });

    test('rebound as the others are', () async {
      final c = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
      addTearDown(c.dispose);
      final mine = ShortcutKey(keyId: LogicalKeyboardKey.keyJ.keyId, ctrl: true, alt: true);
      await c.read(shortcutBindingsProvider.notifier).setBinding(ShortcutAction.commandWindow, mine);
      expect(c.read(shortcutBindingsProvider).bindingFor(ShortcutAction.commandWindow), mine);
      expect(c.read(shortcutBindingsProvider).isCustomised(ShortcutAction.commandWindow), isTrue);
    });

    testWidgets('it matches its key, held down as a person does', (tester) async {
      final c = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
      addTearDown(c.dispose);
      final bindings = c.read(shortcutBindingsProvider);
      KeyEvent? seen;
      final focus = FocusNode();
      addTearDown(focus.dispose);
      await tester.pumpWidget(Focus(
        focusNode: focus,
        autofocus: true,
        onKeyEvent: (_, e) {
          if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.keyO) seen = e;
          return KeyEventResult.handled;
        },
        child: const SizedBox(),
      ));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyO);
      expect(seen, isNotNull);
      expect(bindings.matches(seen!, ShortcutAction.commandWindow), isTrue);
      expect(bindings.matches(seen!, ShortcutAction.findInTerminal), isFalse);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyO);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    });

    testWidgets('while it types live the shell leaves its keys to it, as to a terminal', (tester) async {
      await pump(
        tester,
        SizedBox(width: 1000, child: CommandWindowPanel(sessionId: 's1', scopeId: 's1', onClose: () {})),
      );
      await tester.tap(find.byKey(const ValueKey('command-window-field')));
      await tester.pump();
      expect(CommandWindowKeys.liveHasFocus(), isFalse, reason: 'composing: the box is a text field');
      await tester.tap(find.byKey(const ValueKey('command-window-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('command-window-item-live')));
      await tester.pumpAndSettle();
      expect(CommandWindowKeys.liveHasFocus(), isTrue);
    });
  });

  testWidgets('the session\'s menu opens it, with the keyboard', (tester) async {
    final c = await pump(tester, SessionStatusChip(sessionId: 's1', sessionState: _session('s1')));
    await tester.tap(find.byType(SessionStatusChip));
    await tester.pumpAndSettle();
    expect(find.text(l10n.commandWindowTitle), findsOneWidget);
    final asked = c.read(commandWindowFocusAskProvider);
    await tester.tap(find.text(l10n.commandWindowTitle));
    await tester.pumpAndSettle();
    expect(c.read(commandWindowOpenProvider), isTrue);
    expect(c.read(commandWindowFocusAskProvider), asked + 1);
  });

  group('On a phone', () {
    testWidgets('the terminal\'s menu has it', (tester) async {
      debugTouchLayout = true;
      addTearDown(() => debugTouchLayout = null);
      var opened = 0;
      await pump(
        tester,
        SizedBox(
          width: 400,
          child: TerminalToolbar(
            sessionId: 's1',
            status: SessionStatus.connected,
            onDisconnect: () {},
            onBack: () {},
            onSearch: () {},
            onCommandWindow: () => opened++,
          ),
        ),
      );
      await tester.tap(find.byIcon(LucideIcons.moreVertical));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('toolbar-command-window')));
      await tester.pumpAndSettle();
      expect(opened, 1);
    });

    testWidgets('a key at the end of the row of keys opens it', (tester) async {
      var opened = 0;
      await pump(
        tester,
        SizedBox(width: 400, child: TerminalSoftKeyboard(onKey: (_) {}, onCommandWindow: () => opened++)),
      );
      final key = find.byKey(const ValueKey('keys-row-command-window'));
      expect(key, findsOneWidget);
      expect(find.byTooltip(l10n.commandWindowTitle), findsOneWidget);
      await tester.tap(key);
      await tester.pump();
      expect(opened, 1);
    });

    testWidgets('the row has no such key where none is asked for', (tester) async {
      await pump(tester, SizedBox(width: 400, child: TerminalSoftKeyboard(onKey: (_) {})));
      expect(find.byKey(const ValueKey('keys-row-command-window')), findsNothing);
    });
  });
}
