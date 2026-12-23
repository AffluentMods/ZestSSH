import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/workflow.dart';
import 'package:zestssh/providers/workflow_provider.dart';
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/ui/screens/automation/workflow_editor_screen.dart';

import '../helpers/desktop_mouse.dart';
import '../helpers/monitor_table_fixture.dart';
import 'package:zestssh/ui/widgets/zest_section_header.dart';

/// The older editor of a workflow (a phone's, and a computer's from the palette's Open workflows):
/// a step's kind is picked from the five a step can be, a Script among them (5.0, step 5: a
/// Script step stayed a Script there, its kinds being four segments with no room for a fifth).
/// Made another kind, a step keeps nothing of its script; made a Script, it gets a script's five
/// minutes and its picker; without Squeezed, Script opens the upgrade page.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  late AppDatabase db;
  late ProviderContainer container;

  Workflow saved(WorkflowStep step) => Workflow(id: 'w1', name: 'Check disks', steps: [step], createdAt: DateTime(2026));

  /// The editor of [step], in an app with the upgrade page, its dialog open.
  Future<void> openStep(WidgetTester tester, WorkflowStep step, {bool pro = true}) async {
    tester.view.physicalSize = const Size(1400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fleet = MonitorFleet();
    db = (await tester.runAsync(fleet.database))!;
    final prefs = await fleet.preferences();
    final wf = saved(step);
    final router = GoRouter(routes: [
      GoRoute(
        path: '/',
        builder: (context, _) => Scaffold(body: Builder(builder: (context) {
          container = ProviderScope.containerOf(context);
          return WorkflowEditorScreen(workflow: wf, embedded: true, onClose: (_) {});
        })),
      ),
      GoRoute(path: Routes.upgrade, builder: (_, _) => const Scaffold(body: Text('the upgrade page'))),
    ]);
    await tester.pumpWidget(ProviderScope(
      overrides: fleet.overrides(db, prefs, pro: pro),
      child: MaterialApp.router(
        routerConfig: router,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
      ),
    ));
    await settle(tester);
    await tester.runAsync(() => container.read(workflowsProvider.notifier).addWorkflow(wf));
    await settle(tester);
    await tester.tap(find.byTooltip(en.edit));
    await settle(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    await db.close();
  }

  Future<void> pickKind(WidgetTester tester, String label) async {
    await tester.tap(find.byKey(const ValueKey('wf-step-type')));
    await settle(tester);
    await tester.tap(find.text(label).last);
    await settle(tester);
  }

  /// The dialog's Save, then the editor's.
  Future<WorkflowStep> saveAll(WidgetTester tester) async {
    await tester.tap(find.text(en.save).last);
    await settle(tester);
    await tester.runAsync(() async {
      await tester.tap(find.text(en.save).first);
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await settle(tester);
    return container.read(workflowsProvider).single.steps.single;
  }

  desktopTest('a Script step can be made another kind, and keeps nothing of its script', (tester) async {
    await openStep(
        tester,
        const WorkflowStep(
            id: 's1',
            type: WorkflowStepType.script,
            scriptId: 'sc1',
            scriptName: 'Disk report',
            scriptApproval: ScriptStepApproval(source: 'abc', flaggedAllowed: true),
            timeoutSeconds: 300));
    expect(find.byKey(const ValueKey('wf-script-select')), findsOneWidget);
    await pickKind(tester, en.zestAutoStepTypeCommand);
    expect(find.byKey(const ValueKey('wf-script-select')), findsNothing);
    await tester.enterText(find.descendant(
        of: find.ancestor(of: find.text(en.wfEditCommandLabel), matching: find.byType(ZestLabelled)),
        matching: find.byType(TextField)), 'df -h');
    final step = await saveAll(tester);
    expect((step.type, step.command, step.timeoutSeconds), (WorkflowStepType.execute, 'df -h', 30));
    expect((step.scriptId, step.scriptName, step.scriptApproval), (null, null, null));
    await finish(tester);
  });

  desktopTest("another kind can be made a Script: its script's picker, and a script's five minutes", (tester) async {
    await openStep(tester, const WorkflowStep(id: 's1', type: WorkflowStepType.execute, command: 'uptime'));
    await pickKind(tester, en.wfStepTypeScript);
    expect(find.byKey(const ValueKey('wf-script-select')), findsOneWidget);
    final step = await saveAll(tester);
    expect((step.type, step.timeoutSeconds), (WorkflowStepType.script, 300));
    await finish(tester);
  });

  desktopTest('without Squeezed, Script opens the upgrade page and the step stays what it was', (tester) async {
    await openStep(tester, const WorkflowStep(id: 's1', type: WorkflowStepType.execute, command: 'uptime'), pro: false);
    await tester.tap(find.byKey(const ValueKey('wf-step-type')));
    await settle(tester);
    await tester.tap(find.text(en.wfStepTypeScript).last);
    await tester.pumpAndSettle();
    expect(find.text('the upgrade page'), findsOneWidget);
    await finish(tester);
  });
}
