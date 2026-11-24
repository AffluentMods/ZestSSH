import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart' show v3ActiveSessionTabProvider;
import 'package:zestssh/providers/settings_providers.dart' show largeScreenLayoutProvider;
import 'package:zestssh/providers/terminal_providers.dart' show activeSessionsProvider;
import 'package:zestssh/providers/work_tabs_provider.dart' show workTabsProvider;
import 'package:zestssh/router/router.dart' show AppHome;
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/theme/ui_density.dart';
import 'package:zestssh/ui/screens/desktop/desktop_shell.dart';
import 'package:zestssh/ui/screens/desktop/widgets/narrow_sidebar.dart';
import 'package:zestssh/ui/screens/editor/editor_workspace.dart';
import 'package:zestssh/ui/screens/editor/text_editor_screen.dart';
import 'package:zestssh/ui/screens/home/home_screen.dart';
import 'package:zestssh/ui/widgets/window_bar.dart' show WindowControls;
import 'package:zestssh/utils/platform_utils.dart';

import '../helpers/code_editor_text.dart';
import '../helpers/fake_editor_source.dart';
import '../helpers/quick_wins_fixture.dart';
import 'sharing_ui_fakes.dart';

/// The large-screen layout (4.0, as
/// designed): a phone or a tablet
/// whose shortest side is 600 or more and which is 840 or more wide has the
/// computer's shell at touch size; phones keep their tabs and a small tablet
/// upright the tablet's. The controls' size follows Settings' density, Auto
/// following the input.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  mockQuickWinsChannels();

  group('the size rule', () {
    test('a large screen: 600 or more on its shortest side, 840 or more wide', () {
      expect(isLargeScreen(const Size(1024, 1366)), isTrue, reason: 'an iPad Pro 12.9 upright');
      expect(isLargeScreen(const Size(1366, 1024)), isTrue, reason: 'and sideways');
      expect(isLargeScreen(const Size(1280, 800)), isTrue, reason: 'a 10 inch Android tablet sideways');
      expect(isLargeScreen(const Size(800, 1280)), isFalse, reason: 'upright it is 800 wide');
      expect(isLargeScreen(const Size(834, 1194)), isFalse, reason: 'an iPad Pro 11 upright: 834 wide');
      expect(isLargeScreen(const Size(932, 430)), isFalse, reason: 'a phone sideways: 430 on its short side');
      expect(isLargeScreen(const Size(430, 932)), isFalse);
      expect(isLargeScreen(const Size(840, 600)), isTrue, reason: 'both edges are in');
      expect(isLargeScreen(const Size(839, 600)), isFalse);
      expect(isLargeScreen(const Size(900, 599)), isFalse);
    });

    test('a computer is always the shell; a phone or a tablet only on a large screen', () {
      debugTouchLayout = false;
      addTearDown(() => debugTouchLayout = null);
      expect(desktopShellInUse, isTrue);
      debugTouchLayout = true;
      expect(desktopShellInUse, isFalse, reason: 'no shell stands on the touch screen yet');
      touchDesktopShells++;
      addTearDown(() => touchDesktopShells = 0);
      expect(desktopShellInUse, isTrue);
    });
  });

  group('Home by the screen', () {
    for (final (name, size, shell) in [
      ('an iPad Pro 12.9 upright', const Size(1024, 1366), true),
      ('a tablet sideways', const Size(1280, 800), true),
      ('a 10 inch tablet upright (800 wide)', const Size(800, 1280), false),
      ('a phone', quickWinsPhone, false),
    ]) {
      testWidgets('$name: ${shell ? "the computer's shell" : "the tabs"}', (tester) async {
        debugTouchLayout = true;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          await pumpQuickWins(tester, const AppHome(), size);
          expect(find.byType(DesktopShell), shell ? findsOneWidget : findsNothing);
          expect(find.byType(HomeScreen), shell ? findsNothing : findsOneWidget);
          if (shell) {
            // An app bar, no window's controls; it counts itself up.
            expect(find.byType(WindowControls), findsNothing);
            expect(find.byKey(const ValueKey('app-bar-title')), findsOneWidget);
            expect(touchDesktopShells, 1);
            expect(desktopShellInUse, isTrue);
            // Upright, the slim rail with names; sideways the full sidebar.
            final rail = tester.getSize(find.byType(NarrowSidebar));
            expect(
              rail.width,
              size.height > size.width ? NarrowSidebar.labelledRailWidth : NarrowSidebar.touchExpandedWidth,
            );
          }
          await unpumpQuickWins(tester);
          expect(touchDesktopShells, 0, reason: 'the shell counts itself down as it goes');
        } finally {
          debugTouchLayout = null;
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }

    testWidgets('turned, a tablet goes from the shell to its tabs and back', (tester) async {
      debugTouchLayout = true;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        await pumpQuickWins(tester, const AppHome(), const Size(1280, 800));
        expect(find.byType(DesktopShell), findsOneWidget);
        tester.view.physicalSize = const Size(800, 1280);
        await settleQuickWins(tester);
        expect(find.byType(DesktopShell), findsNothing);
        expect(find.byType(HomeScreen), findsOneWidget);
        expect(touchDesktopShells, 0);
        tester.view.physicalSize = const Size(1280, 800);
        await settleQuickWins(tester);
        expect(find.byType(DesktopShell), findsOneWidget);
        expect(touchDesktopShells, 1);
        await unpumpQuickWins(tester);
      } finally {
        debugTouchLayout = null;
        debugDefaultTargetPlatformOverride = null;
      }
    });

    // 4.2: the session the person is in goes with them. Upright, the tabs
    // showed Hosts with the session out of sight under Sessions; turned
    // back, the phone's terminal stayed over the computer layout.
    testWidgets('turned, the session in front is in front in the other Home too, both ways', (tester) async {
      debugTouchLayout = true;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final s = await pumpQuickWins(tester, const AppHome(), const Size(1280, 800),
            extra: [activeSessionsProvider.overrideWith(FakeSessions.new)]);
        final c = s.container;
        (c.read(activeSessionsProvider.notifier) as FakeSessions).show({'s1': connectedSession('s1', 'Web 1')});
        final tabs = c.read(workTabsProvider.notifier);
        tabs.setActiveTab(tabs.tabContaining('s1')!.id);
        c.read(v3ActiveSessionTabProvider.notifier).state = 's1';
        await settleQuickWins(tester);
        expect(find.byType(DesktopShell), findsOneWidget);

        // Upright: the tabs, with the phone's terminal for that session over
        // them (the fixture's router shows a page's address).
        tester.view.physicalSize = const Size(800, 1280);
        await settleQuickWins(tester);
        expect(find.byType(DesktopShell, skipOffstage: false), findsNothing);
        expect(find.text('/terminal/s1'), findsOneWidget, reason: 'the session went with the person');

        // And back on its side: that page goes, the shell has the session in
        // front.
        c.read(v3ActiveSessionTabProvider.notifier).state = null;
        tester.view.physicalSize = const Size(1280, 800);
        await settleQuickWins(tester);
        expect(find.text('/terminal/s1'), findsNothing, reason: 'the phone page does not stay over the shell');
        expect(find.byType(DesktopShell), findsOneWidget);
        expect(c.read(v3ActiveSessionTabProvider), 's1');

        // With the Hosts page in front, nothing is opened.
        c.read(v3ActiveSessionTabProvider.notifier).state = null;
        await settleQuickWins(tester);
        tester.view.physicalSize = const Size(800, 1280);
        await settleQuickWins(tester);
        expect(find.byType(HomeScreen), findsOneWidget);
        expect(find.text('/terminal/s1'), findsNothing);
        await unpumpQuickWins(tester);
      } finally {
        debugTouchLayout = null;
        debugDefaultTargetPlatformOverride = null;
      }
    });

    // The file editor in front in the computer layout, turned upright: its
    // files stayed in the app's tabs out of sight, with nothing on the tabs
    // layout to bring them back.
    testWidgets('turned with the file editor in front, the tabs show the editor with its unsaved text', (tester) async {
      debugTouchLayout = true;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final s = await pumpQuickWins(tester, const AppHome(), const Size(1280, 800));
        expect(find.byType(DesktopShell), findsOneWidget);
        final file = FakeEditorSource('/srv/app.json', text: '{}\n');
        await openInEditor(tester.element(find.byType(DesktopShell)), file);
        await settleQuickWins(tester);
        final ws = s.container.read(editorWorkspaceProvider);
        expect(ws.front, isTrue);
        expect(find.byKey(const ValueKey('editor-in-shell')), findsOneWidget);
        editorCode(tester).text = '{"changed": true}\n';
        await tester.pump(const Duration(milliseconds: 150));

        tester.view.physicalSize = const Size(800, 1280);
        await settleQuickWins(tester);
        expect(find.byType(HomeScreen, skipOffstage: false), findsOneWidget);
        expect(find.byType(TextEditorScreen), findsOneWidget, reason: 'the editor in front, as it was');
        expect(editorCode(tester).text, '{"changed": true}\n');
        expect(ws.front, isFalse, reason: 'a page now, not the shell\'s');
        expect(ws.unsaved, hasLength(1));
        expect(file.writes, isEmpty);
        await unpumpQuickWins(tester);
      } finally {
        debugTouchLayout = null;
        debugDefaultTargetPlatformOverride = null;
      }
    });

    // 4.2: Back with nothing left to go back to closed the app on Android,
    // and every open session with it, with no question.
    testWidgets('Back on the first page, on Android: with a session open the app goes to the background; with none '
        'it is left as before', (tester) async {
      debugTouchLayout = true;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final messenger = tester.binding.defaultBinaryMessenger;
      const android = MethodChannel('com.affluentlabs.zestssh/foreground');
      final asked = <String>[];
      final left = <String>[];
      messenger.setMockMethodCallHandler(android, (call) async {
        asked.add(call.method);
        return call.method == 'moveToBack' ? true : null;
      });
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemNavigator.pop') left.add(call.method);
        return null;
      });
      try {
        final s = await pumpQuickWins(tester, const AppHome(), quickWinsPhone,
            extra: [activeSessionsProvider.overrideWith(FakeSessions.new)]);
        final sessions = s.container.read(activeSessionsProvider.notifier) as FakeSessions;

        await tester.binding.handlePopRoute();
        await settleQuickWins(tester);
        expect(left, ['SystemNavigator.pop'], reason: 'no session open: Back leaves the app');
        expect(asked.where((m) => m == 'moveToBack'), isEmpty);

        left.clear();
        sessions.show({'s1': connectedSession('s1', 'Web 1')});
        await settleQuickWins(tester);
        await tester.binding.handlePopRoute();
        await settleQuickWins(tester);
        expect(asked.where((m) => m == 'moveToBack').length, 1, reason: 'to the background, its session running on');
        expect(left, isEmpty, reason: 'the app is not closed');
        await unpumpQuickWins(tester);
      } finally {
        messenger.setMockMethodCallHandler(android, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        debugTouchLayout = null;
        debugDefaultTargetPlatformOverride = null;
      }
    });

    // 4.2: the terminal that comes to the front after a turn asked for the
    // on-screen keyboard, which was up after every turn though it was not
    // before.
    testWidgets('turned with the on-screen keyboard down, it is put away again after the session is carried across',
        (tester) async {
      debugTouchLayout = true;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final s = await pumpQuickWins(tester, const AppHome(), const Size(1280, 800),
            extra: [activeSessionsProvider.overrideWith(FakeSessions.new)]);
        final c = s.container;
        (c.read(activeSessionsProvider.notifier) as FakeSessions).show({'s1': connectedSession('s1', 'Web 1')});
        final tabs = c.read(workTabsProvider.notifier);
        tabs.setActiveTab(tabs.tabContaining('s1')!.id);
        c.read(v3ActiveSessionTabProvider.notifier).state = 's1';
        await settleQuickWins(tester);
        tester.testTextInput.log.clear();
        tester.view.physicalSize = const Size(800, 1280);
        await settleQuickWins(tester);
        expect(find.text('/terminal/s1'), findsOneWidget);
        expect(tester.testTextInput.log.any((call) => call.method == 'TextInput.hide'), isTrue,
            reason: 'it was down before the turn');
        await unpumpQuickWins(tester);
      } finally {
        debugTouchLayout = null;
        debugDefaultTargetPlatformOverride = null;
      }
    });

    // 4.1.1: a tablet with a keyboard is kept on its side, so turning it was
    // no way to get the tabs (a report of 4.0.0). Settings chooses.
    test('the choice: kept as a word, anything else is the computer layout; a tablet either way up is offered it', () {
      expect(LargeScreenLayout.of('tabs'), LargeScreenLayout.tabs);
      expect(LargeScreenLayout.of('computer'), LargeScreenLayout.computer);
      expect(LargeScreenLayout.of(null), LargeScreenLayout.computer);
      expect(LargeScreenLayout.of('??'), LargeScreenLayout.computer);
      expect(canBeLargeScreen(const Size(800, 1280)), isTrue, reason: 'upright: a large screen once turned');
      expect(canBeLargeScreen(const Size(1280, 800)), isTrue);
      expect(canBeLargeScreen(const Size(412, 915)), isFalse, reason: 'a phone');
      expect(canBeLargeScreen(const Size(915, 412)), isFalse, reason: 'a phone on its side');
      addTearDown(() => largeScreenLayout = LargeScreenLayout.computer);
      largeScreenLayout = LargeScreenLayout.tabs;
      expect(hasLargeScreenShell(const Size(1280, 800)), isFalse);
      largeScreenLayout = LargeScreenLayout.computer;
      expect(hasLargeScreenShell(const Size(1280, 800)), isTrue);
      expect(hasLargeScreenShell(const Size(800, 1280)), isFalse);
    });

    testWidgets('Tabs chosen: a tablet on its side has the tabs, and the computer layout again once chosen back',
        (tester) async {
      debugTouchLayout = true;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        await pumpQuickWins(tester, const AppHome(), const Size(1280, 800));
        expect(find.byType(DesktopShell), findsOneWidget);
        final container = ProviderScope.containerOf(tester.element(find.byType(AppHome)));
        container.read(largeScreenLayoutProvider.notifier).set(LargeScreenLayout.tabs);
        await settleQuickWins(tester);
        expect(find.byType(DesktopShell), findsNothing);
        expect(find.byType(HomeScreen), findsOneWidget);
        expect(touchDesktopShells, 0);
        expect(container.read(sharedPreferencesProvider).getString(kLargeScreenLayoutKey), 'tabs');
        container.read(largeScreenLayoutProvider.notifier).set(LargeScreenLayout.computer);
        await settleQuickWins(tester);
        expect(find.byType(DesktopShell), findsOneWidget);
        await unpumpQuickWins(tester);
      } finally {
        largeScreenLayout = LargeScreenLayout.computer;
        debugTouchLayout = null;
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('the density', () {
    Future<ProviderContainer> container(Map<String, Object> prefs) async {
      SharedPreferences.setMockInitialValues(prefs);
      final shared = await SharedPreferences.getInstance();
      final c = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(shared)]);
      addTearDown(c.dispose);
      return c;
    }

    test('Auto: the device until an input is used, then the input', () async {
      debugTouchLayout = true;
      addTearDown(() => debugTouchLayout = null);
      final c = await container({});
      expect(c.read(uiDensityProvider), UiDensity.auto);
      expect(c.read(touchSizedProvider), isTrue, reason: 'a tablet is touch sized at first');
      expect(c.read(mouseExtrasProvider), isFalse);
      c.read(lastPointerKindProvider.notifier).state = PointerDeviceKind.mouse;
      expect(c.read(touchSizedProvider), isFalse, reason: 'a mouse makes it compact');
      expect(c.read(mouseExtrasProvider), isTrue);
      c.read(lastPointerKindProvider.notifier).state = PointerDeviceKind.trackpad;
      expect(c.read(touchSizedProvider), isFalse);
      c.read(lastPointerKindProvider.notifier).state = PointerDeviceKind.stylus;
      expect(c.read(touchSizedProvider), isTrue, reason: 'a pen is a finger');
      debugTouchLayout = false;
      final computer = await container({});
      expect(computer.read(touchSizedProvider), isFalse, reason: "a computer's is compact at first");
      computer.read(lastPointerKindProvider.notifier).state = PointerDeviceKind.touch;
      expect(computer.read(touchSizedProvider), isTrue, reason: "a 2-in-1's screen touched");
    });

    test('Comfortable and Compact hold whatever the input; the setting is kept', () async {
      final c = await container({kUiDensityKey: 'compact'});
      expect(c.read(uiDensityProvider), UiDensity.compact);
      c.read(lastPointerKindProvider.notifier).state = PointerDeviceKind.touch;
      expect(c.read(touchSizedProvider), isFalse);
      c.read(uiDensityProvider.notifier).state = UiDensity.comfortable;
      c.read(lastPointerKindProvider.notifier).state = PointerDeviceKind.mouse;
      expect(c.read(touchSizedProvider), isTrue);
      expect(UiDensity.parse('nonsense'), UiDensity.auto);
    });

    test("the theme's controls: a finger's 44 and 48 targets, or a computer's 34", () {
      final theme = BuiltInThemes.getById('default_dark');
      final touch = theme.toThemeData(compact: false);
      expect(touch.extension<ZestDensity>()!.touch, isTrue);
      expect(touch.materialTapTargetSize, MaterialTapTargetSize.padded);
      expect(touch.filledButtonTheme.style!.minimumSize!.resolve({}), const Size(0, 44));
      final small = theme.toThemeData(compact: true);
      expect(small.extension<ZestDensity>()!.touch, isFalse);
      expect(small.materialTapTargetSize, MaterialTapTargetSize.shrinkWrap);
      expect(small.filledButtonTheme.style!.minimumSize!.resolve({}), const Size(0, 34));
    });

    testWidgets('the app hears the kind of pointer pressed', (tester) async {
      PointerInputTracker.enabled = true;
      addTearDown(() => PointerInputTracker.enabled = false);
      final c = ProviderContainer();
      addTearDown(c.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: const Directionality(
            textDirection: TextDirection.ltr,
            child: PointerInputTracker(child: SizedBox.expand()),
          ),
        ),
      );
      expect(c.read(lastPointerKindProvider), isNull);
      await tester.tap(find.byType(SizedBox), kind: PointerDeviceKind.mouse);
      expect(c.read(lastPointerKindProvider), PointerDeviceKind.mouse);
      await tester.tap(find.byType(SizedBox));
      expect(c.read(lastPointerKindProvider), PointerDeviceKind.touch);
    });
  });
}
