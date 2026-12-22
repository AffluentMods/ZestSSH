// A remote screen's tab on a tablet's large screen (the computer's shell at
// touch size): the toolbar's On-screen keyboard button brings up the same
// soft keyboard and row of extra keys a phone's screen has, and what is typed
// on them reaches the remote as the phone's does. A computer has no such
// button; neither does a tablet once a hardware keyboard was typed on (until
// the picture is tapped after a quiet spell, as a terminal's row comes back).
// Names and addresses are made up.
import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zest_native/screen.dart';
import 'package:zest_native/screen_testing.dart';
import 'package:zestssh/features/screens/desktop/screen_pane.dart';
import 'package:zestssh/features/screens/desktop/screen_toolbar.dart';
import 'package:zestssh/features/screens/session/screen_shell_service.dart';
import 'package:zestssh/features/screens/session/screen_target.dart';
import 'package:zestssh/features/screens/view/keysyms.dart';
import 'package:zestssh/features/screens/view/screen_view.dart';
import 'package:zestssh/features/screens/view/screen_viewport.dart' show ScreenFit;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/ui/screens/terminal/hardware_keyboard_use.dart';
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

const _ctrl = ScreenKey.controlLeft;

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  late FakeScreenNative native;
  late SharedPreferences prefs;

  final button = find.byKey(const ValueKey('screen-toolbar-softKeyboard'));
  final keyBar = find.byKey(const ValueKey('screen-key-bar'));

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
    debugTouchLayout = null;
    hardwareKeyboardClock = DateTime.now;
  });

  Future<(ScreenShellService, FakeScreenSession)> connectScreen(WidgetTester tester) async {
    final toServer = StreamController<List<int>>();
    final fromServer = StreamController<Uint8List>();
    addTearDown(() {
      // (toServer is closed by the session, which has it until it ends.)
      unawaited(fromServer.close());
    });
    final shell = ScreenShellService(
      target: const DirectTlsTarget('192.0.2.40', 5900),
      trust: _Trust(),
      native: native,
      connectionId: 'c-tab',
      openDirect: (_, _) async => ScreenChannel(fromServer.stream, toServer.sink),
    );
    final connecting = shell.connect();
    for (var i = 0; i < 5; i++) {
      await tester.pump();
      if (native.sessions.isNotEmpty) break;
    }
    final engine = native.sessions.single;
    engine.connect(name: 'demo-desktop', width: 800, height: 500);
    await tester.pump();
    await connecting;
    return (shell, engine);
  }

  /// The screen's tab at a large tablet's size (or a computer's: [touch] false).
  Future<void> pumpPane(WidgetTester tester, ScreenShellService shell, {required bool touch}) async {
    debugTouchLayout = touch;
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = SessionState(
      status: SessionStatus.connected,
      connectionId: 'c-tab',
      connectionLabel: 'Demo desktop',
      session: TerminalSession(
        id: 's1',
        connectionId: 'c-tab',
        terminal: Terminal(),
        shell: shell,
        startedAt: DateTime(2026, 11, 24),
      ),
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: ScreenPane(sessionId: 's1', sessionState: state, front: true)),
      ),
    ));
    await tester.pump();
    await tester.pump();
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  List<(int, int, bool)> takeKeys(FakeScreenSession engine) {
    final out = List.of(engine.keys);
    engine.keys.clear();
    return out;
  }

  testWidgets(
      "a tablet's large screen: the toolbar's On-screen keyboard brings up the soft keyboard and its row of keys; "
      'what is typed reaches the remote as on a phone; tapped again, both go', (tester) async {
    final (shell, engine) = await connectScreen(tester);
    await pumpPane(tester, shell, touch: true);

    expect(button, findsOneWidget);
    expect(tester.widget<Tooltip>(find.descendant(of: button, matching: find.byType(Tooltip)).first).message,
        en.screenOnScreenKeyboard);
    expect(keyBar, findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);

    await tester.tap(button);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue, reason: 'the soft keyboard is asked for');
    expect(keyBar, findsOneWidget);
    final config = tester.testTextInput.setClientArgs!['inputType'] as Map;
    expect(config['name'], 'TextInputType.visiblePassword', reason: "the phone's: nothing corrected or learned");
    takeKeys(engine);

    // Text from the soft keyboard: keys on the remote, as on a phone.
    tester.testTextInput.updateEditingValue(
        const TextEditingValue(text: '  a', selection: TextSelection.collapsed(offset: 3)));
    await tester.pump();
    expect(takeKeys(engine), [(0x61, 0, true), (0x61, 0, false)]);
    // A deletion: BackSpace.
    tester.testTextInput.updateEditingValue(
        const TextEditingValue(text: ' ', selection: TextSelection.collapsed(offset: 1)));
    await tester.pump();
    const bs = ScreenKey.backspace, enter = ScreenKey.enter;
    expect(takeKeys(engine), [(bs.keysym, bs.scancode, true), (bs.keysym, bs.scancode, false)]);
    // Return.
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pump();
    expect(takeKeys(engine), [(enter.keysym, enter.scancode, true), (enter.keysym, enter.scancode, false)]);

    // The row's keys: Esc alone, Ctrl held for the next key.
    await tester.tap(find.byKey(const ValueKey('screen-key-esc')));
    await tester.pump();
    expect(takeKeys(engine), [(0xff1b, 0x01, true), (0xff1b, 0x01, false)]);
    await tester.tap(find.byKey(const ValueKey('screen-key-ctrl')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('screen-key-tab')));
    await tester.pump();
    expect(takeKeys(engine), [
      (_ctrl.keysym, _ctrl.scancode, true),
      (0xff09, 0x0f, true),
      (0xff09, 0x0f, false),
      (_ctrl.keysym, _ctrl.scancode, false),
    ]);
    // Ctrl held on the row goes with the soft keyboard's next letter too.
    await tester.tap(find.byKey(const ValueKey('screen-key-ctrl')));
    await tester.pump();
    tester.testTextInput.updateEditingValue(
        const TextEditingValue(text: '  c', selection: TextSelection.collapsed(offset: 3)));
    await tester.pump();
    expect(takeKeys(engine), [
      (_ctrl.keysym, _ctrl.scancode, true),
      (0x63, 0, true),
      (0x63, 0, false),
      (_ctrl.keysym, _ctrl.scancode, false),
    ]);

    // Tapped again: the keyboard and the row go.
    await tester.tap(button);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(keyBar, findsNothing);
    await finish(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets("an iPad's large screen: the same button and keys", (tester) async {
    final (shell, engine) = await connectScreen(tester);
    await pumpPane(tester, shell, touch: true);
    expect(button, findsOneWidget);
    await tester.tap(button);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    expect(keyBar, findsOneWidget);
    takeKeys(engine);
    tester.testTextInput.updateEditingValue(
        const TextEditingValue(text: '  hi', selection: TextSelection.collapsed(offset: 4)));
    await tester.pump();
    expect(takeKeys(engine), [(0x68, 0, true), (0x68, 0, false), (0x69, 0, true), (0x69, 0, false)]);
    await tester.tap(find.byKey(const ValueKey('screen-key-esc')));
    await tester.pump();
    expect(takeKeys(engine), [(0xff1b, 0x01, true), (0xff1b, 0x01, false)]);
    await finish(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('the keyboard put away by itself (Back, its own key): the row goes with it', (tester) async {
    final (shell, _) = await connectScreen(tester);
    await pumpPane(tester, shell, touch: true);
    await tester.tap(button);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    await tester.pump();
    expect(keyBar, findsOneWidget);
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    await tester.pump();
    expect(keyBar, findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);
    await finish(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('view only: the button does nothing; turned on while the keys are up, they go', (tester) async {
    final (shell, _) = await connectScreen(tester);
    await pumpPane(tester, shell, touch: true);
    await tester.tap(button);
    await tester.pump();
    expect(keyBar, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('screen-toolbar-viewOnly')));
    await tester.pump();
    expect(keyBar, findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(button);
    await tester.pump();
    expect(keyBar, findsNothing);
    await finish(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a hardware keyboard typed on: no button; a tap on the picture after a quiet spell brings it back',
      (tester) async {
    var now = DateTime(2026, 11, 24, 9);
    hardwareKeyboardClock = () => now;
    final (shell, engine) = await connectScreen(tester);
    await pumpPane(tester, shell, touch: true);
    expect(button, findsOneWidget);
    final container = ProviderScope.containerOf(tester.element(find.byType(ScreenPane)));
    // A key only a hardware keyboard sends, into the picture: it reaches the
    // remote, and the app knows a keyboard is there.
    takeKeys(engine);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect([for (final k in takeKeys(engine)) (k.$1, k.$3)], [(0xff1b, true), (0xff1b, false)]);
    expect(container.read(hardwareKeyboardUseProvider).used, isTrue);
    expect(button, findsNothing);

    // A tap soon after: still none.
    final picture = find.byType(ScreenView);
    await tester.tapAt(tester.getCenter(picture));
    await tester.pump(const Duration(milliseconds: 600));
    expect(button, findsNothing);
    // After the quiet spell: back.
    now = now.add(HardwareKeyboardUse.quietForRow);
    await tester.tapAt(tester.getCenter(picture));
    await tester.pump(const Duration(milliseconds: 600));
    expect(button, findsOneWidget);
    await finish(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets("a narrow pane at a finger's size (a tablet's split): the toolbar fits, its left buttons slide sideways",
      (tester) async {
    debugTouchLayout = true;
    tester.view.physicalSize = const Size(480, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var toggled = 0;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ScreenToolbar(
          fit: ScreenFit.fit,
          viewOnly: false,
          fullScreen: false,
          security: 'TLS',
          onAction: (_) {},
          onMenu: (_) {},
          onToggleClipboard: () {},
          onToggleSoftKeyboard: () => toggled++,
        ),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull, reason: 'no overflow');
    // Every button a finger's 48 square, said and pressed by a screen
    // reader, the sliding part's included (those of it in view now).
    final handle = tester.ensureSemantics();
    for (final key in ['softKeyboard', 'viewOnly', 'sendCtrlAltDel', 'menu', 'disconnect']) {
      final node = tester.getSemantics(
          find.descendant(of: find.byKey(ValueKey('screen-toolbar-$key')), matching: find.byType(HitArea)));
      final data = node.getSemanticsData();
      expect(data.hasAction(SemanticsAction.tap), isTrue, reason: key);
      expect(data.label, isNotEmpty, reason: key);
      expect(node.rect.width, greaterThanOrEqualTo(48), reason: key);
      expect(node.rect.height, greaterThanOrEqualTo(48), reason: key);
    }
    handle.dispose();
    // Menu and Disconnect stay at the right end.
    expect(tester.getTopRight(find.byKey(const ValueKey('screen-toolbar-disconnect'))).dx, lessThanOrEqualTo(480));
    await tester.tap(button);
    expect(toggled, 1);
    await tester.dragUntilVisible(find.byKey(const ValueKey('screen-toolbar-fullScreen')),
        find.byKey(const ValueKey('screen-toolbar-scroll')), const Offset(-60, 0));
    expect(find.byKey(const ValueKey('screen-toolbar-fullScreen')).hitTestable(), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a computer: no On-screen keyboard button', (tester) async {
    final (shell, _) = await connectScreen(tester);
    await pumpPane(tester, shell, touch: false);
    expect(find.byKey(const ValueKey('screen-toolbar')), findsOneWidget);
    expect(button, findsNothing);
    expect(find.byTooltip(en.screenOnScreenKeyboard), findsNothing);
    await finish(tester);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows, TargetPlatform.macOS, TargetPlatform.linux}));
}
