import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/ui/screens/desktop/widgets/monitor_detail_pane.dart';
import 'package:zestssh/ui/screens/desktop/widgets/monitor_table_view.dart';

import '../helpers/desktop_mouse.dart';
import '../helpers/wide_pages_fixture.dart';
import '../visual/shots_util.dart' show loadShotFonts;

/// The Server monitor on a wide window (the owner, December 2026: the
/// table "too widely stretched"): the table as wide as its columns and no
/// wider, its bars no longer than reads, the detail pane in the room that
/// leaves, and a host with no figures saying its whole sentence. A narrow
/// window is as it was: the table scrolls sideways.
///
/// The page is drawn beside a strip as wide as the window's rail and hosts
/// list (316), so it has the room it has in the window.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  setUp(() => L10nGlobal.update(en));

  late AppDatabase db;

  /// The longest a bar reads as a measure (the owner's brief: 100 to 140).
  const barMost = 140.0;

  Future<void> pump(WidgetTester tester, Size size) async {
    await tester.runAsync(loadShotFonts);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fleet = WideFleet();
    db = (await tester.runAsync(fleet.database))!;
    final prefs = await fleet.preferences();
    await tester.pumpWidget(fleet.app(
      fleet.overrides(db, prefs),
      const Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [SizedBox(width: 316), Expanded(child: MonitorTableView())],
      ),
    ));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    await tester.runAsync(db.close);
  }

  Finder row(String id) => find.byKey(ValueKey(id));
  Finder inRow(String id, Finder f) => find.descendant(of: row(id), matching: f);

  /// The hosts' rows, top to bottom.
  List<String> order(WidgetTester tester) {
    final shown = [
      for (final id in WideFleet.wideHosts.keys)
        if (row(id).evaluate().isNotEmpty) id,
    ]..sort((a, b) => tester.getTopLeft(row(a)).dy.compareTo(tester.getTopLeft(row(b)).dy));
    return shown;
  }

  desktopTest('2560 wide: the table is as wide as its columns, its bars capped, the detail pane in the room left',
      (tester) async {
    await pump(tester, const Size(2560, 1400));
    final page = 2560 - 316.0;
    final table = tester.getSize(row('web1')).width;
    expect(table, lessThan(1700), reason: "its columns' width, not the page's ($page)");
    // The detail pane stands in the room that leaves, right after the table.
    expect(find.byType(MonitorDetailPane), findsOneWidget);
    expect(tester.getTopLeft(find.byType(MonitorDetailPane)).dx, closeTo(316 + table, 1));
    // With none picked, the first row's host: problems first, hypervisor-b (CPU critical).
    expect(find.descendant(of: find.byType(MonitorDetailPane), matching: find.text('hypervisor-b')), findsOneWidget);
    expect(order(tester).first, 'hvb');
    // A bar no longer than reads.
    for (final m in const ['cpu', 'ram', 'disk']) {
      final bar = tester.getSize(inRow('web1', find.byKey(ValueKey('monitor-bar-$m'))));
      expect(bar.width, lessThanOrEqualTo(barMost), reason: m);
      expect(bar.width, greaterThanOrEqualTo(90), reason: '$m: long enough to read its tick');
    }
    // A host's name and its last figure within reach of each other.
    final name = tester.getRect(inRow('web1', find.text('web-01.example.com')));
    final seen = tester.getRect(inRow('web1', find.text('2m')));
    expect(seen.left - name.left, lessThan(1400));
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  desktopTest('a host picked shows its details there; no close where the pane stands for good', (tester) async {
    await pump(tester, const Size(2560, 1400));
    expect(find.byTooltip('Close'), findsNothing);
    await tester.tap(inRow('db1', find.text('db-primary')));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.descendant(of: find.byType(MonitorDetailPane), matching: find.text('db-primary')), findsOneWidget);
    await finish(tester);
  });

  desktopTest('1920 wide: no room for the pane beside the table, so none until a host is picked', (tester) async {
    await pump(tester, const Size(1920, 1080));
    expect(find.byType(MonitorDetailPane), findsNothing);
    await tester.tap(inRow('db1', find.text('db-primary')));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(MonitorDetailPane), findsOneWidget, reason: 'as before: picked, it opens');
    await finish(tester);
  });

  desktopTest('sorting and the filters still work beside the pane', (tester) async {
    await pump(tester, const Size(2560, 1400));
    await tester.tap(find.text(en.monitorColHost.toUpperCase()));
    await tester.pump();
    expect(order(tester).take(3), ['api1', 'api2', 'build']);
    await tester.tap(find.byKey(const ValueKey('monitor-filter-warning')));
    await tester.pump();
    expect(order(tester), unorderedEquals(['api1', 'cache', 'db1']));
    await tester.tap(find.byKey(const ValueKey('monitor-filter-all')));
    await tester.pump();
    expect(order(tester), hasLength(20));
    await finish(tester);
  });

  desktopTest('a host with no figures says its whole sentence where there is room', (tester) async {
    await pump(tester, const Size(2560, 1400));
    for (final (id, words) in [
      ('kiosk', en.hostScreenNoTerminal),
      ('office', en.hostScreenNoTerminal),
      ('build', en.monitorTableNotWatched),
    ]) {
      final paragraph = tester.renderObject<RenderParagraph>(inRow(id, find.text(words)));
      expect(paragraph.didExceedMaxLines, isFalse, reason: '$id: "$words" cut short');
    }
    await finish(tester);
  });

  desktopTest('a narrow window: the table scrolls sideways as before', (tester) async {
    await pump(tester, const Size(1000, 700));
    expect(find.byType(MonitorDetailPane), findsNothing);
    // The table's own sideways scroll (the rows are in it), not the filters'.
    final scroll = tester.state<ScrollableState>(find.ancestor(
      of: row('hvb'),
      matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.right),
    ));
    expect(scroll.position.maxScrollExtent, greaterThan(0));
    expect(tester.takeException(), isNull);
    await finish(tester);
  });
}
