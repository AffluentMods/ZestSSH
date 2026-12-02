// The app's way of running an alert's action (5.0) for a workflow and a
// script: a workflow is found at the first match, before anything showed the
// list of workflows, and without Squeezed nothing runs and a notice says so,
// once for each alert, with no upgrade page pushed over what the person does.
// (All names made up.)

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/features/triggers/trigger_act_target.dart';
import 'package:zestssh/features/triggers/trigger_action.dart';
import 'package:zestssh/features/triggers/trigger_actor.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/models/workflow.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/workflow_provider.dart';
import 'package:zestssh/router/routes.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The workflows, with a run noted in place of run.
class _Workflows extends WorkflowNotifier {
  _Workflows(super.dao, super.ref);

  final runs = <String>[];

  @override
  Future<WorkflowResult> runWorkflow(String workflowId, {bool unattended = false, Workflow? thisRun}) async {
    runs.add(workflowId);
    return WorkflowResult(
        workflowId: workflowId, workflowName: '', success: true, stepResults: const [], totalElapsed: Duration.zero);
  }
}

CompiledTrigger _trigger(ZestAction action) => CompiledTrigger.tryCompile(
      id: 'tr-1',
      name: 'Deploy done',
      pattern: 'deploy finished',
      caseSensitive: false,
      notify: false,
      highlight: false,
      highlightColor: null,
      playSound: false,
      connectionId: null,
      act: TriggerAct(action: action),
    )!;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  setUpAll(() => L10nGlobal.update(en));

  late AppDatabase db;
  late ProviderContainer container;
  late GoRouter router;
  late _Workflows workflows;

  Future<AppTriggerActTarget> pump(WidgetTester tester, {required bool squeezed}) async {
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await tester.runAsync(() async {
      await db.workflowsDao.upsert(WorkflowNotifier.toCompanion(Workflow(
        id: 'wf-check',
        name: 'Health check',
        createdAt: DateTime(2026, 11, 24),
        steps: const [WorkflowStep(id: 's', type: WorkflowStepType.notify, command: 'done')],
      )));
      final at = DateTime(2026, 11, 24);
      await db.scriptsDao.insertScript(
          ScriptsCompanion.insert(id: 'sc-disk', name: 'Disk report', source: "zest.log('x');", createdAt: at, updatedAt: at));
    });
    router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, _) => const Scaffold(body: Text('terminal'))),
      GoRoute(path: Routes.upgrade, builder: (_, _) => const Scaffold(body: Text('upgrade page'))),
    ]);
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      treeDatabaseProvider.overrideWithValue(db),
      workflowsDaoProvider.overrideWithValue(db.workflowsDao),
      workflowsProvider.overrideWith((ref) => workflows = _Workflows(ref.watch(workflowsDaoProvider), ref)),
      isProProvider.overrideWith((ref) => _Pro(squeezed)),
      triggerActContextProvider.overrideWithValue(() => router.routerDelegate.navigatorKey.currentContext),
    ]);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        routerConfig: router,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
      ),
    ));
    await tester.pumpAndSettle();
    return container.read(triggerActTargetProvider) as AppTriggerActTarget;
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.pump(const Duration(minutes: 1));
    await tester.runAsync(db.close);
  }

  Future<TriggerActOutcome> run(WidgetTester tester, AppTriggerActTarget target, ZestAction action) async {
    final trigger = _trigger(action);
    final outcome = await tester.runAsync(() async {
      // What the person agreed to: the action as it runs now.
      final agreement = triggerAgreement(trigger.actFingerprint!, await triggerActionRunsOf(container.read, action));
      return target.run(trigger, action, sessionId: 's1', agreement: agreement);
    });
    await tester.pumpAndSettle();
    return outcome!;
  }

  List<String?> notices() => [for (final n in container.read(notificationCenterProvider).history) n.body];

  testWidgets('a workflow runs at the first match, before anything showed the list of workflows', (tester) async {
    final target = await pump(tester, squeezed: true);
    expect(await run(tester, target, const ZestAction.workflow('wf-check')), TriggerActOutcome.done);
    expect(workflows.runs, ['wf-check']);
    expect(notices(), isNot(contains(en.trgActGone)), reason: 'the list was read only at the match, still empty');
    await finish(tester);
  });

  testWidgets('without Squeezed a workflow or a script runs nothing, says so once, and opens no upgrade page',
      (tester) async {
    final target = await pump(tester, squeezed: false);
    for (var i = 0; i < 2; i++) {
      expect(await run(tester, target, const ZestAction.workflow('wf-check')), TriggerActOutcome.refused);
      expect(await run(tester, target, const ZestAction.script('sc-disk')), TriggerActOutcome.refused);
    }
    expect(find.text('upgrade page'), findsNothing, reason: 'the upgrade page was pushed at every match');
    expect(router.routerDelegate.currentConfiguration.uri.path, '/');
    expect(workflows.runs, isEmpty);
    expect(notices(), [en.trgActNeedsSqueezed], reason: 'said once for the alert');
    await finish(tester);
  });
}
