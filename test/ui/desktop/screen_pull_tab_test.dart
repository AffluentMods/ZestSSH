// A remote screen's pull tab and the toolbar's Menu button (computers and a
// tablet's large screen). The tab hangs on the right edge of the picture's
// area, centred: in the black bar beside a fitted picture, else faint over the
// picture's edge. A click opens the session panel, with the same tab on the
// panel's edge (its arrow turned round) to close it, and the picture keeps the
// keyboard. It is there in full screen and in a split; a tablet's is finger
// sized. The toolbar's menu button is drawn as a button, its dots larger,
// with its word where the bar is wide. Names and addresses are made up.
import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zest_native/screen.dart';
import 'package:zest_native/screen_testing.dart';
import 'package:zestssh/features/screens/desktop/screen_pane.dart';
import 'package:zestssh/features/screens/desktop/screen_toolbar.dart';
import 'package:zestssh/features/screens/menu/screen_session_panel.dart' show screenPanelWidthFor;
import 'package:zestssh/features/screens/session/screen_shell_service.dart';
import 'package:zestssh/features/screens/session/screen_target.dart';
import 'package:zestssh/features/screens/view/screen_pull_tab.dart';
import 'package:zestssh/features/screens/view/screen_view.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/window_service.dart';
import 'package:zestssh/ui/widgets/hit_area.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import '../../features/screens/screen_clipboard_test.dart' show FakeClipboardIo;
import '../../features/screens/view/screen_view_fixture.dart';

