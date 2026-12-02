import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zestssh/database/daos/activity_log_dao.dart';
import 'package:zestssh/database/daos/scheduled_tasks_dao.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/activity/activity_log.dart';
import 'package:zestssh/features/activity/activity_screen.dart';
import 'package:zestssh/features/automation/workflow_events.dart';
import 'package:zestssh/features/mcp/widgets/mcp_settings_parts.dart' show McpActivityList;
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/features/scripting/script_service.dart' show ScriptStore;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/workflow.dart';
import 'package:zestssh/models/workflow_event.dart';
import 'package:zestssh/providers/automation_provider.dart' show recordScheduledRun;
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart' show recordingModeProvider, recordingRedactLevelProvider;
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/services/profiles/guest_tables.dart' show GuestTableFate, kGuestTables;
import 'package:zestssh/utils/redactor.dart' show RedactLevel;

/// The one activity log (5.0, step 5.7): who or what did it, the host, what ran as written, the approval
/// it ran under and how it ended; never a terminal's output, never what looks like a secret; on one
/// screen, with its filters. Names and addresses are made up.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase db;

  setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  test('what ran as written, on one line and cut; a command that looks like it carries a secret is not kept', () async {
    await logActivity(db, actor: ActivityActor.person, action: 'run', command: 'df -h\n/var\x1b', outcome: 'ok', hostId: 'h1');
    await logActivity(db, actor: ActivityActor.person, action: 'run', command: 'mysql -u root -pHunter2 shop', outcome: 'ok');
    await logActivity(db, actor: ActivityActor.person, action: 'run', command: 'x' * 900, outcome: 'failed', exitCode: 3);
    final e = await db.activityLogDao.getAll();
    expect(e.map((x) => x.detail?.length), unorderedEquals([kActivityDetailMax + 1, null, 10]));
    expect(e.where((x) => x.hostId == 'h1').single.detail, 'df -h /var', reason: 'on one line, no control character');
    final cut = e.where((x) => x.exitCode != null).single;
    expect((cut.outcome, cut.detail!.endsWith('…')), ('failed', true));
  });

  test('the newest are kept', () async {
    for (var i = 0; i < 5; i++) {
      await db.activityLogDao.add(ActivityLogCompanion.insert(
          id: 'e$i', at: DateTime(2026, 11, 24, 9, i), actor: 'person', action: 'run', outcome: 'ok'), keep: 3);
    }
    expect([for (final e in await db.activityLogDao.getAll()) e.id], ['e4', 'e3', 'e2']);
  });

  // A security review: the newest by count, so an AI app's free calls (a list asks nothing) pushed
  // out the run_command the person allowed before them.
  test('what an AI app did unasked is counted apart: its lists never push out what a person did or allowed',
      () async {
    Future<void> add(String id, int minute, String actor, String action, {String? approval}) =>
        db.activityLogDao.add(
            ActivityLogCompanion.insert(
                    id: id, at: DateTime(2026, 11, 24, 9).add(Duration(minutes: minute)), actor: actor, action: action, outcome: 'ok')
                .copyWith(approval: Value(approval)),
            keep: 3);
    await add('allowed', 0, 'ai_app', 'run_command', approval: 'asked');
    await add('mine', 1, 'person', 'run');
    for (var i = 0; i < 6; i++) {
      await add('list$i', 2 + i, 'ai_app', 'list_hosts');
    }
    expect([for (final e in await db.activityLogDao.getAll()) e.id], ['list5', 'list4', 'list3', 'mine', 'allowed'],
        reason: 'the newest 3 of the lists, and what was done or allowed, apart');
    // The other kind keeps its own newest 3.
    for (var i = 0; i < 3; i++) {
      await add('run$i', 10 + i, 'person', 'run');
    }
    expect([for (final e in await db.activityLogDao.getAll()) e.id], ['run2', 'run1', 'run0', 'list5', 'list4', 'list3']);
    // The kinds as the log writes them.
    ActivityLogEntry entry(ActivityActor actor, ActivityApproval? approval) => ActivityLogEntry(
        id: 'x', at: DateTime(2026, 11, 24), actor: actor.key, action: 'list', outcome: 'ok', approval: approval?.name);
    expect(
        [
          for (final (actor, approval) in [
            (ActivityActor.aiApp, null),
            (ActivityActor.aiApp, ActivityApproval.none),
            (ActivityActor.aiApp, ActivityApproval.asked),
            (ActivityActor.person, null),
          ])
            ActivityLogDao.unaskedOfAiApp(entry(actor, approval)),
        ],
        [true, true, false, false]);
  });

  test("a script's calls of a host: the script, its host, what it typed as its record kept it, its approved plan",
      () async {
    final at = DateTime(2026, 11, 24);
    await db.scriptsDao.insertScript(ScriptsCompanion.insert(id: 'sc1', name: 'Disk report', source: '1', createdAt: at, updatedAt: at));
    final record = ScriptRunRecord(source: '1');
    record.plan = ScriptApprovalNote(ScriptApprovalWhy.plan, at)..answer = ScriptApprovalAnswer.yes;
    record.begin('log').text = 'not of a host';
    record.begin('session.run')
      ..hostId = 'h1'
      ..hostName = 'web-01'
      ..keepSent('df -h')
      ..outcome = 'ok';
    record.begin('session.send')
      ..hostId = 'h1'
      ..hostName = 'web-01'
      ..outcome = 'refused';
    record.finish('ok');
    final container = ProviderContainer(overrides: [treeDatabaseProvider.overrideWithValue(db)]);
    addTearDown(container.dispose);
    await ScriptStore(container.read).keepRun('sc1', record, ran: true);
    final e = await db.activityLogDao.getAll();
    expect({for (final x in e) (x.actor, x.actorName, x.hostName, x.action, x.detail, x.approval, x.outcome)}, {
      ('script', 'Disk report', 'web-01', 'run', 'df -h', 'plan', 'ok'),
      ('script', 'Disk report', 'web-01', 'send', null, 'plan', 'refused'),
    });
    expect(e, hasLength(2), reason: 'a call not of a host (a log line) is not an entry');
  });

  test("a scheduled task's run: the schedule, with nobody there", () async {
    await recordScheduledRun(ScheduledTasksDao(db), 't1', (stdout: 'disk full', exitCode: 1), DateTime(2026, 11, 24));
    final e = (await db.activityLogDao.getAll()).single;
    expect((e.actor, e.action, e.approval, e.outcome, e.exitCode, e.detail), ('schedule', 'task', 'unattended', 'failed', 1, null),
        reason: 'what it printed is never kept');
  });

  test("automation history's page is the one log (the palette's entry and Settings' row go there)", () {
    final router = File('lib/router/router.dart').readAsStringSync().replaceAll('\r\n', '\n');
    expect(router, contains('        path: Routes.automationHistory,\n'
        "        builder: (context, state) => ActivityScreen(who: state.uri.queryParameters['who']),\n"));
  });

  test("a guest's log comes into the account with the rest of what it did, as automation's history does", () {
    expect((kGuestTables['activity_log'], kGuestTables['automation_history']), (GuestTableFate.copied, GuestTableFate.copied));
  });

  test("automation history's kinds hold the shared API's actions too", () {
    expect({for (final a in ['execute', 'run_command', 'run', 'send']) activityKind(a)}, {ActivityKind.command});
    expect({for (final a in ['open', 'open_session']) activityKind(a)}, {ActivityKind.open});
    expect({for (final a in ['workflow', 'step']) activityKind(a)}, {ActivityKind.workflow});
    expect({for (final a in ['run_script', 'propose_script']) activityKind(a)}, {ActivityKind.script});
    expect([activityKind('snippet'), activityKind('batch'), activityKind('connect'), activityKind('task')],
        [ActivityKind.snippet, ActivityKind.batch, ActivityKind.connect, ActivityKind.task]);
    expect({for (final a in ['list_hosts', 'read_output', 'read_script', 'close', 'waitFor']) activityKind(a)}, {ActivityKind.other});
  });

  test('inside a run an event started, the trigger is who did it', () async {
    ActivityActor? seen;
    final hub = WorkflowEventHub(
      workflows: () async => [
        Workflow(id: 'w', name: 'W', createdAt: DateTime(2026), steps: const [],
            onEvents: const [WorkflowEventTrigger(event: WorkflowEvent.scheduledTaskFailed)]),
      ],
      isOwnHost: (_) async => true,
      groupOf: (_) async => null,
      run: (w) async => seen = actorNow(ActivityActor.schedule),
      turnOff: (_, _) async {},
    );
    await hub.fire(const WorkflowEventData(WorkflowEvent.scheduledTaskFailed));
    await pumpEventQueue();
    expect(seen, ActivityActor.trigger);
    expect(actorNow(ActivityActor.person), ActivityActor.person, reason: 'outside one');
  });

  test("inside a scheduled task's run the schedule did it, unattended; through a key, the key approved it", () async {
    expect(await runActivityBy(ActivityRunBy(task: 'Nightly'), () async => (actorNow(ActivityActor.person), approvalNow(unattended: false))),
        (ActivityActor.schedule, ActivityApproval.unattended));
    expect(await runActivityBy(ActivityRunBy()..keyLabel = 'phone', () async => (actorNow(ActivityActor.person), approvalNow(unattended: true))),
        (ActivityActor.person, ActivityApproval.key));
    expect(await runActivityBy(ActivityRunBy(), () async => approvalNow(unattended: false)), ActivityApproval.none,
        reason: 'a key not known approved nothing');
    expect((approvalNow(unattended: true), approvalNow(unattended: false)), (ActivityApproval.unattended, ActivityApproval.none));
  });

  /// A person's command, an AI app's refused, a schedule's failed; and AI apps' settings' list of theirs.
  Future<void> seed(WidgetTester tester) => tester.runAsync(() async {
        for (final (id, actor, action, outcome, detail) in [
          ('a', 'person', 'execute', 'ok', 'uptime'),
          ('b', 'ai_app', 'run_command', 'refused', 'rm -rf /tmp/build'),
          ('c', 'schedule', 'task', 'failed', 'backup.sh'),
        ]) {
          await db.activityLogDao.add(
              ActivityLogCompanion.insert(id: id, at: DateTime(2026, 11, 24, 9), actor: actor, action: action, outcome: outcome)
                  .copyWith(detail: Value(detail)),
              keep: kActivityKept);
        }
        await db.automationHistoryDao.insert(AutomationHistoryCompanion.insert(
            id: 'm1', timestamp: DateTime(2026, 11, 24, 9), action: 'mcp_run_command', connectionId: 'h1', command: 'rm -rf /tmp/build',
            success: false, elapsedMs: 0));
      });

  /// [router]'s app, ZestSSH unlocked, the entries there once they are.
  Future<void> pumpApp(WidgetTester tester, GoRouter router) async {
    final container = ProviderContainer(overrides: [
      treeDatabaseProvider.overrideWithValue(db),
      dbReadyProvider.overrideWithValue(true),
      // (What AI apps did is drawn through recording mode's mask, which reads these.)
      recordingModeProvider.overrideWith((ref) => false),
      recordingRedactLevelProvider.overrideWith((ref) => RedactLevel.layout),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        routerConfig: router,
      ),
    ));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
    }
  }

  /// As the app's router has it: the page, and who to show first from the link.
  GoRoute activityRoute() =>
      GoRoute(path: Routes.automationHistory, builder: (context, state) => ActivityScreen(who: state.uri.queryParameters['who']));

  Set<String> shown() => {
        for (final id in ['a', 'b', 'c'])
          if (find.byKey(ValueKey('activity-$id')).evaluate().isNotEmpty) id,
      };

  testWidgets("AI apps' settings open it showing theirs; a who it does not know shows everyone's", (tester) async {
    await seed(tester);
    await pumpApp(tester, GoRouter(routes: [
      GoRoute(path: '/', builder: (context, state) => const Scaffold(body: McpActivityList())),
      activityRoute(),
    ]));
    await tester.tap(find.byKey(const ValueKey('mcp-activity-all')));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
    }
    expect(shown(), {'b'});
    await pumpApp(tester, GoRouter(initialLocation: '${Routes.automationHistory}?who=nobody', routes: [activityRoute()]));
    expect(shown(), {'a', 'b', 'c'});
  });

  testWidgets('one screen: who did it, what kind of thing and how it ended as filters, and a search', (tester) async {
    await seed(tester);
    await pumpApp(tester, GoRouter(initialLocation: Routes.automationHistory, routes: [activityRoute()]));
    expect(shown(), {'a', 'b', 'c'});
    await tester.tap(find.byKey(const ValueKey('activity-who-ai_app')));
    await tester.pump();
    expect(shown(), {'b'});
    await tester.tap(find.byKey(const ValueKey('activity-who-all')));
    await tester.tap(find.byKey(const ValueKey('activity-kind-command')));
    await tester.pump();
    expect(shown(), {'a', 'b'}, reason: "a person's command and an AI app's are both commands");
    await tester.tap(find.byKey(const ValueKey('activity-kind-task')));
    await tester.pump();
    expect(shown(), {'c'});
    await tester.tap(find.byKey(const ValueKey('activity-kind-all')));
    await tester.tap(find.byKey(const ValueKey('activity-outcome-failed')));
    await tester.pump();
    expect(shown(), {'c'});
    await tester.tap(find.byKey(const ValueKey('activity-outcome-all')));
    await tester.enterText(find.byKey(const ValueKey('activity-search')), 'UPTIME');
    await tester.pump();
    expect(shown(), {'a'});
  });
}
