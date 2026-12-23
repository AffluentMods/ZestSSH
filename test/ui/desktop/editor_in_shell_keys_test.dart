import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/providers/desktop_providers.dart' show v3ActiveSessionTabProvider;
import 'package:zestssh/providers/settings_providers.dart' show terminalFontSizeProvider;
import 'package:zestssh/providers/terminal_providers.dart' show activeSessionsProvider;
import 'package:zestssh/providers/work_tabs_provider.dart' show workTabsProvider;
import 'package:zestssh/ui/screens/desktop/desktop_shell.dart';
import 'package:zestssh/ui/screens/editor/editor_workspace.dart';
import 'package:zestssh/ui/screens/editor/text_editor_screen.dart';
import 'package:zestssh/utils/platform_utils.dart';

import '../../helpers/code_editor_text.dart';
import '../../helpers/fake_editor_source.dart';
import '../../helpers/quick_wins_fixture.dart';
import '../sharing_ui_fakes.dart';

/// The file editor in the shell's workspace area (4.0.1) keeps the terminal
/// area behind it, out of sight. A terminal that had the keyboard as the
/// editor came in front went on taking every key typed, and the shell's keys
/// meant for what shows (paste, close the tab) acted on the live session
/// behind it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  mockQuickWinsChannels();

  late List<String> typed;
  String? clipboard;

  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    clipboard = 'uptime';
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': clipboard};
      if (call.method == 'Clipboard.hasStrings') return {'value': clipboard != null};
      return null;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('window_manager'), (call) async => false);
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    messenger.setMockMethodCallHandler(const MethodChannel('window_manager'), null);
  });

  /// The computer's shell with one live session in front, its terminal
  /// holding the keyboard.
  Future<ProviderContainer> pumpShell(WidgetTester tester) async {
    debugTouchLayout = false;
    addTearDown(() => debugTouchLayout = null);
    final s = await pumpQuickWins(tester, const DesktopShell(), const Size(1400, 900),
        extra: [activeSessionsProvider.overrideWith(FakeSessions.new)]);
    final c = s.container;
    final sessions = c.read(activeSessionsProvider.notifier) as FakeSessions;
    final tabs = c.read(workTabsProvider.notifier);
    sessions.show({'s1': connectedSession('s1', 'Web 1')});
    tabs.setActiveTab(tabs.tabContaining('s1')!.id);
    c.read(v3ActiveSessionTabProvider.notifier).state = 's1';
    typed = [];
    sessions.state['s1']!.session!.terminal.onOutput = typed.add;
    await settleQuickWins(tester);
    final terminal = sessions.state['s1']!.session!.terminal;
    final view = tester
        .widgetList<TerminalView>(find.byType(TerminalView, skipOffstage: false))
        .firstWhere((v) => identical(v.terminal, terminal));
    view.focusNode!.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.pump();
    expect(typed, ['a'], reason: 'the terminal has the keyboard to begin with');
    return c;
  }

  Future<void> openFile(WidgetTester tester, FakeEditorSource file) async {
    await openInEditor(tester.element(find.byType(DesktopShell)), file);
    await settleQuickWins(tester);
    expect(find.byKey(const ValueKey('editor-in-shell')), findsOneWidget);
  }

  testWidgets('with the editor in front, what is typed goes to its code, not to the terminal behind it',
      (tester) async {
    final c = await pumpShell(tester);
    await openFile(tester, FakeEditorSource('/srv/app.json', text: '{}\n'));
    expect(c.read(editorWorkspaceProvider).front, isTrue);
    // The code field has the keyboard (its typing comes through the text
    // input, which a test's key events do not drive).
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'editor-app.json');

    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.pump();
    expect(typed, ['a'], reason: 'nothing reached the hidden live host');
    expect(editorCode(tester).text, '{}\n');
    await unpumpQuickWins(tester);
  });

  testWidgets("with the editor in front, the shell's paste and close tab do nothing to the session behind it",
      (tester) async {
    final c = await pumpShell(tester);
    await openFile(tester, FakeEditorSource('/srv/app.json', text: '{}\n'));

    // Ctrl+Shift+V (the code field binds Ctrl+V only).
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    // Ctrl+Shift+W.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settleQuickWins(tester);
    await tester.pump(const Duration(seconds: 10));

    expect(c.read(workTabsProvider.notifier).tabContaining('s1'), isNotNull, reason: 'its tab is still open');
    expect(c.read(activeSessionsProvider), contains('s1'));
    expect(c.read(editorWorkspaceProvider).front, isTrue);
    expect(typed, ['a'], reason: 'the clipboard never went to the hidden host');
    await unpumpQuickWins(tester);
  });

  testWidgets("Ctrl and the wheel size the terminal's text over a terminal, and not over a page or the editor",
      (tester) async {
    final c = await pumpShell(tester);
    Future<double> wheel() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendEventToBinding(
          const PointerScrollEvent(position: Offset(800, 500), scrollDelta: Offset(0, -20)));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settleQuickWins(tester);
      return c.read(terminalFontSizeProvider);
    }

    final usual = c.read(terminalFontSizeProvider);
    final larger = await wheel();
    expect(larger, usual + 1);

    await openFile(tester, FakeEditorSource('/srv/app.json', text: '{}\n'));
    expect(await wheel(), larger, reason: 'the editor is in front');
    c.read(editorWorkspaceProvider).front = false;
    c.read(workTabsProvider.notifier).clearActiveTab();
    await settleQuickWins(tester);
    expect(await wheel(), larger, reason: 'a page is in front');
    await unpumpQuickWins(tester);
  });
}
