// Pasting on an iPhone, in both of its layouts: the phone's own terminal
// and the computer layout an iPhone Duo's open screen (and an iPad) uses, a
// pane with a finger's menu and the row of keys under it.
//
// A report from an iPhone Duo: Paste did not work, and Claude Code, in tmux,
// said it had no image in its clipboard, which is its answer to Ctrl+V
// (0x16). No way to paste may ever send that. Each way is tried with text on
// the clipboard, with nothing, and with what iOS gives the app when it does
// not allow the paste (Paste from Other Apps set to Deny: no text at all),
// and with the row's Ctrl held: a paste of "v" went as Ctrl+V then, and a
// longer paste left Ctrl held, so that the next "v" typed went as Ctrl+V.
// What reaches the session is what the session's own output handler makes
// of it (withKeyRowModifier, the held Ctrl or Alt of the key row).

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/terminal/send_to_server.dart' show readPastedImage;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/pane_tree_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/connection_health_service.dart';
import 'package:zestssh/ui/screens/desktop/widgets/desktop_terminal_area.dart';
import 'package:zestssh/ui/screens/terminal/terminal_screen.dart';
import 'package:zestssh/ui/screens/terminal/widgets/terminal_soft_keyboard.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart' show debugTopSnackBarOnPhone;
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import 'sharing_ui_fakes.dart';

class _Health extends ConnectionHealthNotifier {}

final _l10n = lookupAppLocalizations(const Locale('en'));

