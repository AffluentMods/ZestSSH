import 'dart:convert';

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
import 'package:zestssh/models/automation_api_key.dart';
import 'package:zestssh/models/scheduled_task.dart';
import 'package:zestssh/models/workflow.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/redaction_providers.dart';
import 'package:zestssh/providers/scheduled_task_providers.dart' show ScheduledTasksHere;
import 'package:zestssh/providers/settings_providers.dart' show recordingModeProvider;
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/automation/scheduled_tasks_screen.dart';
import 'package:zestssh/ui/screens/desktop/widgets/automation_view.dart';

import 'shots_util.dart';

/// Pictures of a computer's scheduled tasks, the Schedules tab of
/// Automation, and of a phone's cards, with the real fonts:
///
///   flutter test --dart-define=ZEST_SHOTS=true test/visual/schedules_shots_test.dart
///
/// Pictures land in build/shots/ (schedules-*). Every host, command and name
/// on them is made up.
class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final l10n = lookupAppLocalizations(const Locale('en'));

  Future<AppDatabase> seeded() async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final made = DateTime.now().subtract(const Duration(days: 20));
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
    await db.workflowsDao.upsert(WorkflowsCompanion.insert(
      id: 'w-update',
      name: 'Update packages',
      createdAt: made,
      stepsJson: Value(jsonEncode([
        for (final (id, command) in const [
          ('s1', 'sudo apt-get update'),
          ('s2', 'sudo apt-get upgrade -y'),
          ('s3', 'sudo systemctl restart nginx'),
        ])
          WorkflowStep(id: id, type: WorkflowStepType.execute, command: command, targetGroupId: 'g-web').toJson(),
      ])),
    ));
    final now = DateTime.now();
    final today3 = DateTime(now.year, now.month, now.day, 3);
    final lastSunday = DateTime(now.year, now.month, now.day - (now.weekday % 7), 4);
    final halfHour = DateTime(now.year, now.month, now.day, now.hour, now.minute < 30 ? 0 : 30);
    for (final (id, name, action, host, command, type, every, hour, day, last, result) in [
      ('t1', 'Nightly database dump', 'execute', 'h-db-primary', 'pg_dump shop > backups/shop.dump', 'daily', 1440, 3, null,
          today3, const ScheduledRunOutcome(ok: true, took: Duration(seconds: 41)).encode()),
      ('t2', 'Restart the API if it is down', 'execute', 'h-web-01', 'docker compose up -d api', 'interval', 30, null, null,
          halfHour, const ScheduledRunOutcome(ok: true, took: Duration(seconds: 2)).encode()),
      ('t3', 'Weekly log clean-up', 'execute', 'h-web-01', 'journalctl --vacuum-time=14d', 'weekly', 10080, 4, 7,
          lastSunday,
          const ScheduledRunOutcome(ok: false, took: Duration(seconds: 15), reason: 'Connection refused', exitCode: 1).encode()),
      ('t4', 'Update packages on Web', 'workflow', '', null, 'daily', 1440, 5, null, null, null),
    ]) {
      await db.scheduledTasksDao.upsert(ScheduledTasksCompanion(
        id: Value(id),
        name: Value(name),
        action: Value(action),
        connectionId: Value(host),
        command: Value(command),
        workflowId: Value(action == 'workflow' ? 'w-update' : null),
        scheduleType: Value(type),
        intervalMinutes: Value(every),
        hour: Value(hour),
        minute: Value(hour == null ? null : 0),
        dayOfWeek: Value(day),
        enabled: const Value(true),
        apiKeyId: const Value('k-1'),
        // Made before each one's last run, so its next run counts from it;
        // the workflow's just now, so it waits for its first time.
        createdAt: Value(last == null ? now.subtract(const Duration(minutes: 1)) : made.add(Duration(minutes: i++))),
        lastRunAt: Value(last),
        lastResult: Value(result),
      ));
    }
    return db;
  }

  Future<(AppDatabase, GlobalKey)> shown(WidgetTester tester, String themeId, Widget home, Size size) async {
    L10nGlobal.update(l10n);
    AppColors.applyTheme(BuiltInThemes.getById(themeId).colorScheme);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final key = AutomationApiKey.fromSecret(id: 'k-1', label: 'This computer', secret: 'zk_made_up_0000', createdAt: DateTime(2026, 11));
    FlutterSecureStorage.setMockInitialValues({'automation_api_keys': jsonEncode([key.toJson()])});
    SharedPreferences.setMockInitialValues({'automation_enabled': true});
    final prefs = await SharedPreferences.getInstance();
    final db = (await tester.runAsync(seeded))!;
    final boundary = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: boundary,
      child: ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          databaseProvider.overrideWithValue(db),
          treeDatabaseProvider.overrideWithValue(db),
          redactionFleetRegistrar.overrideWith((ref) {}),
          recordingModeProvider.overrideWith((ref) => false),
          isProProvider.overrideWith((ref) => _Pro()),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: BuiltInThemes.getById(themeId).toThemeData(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: home,
        ),
      ),
    ));
    await settle(tester);
    return (db, boundary);
  }

  Future<void> done(WidgetTester tester, AppDatabase db) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 11));
    await tester.runAsync(db.close);
  }

  for (final themeId in ['graphite', 'default_light']) {
    final tag = themeId == 'graphite' ? 'dark' : 'light';
    testWidgets('Schedules on a computer, and a phone\'s cards ($tag)', (tester) async {
      if (!shotsEnabled) return;
      realShadows();
      await tester.runAsync(loadShotFonts);
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      ScheduledTasksScreen.debugHere = ScheduledTasksHere.computer;
      try {
        var (db, key) = await shown(tester, themeId, const Scaffold(body: AutomationView()), const Size(1440, 900));
        await tester.tap(find.text(l10n.zestAutoTabSchedules));
        await settle(tester);
        await saveShot(tester, key, 'schedules-computer-$tag');
        await tester.tap(find.byKey(const ValueKey('sched-details-t3')));
        await settle(tester);
        await saveShot(tester, key, 'schedules-computer-details-$tag');
        await done(tester, db);

        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        ScheduledTasksScreen.debugHere = ScheduledTasksHere.android;
        (db, key) = await shown(tester, themeId, const ScheduledTasksScreen(), const Size(390, 844));
        await saveShot(tester, key, 'schedules-phone-$tag', pixelRatio: 2);
        await done(tester, db);
      } finally {
        ScheduledTasksScreen.debugHere = null;
        debugDefaultTargetPlatformOverride = null;
        plainShadows();
      }
    });
  }
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 60));
  }
}
