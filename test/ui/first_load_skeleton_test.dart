import 'dart:async';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/daos/connections_dao.dart' show ConnectionWithDetails;
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart' show hostPanelWidthProvider;
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/desktop/widgets/host_slide_out_panel.dart';
import 'package:zestssh/ui/screens/desktop/widgets/monitor_table_view.dart';
import 'package:zestssh/ui/screens/monitoring/server_monitor_screen.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;
import 'package:zestssh/ui/widgets/zest_skeleton.dart';

import '../helpers/monitor_table_fixture.dart';
import '../visual/shots_util.dart' show loadShotFonts;

/// A first load is drawn as the rows it will become (5.5.4, review item 15):
/// the Hosts drawer showed a bare spinner in the middle of its list, which
/// read as an empty list about to say so. The shapes are at the rows' own
/// height, said once to a screen reader, and still where less motion is
/// asked for.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  testWidgets('the Hosts drawer, while its hosts load: rows as shapes at 30, said once, no spinner', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    // Opened on the real clock, and closed on it at the end.
    await tester.runAsync(() => db.customSelect('SELECT 1').get());
    // Hosts that never come: the first load, held.
    final never = StreamController<List<ConnectionWithDetails>>();
    // Closed without waiting: its done event never comes under the test's clock.
    addTearDown(() {
      never.close();
    });
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        databaseProvider.overrideWithValue(db),
        treeDatabaseProvider.overrideWithValue(db),
        healthChecksEnabledProvider.overrideWith((ref) => false),
        hostPanelWidthProvider.overrideWith((ref) => 440),
        connectionsWithDetailsProvider.overrideWith((ref) => never.stream),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: Row(children: [
            HostSlideOutPanel(onConnectTo: (_) {}, onManageHosts: () {}, onClose: () {}),
            const Expanded(child: SizedBox()),
          ]),
        ),
      ),
    ));
    // The drawer's other lists (groups, sessions) come from the database on
    // the real clock, as in the drawer's own tests.
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 120));
    }

    expect(find.byType(CircularProgressIndicator), findsNothing, reason: 'no bare spinner');
    final skeleton = find.byType(ZestSkeletonList);
    expect(skeleton, findsOneWidget);
    expect(tester.widget<ZestSkeletonList>(skeleton).rowHeight, 30, reason: "the drawer's rows are 30 high");
    final n = tester.getSemantics(find.byKey(const ValueKey('zest-skeleton')));
    expect(n.label, en.hostsLoadingList, reason: 'said once, by its own node');
    // Unmounted, the drawer's queries let go on the next turn of the clock,
    // then the database closes on the real one.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 10));
    handle.dispose();
    await tester.runAsync(db.close);
  });

  testWidgets('the shapes breathe, and are still where less motion is asked for', (tester) async {
    Widget body(bool still) => MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: still),
            child: const Scaffold(body: ZestSkeletonList(label: 'Loading')),
          ),
        );
    await tester.pumpWidget(body(false));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpWidget(body(true));
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    // Settles at once: nothing keeps it moving.
    await tester.pumpAndSettle();
    expect(find.byType(ZestSkeletonBox), findsWidgets);
  });

  // The Monitor (5.5.4, review item 15: the third of the three named): its
  // hosts' first load was a spinner in the middle of the page, on a phone
  // and on a computer.

  /// The fleet's Monitor, [screen], drawn as a phone's ([touch]) or a
  /// computer's, its hosts held on their way where [loading].
  Future<void> pumpMonitor(WidgetTester tester, Widget screen, {required bool loading, required Size size}) async {
    await tester.runAsync(loadShotFonts);
    final theme = BuiltInThemes.getById('graphite');
    AppColors.applyTheme(theme.colorScheme);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fleet = MonitorFleet();
    final db = (await tester.runAsync(fleet.database))!;
    final prefs = (await tester.runAsync(fleet.preferences))!;
    addTearDown(() => tester.runAsync(db.close));
    final never = StreamController<List<ConnectionWithDetails>>();
    addTearDown(() {
      never.close();
    });
    await tester.pumpWidget(fleet.app([
      ...fleet.overrides(db, prefs),
      if (loading) connectionsWithDetailsProvider.overrideWith((ref) => never.stream),
    ], screen, theme: theme.toThemeData()));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> unpump(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  void drawn(String name, Future<void> Function(WidgetTester tester) body, {required bool touch}) {
    testWidgets(name, (tester) async {
      debugTouchLayout = touch;
      debugDefaultTargetPlatformOverride = touch ? TargetPlatform.android : TargetPlatform.windows;
      try {
        await body(tester);
      } finally {
        debugTouchLayout = null;
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  drawn("a phone's Monitor, while its hosts load: cards as shapes at a card's height, said once, no spinner",
      touch: true, (tester) async {
    const size = Size(390, 844);
    final handle = tester.ensureSemantics();
    await pumpMonitor(tester, const ServerMonitorScreen(), loading: true, size: size);
    expect(find.byType(CircularProgressIndicator), findsNothing, reason: 'no bare spinner');
    final skeleton = find.byKey(const ValueKey('monitor-cards-skeleton'));
    expect(skeleton, findsOneWidget);
    final list = tester.widget<ZestSkeletonList>(skeleton);
    expect(list.card, isTrue, reason: 'each host a card of its own');
    expect(list.gap, 12, reason: "the cards' own margin");
    final n = tester.getSemantics(find.byKey(const ValueKey('zest-skeleton')));
    expect(n.label, en.hostsLoadingList, reason: 'said once, by its own node');
    expect(tester.takeException(), isNull, reason: 'nothing overflows');
    await unpump(tester);
    handle.dispose();

    // The cards that come stand where their shapes stood: a card with its
    // readings is the shapes' height, to a few pixels.
    await pumpMonitor(tester, const ServerMonitorScreen(), loading: false, size: const Size(390, 2400));
    final card = find.ancestor(of: find.text('db-primary'), matching: find.byType(Card)).first;
    expect(tester.getSize(card).height - 12, closeTo(kMonitorCardSkeletonHeight, 6), reason: 'a card is its margin of 12 over its shapes');
    await unpump(tester);
  });

  drawn("a computer's Monitor, while its hosts load: its rows as shapes in its columns, under its header's place",
      touch: false, (tester) async {
    const size = Size(1400, 800);
    final handle = tester.ensureSemantics();
    await pumpMonitor(tester, const MonitorTableView(), loading: true, size: size);
    expect(find.byType(CircularProgressIndicator), findsNothing, reason: 'no bare spinner');
    final skeleton = find.byKey(const ValueKey('monitor-table-skeleton'));
    expect(skeleton, findsOneWidget);
    expect(tester.widget<ZestSkeletonList>(skeleton).rowHeight, 54, reason: "the table's rows are 54 high");
    final n = tester.getSemantics(find.byKey(const ValueKey('zest-skeleton')));
    expect(n.label, en.hostsLoadingList, reason: 'said once, by its own node');
    expect(tester.takeException(), isNull, reason: 'nothing overflows');
    // The table's header stands over them, its line under it.
    final header = find.byKey(const ValueKey('monitor-col-edge-host'));
    expect(header, findsOneWidget);
    expect(tester.getTopLeft(skeleton).dy - tester.getTopLeft(header).dy, 37);
    await unpump(tester);
    handle.dispose();

    // The first row that comes stands where the first row of shapes stood,
    // under the header.
    await pumpMonitor(tester, const MonitorTableView(), loading: false, size: size);
    final firstRow = [
      for (final id in MonitorFleet.hosts.keys)
        if (find.byKey(ValueKey(id)).evaluate().isNotEmpty) tester.getTopLeft(find.byKey(ValueKey(id))).dy,
    ].reduce((a, b) => a < b ? a : b);
    expect(firstRow - tester.getTopLeft(header).dy, 37);
    await unpump(tester);
  });

  drawn("a computer's Monitor in a narrow window: the rows of shapes are cut at its edge, nothing overflows",
      touch: false, (tester) async {
    await pumpMonitor(tester, const MonitorTableView(), loading: true, size: const Size(700, 600));
    expect(find.byKey(const ValueKey('monitor-table-skeleton')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await unpump(tester);
  });
}
