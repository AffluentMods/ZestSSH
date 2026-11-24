import 'dart:math' show sin;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/monitor_poll_providers.dart' show agentlessMonitorPollerProvider;
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/monitoring_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/redaction_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/services/connection_health_service.dart';
import 'package:zestssh/services/server_stats_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/desktop/widgets/automation_view.dart';
import 'package:zestssh/ui/screens/desktop/widgets/snippets_library_view.dart';
import 'package:zestssh/ui/screens/monitoring/server_detail_screen.dart';

import '../helpers/monitor_table_fixture.dart';
import 'shots_util.dart';

/// Pictures of the empty Automation and Snippets pages of a computer and a
/// phone's host page in Server monitor, as designed (made-up hosts only),
/// with the real fonts, in the dark theme:
///
///   flutter test --dart-define=ZEST_SHOTS=true test/visual/meh_empty_server_shots_test.dart
///
/// Pictures land in build/shots/meh/: a computer's at 1440 by 900, a phone's
/// at twice the size of a 390 by 844 screen.
const _theme = 'graphite';

class _Health extends ConnectionHealthNotifier {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 80));
    }
  }

  Future<AppDatabase> hosts() async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final made = DateTime(2026, 1, 1);
    await db.into(db.connectionGroups).insert(ConnectionGroupsCompanion.insert(id: 'g-web', name: 'Web', createdAt: made));
    var i = 0;
    for (final (label, address, group) in const [
      ('web-01', '192.168.10.21', 'g-web'),
      ('web-02', '192.168.10.22', 'g-web'),
      ('db-primary', '192.168.10.31', null),
    ]) {
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: 'h-$label',
            label: label,
            host: address,
            groupId: Value(group),
            sortOrder: Value(i++),
            createdAt: made,
            updatedAt: made,
          ));
    }
    return db;
  }

  Future<GlobalKey> pumpComputer(WidgetTester tester, Widget page, AppDatabase db) async {
    L10nGlobal.update(en);
    final theme = BuiltInThemes.getById(_theme);
    AppColors.applyTheme(theme.colorScheme);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'automation_enabled': true, 'app_theme_id': _theme});
    final prefs = await SharedPreferences.getInstance();
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          databaseProvider.overrideWithValue(db),
          treeDatabaseProvider.overrideWithValue(db),
          redactionFleetRegistrar.overrideWith((ref) {}),
          isProProvider.overrideWith((ref) => FleetPro(true)),
          recordingModeProvider.overrideWith((ref) => false),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme.toThemeData(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(body: page),
        ),
      ),
    ));
    await settle(tester);
    return key;
  }

  Future<void> finish(WidgetTester tester, AppDatabase db) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 11));
    await tester.runAsync(db.close);
  }

  testWidgets('a computer: Automation with no workflow yet, then a template chosen', (tester) async {
    if (!shotsEnabled) return;
    realShadows();
    await tester.runAsync(loadShotFonts);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final db = (await tester.runAsync(hosts))!;
      final key = await pumpComputer(tester, const AutomationView(), db);
      await saveShot(tester, key, 'meh/meh-automation/automation-empty-$_theme');
      await tester.tap(find.byKey(const ValueKey('automation-start-new')));
      await settle(tester);
      await saveShot(tester, key, 'meh/meh-automation/automation-new-chosen-$_theme');
      await finish(tester, db);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      plainShadows();
    }
  });

  testWidgets('a computer: Snippets with no snippet yet, then New snippet', (tester) async {
    if (!shotsEnabled) return;
    realShadows();
    await tester.runAsync(loadShotFonts);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final db = (await tester.runAsync(hosts))!;
      final key = await pumpComputer(tester, const SnippetsLibraryView(), db);
      await saveShot(tester, key, 'meh/meh-snippets/snippets-empty-$_theme');
      await tester.tap(find.byKey(const ValueKey('snippets-new')).first);
      await settle(tester);
      await saveShot(tester, key, 'meh/meh-snippets/snippets-new-editor-$_theme');
      await finish(tester, db);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      plainShadows();
    }
  });

  testWidgets("a phone: a host's page in Server monitor", (tester) async {
    if (!shotsEnabled) return;
    realShadows();
    await tester.runAsync(loadShotFonts);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final fleet = MonitorFleet();
      final db = (await tester.runAsync(fleet.database))!;
      final prefs = (await tester.runAsync(fleet.preferences))!;
      await prefs.setString('app_theme_id', _theme);
      final theme = BuiltInThemes.getById(_theme);
      AppColors.applyTheme(theme.colorScheme);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      // web-01 as an Ubuntu VM reads it: no thermal zone, no update-notifier.
      final web1 = ServerStats(
        cpuPercent: 22,
        ramUsedMB: 5898,
        ramTotalMB: 8192,
        diskPercent: 38,
        loadAverage: const [0.42, 0.38, 0.35],
        pingMs: 1,
        uptimeSeconds: 6 * 86400 + 3600,
        noSwap: true,
        netRxBytesPerSec: 1250000,
        netTxBytesPerSec: 86000,
        diskReadBytesPerSec: 0,
        diskWriteBytesPerSec: 225000,
        osName: 'Ubuntu 24.04.1 LTS',
        kernel: '6.8.0-45-generic',
        failedUnits: 0,
        collectedAt: fleet.now.subtract(const Duration(minutes: 2)),
        source: MetricSource.ssh,
      );
      final key = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            databaseProvider.overrideWithValue(db),
            treeDatabaseProvider.overrideWithValue(db),
            isProProvider.overrideWith((ref) => FleetPro(true)),
            serverStatsProvider.overrideWith((ref) => FleetStats(ref, {...fleet.stats, 'web1': web1})),
            agentlessMonitorPollerProvider.overrideWith((ref) => FleetPoller(fleet.statuses)),
            monitorRecentSamplesProvider.overrideWith((ref, id) async => fleet.samplesFor(id)),
            healthChecksEnabledProvider.overrideWith((ref) => false),
            connectionHealthProvider.overrideWith((ref) => _Health()),
            recordingModeProvider.overrideWith((ref) => false),
            // A day of web-01's readings, every half hour, for its chart.
            monitorHistorySamplesProvider.overrideWith((ref, arg) async => [
                  for (var i = 0; i < 48; i++)
                    MonitorSample(
                      id: i,
                      connectionId: arg.$1,
                      capturedAt: fleet.now.subtract(Duration(minutes: (47 - i) * 30)),
                      ok: true,
                      resolutionSeconds: 1800,
                      cpuPercent: 18 + 14 * sin(i / 3) + (i == 30 ? 40 : 0),
                      ramPercent: 64 + 6 * sin(i / 7),
                      diskPercent: 37 + i / 24,
                    ),
                ]),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: theme.toThemeData(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: const ServerDetailScreen(connectionId: 'web1', serverName: 'web-01', host: '192.168.10.21', port: 22),
          ),
        ),
      ));
      await settle(tester);
      await saveShot(tester, key, 'meh/meh-server/phone-server-detail-$_theme', pixelRatio: 2);
      // All of it, as it scrolls.
      tester.view.physicalSize = const Size(390, 1500);
      await settle(tester);
      await saveShot(tester, key, 'meh/meh-server/phone-server-detail-whole-$_theme', pixelRatio: 2);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 1));
      await tester.runAsync(db.close);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      plainShadows();
    }
  });
}
