import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/daos/connections_dao.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/monitoring/monitor_evaluation.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/monitoring_providers.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/desktop/widgets/monitor_detail_pane.dart';

import '../visual/shots_util.dart';

/// How far back a host's charts go is one choice for every host, and is there
/// when Server monitor opens again (it went back to 24 hours at each host).
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUpAll(() async => loadShotFonts());

  testWidgets('the range stays from host to host, and to the next opening', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(() => tester.runAsync(db.close));
      late List<ConnectionWithDetails> hosts;
      await tester.runAsync(() async {
        final at = DateTime(2026, 10, 1);
        for (final n in ['1', '2']) {
          await db.into(db.connections).insert(ConnectionsCompanion.insert(
              id: 'c$n', label: 'web-0$n', host: '192.168.10.1$n', createdAt: at, updatedAt: at));
        }
        hosts = await db.connectionsDao.watchAllWithDetails().first;
      });
      tester.view.physicalSize = const Size(430, 1700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final asked = <(String, MonitorHistoryRange)>[];
      Future<void> show(int host, {Key? key}) async {
        asked.clear();
        await tester.pumpWidget(ProviderScope(
          key: key,
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            databaseProvider.overrideWithValue(db),
            monitorHistorySamplesProvider.overrideWith((ref, of) async {
              asked.add(of);
              return const [];
            }),
          ],
          child: MaterialApp(
            theme: BuiltInThemes.getById('graphite').toThemeData(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SizedBox(
                height: 1600,
                child: MonitorDetailPane(
                  details: hosts[host],
                  view: const MonitorHostView(bucket: MonitorBucket.healthy, metrics: []),
                  stats: null,
                  onClose: () {},
                  onRefresh: () async {},
                  onViewFailedUnits: () {},
                ),
              ),
            ),
          ),
        ));
        await tester.pump();
        await tester.pump();
      }

      const first = ValueKey('first'), next = ValueKey('next');
      await show(0, key: first);
      expect(asked.last.$2, MonitorHistoryRange.twentyFourHours);
      await tester.tap(find.text(lookupAppLocalizations(const Locale('en')).zestMonRange7d));
      await tester.pump();
      expect(asked.last.$2, MonitorHistoryRange.sevenDays);

      await show(1, key: first);
      expect(asked, [(hosts[1].connection.id, MonitorHistoryRange.sevenDays)]);

      await tester.pumpWidget(const SizedBox());
      await show(0, key: next);
      expect({for (final a in asked) a.$2}, {MonitorHistoryRange.sevenDays});
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
