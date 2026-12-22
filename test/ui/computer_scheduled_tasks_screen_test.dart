import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/automation_api_key.dart';
import 'package:zestssh/models/scheduled_task.dart';
import 'package:zestssh/models/workflow.dart';
import 'package:zestssh/providers/desktop_providers.dart' show NavSection, activeSidebarNavProvider;
import 'package:zestssh/providers/purchase_providers.dart' show isProProvider;
import 'package:zestssh/providers/scheduled_task_providers.dart';
import 'package:zestssh/router/router.dart' show scheduledTasksPage;
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/services/task_scheduler_service.dart';
import 'package:zestssh/ui/screens/automation/scheduled_tasks_screen.dart';
import 'package:zestssh/ui/screens/desktop/widgets/automation_view.dart';
import 'package:zestssh/ui/widgets/copy_details_button.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart' show debugTopSnackBarOnPhone;

import '../a11y/a11y_checks.dart';
import '../a11y/hosts_a11y_harness.dart' hide a11yFailures;

/// A computer's scheduled tasks: the Schedules tab of Automation, beside
/// Workflows, Runs and API keys (they were a phone's page of their own, a
/// column of cards in a wide window, reached from Runs). A table of what
/// each runs, when, on which host, its last run (how long it took, or why it
/// failed, with its code, Details that copy, and Try again) and when it runs
/// next, then Run now, its switch and a menu with Delete. The old route opens
/// the tab. A phone keeps its cards, which say the host and why a run failed
/// too. Held to the accessibility pass's checks in every theme and at 150%
/// text.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  setUp(() {
    ScheduledTasksScreen.debugHere = ScheduledTasksHere.computer;
    final key = AutomationApiKey.fromSecret(id: 'k-1', label: 'This computer', secret: 'zk_made_up_0000', createdAt: DateTime(2026, 11));
    FlutterSecureStorage.setMockInitialValues({'automation_api_keys': jsonEncode([key.toJson()])});
  });
  tearDown(() => ScheduledTasksScreen.debugHere = null);

  /// What the logs task's failed run said: a first line, and the code on a
  /// later one.
  const refused = 'Connection failed: connection refused\nmosh-server is not installed on the host (ZS-1004)';

  Future<AppDatabase> withTasks() async {
    final db = await fleetDatabase();
    final made = DateTime.now().subtract(const Duration(days: 2));
    await db.workflowsDao.upsert(WorkflowsCompanion.insert(
      id: 'w-update',
      name: 'Update packages',
      createdAt: made,
      stepsJson: Value(jsonEncode([
        for (final id in ['s1', 's2', 's3'])
          WorkflowStep(id: id, type: WorkflowStepType.execute, command: 'apt-get upgrade -y', targetGroupId: 'g_web')
              .toJson(),
      ])),
    ));
    for (final (id, name, action, host, type, every, hour, day, lastRun, result) in [
      ('t-dump', 'Nightly database dump', 'execute', 'c8', 'daily', 1440, 3, null,
          DateTime.now().subtract(const Duration(minutes: 5)),
          const ScheduledRunOutcome(ok: true, took: Duration(seconds: 41)).encode()),
      ('t-api', 'Restart the API if it is down', 'execute', 'c0', 'interval', 30, null, null,
          made.add(const Duration(hours: 1)), const ScheduledRunOutcome(ok: true, took: Duration(seconds: 2)).encode()),
      ('t-logs', 'Weekly log clean-up', 'execute', 'c0', 'weekly', 10080, 4, 7, made.add(const Duration(hours: 1)),
          const ScheduledRunOutcome(ok: false, took: Duration(seconds: 3), reason: refused, exitCode: 255).encode()),
      ('t-update', 'Update packages on Web', 'workflow', '', 'daily', 1440, 5, null, null, null),
    ]) {
      await db.scheduledTasksDao.upsert(ScheduledTasksCompanion(
        id: Value(id),
        name: Value(name),
        action: Value(action),
        connectionId: Value(host),
        command: Value(action == 'execute' ? 'journalctl --vacuum-time=14d' : null),
        workflowId: Value(action == 'workflow' ? 'w-update' : null),
        scheduleType: Value(type),
        intervalMinutes: Value(every),
        hour: Value(hour),
        minute: Value(hour == null ? null : 0),
        dayOfWeek: Value(day),
        enabled: const Value(true),
        apiKeyId: const Value('k-1'),
        createdAt: Value(made),
        lastRunAt: Value(lastRun),
        lastResult: Value(result),
      ));
    }
    return db;
  }

  /// Automation with its Schedules tab open; Run now and Try again hand
  /// their task to [ran].
  Future<A11yScreen> schedules(WidgetTester tester,
      {AppDatabase? db, List<String>? ran, String themeId = 'graphite', double textScale = 1, Size size = const Size(1440, 900)}) async {
    final screen = await pumpA11y(tester, const AutomationView(),
        db: db,
        themeId: themeId,
        textScale: textScale,
        size: size,
        overrides: [
          runScheduledTaskNowProvider.overrideWithValue((task) async {
            ran?.add(task.id);
            return true;
          }),
        ]);
    await tester.tap(find.text(en.zestAutoTabSchedules));
    await a11ySettle(tester);
    return screen;
  }

  String textOf(WidgetTester tester, Key key) => tester.widget<Text>(find.byKey(key)).data!;

  testWidgets('a table: what each runs, when, on which host, its last run and its next', (tester) async {
    final db = (await tester.runAsync(withTasks))!;
    final screen = await schedules(tester, db: db);
    expect(find.text(en.schedTaskComputerBanner), findsOneWidget);
    for (final head in [en.schedColSchedule, en.schedColRuns, en.schedColOn, en.schedColLastRun, en.schedColNext]) {
      expect(find.text(head.toUpperCase()), findsOneWidget, reason: head);
    }
    expect(find.byKey(const ValueKey('automation-new-schedule')), findsOneWidget, reason: 'one way to a new schedule');
    expect(find.byKey(const ValueKey('automation-scheduled-tasks')), findsNothing, reason: 'no page of their own any more');
    expect(find.byType(FloatingActionButton), findsNothing, reason: "a phone's round +");

    // Which host each runs on, the workflow's by its steps' group.
    expect(find.descendant(of: find.byKey(const ValueKey('sched-host-t-dump')), matching: find.text('db-primary')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('sched-host-t-api')), matching: find.text('web-01')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('sched-host-t-update')), matching: find.text(en.wfTargetGroupNamed('Web'))),
        findsOneWidget);
    expect(find.text(en.schedWorkflowSteps(3)), findsOneWidget);
    expect(find.text(en.schedTaskDailyAt('03:00')), findsOneWidget);

    // The last run, with how long it took; one never run says so.
    expect(find.descendant(of: find.byKey(const ValueKey('sched-last-t-dump')), matching: find.text(en.schedTookSeconds(41))),
        findsOneWidget);
    expect(textOf(tester, const ValueKey('sched-last-t-update')), en.schedNotRunYet);

    // Next: a real time, or within a minute for one already due.
    expect(textOf(tester, const ValueKey('sched-task-next-t-api')), en.schedWithinMinute,
        reason: 'missed while the app was closed: not the time it happens to be now');
    final dump = (await tester.runAsync(() => db.scheduledTasksDao.getById('t-dump')))!;
    final next = screen.container.read(computerTaskSchedulerProvider).nextDue(dump);
    expect(textOf(tester, const ValueKey('sched-task-next-t-dump')), scheduledRunWhen(en, next));
    expect(next.isAfter(DateTime.now()), isTrue);
    await finishA11y(tester);
  });

  testWidgets('a failed run says why in red, with its code, Details that copy, and Try again', (tester) async {
    final db = (await tester.runAsync(withTasks))!;
    final ran = <String>[];
    await schedules(tester, db: db, ran: ran);
    final row = find.byKey(const ValueKey('sched-row-t-logs'));
    expect(find.descendant(of: row, matching: find.textContaining('Failed, ')), findsOneWidget);
    expect(find.descendant(of: row, matching: find.text(en.schedReasonWithCode('Connection failed: connection refused', 'ZS-1004'))),
        findsOneWidget, reason: 'the reason kept and never shown, with the code it named');
    expect(find.descendant(of: find.byKey(const ValueKey('sched-run-t-logs')), matching: find.text(en.schedTryAgain)), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('sched-run-t-dump')), matching: find.text(en.schedRunNow)), findsOneWidget);

    // Details: all of what it said, the exit status, and Copy details.
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.tap(find.byKey(const ValueKey('sched-details-t-logs')));
    await a11ySettle(tester);
    expect(find.text(en.schedDetailsTitle('Weekly log clean-up')), findsOneWidget);
    expect(find.text(en.schedDetailsExit(255)), findsOneWidget);
    expect(find.textContaining('mosh-server is not installed'), findsOneWidget);
    await tester.tap(find.byType(CopyDetailsButton));
    await a11ySettle(tester);
    expect(copied, contains('ZestSSH error details'));
    expect(copied, contains('Code: ZS-1004'));
    expect(copied, contains('Exit status: 255'));
    await tester.tap(find.text(en.close).last);
    await a11ySettle(tester);

    await tester.tap(find.byKey(const ValueKey('sched-run-t-logs')));
    await a11ySettle(tester);
    expect(ran, ['t-logs']);
    await finishA11y(tester);
  });

  testWidgets('Run now runs the task; a task switched off cannot be run', (tester) async {
    final db = (await tester.runAsync(withTasks))!;
    final ran = <String>[];
    await schedules(tester, db: db, ran: ran);
    await tester.tap(find.byKey(const ValueKey('sched-run-t-dump')));
    await a11ySettle(tester);
    expect(ran, ['t-dump']);

    await tester.tap(find.byKey(const ValueKey('sched-task-on-t-api')));
    await a11ySettle(tester);
    expect((await tester.runAsync(() => db.scheduledTasksDao.getById('t-api')))!.enabled, isFalse);
    expect(textOf(tester, const ValueKey('sched-task-next-t-api')), en.schedNextOff);
    await tester.tap(find.byKey(const ValueKey('sched-run-t-api')), warnIfMissed: false);
    await a11ySettle(tester);
    expect(ran, ['t-dump'], reason: 'a task that is off is not run by hand');
    await finishA11y(tester);
  });

  testWidgets("Delete is in the row's menu and asks first", (tester) async {
    final db = (await tester.runAsync(withTasks))!;
    await schedules(tester, db: db);
    await tester.tap(find.byKey(const ValueKey('sched-more-t-dump')));
    await a11ySettle(tester);
    await tester.tap(find.byKey(const ValueKey('sched-delete-t-dump')));
    await a11ySettle(tester);
    expect(find.text(en.schedTaskDeleteMessage), findsOneWidget);
    await tester.tap(find.text(en.delete).last);
    await a11ySettle(tester);
    expect((await tester.runAsync(() => db.scheduledTasksDao.getById('t-dump'))), isNull);
    expect(find.text('Nightly database dump'), findsNothing);
    expect(find.text('Weekly log clean-up'), findsOneWidget);
    await finishA11y(tester);
  });

  testWidgets('with no task yet, it says when tasks run above the way to make one', (tester) async {
    await schedules(tester);
    expect(find.text(en.schedTaskComputerBanner), findsOneWidget);
    expect(find.text(en.scheduledEmptyTitle), findsOneWidget);
    expect(find.text(en.scheduledIosTitle), findsNothing, reason: 'a computer said scheduling was Android only');
    await finishA11y(tester);
  });

  testWidgets('before Squeezed: made-up schedules in the table, behind what Squeezed gives, and no New schedule',
      (tester) async {
    final screen = await schedules(tester);
    (screen.container.read(isProProvider.notifier) as A11yPro).state = false;
    await a11ySettle(tester);
    expect(find.text(en.lockedScheduledTitle), findsOneWidget);
    expect(find.text(en.schedColLastRun.toUpperCase()), findsOneWidget, reason: 'the preview is the table');
    expect(find.byKey(const ValueKey('automation-new-schedule')), findsNothing);
    expect(takeAllExceptions(tester, 'Schedules before Squeezed'), isEmpty);
    await finishA11y(tester);
  });

  testWidgets('the old route opens the Schedules tab on a computer, and is no page of its own', (tester) async {
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (context, state) => const Scaffold(body: AutomationView())),
      GoRoute(path: Routes.scheduledTasks, builder: (context, state) => scheduledTasksPage(context)),
    ]);
    final screen = await pumpA11y(tester, const SizedBox(), router: router);
    expect(find.text(en.schedTaskComputerBanner), findsNothing, reason: 'Workflows is open');
    unawaitedPush(router, Routes.scheduledTasks);
    await a11ySettle(tester);
    await a11ySettle(tester);
    expect(find.byType(ScheduledTasksScreen), findsNothing);
    expect(screen.container.read(activeSidebarNavProvider), NavSection.automation);
    expect(find.text(en.schedTaskComputerBanner), findsOneWidget, reason: 'the Schedules tab is open');
    expect(router.routerDelegate.currentConfiguration.last.matchedLocation, '/');
    await finishA11y(tester);
  });

  testWidgets("a phone's card says the host and why its last run failed, with Details", (tester) async {
    ScheduledTasksScreen.debugHere = ScheduledTasksHere.android;
    final db = (await tester.runAsync(withTasks))!;
    await pumpA11y(tester, const ScheduledTasksScreen(), db: db, scaffold: false, size: const Size(390, 844), touch: true);
    expect(find.text(en.schedCardOn('db-primary')), findsOneWidget);
    expect(find.byKey(const ValueKey('sched-task-reason-t-logs')), findsOneWidget);
    expect(find.text(en.schedFailedLine(en.schedReasonWithCode('Connection failed: connection refused', 'ZS-1004'))),
        findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sched-task-details-t-logs')));
    await a11ySettle(tester);
    expect(find.text(en.schedDetailsTitle('Weekly log clean-up')), findsOneWidget);
    expect(find.byType(CopyDetailsButton), findsOneWidget);
    await finishA11y(tester);
  });

  testWidgets('a window too narrow for the table: its cards run a task now, try a failed one again, and delete',
      (tester) async {
    final db = (await tester.runAsync(withTasks))!;
    final ran = <String>[];
    await schedules(tester, db: db, ran: ran, size: const Size(700, 1400));
    expect(find.byKey(const ValueKey('sched-row-t-dump')), findsNothing, reason: 'cards, not the table');
    final run = find.byKey(const ValueKey('sched-task-run-t-dump'));
    expect(find.descendant(of: run, matching: find.text(en.schedRunNow)), findsOneWidget);
    final again = find.byKey(const ValueKey('sched-task-run-t-logs'));
    expect(find.descendant(of: again, matching: find.text(en.schedTryAgain)), findsOneWidget);
    await tester.ensureVisible(run);
    await tester.tap(run);
    await tester.ensureVisible(again);
    await tester.tap(again);
    await a11ySettle(tester);
    expect(ran, ['t-dump', 't-logs']);

    final delete = find.byKey(const ValueKey('sched-task-delete-t-dump'));
    await tester.ensureVisible(delete);
    await tester.tap(delete);
    await a11ySettle(tester);
    await tester.tap(find.text(en.delete).last);
    await a11ySettle(tester);
    expect(await tester.runAsync(() => db.scheduledTasksDao.getById('t-dump')), isNull);
    await finishA11y(tester);
  });

  /// A phone's page, its Run now handing the task to [ran].
  Future<void> phone(WidgetTester tester, AppDatabase db, {List<String>? ran}) async {
    debugTopSnackBarOnPhone = true;
    addTearDown(() => debugTopSnackBarOnPhone = null);
    await pumpA11y(
      tester,
      const ScheduledTasksScreen(),
      db: db,
      scaffold: false,
      size: const Size(390, 1400),
      touch: true,
      overrides: [
        runScheduledTaskNowProvider.overrideWithValue((task) async {
          ran?.add(task.id);
          return true;
        }),
      ],
    );
  }

  testWidgets("a phone's cards have Run now, Try again after a failure, and neither while the task is off",
      (tester) async {
    ScheduledTasksScreen.debugHere = ScheduledTasksHere.android;
    final db = (await tester.runAsync(withTasks))!;
    await tester.runAsync(() => db.scheduledTasksDao.setEnabled('t-api', false));
    final ran = <String>[];
    await phone(tester, db, ran: ran);
    await tester.tap(find.byKey(const ValueKey('sched-task-run-t-dump')));
    await tester.tap(find.byKey(const ValueKey('sched-task-run-t-logs')));
    await tester.tap(find.byKey(const ValueKey('sched-task-run-t-api')), warnIfMissed: false);
    await a11ySettle(tester);
    expect(ran, ['t-dump', 't-logs']);
    await finishA11y(tester);
  });

  testWidgets('a task whose key is gone is not turned on, and says it needs one', (tester) async {
    ScheduledTasksScreen.debugHere = ScheduledTasksHere.android;
    final db = (await tester.runAsync(withTasks))!;
    await tester.runAsync(() => (db.update(db.scheduledTasks)..where((t) => t.id.equals('t-dump')))
        .write(const ScheduledTasksCompanion(enabled: Value(false), apiKeyId: Value('k-gone'))));
    await phone(tester, db);
    expect(find.text(en.schedTaskNeedsApiKey), findsOneWidget, reason: 'on its card');
    await tester.tap(find.byKey(const ValueKey('sched-task-on-t-dump')));
    await a11ySettle(tester);
    expect(find.text(en.schedTaskNeedsApiKey), findsNWidgets(2), reason: 'and said when it is tapped');
    expect((await tester.runAsync(() => db.scheduledTasksDao.getById('t-dump')))!.enabled, isFalse);
    await finishA11y(tester);
  });

  testWidgets('a new task the scheduler refuses: the sheet stays with what was filled in, and says so', (tester) async {
    ScheduledTasksScreen.debugHere = ScheduledTasksHere.android;
    TaskSchedulerService.debugAvailable = true;
    const channel = MethodChannel('com.affluentlabs.zestssh/scheduler');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel, (call) async => throw PlatformException(code: 'SCHEDULER', message: 'not enqueued'));
    addTearDown(() {
      TaskSchedulerService.debugAvailable = null;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });
    final db = (await tester.runAsync(fleetDatabase))!;
    await phone(tester, db);
    await tester.tap(find.byType(FloatingActionButton));
    await a11ySettle(tester);
    await tester.enterText(find.byType(TextField).first, 'Check disk space');
    Future<void> pick(String hint, String value) async {
      await tester.ensureVisible(find.text(hint));
      await tester.tap(find.text(hint));
      await a11ySettle(tester);
      await tester.tap(find.text(value).last);
      await a11ySettle(tester);
    }

    await pick(en.schedTaskSelectConnection, 'web-01');
    await tester.enterText(find.byType(TextField).last, 'df -h /');
    await pick(en.schedTaskSelectApiKey, 'This computer');
    await tester.tap(find.byKey(const ValueKey('sched-task-schedule')));
    await a11ySettle(tester);
    expect(find.text(en.schedTaskNotSaved), findsOneWidget);
    expect(find.text(en.schedTaskScheduledConfirm('Check disk space')), findsNothing);
    expect(find.text('Check disk space'), findsOneWidget, reason: 'still in its field, to be tried again');
    expect(await tester.runAsync(() => db.scheduledTasksDao.getAll()), isEmpty);
    await finishA11y(tester);
  });

  for (final themeId in a11yThemes) {
    testWidgets('names, targets and contrast ($themeId)', (tester) async {
      final handle = tester.ensureSemantics();
      final db = (await tester.runAsync(withTasks))!;
      await schedules(tester, db: db, themeId: themeId);
      await expectA11y(tester, computer: true, where: 'Schedules ($themeId)');
      await finishA11y(tester);
      handle.dispose();
    });
  }

  testWidgets('at 150% text nothing runs over', (tester) async {
    final db = (await tester.runAsync(withTasks))!;
    await schedules(tester, db: db, textScale: 1.5);
    expect(takeAllExceptions(tester, 'Schedules at 150%'), isEmpty);
    await finishA11y(tester);
  });
}

/// Pushes [route] without waiting for the page to be popped.
void unawaitedPush(GoRouter router, String route) {
  // ignore: discarded_futures
  router.push<void>(route);
}
