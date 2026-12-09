import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/pane_tree.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/pane_tree_provider.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/connection_health_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/desktop/widgets/desktop_terminal_area.dart';

import '../../visual/shots_util.dart';
import '../sharing_ui_fakes.dart';

class _Health extends ConnectionHealthNotifier {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<({ProviderContainer container, SharedPreferences prefs, String leafA, String leafB, List<String> typedB})>
      pumpSplit(
    WidgetTester tester, {
    bool split = true,
    bool dim = false,
  }) async {
    await tester.runAsync(loadShotFonts);
    AppColors.applyTheme(BuiltInThemes.getById('default_dark').colorScheme);
    tester.view.physicalSize = const Size(1200, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({'cursor_blink': false, 'dim_inactive_panes': dim});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      activeSessionsProvider.overrideWith(FakeSessions.new),
      connectionHealthProvider.overrideWith((ref) => _Health()),
    ]);
    addTearDown(container.dispose);

    final sessions = container.read(activeSessionsProvider.notifier) as FakeSessions;
    final tabs = container.read(workTabsProvider.notifier);
    final s1 = connectedSession('s1', 'Web 1');
    final s2 = connectedSession('s2', 'Db 1');
    final typedB = <String>[];
    s2.session!.terminal.onOutput = typedB.add;

    sessions.show(split ? {'s1': s1, 's2': s2} : {'s1': s1});
    final tabId = tabs.tabContaining('s1')!.id;
    tabs.setActiveTab(tabId);
    container.read(v3ActiveSessionTabProvider.notifier).state = 's1';

    final leafA = PaneLeaf(id: 'leaf-a', sessionIds: const ['s1']);
    final leafB = PaneLeaf(id: 'leaf-b', sessionIds: const ['s2']);
    if (split) {
      container.read(paneTreeProvider.notifier).setTree(
            PaneSplit(first: leafA, second: leafB, axis: Axis.horizontal),
          );
      container.read(focusedPaneProvider.notifier).state = leafA.id;
    } else {
      container.read(paneTreeProvider.notifier).setTree(leafA);
      container.read(focusedPaneProvider.notifier).state = leafA.id;
    }

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: ThemeData(fontFamily: 'GeistSans', brightness: Brightness.dark),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: DesktopTerminalArea(
            onConnectTo: (_) {},
            onToggleSftp: (_) {},
            onApplyLayout: (_) {},
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    return (container: container, prefs: prefs, leafA: leafA.id, leafB: leafB.id, typedB: typedB);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  testWidgets('off by default; when on, dims only unfocused panes in a 2+ pane split and never a single pane',
      (tester) async {
    final s = await pumpSplit(tester, split: true, dim: false);
    expect(s.container.read(dimInactivePanesProvider), isFalse);
    expect(find.byKey(ValueKey('pane-dim-overlay-${s.leafA}')), findsNothing);
    expect(find.byKey(ValueKey('pane-dim-overlay-${s.leafB}')), findsNothing);

    await s.container.read(settingsUpdaterProvider).setDimInactivePanes(true);
    await tester.pump();
    expect(s.prefs.getBool('dim_inactive_panes'), isTrue);
    expect(find.byKey(ValueKey('pane-dim-overlay-${s.leafA}')), findsNothing, reason: 'focused pane stays clear');
    expect(find.byKey(ValueKey('pane-dim-overlay-${s.leafB}')), findsOneWidget, reason: 'unfocused pane is dimmed');
    await finish(tester);

    // Single pane never dims even with the setting on.
    final single = await pumpSplit(tester, split: false, dim: true);
    expect(find.byKey(ValueKey('pane-dim-overlay-${single.leafA}')), findsNothing);
    await finish(tester);
  });

  testWidgets('first click on a dimmed pane focuses it, clears its dim overlay, and still reaches its terminal',
      (tester) async {
    final s = await pumpSplit(tester, split: true, dim: true);
    expect(s.container.read(focusedPaneProvider), s.leafA);
    expect(find.byKey(ValueKey('pane-dim-overlay-${s.leafA}')), findsNothing);
    expect(find.byKey(ValueKey('pane-dim-overlay-${s.leafB}')), findsOneWidget);

    // Click once directly inside the dimmed right pane's TerminalView.
    final views = find.byType(TerminalView);
    expect(views, findsNWidgets(2));
    await tester.tap(views.last);
    await tester.pump();
    await tester.pump();

    expect(s.container.read(focusedPaneProvider), s.leafB, reason: 'first click focuses the dimmed pane');
    expect(find.byKey(ValueKey('pane-dim-overlay-${s.leafB}')), findsNothing, reason: 'newly focused pane is clear');
    expect(find.byKey(ValueKey('pane-dim-overlay-${s.leafA}')), findsOneWidget, reason: 'previous pane is now dimmed');

    // Typing right after that single click reaches the newly focused pane's terminal.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
    await tester.pump();
    expect(s.typedB, contains('x'), reason: 'IgnorePointer lets the first click reach TerminalView');
    await finish(tester);
  });
}
