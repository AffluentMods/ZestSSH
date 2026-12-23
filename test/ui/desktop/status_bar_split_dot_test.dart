import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/pane_tree.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/pane_tree_provider.dart';
import 'package:zestssh/providers/sync_health_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/ui/screens/desktop/widgets/desktop_status_bar.dart';

import '../sharing_ui_fakes.dart';

/// The status bar's session dots light the session in front: in a split,
/// the pane in focus (it lit the dot at the selected tab's index into the
/// connected sessions, a neighbour's, whatever pane had the focus). And
/// only what a click does something to lights under the pointer: a readout
/// that only says something draws no hover box; the font button shows a
/// click cursor. Hosts are made up.
void main() {
  late ProviderContainer c;

  Future<void> pump(WidgetTester tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(1400, 200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      syncHealthClockProvider.overrideWith((ref) => const Stream<DateTime>.empty()),
      activeSessionsProvider.overrideWith(FakeSessions.new),
    ]);
    addTearDown(c.dispose);
    // (The tabs follow the sessions from when they are first read.)
    final tabs = c.read(workTabsProvider.notifier);
    (c.read(activeSessionsProvider.notifier) as FakeSessions).show({
      's1': connectedSession('s1', 'web-01', host: '192.0.2.11'),
      's2': connectedSession('s2', 'web-02', host: '192.0.2.12'),
    });
    // One tab holding both, side by side.
    final dest = tabs.tabContaining('s1')!.id;
    final other = tabs.tabContaining('s2');
    if (other != null && other.id != dest) tabs.mergeTabs(other.id, dest);
    tabs.setActiveTab(dest);
    c.read(paneTreeProvider.notifier).setTree(PaneSplit(
          first: PaneLeaf(sessionIds: const ['s1']),
          second: PaneLeaf(sessionIds: const ['s2']),
          axis: Axis.horizontal,
        ));
    c.read(desktopSelectedTabProvider.notifier).state = 0;
    c.read(v3ActiveSessionTabProvider.notifier).state = 's1';
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: Locale('en'),
        home: Scaffold(body: Align(alignment: Alignment.bottomCenter, child: DesktopStatusBar())),
      ),
    ));
    await tester.pump();
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  String focusLeaf(int i) {
    final leaves = c.read(paneTreeProvider)!.allLeaves.toList();
    final id = leaves[i].id;
    c.read(focusedPaneProvider.notifier).state = id;
    return id;
  }

  testWidgets('a split of two: the dot of the pane in focus is the one lit', (tester) async {
    await pump(tester);
    // Each dot is named by its host in a tooltip; the lit one is the larger.
    Size dot(String host) =>
        tester.getSize(find.descendant(of: find.byTooltip(host), matching: find.byType(Container)).first);
    focusLeaf(1);
    await tester.pump();
    expect(dot('web-02'), const Size(8, 8), reason: 'web-02 has the focus');
    expect(dot('web-01'), const Size(6, 6), reason: 'web-01 is not lit');
    expect(find.byKey(const ValueKey('status-dot-s2-front')), findsOneWidget);

    focusLeaf(0);
    await tester.pump();
    expect(dot('web-01'), const Size(8, 8), reason: 'the focus moved to web-01');
    expect(dot('web-02'), const Size(6, 6));
    await finish(tester);
  });

  testWidgets('a session open for days says days and hours, not 2143:13:29', (tester) async {
    await pump(tester);
    // (The fake sessions began on 1 October 2026.)
    expect(find.textContaining(RegExp(r'^\d+d \d+h$')), findsOneWidget);
    expect(find.textContaining(RegExp(r'^\d{3,}:\d\d:\d\d$')), findsNothing);
    await finish(tester);
  });

  Color? boxColorAround(WidgetTester tester, Finder child) {
    final box = tester.widget<Container>(find.ancestor(of: child, matching: find.byType(Container)).first);
    return (box.decoration as BoxDecoration?)?.color;
  }

  testWidgets('a readout draws no hover box; the font button does, with a click cursor', (tester) async {
    await pump(tester);
    focusLeaf(1);
    await tester.pump();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);

    for (final readout in [const ValueKey('status-sessions'), const ValueKey('status-user-host')]) {
      await mouse.moveTo(tester.getCenter(find.byKey(readout)));
      await tester.pump();
      expect(boxColorAround(tester, find.byKey(readout)), Colors.transparent, reason: '$readout only says something');
    }

    final font = find.byKey(const ValueKey('status-font-button'));
    expect(tester.widget<MouseRegion>(font).cursor, SystemMouseCursors.click);
    final fontText = find.descendant(of: font, matching: find.byType(Text)).first;
    await mouse.moveTo(tester.getCenter(fontText));
    await tester.pump();
    expect(boxColorAround(tester, fontText), isNot(Colors.transparent), reason: 'a click opens the font menu');
    await finish(tester);
  });
}
