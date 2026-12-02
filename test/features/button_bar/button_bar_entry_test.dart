// The ways to the button bar and keys that send (5.0): a key that sends
// fires only in a terminal and never while ZestSSH is locked; Settings adds
// one and refuses a key another shortcut has; a shortcut is not given a key
// that sends; the session's menu shows and hides the bar; on a phone the bar
// is a page of the key row, and the terminal's menu opens its editor.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/button_bar/button_bar_providers.dart';
import 'package:zestssh/features/button_bar/key_mappings.dart';
import 'package:zestssh/features/button_bar/key_mappings_panel.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/shortcuts/shortcut_action.dart';
import 'package:zestssh/features/shortcuts/shortcut_key.dart';
import 'package:zestssh/features/shortcuts/shortcut_words.dart';
import 'package:zestssh/features/shortcuts/widgets/keyboard_shortcuts_panel.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/shortcut_overrides_provider.dart';
import 'package:zestssh/providers/snippet_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/ui/screens/desktop/widgets/session_chrome.dart';
import 'package:zestssh/ui/screens/terminal/widgets/terminal_soft_keyboard.dart';
import 'package:zestssh/ui/screens/terminal/widgets/terminal_toolbar.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart' show debugTopSnackBarOnPhone;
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
        startedAt: DateTime(2026, 11, 24, 9),
      ),
    );

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    debugTopSnackBarOnPhone = true;
  });
  tearDown(() => debugTopSnackBarOnPhone = null);

  Future<ProviderContainer> pump(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      activeSessionsProvider.overrideWith(_Sessions.new),
      snippetsProvider.overrideWith((ref) => Stream.value(const <Snippet>[])),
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

  final ctrlAltR = ShortcutKey(keyId: LogicalKeyboardKey.keyR.keyId, ctrl: true, alt: true);
  final mappings = [KeyMapping(ctrlAltR, const ZestAction.text('sudo -i', enter: true))];

  group('A key that sends fires', () {
    /// What each key down pressed into a Focus finds, as the shell asks.
    Future<List<KeyMapping?>> pressCtrlAltR(WidgetTester tester, {required bool locked, required bool inTerminal}) async {
      final got = <KeyMapping?>[];
      await pump(
        tester,
        Focus(
          autofocus: true,
          onKeyEvent: (node, event) {
            if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.keyR) {
              got.add(keyThatSends(event, mappings, locked: locked, inTerminal: inTerminal));
            }
            return KeyEventResult.handled;
          },
          child: const SizedBox(width: 10, height: 10),
        ),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      // Without Alt it is another key.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      return got;
    }

    testWidgets('in a terminal, its key and no other', (tester) async {
      expect(await pressCtrlAltR(tester, locked: false, inTerminal: true), [mappings.single, null]);
    });

    testWidgets('never while ZestSSH is locked', (tester) async {
      expect(await pressCtrlAltR(tester, locked: true, inTerminal: true), [null, null]);
    });

    testWidgets('never where the keyboard is not in a terminal', (tester) async {
      expect(await pressCtrlAltR(tester, locked: false, inTerminal: false), [null, null]);
    });
  });

  group('Settings: keys that send', () {
    Future<void> pressCombo(WidgetTester tester, List<LogicalKeyboardKey> held, LogicalKeyboardKey key) async {
      for (final h in held) {
        await tester.sendKeyDownEvent(h);
      }
      await tester.sendKeyEvent(key);
      for (final h in held.reversed) {
        await tester.sendKeyUpEvent(h);
      }
      await tester.pump();
    }

    testWidgets('a key another shortcut has, or a letter alone, is refused saying why; a free one is kept',
        (tester) async {
      final c = await pump(tester, const SizedBox(width: 700, child: KeyMappingsPanel()));
      expect(find.text(l10n.keyMapEmpty), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('key-mapping-add')));
      await tester.pumpAndSettle();
      // Ctrl+Shift+K: the command palette's.
      await pressCombo(tester, [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.shiftLeft], LogicalKeyboardKey.keyK);
      final palette = ShortcutKey(keyId: LogicalKeyboardKey.keyK.keyId, ctrl: true, shift: true);
      expect(find.text(l10n.keyMapUsedByShortcut(palette.displayLabel, shortcutName(l10n, ShortcutAction.commandPalette))),
          findsOneWidget);
      await pressCombo(tester, const [], LogicalKeyboardKey.keyQ);
      expect(find.text(l10n.keyMapNeedsModifier), findsOneWidget);
      // Saving a refused key keeps nothing.
      await tester.tap(find.byKey(const ValueKey('key-mapping-save')));
      await tester.pumpAndSettle();
      expect(c.read(keyMappingsProvider), isEmpty);

      await pressCombo(tester, [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.altLeft], LogicalKeyboardKey.keyR);
      expect(find.byKey(const ValueKey('key-mapping-error')), findsNothing);
      await tester.enterText(
          find.descendant(of: find.byKey(const ValueKey('key-mapping-text')), matching: find.byType(TextField)), 'sudo -i');
      await tester.tap(find.byKey(const ValueKey('key-mapping-save')));
      await tester.pumpAndSettle();
      expect(c.read(keyMappingsProvider), [KeyMapping(ctrlAltR, const ZestAction.text('sudo -i', enter: true))]);
      expect(decodeKeyMappings(prefs.getString('key_mappings')), c.read(keyMappingsProvider),
          reason: "kept with the person's settings");
      expect(find.text(l10n.buttonBarDescTextEnter('sudo -i')), findsOneWidget);
      expect(find.text(ctrlAltR.displayLabel), findsOneWidget);
    });

    testWidgets('a shortcut is not given a key that sends', (tester) async {
      final f5 = ShortcutKey(keyId: LogicalKeyboardKey.f5.keyId);
      await prefs.setString('key_mappings', encodeKeyMappings([KeyMapping(f5, const ZestAction.text('ls'))]));
      final c = await pump(tester, const SizedBox(width: 900, height: 880, child: SingleChildScrollView(child: KeyboardShortcutsPanel())));
      final before = c.read(shortcutBindingsProvider).bindingFor(ShortcutAction.quickConnect);
      await tester.tap(find.text(before!.displayLabel).first);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.f5);
      await tester.pump();
      await tester.tap(find.text(l10n.save));
      await tester.pumpAndSettle();
      expect(find.text(l10n.keyMapShortcutTaken(f5.displayLabel)), findsOneWidget);
      expect(c.read(shortcutBindingsProvider).bindingFor(ShortcutAction.quickConnect), before);
    });
  });

  testWidgets("the session's menu shows and hides the bar, and remembers it on this device", (tester) async {
    final c = await pump(tester, SessionStatusChip(sessionId: 's1', sessionState: _session('s1')));
    await tester.tap(find.byType(SessionStatusChip));
    await tester.pumpAndSettle();
    expect(find.text(l10n.buttonBarShow), findsOneWidget, reason: 'hidden while the bar has no buttons');
    expect(find.text(l10n.buttonBarEditBar), findsOneWidget);
    await tester.tap(find.text(l10n.buttonBarShow));
    await tester.pumpAndSettle();
    expect(c.read(buttonBarShownProvider), isTrue);
    expect(prefs.getBool('button_bar_shown'), isTrue);
    // (The notice goes first.)
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(SessionStatusChip));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.buttonBarHide));
    await tester.pumpAndSettle();
    expect(c.read(buttonBarShownProvider), isFalse);
  });

  group('On a phone', () {
    testWidgets('the bar is a page of the key row, and a key goes there and back', (tester) async {
      await pump(
        tester,
        SizedBox(
          width: 400,
          child: TerminalSoftKeyboard(
            onKey: (_) {},
            buttonsPage: (height) => SizedBox(key: const ValueKey('the-page'), height: height),
          ),
        ),
      );
      final key = find.byKey(const ValueKey('keys-row-button-bar'));
      expect(key, findsOneWidget);
      expect(find.byTooltip(l10n.buttonBarTitle), findsOneWidget);
      expect(find.byKey(const ValueKey('the-page')), findsNothing);
      await tester.tap(key);
      await tester.pump();
      expect(find.byKey(const ValueKey('the-page')), findsOneWidget);
      expect(find.byKey(const ValueKey('softkey-esc')), findsNothing, reason: 'the page in place of the keys');
      await tester.tap(find.byTooltip(l10n.buttonBarBackToKeys));
      await tester.pump();
      expect(find.byKey(const ValueKey('the-page')), findsNothing);
    });

    testWidgets('no such key where the bar has no buttons', (tester) async {
      await pump(tester, SizedBox(width: 400, child: TerminalSoftKeyboard(onKey: (_) {})));
      expect(find.byKey(const ValueKey('keys-row-button-bar')), findsNothing);
    });

    testWidgets("the terminal's menu opens the bar's editor", (tester) async {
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
            onButtonBar: () => opened++,
          ),
        ),
      );
      await tester.tap(find.byIcon(LucideIcons.moreVertical));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('toolbar-button-bar')));
      await tester.pumpAndSettle();
      expect(opened, 1);
    });
  });
}