const _esc = '\x1b';
const _ctrlV = '\x16';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// What the clipboard gives the app: null for nothing, which is also what
  /// iOS gives when it does not allow the paste.
  String? clipboard;

  /// What reaches the session, as its output handler makes it.
  late List<String> sent;
  late Terminal terminal;
  late ProviderContainer container;
  late Future<Uint8List?> Function() imageBefore;

  setUp(() {
    clipboard = null;
    sent = [];
    imageBefore = readPastedImage;
    // No image on the clipboard unless a test puts one there.
    readPastedImage = () async => null;
  });

  tearDown(() => readPastedImage = imageBefore);

  void mockClipboard(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      switch (call.method) {
        case 'Clipboard.getData':
          return clipboard == null ? null : <String, Object?>{'text': clipboard};
        case 'Clipboard.hasStrings':
          return <String, Object?>{'value': clipboard?.isNotEmpty ?? false};
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  }

  /// The session [sessions] shows, its output read as the app's handler
  /// reads it: the key row's held Ctrl or Alt on what is typed.
  void wire(FakeSessions sessions) {
    terminal = sessions.state['s1']!.session!.terminal;
    terminal.onOutput = (data) {
      final typed = terminal.outputOrigin == TerminalOutputOrigin.typed;
      sent.add(
          typed ? withKeyRowModifier(container.read(mobileSoftKeyModifierProvider.notifier), data, terminal.outputTyped) : data);
    };
  }

  ProviderContainer newContainer(SharedPreferences prefs) {
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      activeSessionsProvider.overrideWith(FakeSessions.new),
      connectionHealthProvider.overrideWith((ref) => _Health()),
    ]);
    addTearDown(c.dispose);
    return c;
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
    debugDefaultTargetPlatformOverride = null;
    debugTouchLayout = null;
    debugPhoneKeysRow = null;
    debugTopSnackBarOnPhone = null;
  }

  /// [text] committed by the on-screen keyboard into the terminal's hidden
  /// field (which holds six spaces, for a delete to take): a key typed, or
  /// the keyboard's own Paste, which iOS does by putting the clipboard's
  /// text there.
  Future<void> commit(WidgetTester tester, String text) async {
    expect(tester.testTextInput.hasAnyClients, isTrue, reason: 'the terminal has the keyboard');
    tester.testTextInput.updateEditingValue(TextEditingValue(
      text: '      $text',
      selection: TextSelection.collapsed(offset: 6 + text.length),
    ));
    await settle(tester);
  }

  /// [key] pressed on a hardware keyboard with [held] held down.
  Future<void> chord(WidgetTester tester, List<LogicalKeyboardKey> held, LogicalKeyboardKey key) async {
    for (final k in held) {
      await tester.sendKeyDownEvent(k);
    }
    await tester.sendKeyEvent(key);
    for (final k in held.reversed) {
      await tester.sendKeyUpEvent(k);
    }
    await settle(tester);
  }

  final ctrlKey = find.descendant(of: find.byType(TerminalSoftKeyboard), matching: find.text('CTRL'));
  Finder ctrlNamed() => find.bySemanticsLabel(_l10n.softKbModifierKeyLabel('CTRL'));
  SoftKeyModifier held() => container.read(mobileSoftKeyModifierProvider);

  final nothingNotice = find.text(_l10n.terminalPasteNothingIos);

  /// No Ctrl+V reached the session.
  void noControlKeySent() {
    expect(sent.join(), isNot(contains(_ctrlV)), reason: 'a paste sent Ctrl+V');
  }

  group("an iPhone Duo's open screen (the computer layout)", () {
    final paste = find.byKey(const ValueKey('pane-touch-paste'));

    Future<void> pumpLarge(WidgetTester tester, {SoftKeyModifier heldBefore = SoftKeyModifier.none}) async {
      debugTouchLayout = true;
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      debugTopSnackBarOnPhone = true;
      mockClipboard(tester);
      // The open screen of an iPhone Duo, in points.
      tester.view.physicalSize = const Size(2496, 2160);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({'cursor_blink': false});
      container = newContainer(await SharedPreferences.getInstance());
      container.read(mobileSoftKeyModifierProvider.notifier).state = heldBefore;
      final sessions = container.read(activeSessionsProvider.notifier) as FakeSessions;
      final tabs = container.read(workTabsProvider.notifier);
      sessions.show({'s1': connectedSession('s1', 'Web 1')});
      tabs.setActiveTab(tabs.tabContaining('s1')!.id);
      container.read(v3ActiveSessionTabProvider.notifier).state = 's1';
      container.read(paneTreeProvider.notifier).initSinglePane('s1');
      wire(sessions);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: DesktopTerminalArea(onConnectTo: (_) {}, onToggleSftp: (_) {}, onApplyLayout: (_) {}),
          ),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      terminal.write('claude> ');
      await tester.pump();
      expect(find.byType(TerminalSoftKeyboard), findsOneWidget, reason: 'the row of keys under the pane');
    }

    Offset middle(WidgetTester tester) => tester.getCenter(find.byType(TerminalView));

    /// A finger held on the terminal, then its menu's Paste.
    Future<void> pasteFromMenu(WidgetTester tester) async {
      final finger = await tester.startGesture(middle(tester), kind: ui.PointerDeviceKind.touch);
      await tester.pump(const Duration(seconds: 1));
      await finger.up();
      await settle(tester);
      expect(paste, findsOneWidget);
      await tester.tap(paste);
      await settle(tester);
    }

    /// A tap on the terminal: it takes the keyboard.
    Future<void> takeKeyboard(WidgetTester tester) async {
      await tester.tapAt(middle(tester), kind: ui.PointerDeviceKind.touch);
      await settle(tester);
    }

    testWidgets("the finger's Paste pastes the clipboard's text, in brackets where the program asked for them",
        (tester) async {
      await pumpLarge(tester);
      clipboard = 'uptime';
      await pasteFromMenu(tester);
      expect(sent, ['uptime']);
      sent.clear();
      // Claude Code asks for bracketed paste (tmux hands that on).
      terminal.write('$_esc[?2004h');
      clipboard = 'explain this\nerror';
      await pasteFromMenu(tester);
      expect(sent, ['$_esc[200~explain this\rerror$_esc[201~']);
      noControlKeySent();
      await finish(tester);
    });

    testWidgets("with nothing on the clipboard, or nothing iOS lets the app have, the finger's Paste sends nothing and "
        'names Paste from Other Apps', (tester) async {
      await pumpLarge(tester);
      terminal.write('$_esc[?2004h');
      for (final nothing in [null, '']) {
        clipboard = nothing;
        await pasteFromMenu(tester);
        expect(sent, isEmpty, reason: 'clipboard ${nothing == null ? 'with no text' : 'empty'}: no key, no empty paste');
        expect(nothingNotice, findsWidgets);
        await tester.pump(const Duration(seconds: 10));
      }
      await finish(tester);
    });

    testWidgets('an image alone on the clipboard goes as a file, never as a key: a session with no SFTP says so and '
        'nothing is typed', (tester) async {
      await pumpLarge(tester);
      readPastedImage = () async => Uint8List.fromList(const [0x89, 0x50, 0x4e, 0x47]);
      await pasteFromMenu(tester);
      expect(sent, isEmpty);
      expect(find.text(_l10n.sendFileNoSftp), findsOneWidget);
      await finish(tester);
    });

    testWidgets("with the row's Ctrl held, Paste of a \"v\" sends v, not Ctrl+V, and Ctrl lets go: the v typed next "
        'is a v', (tester) async {
      await pumpLarge(tester);
      await tester.tap(ctrlKey);
      await settle(tester);
      expect(held(), SoftKeyModifier.ctrl);
      clipboard = 'v';
      await pasteFromMenu(tester);
      expect(sent, ['v']);
      expect(held(), SoftKeyModifier.none);
      await takeKeyboard(tester);
      await commit(tester, 'v');
      expect(sent, ['v', 'v']);
      noControlKeySent();
      await finish(tester);
    });

    testWidgets('Ctrl held before a longer paste lets go with it: the next v typed is not Ctrl+V', (tester) async {
      await pumpLarge(tester);
      await tester.tap(ctrlKey);
      await settle(tester);
      clipboard = 'claude --help';
      await pasteFromMenu(tester);
      expect(sent, ['claude --help']);
      expect(held(), SoftKeyModifier.none);
      final semantics = tester.ensureSemantics();
      expect(tester.getSemantics(ctrlNamed()), isNot(containsSemantics(isToggled: true)), reason: 'shown let go');
      semantics.dispose();
      await takeKeyboard(tester);
      await commit(tester, 'v');
      expect(sent, ['claude --help', 'v']);
      await finish(tester);
    });

    testWidgets('a Ctrl held already when the row is built is shown held (it was shown let go, and the next v went '
        'as Ctrl+V)', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpLarge(tester, heldBefore: SoftKeyModifier.ctrl);
      expect(tester.getSemantics(ctrlNamed()), containsSemantics(isToggled: true));
      // Tapped, it lets go, as a held key does.
      await tester.tap(ctrlKey);
      await settle(tester);
      expect(held(), SoftKeyModifier.none);
      semantics.dispose();
      await finish(tester);
    });

    testWidgets("the keyboard's own Paste (iOS puts the text into the field) sends no key: lines go as a paste, in "
        'brackets where asked; a line as typed', (tester) async {
      await pumpLarge(tester);
      await takeKeyboard(tester);
      terminal.write('$_esc[?2004h');
      await commit(tester, 'uptime\nwhoami');
      expect(sent, ['$_esc[200~uptime\rwhoami$_esc[201~']);
      sent.clear();
      await commit(tester, 'uptime');
      expect(sent, ['uptime']);
      noControlKeySent();
      await finish(tester);
    });

    testWidgets("Cmd+V on a keyboard pastes; with nothing to paste it sends nothing; Ctrl+V is the program's key",
        (tester) async {
      await pumpLarge(tester);
      await takeKeyboard(tester);
      clipboard = 'uptime';
      await chord(tester, [LogicalKeyboardKey.metaLeft], LogicalKeyboardKey.keyV);
      expect(sent, ['uptime']);
      sent.clear();
      clipboard = null;
      await chord(tester, [LogicalKeyboardKey.metaLeft], LogicalKeyboardKey.keyV);
      expect(sent, isEmpty);
      expect(nothingNotice, findsOneWidget);
      // (A keyboard's own Ctrl+V is a key of the terminal, as on every
      // terminal: vim's block selection, the shell's next key as it is.)
      await chord(tester, [LogicalKeyboardKey.controlLeft], LogicalKeyboardKey.keyV);
      expect(sent, [_ctrlV]);
      await finish(tester);
    });
  });

  group("an iPhone's own terminal (the phone layout)", () {
    Future<void> pumpPhone(WidgetTester tester, {SoftKeyModifier heldBefore = SoftKeyModifier.none}) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      debugPhoneKeysRow = true;
      debugTopSnackBarOnPhone = true;
      mockClipboard(tester);
      tester.view.physicalSize = const Size(1179, 2556);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({'cursor_blink': false});
      container = newContainer(await SharedPreferences.getInstance());
      container.read(mobileSoftKeyModifierProvider.notifier).state = heldBefore;
      final sessions = container.read(activeSessionsProvider.notifier) as FakeSessions;
      sessions.show({'s1': connectedSession('s1', 'Web 1')});
      wire(sessions);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: Locale('en'),
          home: TerminalScreen(sessionId: 's1'),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      terminal.write('claude> ');
      await tester.pump();
      expect(find.byType(TerminalSoftKeyboard), findsOneWidget, reason: 'the row of keys');
    }

    Offset middle(WidgetTester tester) => tester.getCenter(find.byType(TerminalView));

    /// A finger held on the terminal, then Paste in its sheet.
    Future<void> pasteFromSheet(WidgetTester tester) async {
      final press = await tester.startGesture(middle(tester));
      await tester.pump(const Duration(milliseconds: 900));
      await press.up();
      await settle(tester);
      final paste = find.text(_l10n.terminalPaste).last;
      await tester.ensureVisible(paste);
      await tester.pump();
      await tester.tap(paste);
      await settle(tester);
    }

    // (The three-finger tap this screen also names for a paste never fires:
    // it counts the fingers still down as each one lifts, which is one at
    // the last. Not changed here; iOS takes a three-finger tap for its own
    // edit bar in any case.)
    testWidgets("the sheet's Paste pastes the clipboard's text, in brackets where asked",
        (tester) async {
      await pumpPhone(tester);
      clipboard = 'uptime';
      await pasteFromSheet(tester);
      expect(sent, ['uptime']);
      sent.clear();
      terminal.write('$_esc[?2004h');
      await pasteFromSheet(tester);
      expect(sent, ['$_esc[200~uptime$_esc[201~']);
      noControlKeySent();
      await finish(tester);
    });

    testWidgets("with nothing on the clipboard, or nothing iOS lets the app have, the sheet's Paste sends nothing and "
        'names Paste from Other Apps', (tester) async {
      await pumpPhone(tester);
      terminal.write('$_esc[?2004h');
      for (final nothing in [null, '']) {
        clipboard = nothing;
        await pasteFromSheet(tester);
        expect(sent, isEmpty, reason: "the sheet's Paste, clipboard ${nothing == null ? 'with no text' : 'empty'}");
        expect(nothingNotice, findsWidgets);
        await tester.pump(const Duration(seconds: 10));
      }
      await finish(tester);
    });

    testWidgets("with the row's Ctrl held, Paste of a \"v\" sends v, not Ctrl+V, and Ctrl lets go: the v typed next "
        'is a v', (tester) async {
      await pumpPhone(tester);
      await tester.tap(ctrlKey);
      await settle(tester);
      expect(held(), SoftKeyModifier.ctrl);
      clipboard = 'v';
      await pasteFromSheet(tester);
      expect(sent, ['v']);
      expect(held(), SoftKeyModifier.none);
      await commit(tester, 'v');
      expect(sent, ['v', 'v']);
      noControlKeySent();
      await finish(tester);
    });

    testWidgets('a Ctrl held already when the screen opens is shown held, and is used by the next key only',
        (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpPhone(tester, heldBefore: SoftKeyModifier.ctrl);
      expect(tester.getSemantics(ctrlNamed()), containsSemantics(isToggled: true));
      await commit(tester, 'c');
      expect(sent, ['\x03'], reason: 'Ctrl+C, as the row showed');
      expect(held(), SoftKeyModifier.none);
      expect(tester.getSemantics(ctrlNamed()), isNot(containsSemantics(isToggled: true)));
      semantics.dispose();
      await finish(tester);
    });

    testWidgets("the keyboard's own Paste and Cmd+V send no key; with nothing to paste Cmd+V sends nothing",
        (tester) async {
      await pumpPhone(tester);
      terminal.write('$_esc[?2004h');
      await commit(tester, 'uptime\nwhoami');
      expect(sent, ['$_esc[200~uptime\rwhoami$_esc[201~']);
      sent.clear();
      clipboard = 'uptime';
      await chord(tester, [LogicalKeyboardKey.metaLeft], LogicalKeyboardKey.keyV);
      expect(sent, ['$_esc[200~uptime$_esc[201~']);
      sent.clear();
      clipboard = null;
      await chord(tester, [LogicalKeyboardKey.metaLeft], LogicalKeyboardKey.keyV);
      expect(sent, isEmpty);
      expect(nothingNotice, findsOneWidget);
      noControlKeySent();
      await finish(tester);
    });
  });
}
