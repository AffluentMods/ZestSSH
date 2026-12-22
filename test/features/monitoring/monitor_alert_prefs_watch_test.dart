import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/monitoring/monitor_host_alerts.dart';
import 'package:zestssh/features/monitoring/monitor_thresholds.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/monitoring_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/services/server_stats_service.dart';
import 'package:zestssh/ui/screens/monitoring/server_detail_screen.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  setUp(() => L10nGlobal.update(en));
  tearDown(() => L10nGlobal.update(en));

  testWidgets('ServerDetailScreen rebuilds immediately when hostAlertPrefsProvider mutes a metric', (tester) async {
    final now = DateTime.now();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'h1',
          label: 'web-01',
          host: '192.168.10.21',
          monitored: const Value(true),
          createdAt: now,
          updatedAt: now,
        ));

    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      healthChecksEnabledProvider.overrideWith((ref) => false),
      serverStatsProvider.overrideWith((ref) {
        final n = ServerStatsNotifier(ref);
        n.state = {
          'h1': ServerStats(
            cpuPercent: 98,
            ramUsedMB: 2000,
            ramTotalMB: 8000,
            diskPercent: 30,
            collectedAt: now,
            source: MetricSource.ssh,
          ),
        };
        return n;
      }),
    ]);
    addTearDown(container.dispose);

    tester.view.physicalSize = const Size(500, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: Locale('en'),
        home: ServerDetailScreen(
          connectionId: 'h1',
          serverName: 'web-01',
          host: '192.168.10.21',
          port: 22,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text(en.monitorBucketCritical), findsOneWidget);

    // Mute CPU alert via hostAlertPrefsProvider: the detail screen must
    // rebuild immediately from Critical to Healthy without waiting for another poll.
    container.read(hostAlertPrefsProvider.notifier).mute('h1', MonitorMetric.cpu);
    await tester.pumpAndSettle();
    expect(find.text(en.monitorBucketCritical), findsNothing,
        reason: 'muting the breached metric must immediately rebuild ServerDetailScreen');

    // Verify ServerMonitorScreen and DesktopShell also watch/listen to
    // hostAlertPrefsProvider, and per-card refresh retries agentless & Prometheus.
    final monitorSrc =
        File('lib/ui/screens/monitoring/server_monitor_screen.dart').readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(monitorSrc, contains('ref.watch(hostAlertPrefsProvider)'));
    expect(monitorSrc, contains('agentlessMonitorPollerProvider.notifier) .retry(conn.id)'));
    final shellSrc = File('lib/ui/screens/desktop/desktop_shell.dart').readAsStringSync();
    expect(shellSrc, contains('ref.listen(hostAlertPrefsProvider'));

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
