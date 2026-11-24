import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/daos/connections_dao.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/monitoring/monitor_evaluation.dart';
import 'package:zestssh/features/monitoring/monitor_thresholds.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/monitoring_providers.dart';
import 'package:zestssh/services/server_stats_service.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/desktop/widgets/monitor_detail_pane.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/utils/byte_size.dart';

/// A phone's host page in Server monitor: the six numbers first, no N/A
/// tile for what the host does not report but that said once, with what
/// reading it needs (and the install command where a package is what it
/// takes), and the system in words, its unknown parts left out.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  MetricEval eval(MonitorMetric m, double? v) =>
      MetricEval(metric: m, value: v, warn: 70, crit: 85, severity: MetricSeverity.healthy);

  final view = MonitorHostView(bucket: MonitorBucket.healthy, metrics: [
    eval(MonitorMetric.cpu, 22),
    eval(MonitorMetric.ram, 72),
    eval(MonitorMetric.disk, 38),
    eval(MonitorMetric.swap, null),
    eval(MonitorMetric.temp, null),
    eval(MonitorMetric.latency, 1),
  ]);

  Future<void> pump(WidgetTester tester, ServerStats? stats, {MonitorHostView? hostView}) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    late ConnectionWithDetails details;
    await tester.runAsync(() async {
      final at = DateTime(2026, 10, 1);
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'c1', label: 'web-01', host: '192.168.10.21', createdAt: at, updatedAt: at));
      details = (await db.connectionsDao.watchAllWithDetails().first).single;
    });
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        databaseProvider.overrideWithValue(db),
        monitorHistorySamplesProvider.overrideWith((ref, _) async => const []),
      ],
      child: MaterialApp(
        theme: BuiltInThemes.getById('graphite').toThemeData(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: MonitorDetailPane(
            phoneLayout: true,
            details: details,
            view: hostView ?? view,
            stats: stats,
            onClose: () {},
            onRefresh: () async {},
            onViewFailedUnits: () {},
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  final ubuntu = ServerStats(
    collectedAt: DateTime(2026, 11, 23, 9),
    cpuPercent: 22,
    ramUsedMB: 5898,
    ramTotalMB: 8192,
    diskPercent: 38,
    loadAverage: const [0.4, 0.4, 0.4],
    pingMs: 1,
    uptimeSeconds: 6 * 86400 + 3600,
    noSwap: true,
    osName: 'Ubuntu 24.04.1 LTS',
    kernel: '6.8.0-45-generic',
  );

  testWidgets('the six numbers first, as tiles, and no N/A anywhere', (tester) async {
    await pump(tester, ubuntu);
    for (final key in ['cpu', 'ram', 'disk', 'load', 'ping', 'up']) {
      expect(find.byKey(ValueKey('monitor-phone-tile-$key')), findsOneWidget, reason: key);
    }
    for (final key in ['swap', 'temp', 'net', 'diskIo']) {
      expect(find.byKey(ValueKey('monitor-phone-tile-$key')), findsNothing, reason: key);
    }
    expect(find.text(en.zestMonNotAvailable), findsNothing);
    expect(find.textContaining(en.zestMonNotAvailable), findsNothing);
    // The tiles come before the chart.
    final tiles = tester.getTopLeft(find.byKey(const ValueKey('monitor-phone-tiles')));
    final chart = tester.getTopLeft(find.text(en.zestMonLast24h.toUpperCase()));
    expect(tiles.dy, lessThan(chart.dy));
    // The chart's range as chips, its heading saying which.
    await tester.tap(find.byKey(const ValueKey('monitor-range-sevenDays')));
    await tester.pump();
    expect(find.text(en.zestMonLast7d.toUpperCase()), findsOneWidget);
    // A computer's sentence on how the chart works is not on a phone's page.
    expect(find.byKey(const ValueKey('monitor-legend-hint')), findsNothing);
    await finish(tester);
  });

  testWidgets('what is not read is said once, with what it needs and the install command', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await pump(tester, ubuntu);
    final note = find.byKey(const ValueKey('monitor-phone-not-read'));
    expect(note, findsOneWidget);
    final names = [en.zestMonMetricTemp, en.zestMonMetricNetwork, en.zestMonMetricDiskIo, en.zestMonMetricUpdates];
    expect(find.descendant(of: note, matching: find.text(en.zestMonNotRead(names.join(en.zestMonSysJoin)))), findsOneWidget);
    // Swap: the host has none, so it is not "not read".
    expect(find.descendant(of: note, matching: find.textContaining(en.zestMonMetricSwap)), findsNothing);
    for (final need in [en.zestMonNeedTemp, en.zestMonNeedIoNext, en.zestMonNeedUpdates('update-notifier-common')]) {
      expect(find.descendant(of: note, matching: find.text(need)), findsOneWidget, reason: need);
    }
    expect(find.text(en.zestMonNeedLinux), findsNothing);
    debugTopSnackBarOnPhone = true;
    addTearDown(() => debugTopSnackBarOnPhone = null);
    await tester.tap(find.byKey(const ValueKey('monitor-copy-install')));
    await tester.pump();
    await tester.pump();
    expect(copied, 'sudo apt-get install -y update-notifier-common');
    expect(find.text(en.zestMonInstallCopied), findsOneWidget);
    await finish(tester);
  });

  testWidgets('the system in words, from what is read; unknown parts left out', (tester) async {
    await pump(tester, ubuntu);
    final memory = formatByteSize(8192 * 1024 * 1024, digits: SizeDigits.belowTen, l10n: en);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('monitor-phone-system'))).data,
      'Ubuntu 24.04.1 LTS, ${en.zestMonSysKernel('6.8')}, ${en.zestMonSysMemory(memory)}',
    );
    await finish(tester);

    await pump(tester, ServerStats(collectedAt: DateTime(2026, 11, 23, 9), cpuPercent: 5, kernel: '6.1.0-13-amd64'));
    expect(tester.widget<Text>(find.byKey(const ValueKey('monitor-phone-system'))).data, en.zestMonSysKernel('6.1'));
    await finish(tester);
  });

  testWidgets('nothing read yet: said once, in place of the tiles', (tester) async {
    await pump(tester, null);
    expect(find.byKey(const ValueKey('monitor-phone-nothing-yet')), findsOneWidget);
    expect(find.text(en.zestMonNothingYet), findsOneWidget);
    expect(find.byKey(const ValueKey('monitor-phone-tiles')), findsNothing);
    expect(find.byKey(const ValueKey('monitor-phone-not-read')), findsNothing);
    await finish(tester);
  });

  testWidgets('a computer keeps its pane: the Now cards, N/A where a value is missing', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    late ConnectionWithDetails details;
    await tester.runAsync(() async {
      final at = DateTime(2026, 10, 1);
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'c1', label: 'web-01', host: '192.168.10.21', createdAt: at, updatedAt: at));
      details = (await db.connectionsDao.watchAllWithDetails().first).single;
    });
    tester.view.physicalSize = const Size(460, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    try {
      await tester.pumpWidget(ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          databaseProvider.overrideWithValue(db),
          monitorHistorySamplesProvider.overrideWith((ref, _) async => const []),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: MonitorDetailPane(
              details: details,
              view: view,
              stats: ubuntu,
              onClose: () {},
              onRefresh: () async {},
              onViewFailedUnits: () {},
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(find.text(en.zestMonNow.toUpperCase()), findsOneWidget);
      expect(find.byKey(const ValueKey('monitor-phone-tiles')), findsNothing);
      expect(find.text(en.zestMonNotAvailable), findsWidgets);
      await finish(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
