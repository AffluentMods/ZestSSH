import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/hosts/state/host_sort_mode.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/monitoring_providers.dart';
import 'package:zestssh/providers/snippet_providers.dart';
import 'package:zestssh/ui/widgets/split_pane.dart';
import 'package:zestssh/utils/saved_sort.dart';

ServerStatsNotifier _stats(ProviderContainer c) => c.read(serverStatsProvider.notifier);

/// What a person chose for a list or a panel is there at the next start.
void main() {
  late SharedPreferences prefs;

  Future<void> start([Map<String, Object> kept = const {}]) async {
    SharedPreferences.setMockInitialValues(kept);
    prefs = await SharedPreferences.getInstance();
  }

  /// The app started anew.
  ProviderContainer app() {
    final c = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    addTearDown(c.dispose);
    return c;
  }

  Future<WidgetRef> refIn(WidgetTester tester, ProviderContainer c) async {
    late WidgetRef ref;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: Consumer(builder: (_, r, _) {
        ref = r;
        return const SizedBox();
      }),
    ));
    return ref;
  }

  test('a sort as it is written down', () {
    for (final s in const [SavedSort('name'), SavedSort('name', reversed: true)]) {
      final back = SavedSort.parse(s.text)!;
      expect((back.by, back.reversed), (s.by, s.reversed));
    }
    for (final bad in [null, '', ' ', 'name up', 'name desc desc', ' desc']) {
      expect(SavedSort.parse(bad), isNull, reason: '$bad');
    }
  });

  testWidgets("the hosts' sort", (tester) async {
    await start();
    final c = app();
    expect(c.read(hostSortModeProvider), HostSortMode.recent, reason: 'nothing chosen yet');
    final ref = await refIn(tester, c);
    final other = HostSortMode.values.firstWhere((m) => m != HostSortMode.recent);
    chooseHostSort(ref, other, reversed: true);
    var next = app();
    expect(next.read(hostSortModeProvider), other);
    expect(next.read(hostSortReversedProvider), isTrue);

    // Another sort runs its own way.
    chooseHostSort(ref, HostSortMode.recent);
    expect(c.read(hostSortReversedProvider), isFalse);
    next = app();
    expect(next.read(hostSortModeProvider), HostSortMode.recent);
    expect(next.read(hostSortReversedProvider), isFalse);

    // One this version does not know: the usual, the usual way round.
    await start({'hosts_sort': 'shoeSize desc'});
    next = app();
    expect(next.read(hostSortModeProvider), HostSortMode.recent);
    expect(next.read(hostSortReversedProvider), isFalse);
  });

  testWidgets("the snippets' sort", (tester) async {
    await start();
    final c = app();
    final usual = c.read(snippetSortModeProvider);
    final other = SnippetSortMode.values.firstWhere((m) => m != usual);
    chooseSnippetSort(await refIn(tester, c), other);
    expect(app().read(snippetSortModeProvider), other);
  });

  test('how often Server monitor refreshes by itself, and that it is off', () async {
    await start();
    final stats = _stats(app());
    expect(stats.isAutoRefreshing, isFalse, reason: 'nothing chosen yet');
    stats.startAutoRefresh(10);
    var next = _stats(app());
    expect((next.isAutoRefreshing, next.refreshIntervalSeconds), (true, 10));
    next.startAutoRefresh(60);
    next = _stats(app());
    expect((next.isAutoRefreshing, next.refreshIntervalSeconds), (true, 60));
    next.stopAutoRefresh();
    expect(_stats(app()).isAutoRefreshing, isFalse);
    await start({'monitor_auto_refresh_seconds': 0});
    expect(_stats(app()).isAutoRefreshing, isFalse);
  });

  test("the connection editor's width", () async {
    await start();
    final c = app();
    expect(c.read(connectionEditorWidthProvider), kConnectionEditorDefaultWidth);
    c.read(desktopSettingsUpdaterProvider).setConnectionEditorWidth(820);
    expect(app().read(connectionEditorWidthProvider), 820);
    await start({'desktop_connection_editor_width': 5000.0});
    expect(app().read(connectionEditorWidthProvider), kConnectionEditorMaxWidth);
  });

  testWidgets('a split says its share when the divider is let go, and null on a double click', (tester) async {
    final said = <double?>[];
    await tester.pumpWidget(MaterialApp(
      home: SplitPane(
        initialRatio: 0.3,
        onRatio: said.add,
        first: const SizedBox.expand(key: ValueKey('first')),
        second: const SizedBox.expand(),
      ),
    ));
    double width() => tester.getSize(find.byKey(const ValueKey('first'))).width;
    expect(width(), closeTo(240, 0.5));
    final divider = Offset(width() + 3, 300);
    await tester.dragFrom(divider, const Offset(160, 0));
    await tester.pump(const Duration(milliseconds: 400));
    expect(said, hasLength(1));
    expect(said.single, closeTo(width() / 800, 0.001));
    expect(width(), greaterThan(350));

    final now = Offset(width() + 3, 300);
    await tester.tapAt(now);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(now);
    await tester.pump(const Duration(milliseconds: 400));
    expect(said.last, isNull);
    expect(width(), closeTo(400, 0.5));
  });
}
