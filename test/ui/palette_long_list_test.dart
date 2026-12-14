// The command palette with a long list: its rows are built as they come into
// view (a few dozen, not one per host), its headings and order are those of
// the list, the keys that jump (End, Page Down, Home, Page Up) scroll the row
// they land on into view even when it was not built, so that Enter runs the
// row that is seen, and the scroll jumps where animations are off.
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/models/command_palette_item.dart';
import 'package:zestssh/ui/widgets/command_palette.dart';

import '../helpers/desktop_mouse.dart';
import '../helpers/monitor_table_fixture.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  /// Every row the list has built now.
  Finder tiles() => find.byWidgetPredicate((w) => w.runtimeType.toString() == '_PaletteResultTile');

  Finder rowOf(String id) => find.byKey(ValueKey('palette-row-$id'));

  Future<void> frames(WidgetTester tester, [int n = 6]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<AppDatabase> database({int hosts = 0}) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final at = DateTime(2026, 1, 1);
    await db.batch((b) {
      b.insertAll(db.connections, [
        for (var i = 0; i < hosts; i++)
          ConnectionsCompanion.insert(
            id: 'host-${i.toString().padLeft(4, '0')}',
            label: 'host-${i.toString().padLeft(4, '0')}',
            host: '192.168.${10 + i ~/ 250}.${1 + i % 250}',
            port: const Value(22),
            createdAt: at,
            updatedAt: at,
          ),
      ]);
    });
    return db;
  }

  /// The palette open over an empty page, in a window [height] high, with
  /// [actions] and [hosts] hosts; [ran] is told which action's row was run.
  Future<void> open(
    WidgetTester tester, {
    required List<CommandPaletteItem> actions,
    int hosts = 0,
    double height = 600,
    List<String>? ran,
  }) async {
    L10nGlobal.update(en);
    tester.view.physicalSize = Size(1200, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fleet = MonitorFleet();
    final db = (await tester.runAsync(() => database(hosts: hosts)))!;
    addTearDown(() => tester.runAsync(db.close));
    final prefs = await fleet.preferences();
    late BuildContext at;
    late WidgetRef refAt;
    await tester.pumpWidget(fleet.app(
      fleet.overrides(db, prefs),
      Consumer(builder: (context, ref, _) {
        at = context;
        refAt = ref;
        return const SizedBox.expand();
      }),
    ));
    await frames(tester);
    showCommandPalette(at, refAt, actions: actions, onConnect: (h) => ran?.add('connect:${h.connection.id}')).ignore();
    await frames(tester, 10);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  List<CommandPaletteItem> actionsOf(int n, List<String> ran) => [
        for (var i = 0; i < n; i++)
          CommandPaletteItem(
            id: 'act-${i.toString().padLeft(3, '0')}',
            category: CommandCategory.action,
            title: 'Action ${i.toString().padLeft(3, '0')}',
            subtitle: 'Does thing ${i.toString().padLeft(3, '0')}',
            icon: Icons.bolt,
            onSelect: () => ran.add('act-${i.toString().padLeft(3, '0')}'),
          ),
      ];

  /// Only the hosts listed (with `@` typed), all of them: the built-in Run script row, which is
  /// always the list's last, is not among them.
  Future<void> onlyHosts(WidgetTester tester) async {
    await tester.enterText(find.byKey(const ValueKey('palette-query')), '@');
    await frames(tester);
  }

  ScrollPosition position(WidgetTester tester) => tester.state<ScrollableState>(find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable))).position;

  /// The row is drawn and inside the list's window.
  void expectInView(WidgetTester tester, Finder row) {
    expect(row, findsOneWidget, reason: 'the row is built');
    final list = tester.getRect(find.byType(ListView));
    final r = tester.getRect(row);
    expect(r.top, greaterThanOrEqualTo(list.top - 1), reason: 'not above the list');
    expect(r.bottom, lessThanOrEqualTo(list.bottom + 1), reason: 'not below the list');
  }

  desktopTest('100 hosts in a short window: End brings the last one into view and Enter connects to it', (tester) async {
    final ran = <String>[];
    await open(tester, actions: const [], hosts: 100, height: 520, ran: ran);
    await onlyHosts(tester);
    expect(rowOf('host_host-0099'), findsNothing, reason: 'the last row is not built before it is gone to');
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await frames(tester);
    expectInView(tester, rowOf('host_host-0099'));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await frames(tester);
    expect(ran, ['connect:host-0099']);
    await close(tester);
  });

  desktopTest('Home, Page Down and Page Up bring the row they land on into view', (tester) async {
    await open(tester, actions: const [], hosts: 100, height: 520);
    await onlyHosts(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await frames(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await frames(tester);
    expectInView(tester, rowOf('host_host-0000'));
    for (var i = 0; i < 6; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await frames(tester);
    }
    expectInView(tester, rowOf('host_host-0048'));
    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await frames(tester);
    expectInView(tester, rowOf('host_host-0040'));
    // Down past the last row wraps round to the first, Up from it to the last, each in view.
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await frames(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await frames(tester);
    expectInView(tester, rowOf('host_host-0000'));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await frames(tester);
    expectInView(tester, rowOf('host_host-0099'));
    await close(tester);
  });

  desktopTest('its headings and its order are the list\'s: hosts, then actions in the order given', (tester) async {
    final ran = <String>[];
    await open(tester, actions: actionsOf(100, ran), hosts: 3, height: 900);
    final heads = [en.zestPaletteConnections, en.zestPaletteActions].map((h) => find.text(h.toUpperCase()));
    for (final h in heads) {
      expect(h, findsOneWidget);
    }
    final ys = [
      tester.getTopLeft(heads.first).dy,
      tester.getTopLeft(rowOf('host_host-0000')).dy,
      tester.getTopLeft(rowOf('host_host-0001')).dy,
      tester.getTopLeft(rowOf('host_host-0002')).dy,
      tester.getTopLeft(heads.last).dy,
      tester.getTopLeft(rowOf('act-000')).dy,
      tester.getTopLeft(rowOf('act-001')).dy,
    ];
    expect(ys, [...ys]..sort(), reason: 'heading, hosts, heading, actions, top to bottom');
    // End lands on the last row (the built-in Run script, which follows the actions), in view.
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await frames(tester);
    expectInView(tester, rowOf('action_run_script'));
    expect(ran, isEmpty);
    await close(tester);
  });

  desktopTest('reduced motion: the list is at the row on the first frames; otherwise it eases there', (tester) async {
    await open(tester, actions: const [], hosts: 100, height: 520);
    await onlyHosts(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pump(const Duration(milliseconds: 20));
    expect(rowOf('host_host-0099'), findsNothing, reason: 'still on its way 20 ms in');
    await frames(tester);
    expectInView(tester, rowOf('host_host-0099'));
    await close(tester);

    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await open(tester, actions: const [], hosts: 100, height: 520);
    await onlyHosts(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    expectInView(tester, rowOf('host_host-0099'));
    await close(tester);
  });

  desktopTest('2000 hosts: only the rows in view are built, and moving the selection is quick (numbers printed)',
      (tester) async {
    final ran = <String>[];
    final opened = Stopwatch()..start();
    await open(tester, actions: actionsOf(5, ran), hosts: 2000, height: 700);
    opened.stop();
    final built = tiles().evaluate().length;
    // ignore: avoid_print
    print('PALETTE 2000 hosts + 5 actions: rows built at open = $built (open to first list: ${opened.elapsedMilliseconds} ms incl. test pumps)');
    expect(built, lessThan(60), reason: 'a few dozen rows, not 2,000');
    // (Five in a 700 high window since 5.5.4: the filters' chips under the search field take a row's room.)
    expect(built, greaterThan(4));

    final end = Stopwatch()..start();
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await frames(tester, 1);
    end.stop();
    final builtAtEnd = tiles().evaluate().length;
    final down = Stopwatch()..start();
    for (var i = 0; i < 20; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
    }
    down.stop();
    // ignore: avoid_print
    print('PALETTE End key + one frame = ${end.elapsedMilliseconds} ms, rows built after End = $builtAtEnd; '
        '20 x Up key + frame = ${down.elapsedMilliseconds} ms (${(down.elapsedMicroseconds / 20000).toStringAsFixed(1)} ms each)');
    expect(builtAtEnd, lessThan(60));
    expectInView(tester, rowOf('host_host-1985'));
    await close(tester);
  });
}