class _Trust implements ScreenTrust {
  @override
  Future<String?> pinned() async => null;
  @override
  Future<bool> ask(ScreenCertificate presented, {String? previous}) async => true;
  @override
  Future<void> remember(ScreenCertificate cert) async {}
}

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  late FakeScreenNative native;
  late SharedPreferences prefs;

  final tab = find.byKey(const ValueKey('screen-pull-tab'));
  final panel = find.byKey(const ValueKey('screen-panel'));
  final panelTab = find.byKey(const ValueKey('screen-panel-pull-tab'));
  final view = find.byType(ScreenView);
  final menuButton = find.byKey(const ValueKey('screen-toolbar-menu'));

  setUp(() async {
    native = FakeScreenNative();
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    ScreenPane.debugDecodeTile = syncDecode;
    ScreenPane.debugClipboard = FakeClipboardIo();
  });
  tearDown(() {
    ScreenPane.debugDecodeTile = null;
    ScreenPane.debugClipboard = null;
    ScreenPane.debugSetWindowFullScreen = null;
    WindowService.fullscreen.value = false;
    debugTouchLayout = null;
  });

  Future<(ScreenShellService, FakeScreenSession)> connectScreen(WidgetTester tester) async {
    final toServer = StreamController<List<int>>();
    final fromServer = StreamController<Uint8List>();
    addTearDown(() {
      // (toServer is closed by the session, which has it until it ends.)
      unawaited(fromServer.close());
    });
    final shell = ScreenShellService(
      target: const DirectTlsTarget('192.168.10.31', 5900),
      trust: _Trust(),
      native: native,
      connectionId: 'c-db',
      openDirect: (_, _) async => ScreenChannel(fromServer.stream, toServer.sink),
    );
    final connecting = shell.connect();
    for (var i = 0; i < 5; i++) {
      await tester.pump();
      if (native.sessions.isNotEmpty) break;
    }
    final engine = native.sessions.single;
    engine.connect(name: 'db-primary', width: 800, height: 500);
    await tester.pump();
    await connecting;
    return (shell, engine);
  }

  /// The screen's pane in a window of [size]; [paneWidth]: as wide as that,
  /// at the window's left, beside another pane (a split), else the whole
  /// window. [touch]: a tablet's large screen.
  Future<void> pumpPane(
    WidgetTester tester,
    ScreenShellService shell, {
    Size size = const Size(1280, 800),
    double? paneWidth,
    bool touch = false,
  }) async {
    debugTouchLayout = touch;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = SessionState(
      status: SessionStatus.connected,
      connectionId: 'c-db',
      connectionLabel: 'db-primary',
      host: '192.168.10.31',
      port: 5900,
      session: TerminalSession(
        id: 's1',
        connectionId: 'c-db',
        terminal: Terminal(),
        shell: shell,
        startedAt: DateTime(2026, 11, 25),
      ),
    );
    final pane = ScreenPane(sessionId: 's1', sessionState: state, front: true, leafId: paneWidth == null ? null : 'left');
    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: paneWidth == null
              ? pane
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(width: paneWidth, child: pane),
                    // The split's other pane (a terminal's, say).
                    const Expanded(child: ColoredBox(key: ValueKey('other-pane'), color: Color(0xFF101010))),
                  ],
                ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  void frame(FakeScreenSession engine) {
    engine.frames.add(ScreenFrame(seq: 1, width: 800, height: 500, updates: 1, tiles: [tile(0, 0, 800, 500, const Color(0xFF3060A0))]));
    engine.emit(ScreenEventKind.frame, a: 1);
  }

  Rect pictureOf(WidgetTester tester) =>
      tester.widget<ScreenView>(view).controller.viewport.pictureRect.shift(tester.getTopLeft(view));

  double opacityOf(WidgetTester tester, Finder f) =>
      tester.widget<AnimatedOpacity>(find.descendant(of: f, matching: find.byType(AnimatedOpacity))).opacity;

  IconData glyphOf(WidgetTester tester, Finder f) =>
      tester.widget<Icon>(find.descendant(of: f, matching: find.byType(Icon))).icon!;

  String? focused() => FocusManager.instance.primaryFocus?.debugLabel;

  Future<TestGesture> mouseAt(WidgetTester tester, Offset at) async {
    final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await pointer.addPointer(location: at);
    addTearDown(pointer.removePointer);
    await tester.pump();
    return pointer;
  }

  testWidgets('fitted: the tab sits in the black bar right of the picture, centred on the edge, faint until the '
      'pointer is on it', (tester) async {
    final (shell, engine) = await connectScreen(tester);
    await pumpPane(tester, shell);
    frame(engine);
    await settleFrames(tester);
    expect(tab, findsOneWidget);
    final picture = pictureOf(tester);
    expect(picture.size, const Size(800, 500), reason: 'fitted at its own size, black bars either side');
    final at = tester.getRect(tab);
    final area = tester.getRect(view);
    expect(at.right, area.right, reason: 'on the right edge');
    expect(at.left, greaterThanOrEqualTo(picture.right), reason: 'in the black bar, never over the picture');
    expect(at.size, const Size(ScreenPullTab.width, ScreenPullTab.height));
    expect(at.center.dy, closeTo(area.center.dy, 1), reason: 'centred on the edge');
    expect(glyphOf(tester, tab), LucideIcons.chevronLeft, reason: 'the arrow points the way the panel comes');
    expect(find.byTooltip(en.screenSessionMenu), findsOneWidget);

    expect(opacityOf(tester, tab), ScreenPullTab.besideOpacity);
    final pointer = await mouseAt(tester, area.center);
    await pointer.moveTo(at.center);
    await tester.pump();
    expect(opacityOf(tester, tab), 1, reason: 'lit under the pointer');
    await pointer.moveTo(area.center);
    await tester.pump();
    expect(opacityOf(tester, tab), ScreenPullTab.besideOpacity);
    await finish(tester);
  });

  testWidgets('filled: a picture that reaches the edge has the tab over its edge, narrower and fainter', (tester) async {
    final (shell, engine) = await connectScreen(tester);
    await pumpPane(tester, shell, size: const Size(1000, 800));
    frame(engine);
    await settleFrames(tester);
    expect(tester.getRect(tab).left, greaterThanOrEqualTo(pictureOf(tester).right), reason: 'fitted: beside it');
    await tester.tap(find.byKey(const ValueKey('screen-toolbar-scaling')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('screen-menu-fill')).last);
    await tester.pumpAndSettle();
    final picture = pictureOf(tester);
    final area = tester.getRect(view);
    expect(picture.right, greaterThanOrEqualTo(area.right - 0.5), reason: 'no black bar left at the side');
    final at = tester.getRect(tab);
    expect(tab, findsOneWidget, reason: 'still there');
    expect(at.right, area.right);
    expect(at.width, ScreenPullTab.overWidth, reason: 'narrower over the picture');
    expect(opacityOf(tester, tab), ScreenPullTab.overOpacity, reason: 'fainter over the picture');
    expect(glyphOf(tester, tab), LucideIcons.chevronLeft, reason: 'an arrow, not a bare line');
    // Its target is what it draws: the picture's clicks beside it are the remote's.
    final handle = tester.ensureSemantics();
    final node = tester.getSemantics(find.descendant(of: tab, matching: find.byType(HitArea)));
    expect(node.rect.width, ScreenPullTab.overWidth);
    handle.dispose();
    await finish(tester);
  });

  testWidgets('a click opens the session panel; the tab sits on its edge with the arrow turned round and closes it; '
      'the picture keeps the keyboard', (tester) async {
    final (shell, engine) = await connectScreen(tester);
    await pumpPane(tester, shell);
    frame(engine);
    await settleFrames(tester);
    expect(focused(), 'remote screen');
    final at = tester.getRect(tab);

    await tester.tap(tab);
    await tester.pumpAndSettle();
    expect(panel, findsOneWidget);
    expect(panelTab, findsOneWidget);
    final panelRect = tester.getRect(panel);
    final open = tester.getRect(panelTab);
    expect(open.right, panelRect.left, reason: "on the panel's left edge");
    expect(panelRect.width, screenPanelWidthFor(1280));
    expect(open.center.dy, closeTo(at.center.dy, 1), reason: 'at the height of the closed tab');
    expect(glyphOf(tester, panelTab), LucideIcons.chevronRight, reason: 'the arrow points back out');
    expect(opacityOf(tester, panelTab), 1);
    expect(find.byTooltip(en.screenSessionMenuClose), findsOneWidget);
    expect(engine.keys, isEmpty, reason: 'nothing of the click reached the remote');

    await tester.tap(panelTab);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    await tester.pump();
    expect(focused(), 'remote screen', reason: 'the picture has the keyboard again');
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.pump();
    expect(engine.keys.map((k) => (k.$1, k.$3)), [(0x61, true), (0x61, false)]);

    // Esc closes it as well, with the same outcome.
    engine.keys.clear();
    await tester.tap(tab);
    await tester.pumpAndSettle();
    expect(panel, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    await tester.pump();
    expect(focused(), 'remote screen');
    await finish(tester);
  });

  testWidgets('a screen reader is told a button named Session menu, which it can press, with a 32 wide target',
      (tester) async {
    final handle = tester.ensureSemantics();
    final (shell, engine) = await connectScreen(tester);
    await pumpPane(tester, shell);
    frame(engine);
    await settleFrames(tester);
    final node = tester.getSemantics(find.descendant(of: tab, matching: find.byType(HitArea)));
    final data = node.getSemanticsData();
    expect(data.label, en.screenSessionMenu);
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    expect(node, isSemantics(isButton: true, label: en.screenSessionMenu));
    expect(node.rect.width, ScreenPullTab.pointerTarget, reason: "a pointer's 32, into the black bar");
    expect(node.rect.height, greaterThanOrEqualTo(32));
    expect(find.semantics.byLabel(en.screenSessionMenu), findsOne);
    // Pressed by the screen reader: the panel, with the tab that closes it.
    tester.semantics.tap(find.semantics.byLabel(en.screenSessionMenu));
    await tester.pumpAndSettle();
    expect(panel, findsOneWidget);
    expect(find.semantics.byLabel(en.screenSessionMenuClose), findsOne);
    tester.semantics.tap(find.semantics.byLabel(en.screenSessionMenuClose));
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    handle.dispose();
    await finish(tester);
  });

  testWidgets("in full screen: the frame's tab on the monitor's edge (one tab, not two) opens the same panel",
      (tester) async {
    ScreenPane.debugSetWindowFullScreen = (_) async {};
    final (shell, engine) = await connectScreen(tester);
    await pumpPane(tester, shell);
    frame(engine);
    await settleFrames(tester);
    await tester.tap(find.byKey(const ValueKey('screen-toolbar-fullScreen')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('screen-full-screen')), findsOneWidget);
    final handle = find.byKey(const ValueKey('screen-full-screen-handle'));
    expect(handle, findsOneWidget);
    expect(tab, findsNothing, reason: "the tab's own is not drawn under the full screen as well");
    expect(find.byType(ScreenPullTab), findsOneWidget);
    final at = tester.getRect(handle);
    expect(at.right, 1280);
    expect(at.center.dy, closeTo(400, 1));
    expect(focused(), 'remote screen');

    await tester.tap(handle);
    await tester.pumpAndSettle();
    expect(panel.hitTestable(), findsOneWidget);
    expect(tester.getRect(panelTab).right, tester.getRect(panel).left);
    expect(tester.getRect(panelTab).center.dy, closeTo(400, 1));
    await tester.tap(panelTab);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(find.byKey(const ValueKey('screen-full-screen')), findsOneWidget, reason: 'still in full screen');
    await tester.pump();
    expect(focused(), 'remote screen');
    await tester.tap(find.byKey(const ValueKey('screen-toolbar-fullScreen')), warnIfMissed: false);
    await tester.pump(const Duration(seconds: 6));
    await finish(tester);
  });

  testWidgets("in a split: the tab is on the pane's own right edge, and opens the panel at its height", (tester) async {
    final (shell, engine) = await connectScreen(tester);
    await pumpPane(tester, shell, paneWidth: 900);
    frame(engine);
    await settleFrames(tester);
    final at = tester.getRect(tab);
    expect(at.right, 900, reason: "the pane's edge, not the window's");
    expect(at.left, greaterThanOrEqualTo(pictureOf(tester).right));
    expect(at.center.dy, closeTo(tester.getRect(view).center.dy, 1));
    await tester.tap(tab);
    await tester.pumpAndSettle();
    expect(panel, findsOneWidget);
    expect(tester.getRect(panelTab).center.dy, closeTo(at.center.dy, 1));
    await tester.tap(panelTab);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    await tester.pump();
    expect(focused(), 'remote screen');
    await finish(tester);
  });

  testWidgets("a tablet's large screen: a finger's tab, its target 48 wide, and the panel's too", (tester) async {
    final handle = tester.ensureSemantics();
    final (shell, engine) = await connectScreen(tester);
    await pumpPane(tester, shell, touch: true);
    frame(engine);
    await settleFrames(tester);
    final at = tester.getRect(tab);
    expect(at.size, const Size(ScreenPullTab.touchWidth, ScreenPullTab.touchHeight));
    final node = tester.getSemantics(find.descendant(of: tab, matching: find.byType(HitArea)));
    expect(node.rect.width, ScreenPullTab.touchTarget);
    expect(node.rect.height, greaterThanOrEqualTo(48));
    // The toolbar's keyboard button is still there (the tablet's own row).
    expect(find.byKey(const ValueKey('screen-toolbar-softKeyboard')), findsOneWidget);
    await tester.tap(tab);
    await tester.pumpAndSettle();
    expect(panel, findsOneWidget);
    final open = tester.getSemantics(find.descendant(of: panelTab, matching: find.byType(HitArea)));
    expect(open.rect.width, ScreenPullTab.touchTarget);
    await tester.tap(panelTab);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    handle.dispose();
    await finish(tester);
  });

  testWidgets("the toolbar's menu button: a button's face, 20 px dots, its word where the bar is wide, a 32 target "
      'with a pointer; the tooltip kept; it opens the same panel', (tester) async {
    final handle = tester.ensureSemantics();
    final (shell, engine) = await connectScreen(tester);
    await pumpPane(tester, shell);
    frame(engine);
    await settleFrames(tester);
    final face = find.byKey(const ValueKey('screen-toolbar-menu-face'));
    final box = tester.widget<Container>(face).decoration! as BoxDecoration;
    expect(box.color, isNotNull, reason: 'a filled face');
    expect(box.border, isNotNull, reason: 'outlined');
    final dots = tester.widget<Icon>(find.descendant(of: menuButton, matching: find.byType(Icon)));
    expect(dots.icon, LucideIcons.moreHorizontal);
    expect(dots.size, 20);
    expect(find.descendant(of: menuButton, matching: find.text(en.screenMenuButton)), findsOneWidget);
    expect(find.byTooltip(en.screenMenuTooltipKey('F8')), findsOneWidget);
    final node = tester.getSemantics(find.descendant(of: menuButton, matching: find.byType(HitArea)));
    expect(node.rect.width, greaterThanOrEqualTo(32));
    expect(node.rect.height, greaterThanOrEqualTo(32));
    expect(node.getSemanticsData().label, en.screenMenuTooltipKey('F8'));
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    await tester.tap(menuButton);
    await tester.pumpAndSettle();
    expect(panel, findsOneWidget);
    expect(panelTab, findsOneWidget, reason: 'the panel has its tab whichever way it opened');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.pump();
    expect(focused(), 'remote screen', reason: 'a click on the button left the keyboard with the picture');
    handle.dispose();
    await finish(tester);
  });

  testWidgets('the menu button where the bar is narrow: the dots alone, still 32 wide; a finger: 48 square',
      (tester) async {
    final handle = tester.ensureSemantics();
    final (shell, engine) = await connectScreen(tester);
    await pumpPane(tester, shell, size: const Size(1280, 800), paneWidth: kScreenToolbarLabelledMenuWidth - 60);
    frame(engine);
    await settleFrames(tester);
    expect(find.descendant(of: menuButton, matching: find.text(en.screenMenuButton)), findsNothing);
    var node = tester.getSemantics(find.descendant(of: menuButton, matching: find.byType(HitArea)));
    expect(node.rect.width, greaterThanOrEqualTo(32));
    expect(tester.takeException(), isNull, reason: 'nothing overflows');
    await finish(tester);

    native = FakeScreenNative();
    final (shell2, engine2) = await connectScreen(tester);
    await pumpPane(tester, shell2, touch: true);
    frame(engine2);
    await settleFrames(tester);
    node = tester.getSemantics(find.descendant(of: menuButton, matching: find.byType(HitArea)));
    expect(node.rect.width, greaterThanOrEqualTo(48));
    expect(node.rect.height, greaterThanOrEqualTo(48));
    handle.dispose();
    await finish(tester);
  });
}
