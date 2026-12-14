import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/core/theme/zest_colors.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/automation/pages/automation_workflows_view.dart';
import 'package:zestssh/features/automation/state/workflow_edit_controller.dart';
import 'package:zestssh/features/automation/widgets/workflow_detail_pane.dart';
import 'package:zestssh/features/automation/workflow_events.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/models/workflow.dart';
import 'package:zestssh/models/workflow_event.dart';
import 'package:zestssh/providers/automation_provider.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/workflow_provider.dart';
import 'package:zestssh/services/automation_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/screens/automation/workflow_editor_screen.dart';
import 'package:zestssh/ui/screens/automation/workflow_list_screen.dart';
import 'package:zestssh/ui/widgets/zest_switch.dart';

import '../../helpers/monitor_table_fixture.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Starts when: the workflow editor's choice of the events that start a workflow by itself, on a
/// computer and on a phone. None is on by default; a Save keeps the events (the computer's editor
/// wrote the workflow without them); the lists mark a workflow that starts on events and turn that
/// off; an event turned off for starting too often stays off whatever the list in memory held; and
/// nothing starts without Squeezed. (All names and addresses made up.)
/// The phone's editor and list, at a width the test font's step rows fit (its letters are as wide
/// as they are tall, wider than any real font's).
const _phone = Size(720, 1400);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  setUpAll(() => L10nGlobal.update(en));

  late AppDatabase db;
  late SharedPreferences prefs;
  late AutomationService automation;
  late ProviderContainer container;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Workflow flow(String id, String name, {List<WorkflowEventTrigger> on = const [], bool enabled = true}) => Workflow(
        id: id,
        name: name,
        enabled: enabled,
        createdAt: DateTime(2026, 11, 24),
        onEvents: on,
        steps: [WorkflowStep(id: 's', type: WorkflowStepType.execute, connectionId: 'web1', command: 'uptime')],
      );

  Future<void> seed(WidgetTester tester, List<Workflow> workflows, {bool pro = true, Size size = const Size(2400, 1400)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fleet = MonitorFleet();
    db = (await tester.runAsync(fleet.database))!;
    prefs = await fleet.preferences();
    automation = AutomationService(db, const FlutterSecureStorage());
    container = ProviderContainer(overrides: [
      ...fleet.overrides(db, prefs),
      treeDatabaseProvider.overrideWithValue(db),
      automationServiceProvider.overrideWithValue(automation),
      isProProvider.overrideWith((ref) => _Pro(pro)),
    ]);
    for (final w in workflows) {
      await tester.runAsync(() => container.read(workflowsProvider.notifier).addWorkflow(w));
    }
  }

  Future<void> pump(WidgetTester tester, Widget home) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: home,
      ),
    ));
    await settle(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.pump(const Duration(minutes: 5));
    automation.dispose();
    await tester.runAsync(db.close);
  }

  Future<List<WorkflowEventTrigger>> kept(WidgetTester tester, String id) async {
    final row = await tester.runAsync(() => db.workflowsDao.getById(id));
    return WorkflowEventTrigger.listFromJson(row!.eventsJson);
  }

  Finder eventSwitch(WorkflowEvent e) => find.byKey(ValueKey('workflow-event-${e.key}'));
  bool isOn(WidgetTester tester, WorkflowEvent e) => tester.widget<ZestSwitch>(eventSwitch(e)).value;
  WorkflowDetailPane pane(WidgetTester tester) => tester.widget<WorkflowDetailPane>(find.byType(WorkflowDetailPane));
  WorkflowEditController editor(WidgetTester tester) => pane(tester).controller;
  Finder field(TextEditingController c) =>
      find.byWidgetPredicate((w) => w is EditableText && identical(w.controller, c));

  Future<void> turnOn(WidgetTester tester, WorkflowEvent e) async {
    await tester.ensureVisible(eventSwitch(e));
    await tester.pump();
    await tester.tap(eventSwitch(e));
    await settle(tester);
  }

  group('the model', () {
    const connected = WorkflowEventTrigger(event: WorkflowEvent.hostConnected);
    test('ticked: a new trigger for every host; unticked: a plain one goes, one with hosts chosen stays, off', () {
      var t = WorkflowEventTrigger.ticked(const [], WorkflowEvent.hostConnected, true);
      expect([for (final x in t) x.toJson()], [connected.toJson()]);
      expect(WorkflowEventTrigger.ticked(t, WorkflowEvent.hostConnected, false), isEmpty);
      t = WorkflowEventTrigger.watching(t, WorkflowEvent.hostConnected, hostIds: ['web1']);
      expect(t.single.hostIds, ['web1']);
      t = WorkflowEventTrigger.ticked(t, WorkflowEvent.hostConnected, false);
      expect(t.single.enabled, isFalse);
      expect(t.single.hostIds, ['web1'], reason: 'its hosts are not lost');
      t = WorkflowEventTrigger.ticked(t, WorkflowEvent.hostConnected, true);
      expect(t.single.enabled, isTrue);
      expect(t.single.hostIds, ['web1']);
      // All hosts again.
      expect(WorkflowEventTrigger.watching(t, WorkflowEvent.hostConnected).single.hostIds, isEmpty);
    });

    test('an event turned off elsewhere is off in an open form too, and what the form ticked stays', () {
      const before = [connected];
      final now = [connected.copyWith(enabled: false)];
      final form = [connected, const WorkflowEventTrigger(event: WorkflowEvent.monitorAlert)];
      final merged = WorkflowEventTrigger.withTurnedOff(form, before: before, now: now);
      expect([for (final t in merged) (t.event, t.enabled)],
          [(WorkflowEvent.hostConnected, false), (WorkflowEvent.monitorAlert, true)]);
      expect(identical(WorkflowEventTrigger.withTurnedOff(form, before: before, now: before), form), isTrue);
    });
  });

  group('a computer', () {
    testWidgets('Starts when lists the six events, none on; one turned on is saved with the workflow',
        (tester) async {
      await seed(tester, [flow('wf-backup', 'Nightly backup')]);
      await pump(tester, const Scaffold(body: AutomationWorkflowsView()));
      await tester.tap(find.text('Nightly backup').first);
      await settle(tester);
      expect(find.text(en.wfEventsSection.toUpperCase()), findsOneWidget, reason: 'nothing in the app could set an event');
      expect(find.text(en.wfEventsHelp(6)), findsOneWidget, reason: 'the limit and the loop rule are said');
      for (final e in WorkflowEvent.values) {
        expect(isOn(tester, e), isFalse, reason: 'none by default: ${e.key}');
      }
      for (final words in [
        en.wfEventHostConnectedHelp,
        en.wfEventSessionClosedHelp,
        en.wfEventCommandFailedHelp,
        en.wfEventScheduledTaskFailedHelp,
        en.wfEventBackupOrSyncFailedHelp,
        en.wfEventMonitorAlertHelp,
      ]) {
        expect(find.text(words), findsOneWidget);
      }
      await turnOn(tester, WorkflowEvent.backupOrSyncFailed);
      await turnOn(tester, WorkflowEvent.hostConnected);
      expect(editor(tester).isDirty, isTrue);
      // An event of a host says which hosts it is for; one that is of no host does not.
      expect(find.text(en.wfEventScopeFor(en.wfEventScopeAll)), findsOneWidget);
      expect(find.byKey(const ValueKey('workflow-event-hosts-host_connected')), findsOneWidget);
      expect(find.byKey(const ValueKey('workflow-event-hosts-backup_or_sync_failed')), findsNothing);

      final saving = pane(tester).onSave();
      await settle(tester);
      expect(await saving, isTrue);
      expect([for (final t in await kept(tester, 'wf-backup')) (t.event, t.enabled)],
          [(WorkflowEvent.backupOrSyncFailed, true), (WorkflowEvent.hostConnected, true)]);
      // The list says it starts on events.
      expect(find.byKey(const ValueKey('workflow-events-off-wf-backup')), findsOneWidget);
      expect(find.textContaining(en.wfEventsListBadge), findsOneWidget);
      await finish(tester);
    });

    testWidgets('a Save of anything else keeps the events the workflow has', (tester) async {
      await seed(tester, [
        flow('wf-backup', 'Nightly backup', on: const [
          WorkflowEventTrigger(event: WorkflowEvent.monitorAlert, hostIds: ['web1'], maxPerHour: 3),
          WorkflowEventTrigger(event: WorkflowEvent.scheduledTaskFailed),
        ]),
      ]);
      await pump(tester, const Scaffold(body: AutomationWorkflowsView()));
      await tester.tap(find.text('Nightly backup').first);
      await settle(tester);
      expect(isOn(tester, WorkflowEvent.monitorAlert), isTrue);
      expect(isOn(tester, WorkflowEvent.scheduledTaskFailed), isTrue);
      expect(find.text(en.wfEventScopeFor(en.wfTargetHosts(1))), findsOneWidget);
      await tester.enterText(field(editor(tester).nameController), 'Nightly backup (all)');
      await settle(tester);
      final saving = pane(tester).onSave();
      await settle(tester);
      expect(await saving, isTrue);
      expect([for (final t in await kept(tester, 'wf-backup')) t.toJson()], [
        {'event': 'monitor_alert', 'hostIds': ['web1'], 'maxPerHour': 3},
        {'event': 'scheduled_task_failed'},
      ], reason: 'a Save on a computer wiped the events');
      await finish(tester);
    });

    testWidgets('the list\'s mark turns the events off, asked first, and the editor open beside it does not turn them back on',
        (tester) async {
      await seed(tester, [
        flow('wf-backup', 'Nightly backup', on: const [WorkflowEventTrigger(event: WorkflowEvent.sessionClosed)]),
      ]);
      await pump(tester, const Scaffold(body: AutomationWorkflowsView()));
      await tester.tap(find.text('Nightly backup').first);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('workflow-events-off-wf-backup')));
      await settle(tester);
      expect(find.text(en.wfEventsTurnOffTitle('Nightly backup')), findsOneWidget);
      await tester.tap(find.text(en.cancel));
      await settle(tester);
      expect((await kept(tester, 'wf-backup')).single.enabled, isTrue, reason: 'Cancel changes nothing');
      await tester.tap(find.byKey(const ValueKey('workflow-events-off-wf-backup')));
      await settle(tester);
      await tester.tap(find.text(en.wfEventsTurnOffAction));
      await settle(tester);
      expect(await kept(tester, 'wf-backup'), isEmpty, reason: 'a plain trigger turned off is none');
      expect(find.byKey(const ValueKey('workflow-events-off-wf-backup')), findsNothing);
      expect(isOn(tester, WorkflowEvent.sessionClosed), isFalse, reason: 'off in the open editor too');
      // A Save from the editor that was open all along.
      await tester.enterText(field(editor(tester).nameController), 'Nightly backup 2');
      await settle(tester);
      final saving = pane(tester).onSave();
      await settle(tester);
      expect(await saving, isTrue);
      expect([for (final t in await kept(tester, 'wf-backup')) t.enabled], everyElement(isFalse));
      await finish(tester);
    });

    testWidgets('a workflow set to run only by hand says events do not start it; without Squeezed that is said too',
        (tester) async {
      await seed(tester, [
        flow('wf-manual', 'Manual one', enabled: false, on: const [WorkflowEventTrigger(event: WorkflowEvent.sessionClosed)]),
      ], pro: false);
      await pump(tester, const Scaffold(body: AutomationWorkflowsView()));
      await tester.tap(find.text('Manual one').first);
      await settle(tester);
      expect(find.text(en.wfEventsWorkflowOff), findsOneWidget);
      expect(find.text(en.wfEventsNeedSqueezed), findsOneWidget);
      await finish(tester);
    });
  });

  group('a phone', () {
    testWidgets('the editor has Starts when; an event turned on is saved, and the list\'s badge turns it off',
        (tester) async {
      await seed(tester, [flow('wf-backup', 'Nightly backup')], size: _phone);
      final workflow = container.read(workflowsProvider).single;
      await pump(tester, Scaffold(body: WorkflowEditorScreen(workflow: workflow, embedded: true, onClose: (_) {})));
      expect(find.text(en.wfEventsSection.toUpperCase(), skipOffstage: false), findsOneWidget, reason: 'nothing on a phone set an event');
      await turnOn(tester, WorkflowEvent.commandFailed);
      await tester.tap(find.text(en.save));
      await settle(tester);
      expect([for (final t in await kept(tester, 'wf-backup')) (t.event, t.enabled)], [(WorkflowEvent.commandFailed, true)]);

      await pump(tester, const WorkflowListScreen());
      final badge = find.byKey(const ValueKey('workflow-events-off-wf-backup'));
      expect(badge, findsOneWidget);
      expect(find.text(en.wfEventsListBadge), findsOneWidget);
      await tester.tap(badge);
      await settle(tester);
      await tester.tap(find.text(en.wfEventsTurnOffAction));
      await settle(tester);
      expect(await kept(tester, 'wf-backup'), isEmpty);
      expect(find.text(en.workflowListManual), findsOneWidget);
      await finish(tester);
    });

    testWidgets("a step's On failure choice: the picked one's words read on the orange", (tester) async {
      // White on the brand orange was 2.61:1.
      await seed(tester, [flow('wf-backup', 'Nightly backup')], size: _phone);
      final workflow = container.read(workflowsProvider).single;
      await pump(tester, Scaffold(body: WorkflowEditorScreen(workflow: workflow, embedded: true, onClose: (_) {})));
      await tester.tap(find.byTooltip(en.edit).first);
      await settle(tester);
      final choice = find.byType(SegmentedButton<StepFailureAction>);
      await tester.ensureVisible(choice);
      final style = tester.widget<SegmentedButton<StepFailureAction>>(choice).style!;
      final picked = {WidgetState.selected};
      final ink = style.foregroundColor!.resolve(picked)!;
      final fill = style.backgroundColor!.resolve(picked)!;
      expect(fill, AppColors.orange);
      expect(ZestColors.contrast(ink, fill), greaterThanOrEqualTo(4.5), reason: '$ink on $fill');
      await finish(tester);
    });

    testWidgets('a Save keeps the events it has, and what the list changed meanwhile', (tester) async {
      await seed(tester, [
        flow('wf-backup', 'Nightly backup', on: const [WorkflowEventTrigger(event: WorkflowEvent.monitorAlert, groupIds: ['g-web'])]),
      ], size: _phone);
      final workflow = container.read(workflowsProvider).single;
      await pump(tester, Scaffold(body: WorkflowEditorScreen(workflow: workflow, embedded: true, onClose: (_) {})));
      // The list's switch turned it off while the editor is open.
      await tester.runAsync(() => container.read(workflowsProvider.notifier).toggleEnabled('wf-backup'));
      await settle(tester);
      await tester.tap(find.text(en.save));
      await settle(tester);
      expect([for (final t in await kept(tester, 'wf-backup')) t.toJson()], [
        {'event': 'monitor_alert', 'groupIds': ['g-web']},
      ]);
      expect((await tester.runAsync(() => db.workflowsDao.getById('wf-backup')))!.enabled, isFalse,
          reason: 'the editor wrote the copy it was opened with over the switch');
      await finish(tester);
    });
  });

  group("the app's hub", () {
    testWidgets('a trigger turned off for starting too often stays off when the list changes the workflow',
        (tester) async {
      await seed(tester, [
        flow('wf-backup', 'Nightly backup', on: const [WorkflowEventTrigger(event: WorkflowEvent.scheduledTaskFailed)]),
      ]);
      final hub = container.read(workflowEventHubProvider);
      final notifier = container.read(workflowsProvider.notifier);
      await tester.runAsync(() => hub.turnOff(container.read(workflowsProvider).single, 0));
      expect((await kept(tester, 'wf-backup')).single.enabled, isFalse);
      // The list's switch, off and on again: it wrote the copy in memory, with the trigger on.
      await tester.runAsync(() => notifier.toggleEnabled('wf-backup'));
      await tester.runAsync(() => notifier.toggleEnabled('wf-backup'));
      expect((await kept(tester, 'wf-backup')).single.enabled, isFalse, reason: 'the turn-off was undone');
      expect(container.read(workflowsProvider).single.onEvents.single.enabled, isFalse);
      await finish(tester);
    });

    testWidgets('without Squeezed an event starts nothing, and counts towards no limit', (tester) async {
      await seed(tester, [
        flow('wf-backup', 'Nightly backup',
            on: const [WorkflowEventTrigger(event: WorkflowEvent.scheduledTaskFailed, maxPerHour: 1)]),
      ], pro: false);
      final hub = container.read(workflowEventHubProvider);
      for (var i = 0; i < 3; i++) {
        expect(await tester.runAsync(() => hub.fire(const WorkflowEventData(WorkflowEvent.scheduledTaskFailed))), 0);
      }
      expect((await kept(tester, 'wf-backup')).single.enabled, isTrue, reason: 'turned off for runs that never started');
      await finish(tester);
    });
  });
}
