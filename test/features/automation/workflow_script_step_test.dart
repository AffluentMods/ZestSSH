import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/automation/state/workflow_edit_controller.dart';
import 'package:zestssh/features/automation/widgets/step_card.dart';
import 'package:zestssh/features/automation/workflow_run_gate.dart';
import 'package:zestssh/features/run/run_client.dart';
import 'package:zestssh/features/scripting/saved_host_connector.dart';
import 'package:zestssh/features/scripting/saved_scripts.dart';
import 'package:zestssh/features/scripting/script_host.dart' show ScriptHostInfo;
import 'package:zestssh/features/scripting/script_plan.dart' show planScript, scriptStepMark;
import 'package:zestssh/features/scripting/script_secrets.dart' show scriptSecretsProvider;
import 'package:zestssh/features/scripting/script_runs.dart';
import 'package:zestssh/features/scripting/script_workflow_step.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart' show ScriptConnector;
import 'package:zestssh/features/scripting/widgets/script_step_plan.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/models/workflow.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart' show dangerousCommandProtectionProvider;
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/workflow_provider.dart';
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/services/automation_service.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/services/workflow_service.dart';
import 'package:zestssh/utils/hidden_characters.dart' show commandForQuestion;

import '../scripting/script_test_support.dart';

/// A workflow's Script step (5.0, step 4): one kept script, by its id, held to the plan its person
/// said yes to; with nobody there, only where every host of its plan allows unattended runs, and
/// nothing asked. And a step of a kind a newer version made: the workflow kept, the step said to
/// need that version, and the workflow never run without it.

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Automation that records what it would run and runs nothing.
class _Automation implements AutomationService {
  final ran = <String>[];

  @override
  Future<List<Connection>> hostsOfStep(WorkflowStep step) async => const [];

  @override
  Future<AutomationResult> executeCommand({
    required String connectionId,
    required String command,
    Duration timeout = const Duration(seconds: 30),
    bool unattended = false,
  }) async {
    ran.add(command);
    return const AutomationResult(success: true, output: 'ran', error: '', exitCode: 0, elapsed: Duration.zero);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A connector a test says must not be used.
class _Unused implements ScriptConnector {
  var asked = 0;

  @override
  Future<ShellService> connect(ScriptHostInfo host, {bool Function()? ended, void Function(ShellService shell)? listen}) {
    asked++;
    throw StateError('not this connector');
  }
}

/// The app's sessions, as far as a script's sign-in reaches them.
class _Sessions implements ActiveSessionsNotifier {
  bool? unattended;

  @override
  Future<RunClient> openRunClient(Connection connection,
      {ConnectionLogCallback? onLog,
      bool unattended = false,
      Object? space,
      bool withShell = false,
      bool Function()? ended,
      void Function(SshService ssh)? beforeConnect,
      bool forwardAgent = true}) async {
    this.unattended = unattended;
    throw StateError('signed in to nothing');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  setUp(() => L10nGlobal.update(en));

  group('a step of a kind a newer version made', () {
    // What a newer version writes: a kind this one does not know, with fields of its own, set to go
    // on past a failure.
    final newerJson = <String, dynamic>{
      'id': 'n1',
      'type': 'macro',
      'label': 'Rotate the logs',
      'macroId': 'm-7',
      'args': {'keep': 3},
      'onFailure': 'continue',
    };
    Workflow decoded({bool newerFirst = true}) {
      final command = <String, dynamic>{'id': 'c1', 'type': 'execute', 'connectionId': 'h1', 'command': 'echo hi'};
      return Workflow.fromJson({
        'id': 'w1',
        'name': 'Nightly',
        'createdAt': '2026-11-23T10:00:00.000',
        'steps': newerFirst ? [newerJson, command] : [command, newerJson],
      });
    }

    test('the workflow is kept, and saving it here loses nothing of the step', () {
      final w = decoded();
      expect(w.steps, hasLength(2));
      expect(w.steps.first.type, WorkflowStepType.newer);
      expect(w.steps.first.toJson(), newerJson, reason: 'written back as it came');
      expect(StepDraft.fromStep(w.steps.first).toStep().toJson(), newerJson, reason: "the editor's save");
      expect(Workflow.decodeList(Workflow.encodeList([w])).single.steps.first.toJson(), newerJson);
      // Turned off here: that alone changes, and back on, it is as it came.
      final off = w.steps.first.copyWith(disabled: true);
      expect(off.toJson(), {...newerJson, 'disabled': true});
      expect(off.copyWith(disabled: false).toJson(), newerJson);
      // It stays its kind: the editor neither changes it into another nor offers it.
      final controller = WorkflowEditController()..bind(w);
      addTearDown(controller.dispose);
      controller.setStepType(controller.steps.first, WorkflowStepType.execute);
      expect(controller.steps.first.toStep().toJson(), newerJson);
      expect(kStepTypeOrder, isNot(contains(WorkflowStepType.newer)));
    });

    test('it says it needs a newer version, wherever its steps are listed', () {
      final step = decoded().steps.first;
      expect(step.needsNewerVersion, isTrue);
      expect(step.displaySummary, en.wfStepNeedsNewerVersion);
      expect(stepTitleOf(en, step), 'Rotate the logs', reason: 'its own name, where it has one');
      expect(stepTitleOf(en, WorkflowStep.fromJson({...newerJson}..remove('label'))), en.wfStepNeedsNewerVersion);
      expect(stepTypeLabel(en, step.type), en.wfStepTypeNewer);
    });

    test('a workflow with one never runs: nothing of it, before or after it, whatever it is set to do', () async {
      for (final newerFirst in [true, false]) {
        final automation = _Automation();
        final reported = <WorkflowStepResult>[];
        final w = decoded(newerFirst: newerFirst);
        expect(w.needsNewerVersion, isTrue);
        final result = await WorkflowService(automation, notice: (_, _, _) {})
            .executeWorkflow(w, unattended: true, onStepComplete: (_, _, r) => reported.add(r));
        expect(automation.ran, isEmpty, reason: 'newer first: $newerFirst');
        expect(result.success, isFalse);
        expect(result.errorMessage, en.wfNotRunNeedsNewerVersion);
        expect({for (final r in result.stepResults) r.stepId: (r.success, r.skipped, r.error)}, {
          'n1': (false, false, en.wfStepNeedsNewerVersion),
          'c1': (false, true, en.wfNotRunNeedsNewerVersion),
        });
        expect(reported, hasLength(2));
      }
      // Turned off, it is not the workflow's to run: the rest runs, as in the version that made it.
      final off = decoded();
      expect(off.copyWith(steps: [off.steps.first.copyWith(disabled: true), off.steps.last]).needsNewerVersion, isFalse);
    });
  });

  group('the engine', () {
    test("a Script step runs through its runner: its output in the run's log and in a Notify step after it", () async {
      final automation = _Automation();
      final said = <String>[];
      final calls = <(String?, bool)>[];
      final service = WorkflowService(
        automation,
        notice: (kind, _, body) {
          if (kind == WorkflowNoticeKind.said) said.add(body);
        },
        runScript: (step, {required unattended, cancel}) async {
          calls.add((step.scriptId, unattended));
          return WorkflowStepResult(stepId: step.id, stepType: step.type, success: true, output: 'disk 41%');
        },
      );
      final w = Workflow(id: 'w', name: 'Disk', createdAt: DateTime(2026), steps: const [
        WorkflowStep(id: 's1', type: WorkflowStepType.script, scriptId: 'sc1', scriptName: 'Disk report'),
        WorkflowStep(id: 'n', type: WorkflowStepType.notify, command: 'Said: {{output}}'),
      ]);
      final result = await service.executeWorkflow(w, unattended: true);
      expect(calls, [('sc1', true)]);
      expect(result.success, isTrue);
      expect(result.stepResults.first.output, 'disk 41%');
      expect(said, ['Said: disk 41%']);
      expect(automation.ran, isEmpty);
    });

    // A security review: Cancel waited for a running Script step to end by itself.
    test("a Cancel while a Script step runs reaches it at once", () async {
      final token = CancellationToken();
      final reached = Completer<void>();
      final service = WorkflowService(_Automation(),
          notice: (_, _, _) {},
          runScript: (step, {required unattended, cancel}) async {
            cancel?.onCancel(() {
              if (!reached.isCompleted) reached.complete();
            });
            // As a long run does, until it is stopped.
            await reached.future.timeout(const Duration(seconds: 20), onTimeout: () {});
            return WorkflowStepResult(stepId: step.id, stepType: step.type, success: false, error: 'stopped');
          });
      final w = Workflow(id: 'w', name: 'Disk', createdAt: DateTime(2026), steps: const [
        WorkflowStep(id: 's1', type: WorkflowStepType.script, scriptId: 'sc1'),
      ]);
      final clock = Stopwatch()..start();
      final run = service.executeWorkflow(w, cancellationToken: token);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      token.cancel();
      await run;
      expect(reached.isCompleted, isTrue);
      expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
      // A listener added after the cancel is called at once.
      var late = false;
      token.onCancel(() => late = true);
      expect(late, isTrue);
    });

    test('a step the runner says stops the workflow stops it, even one set to go on', () async {
      final automation = _Automation();
      final service = WorkflowService(automation,
          notice: (_, _, _) {},
          runScript: (step, {required unattended, cancel}) async => WorkflowStepResult(
              stepId: step.id, stepType: step.type, success: false, error: 'changed', stopsWorkflow: true));
      final w = Workflow(id: 'w', name: 'Disk', createdAt: DateTime(2026), steps: const [
        WorkflowStep(id: 's1', type: WorkflowStepType.script, scriptId: 'sc1', onFailure: StepFailureAction.continueNext),
        WorkflowStep(id: 'c1', type: WorkflowStepType.execute, connectionId: 'h1', command: 'echo after'),
      ]);
      final result = await service.executeWorkflow(w);
      expect(automation.ran, isEmpty);
      expect(result.success, isFalse);
    });

    test('the step keeps its script, its name and the plan said yes to, through the editor and the database form', () {
      final step = WorkflowStep(
          id: 's1',
          type: WorkflowStepType.script,
          scriptId: 'sc1',
          scriptName: 'Disk report',
          scriptApproval: ScriptStepApproval(
              source: 'abc',
              plan: 'def',
              at: DateTime.utc(2026, 11, 23, 22),
              device: 'build-pc',
              flaggedAllowed: true,
              steps: const ['s-one', 's-two'],
              sequence: 'ghi',
              ticked: const ['s-two'],
              varies: true),
          timeoutSeconds: 300);
      final again = WorkflowStep.fromJson(jsonDecode(jsonEncode(step.toJson())) as Map<String, dynamic>);
      expect((again.type, again.scriptId, again.scriptName), (WorkflowStepType.script, 'sc1', 'Disk report'));
      expect(again.scriptApproval!.toJson(), {
        'source': 'abc',
        'plan': 'def',
        'at': '2026-11-23T22:00:00.000Z',
        'device': 'build-pc',
        'flaggedAllowed': true,
        'steps': ['s-one', 's-two'],
        'sequence': 'ghi',
        'ticked': ['s-two'],
        'varies': true,
      });
      // A broken entry is no approval: the step waits for its plan to be looked at.
      for (final broken in [null, 'abc', <String, Object?>{}, {'source': ''}, {'source': 3}]) {
        expect(ScriptStepApproval.fromJson(broken), isNull, reason: '$broken');
      }
      expect(ScriptStepApproval.fromJson({'source': 'abc'})!.flaggedAllowed, isFalse, reason: 'the tick is off unless set');
      final bare = ScriptStepApproval.fromJson({'source': 'abc'})!;
      expect((bare.steps, bare.varies), (null, false), reason: 'no steps kept: with nobody there it waits for its plan');
      expect(bare.ticked, isEmpty);
      final draft = StepDraft.fromStep(step);
      expect(draft.toStep().toJson(), step.toJson());
      // Another kind keeps none of it.
      draft.type = WorkflowStepType.execute;
      expect(draft.toStep().scriptId, isNull);
      expect(StepDraft.ofType(WorkflowStepType.script).toStep().timeoutSeconds, 300, reason: "a script's five minutes");
    });
  });

  group('runScriptStep', () {
    late AppDatabase db;
    late SharedPreferences prefs;
    const unattendedSource = "const s = await zest.session.open('h1');\n"
        "const r = await s.run('uptime', { timeoutMs: 5000 });\nconsole.log('up:' + r.output);";

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      SharedPreferences.setMockInitialValues(const {});
      prefs = await SharedPreferences.getInstance();
    });
    tearDown(() => db.close());

    Future<SavedScript> keep(String source, {bool keyAllowsUnattended = false}) async {
      final now = DateTime.utc(2026, 11, 23);
      await db.into(db.identities).insert(IdentitiesCompanion.insert(
          id: 'k1', label: 'deploy key', username: 'deploy', authMethod: 'publicKey', createdAt: now,
          allowUnattended: Value(keyAllowsUnattended)));
      await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
          id: 'h1', label: 'web-01', host: '192.0.2.11', identityId: const Value('k1'), createdAt: now, updatedAt: now));
      await db.scriptsDao.insertScript(ScriptsCompanion.insert(
          id: 'sc1', name: 'Uptime report', source: source, createdAt: now, updatedAt: now));
      return (await db.scriptsDao.getById('sc1'))!;
    }

    ProviderContainer container(
        {required ScriptConnector person, required ScriptConnector nobody, bool pro = true, bool dangerCheck = true}) {
      final c = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        dangerousCommandProtectionProvider.overrideWith((ref) => dangerCheck),
        isProProvider.overrideWith((ref) => _Pro(pro)),
        isAppLockedProvider.overrideWith((ref) => _Lock()),
        dbReadyProvider.overrideWithValue(true),
        treeDatabaseProvider.overrideWithValue(db),
        scriptHostsProvider.overrideWithValue(TestHosts([kWeb])),
        scriptConnectorProvider.overrideWithValue(person),
        scriptUnattendedConnectorProvider.overrideWithValue(nobody),
      ]);
      addTearDown(c.dispose);
      return c;
    }

    WorkflowStep stepFor(SavedScript script,
            {String? seen,
            bool flaggedAllowed = false,
            String? plan,
            DateTime? at,
            String? device,
            List<String>? steps,
            String? sequence,
            List<String> ticked = const [],
            bool varies = false}) =>
        WorkflowStep(
        id: 's1',
        type: WorkflowStepType.script,
        scriptId: script.id,
        scriptName: script.name,
        scriptApproval: ScriptStepApproval(
            source: seen ?? scriptSourceMark(script.source),
            plan: plan,
            at: at,
            device: device,
            flaggedAllowed: flaggedAllowed,
            steps: steps,
            sequence: sequence,
            ticked: ticked,
            varies: varies),
        timeoutSeconds: 30);

    /// What its person approved, as lookAtScriptStepPlan keeps it, of the plan of [source] (the
    /// script's own, or another text standing for the plan it showed then): its steps, and with
    /// [tick] those of them the tick lets run.
    Future<WorkflowStep> approved(SavedScript script,
        {String? source, bool tick = false, bool varies = false, String? plan}) async {
      final p = await planScript(source ?? script.source, TestHosts([kWeb]));
      return stepFor(script,
          plan: plan ?? p.mark,
          flaggedAllowed: tick,
          steps: [...{for (final s in p.steps) s.mark}],
          sequence: p.sequenceMark,
          ticked: tick ? [...{for (final s in p.askedWhenReached) s.tickMark}] : const [],
          varies: varies);
    }

    test('with nobody there: signed in as an unattended run, its output and outcome in the log, its record kept',
        () async {
      final script = await keep(unattendedSource, keyAllowsUnattended: true);
      final shell = ScriptedShell()..onLine = (sh, line) => answerRun(sh, line, output: ' 10:02  up 3 days');
      shell.print(kPrompt);
      final nobody = TestConnector((_) async => shell);
      final person = _Unused();
      final c = container(person: person, nobody: nobody);
      final result = await runScriptStep(c.read, await approved(script), unattended: true);
      expect((result.success, result.error), (true, ''));
      expect(result.output, contains('up: 10:02  up 3 days'));
      expect((nobody.asked, person.asked), (1, 0), reason: "the unattended sign-in, never the person's");
      final record = (await db.scriptsDao.getRecords('sc1')).single;
      expect((record.endedAs, record.startedBy), ('ok', 'workflow'));
      expect((await db.scriptsDao.getById('sc1'))!.lastEndedAs, 'ok');
    });

    test("with nobody there, a host whose key is not allowed unattended runs: nothing opened, said as a Command step's",
        () async {
      final script = await keep(unattendedSource);
      final nobody = _Unused();
      final c = container(person: _Unused(), nobody: nobody);
      final result = await runScriptStep(c.read, await approved(script), unattended: true);
      expect(result.success, isFalse);
      expect(result.needsCredentials, isTrue);
      expect(result.error, en.automationSvcUnattendedNotEnabled('deploy key'));
      expect(nobody.asked, 0);
      // Kept as a record that never ran, refused by the app and said so (never the person's Cancel: a
      // security review), with the approval it was held to; not the script's last outcome.
      final refused = (await db.scriptsDao.getRecords('sc1')).single;
      expect(refused.endedAs, 'refused_key');
      expect((jsonDecode(refused.record) as Map)['ran_under'], isNotNull);
      expect((await db.scriptsDao.getById('sc1'))!.lastEndedAs, isNull);
      // With its person there, the same host is theirs to sign in to: the run goes.
      final shell = ScriptedShell()..onLine = (sh, line) => answerRun(sh, line, output: 'up');
      shell.print(kPrompt);
      final person = TestConnector((_) async => shell);
      final attended =
          await runScriptStep(container(person: person, nobody: _Unused()).read, await approved(script), unattended: false);
      expect(attended.success, isTrue);
      expect(person.asked, 1);
    });

    test('with nobody there, what the plan did not show is refused: nobody is asked', () async {
      // Its second command follows from what the first printed: the dry run typed another.
      final script = await keep("const s = await zest.session.open('h1');\n"
          "const r = await s.run('hostname', { timeoutMs: 5000 });\n"
          "await s.run('echo ' + r.output.trim(), { timeoutMs: 5000 });",
          keyAllowsUnattended: true);
      final shell = ScriptedShell()..onLine = (sh, line) => answerRun(sh, line, output: 'web-01-real');
      shell.print(kPrompt);
      final c = container(person: _Unused(), nobody: TestConnector((_) async => shell));
      final notices = <(String, String)>[];
      final result =
          await runScriptStep(c.read, await approved(script), unattended: true, notice: (title, body) => notices.add((title, body)));
      expect((result.success, result.stopsWorkflow, result.error), (false, true, en.wfScriptPlanStepsChanged('Uptime report')));
      expect(result.output, contains(en.wfScriptStepNotApprovedRefused('echo web-01-real', 'web-01')));
      expect(notices, [('Uptime report', en.wfScriptPlanStepsChanged('Uptime report'))]);
      expect(shell.typed.where((t) => t.contains('echo web-01-real')), isEmpty, reason: 'never typed');
    });

    test('a script edited since its plan was approved, or gone, or none chosen: stops the workflow, opens nothing',
        () async {
      final script = await keep(unattendedSource, keyAllowsUnattended: true);
      final nobody = _Unused();
      final person = _Unused();
      final c = container(person: person, nobody: nobody);
      for (final unattended in [true, false]) {
        final changed = await runScriptStep(c.read, stepFor(script, seen: scriptSourceMark('an older text')), unattended: unattended);
        expect((changed.success, changed.stopsWorkflow, changed.error), (false, true, en.wfScriptPlanNotSeen('Uptime report')));
      }
      final gone = await runScriptStep(c.read, stepFor(script).copyWith(scriptId: 'gone'), unattended: true);
      expect((gone.stopsWorkflow, gone.error), (true, en.wfScriptMissing('Uptime report')));
      final noSteps = await runScriptStep(c.read, stepFor(script), unattended: true);
      expect((noSteps.stopsWorkflow, noSteps.error), (true, en.wfScriptPlanNotSeen('Uptime report')),
          reason: 'an approval that names no steps, with nobody there');
      final none = await runScriptStep(c.read, const WorkflowStep(id: 's', type: WorkflowStepType.script), unattended: true);
      expect((none.stopsWorkflow, none.error), (true, en.wfScriptNotChosen));
      expect((nobody.asked, person.asked), (0, 0));
      expect(await db.scriptsDao.getRecords('sc1'), isEmpty, reason: 'nothing ran, not even a plan');
    });

    test("a security review: Cancel ends a running Script step at once, its sessions closed", () async {
      final script = await keep("const s = await zest.session.open('h1');\n"
          "await s.waitFor('never printed', { timeoutMs: 60000 });\n'late'",
          keyAllowsUnattended: true);
      final shell = ScriptedShell()..print(kPrompt);
      final c = container(person: _Unused(), nobody: TestConnector((_) async => shell));
      final token = CancellationToken();
      final clock = Stopwatch()..start();
      final step = runScriptStep(c.read, await approved(script), unattended: true, cancel: token);
      for (var i = 0; i < 100 && !shell.listened; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(shell.listened, isTrue, reason: 'the run is waiting in its session');
      token.cancel();
      final result = await step;
      expect(clock.elapsed, lessThan(const Duration(seconds: 10)), reason: 'not the 60 s of its wait');
      expect(result.success, isFalse);
      expect(shell.disconnected, isTrue, reason: 'its session closed');
      expect((await db.scriptsDao.getRecords('sc1')).single.endedAs, 'stopped');
    });

    // A security review: an approval with no plan's mark skipped the host boundary.
    test('an approval with no plan mark is a plan not seen: it stops the workflow, with a person there or not, and '
        'opens nothing', () async {
      final script = await keep(unattendedSource, keyAllowsUnattended: true);
      final nobody = _Unused();
      final person = _Unused();
      final c = container(person: person, nobody: nobody);
      final marked = await approved(script);
      final noMark = stepFor(script, steps: marked.scriptApproval!.steps);
      for (final unattended in [true, false]) {
        final r = await runScriptStep(c.read, noMark, unattended: unattended);
        expect((r.success, r.stopsWorkflow, r.error), (false, true, en.wfScriptPlanNotSeen('Uptime report')),
            reason: 'with nobody there: $unattended');
      }
      expect((nobody.asked, person.asked), (0, 0));
    });

    test('without Squeezed nothing runs', () async {
      final script = await keep(unattendedSource, keyAllowsUnattended: true);
      final nobody = _Unused();
      final c = container(person: _Unused(), nobody: nobody, pro: false);
      final result = await runScriptStep(c.read, stepFor(script), unattended: true);
      expect((result.success, result.error), (false, en.wfScriptNeedsSqueezed));
      expect(nobody.asked, 0);
    });

    test("the unattended sign-in is the app's, with nobody there", () async {
      final now = DateTime.utc(2026, 11, 23);
      await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
          id: 'h1', label: 'web-01', host: '192.0.2.11', createdAt: now, updatedAt: now));
      final sessions = _Sessions();
      await expectLater(SavedHostScriptConnector(db: db, sessions: sessions, unattended: true).connect(kWeb), throwsA(anything));
      expect(sessions.unattended, isTrue);
      await expectLater(SavedHostScriptConnector(db: db, sessions: sessions).connect(kWeb), throwsA(anything));
      expect(sessions.unattended, isFalse);
    });

    // Run with nobody there (5.0, step 5): a command the dangerous command check flags, and text with
    // an editing key (Ctrl+U) in it, each caught by the script so that it goes on.
    const flaggedSource = "const s = await zest.session.open('h1');\n"
        "await s.run('uptime', { timeoutMs: 5000 });\n"
        "for (const go of [() => s.run('rm -rf /home', { timeoutMs: 5000 }), () => s.send('old\\u0015new\\n')]) {\n"
        "  try { await go(); console.log('went'); } catch (e) { console.log(e.code); }\n"
        '}';

    test('with nobody there, what is flagged and text with editing keys are refused whatever the setting, and said '
        'in the log; with "Let these run when nobody is there" ticked, they go', () async {
      final script = await keep(flaggedSource, keyAllowsUnattended: true);
      ScriptedShell fresh() => ScriptedShell()
        ..onLine = ((sh, line) => answerRun(sh, line, output: 'up'))
        ..print(kPrompt);
      for (final dangerCheck in [true, false]) {
        final shell = fresh();
        final c = container(person: _Unused(), nobody: TestConnector((_) async => shell), dangerCheck: dangerCheck);
        final result = await runScriptStep(c.read, await approved(script), unattended: true);
        // The script went on past each: its own words for the refusals, each after the log's line.
        expect(result.output.split('\n').where((l) => l == 'refused'), hasLength(2), reason: 'the setting $dangerCheck');
        expect(result.output, contains(en.wfScriptFlaggedRefused('rm -rf /home', 'web-01')));
        expect(result.output, contains(en.wfScriptEditingKeysRefused(commandForQuestion('old\u0015new\n', max: 200), 'web-01')));
        expect(shell.typed.join(), contains('uptime'));
        expect(shell.typed.join(), isNot(contains('rm -rf')), reason: 'never typed');
        expect(shell.typed.join(), isNot(contains('old')));
      }
      final shell = fresh();
      final c = container(person: _Unused(), nobody: TestConnector((_) async => shell));
      final result = await runScriptStep(c.read, await approved(script, tick: true), unattended: true);
      expect(result.output.split('\n').where((l) => l == 'went'), hasLength(2));
      expect(result.output, isNot(contains(en.wfScriptFlaggedRefused('rm -rf /home', 'web-01'))));
      expect(shell.typed.join(), contains('rm -rf /home'));
      // The script changed since: the tick goes with the plan, and nothing runs until it is looked at.
      final again = fresh();
      final changed = await runScriptStep(
          container(person: _Unused(), nobody: TestConnector((_) async => again)).read,
          stepFor(script, seen: scriptSourceMark('an older text'), flaggedAllowed: true),
          unattended: true);
      expect((changed.stopsWorkflow, changed.error), (true, en.wfScriptPlanNotSeen('Uptime report')));
      expect(again.typed, isEmpty);
    });

    // Approved pieces typed otherwise make a line nobody approved: every step of today's plan was
    // among the approved ones, so a set of them let it run.
    test('a plan that leaves an approved piece out does not run, with nobody there or a person, the tick on',
        () async {
      final script = await keep("const s = await zest.session.open('h1');\nawait s.send('rm -rf *\\n');",
          keyAllowsUnattended: true);
      final step = await approved(script,
          source: "const s = await zest.session.open('h1');\nawait s.send('cd /var/tmp/build && ');\n"
              "await s.send('rm -rf *\\n');",
          tick: true);
      for (final unattended in [true, false]) {
        final shell = ScriptedShell()..print(kPrompt);
        final c = container(person: TestConnector((_) async => shell), nobody: TestConnector((_) async => shell));
        final r = await runScriptStep(c.read, step, unattended: unattended);
        expect((r.success, r.stopsWorkflow, r.error), (false, true, en.wfScriptPlanStepsChanged('Uptime report')),
            reason: 'with nobody there: $unattended');
        expect(shell.typed, isEmpty, reason: 'rm -rf * never typed in the home folder');
      }
    });

    test('the record notes the approval it ran under: its plan, when, on this device or not, the tick', () async {
      final script = await keep(unattendedSource, keyAllowsUnattended: true);
      final planned = await planScript(script.source, TestHosts([kWeb]));
      final when = DateTime.utc(2026, 11, 23, 21, 30);
      Future<Map<String, Object?>> ranUnder(WorkflowStep step) async {
        final shell = ScriptedShell()
          ..onLine = ((sh, line) => answerRun(sh, line, output: 'up'))
          ..print(kPrompt);
        final c = container(person: _Unused(), nobody: TestConnector((_) async => shell));
        // (Two runs can start in the same millisecond: only this one's record is left to read.)
        await db.scriptsDao.deleteRecordsOf('sc1');
        expect((await runScriptStep(c.read, step, unattended: true)).success, isTrue);
        final record = (await db.scriptsDao.getRecords('sc1')).single;
        return ((jsonDecode(record.record) as Map)['ran_under'] as Map).cast<String, Object?>();
      }

      final steps = [for (final s in planned.steps) s.mark];
      final sequence = planned.sequenceMark;
      expect(
          await ranUnder(
              stepFor(script, plan: planned.mark, at: when, device: scriptDeviceName(), steps: steps, sequence: sequence)),
          {
        'plan_sha256': planned.mark,
        'approved': '2026-11-23T21:30:00.000Z',
        'on_this_device': true,
        'flagged_allowed': false,
        'same_hosts': true,
      });
      expect(
          await ranUnder(stepFor(script,
              plan: planned.mark, at: when, device: 'another-pc', flaggedAllowed: true, steps: steps, sequence: sequence)),
          {
        'plan_sha256': planned.mark,
        'approved': '2026-11-23T21:30:00.000Z',
        'on_this_device': false,
        'flagged_allowed': true,
        'same_hosts': true,
      });
    });

    test('the hosts are the boundary: a plan that reaches other hosts than the one approved does not run, with a '
        'person there or not, said in the log and in a notice; one that types another date runs only where its person '
        "said its commands change from run to run (a security review)", () async {
      // Its command differs each day (the date it is), its host does not: approved when it typed another.
      final script = await keep("const s = await zest.session.open('h1');\n"
          "await s.run('echo ' + new Date().toISOString().slice(0, 10), { timeoutMs: 5000 });",
          keyAllowsUnattended: true);
      final planned = await planScript("const s = await zest.session.open('h1');\nawait s.run('echo 2026-01-01');", TestHosts([kWeb]));
      ScriptedShell fresh() => ScriptedShell()
        ..onLine = ((sh, line) => answerRun(sh, line, output: 'ok'))
        ..print(kPrompt);
      final approvedThen = "const s = await zest.session.open('h1');\nawait s.run('echo 2026-01-01');";
      final notices = <(String, String)>[];
      // (Two runs can start in the same millisecond: only this one's record is left to read.)
      await db.scriptsDao.deleteRecordsOf('sc1');
      final strict = fresh();
      final refusedDate = await runScriptStep(
          container(person: _Unused(), nobody: TestConnector((_) async => strict)).read,
          await approved(script, source: approvedThen, plan: planned.mark),
          unattended: true,
          notice: (title, body) => notices.add((title, body)));
      expect((refusedDate.success, refusedDate.stopsWorkflow, refusedDate.error),
          (false, true, en.wfScriptPlanStepsChanged('Uptime report')),
          reason: 'another date is a step its person never saw');
      expect(notices, [('Uptime report', en.wfScriptPlanStepsChanged('Uptime report'))]);
      expect(strict.typed, isEmpty, reason: 'nothing opened or typed');
      expect((await db.scriptsDao.getRecords('sc1')).single.endedAs, 'refused_steps', reason: 'review B5');
      final same = fresh();
      final ran = await runScriptStep(
          container(person: _Unused(), nobody: TestConnector((_) async => same)).read,
          await approved(script, source: approvedThen, plan: planned.mark, varies: true),
          unattended: true);
      expect(ran.success, isTrue, reason: 'another date, the same host, its commands said to vary');
      expect(same.typed.join(), contains('echo '));
      // Approved when the script reached another host (as when a group it reads lost one).
      final other = await planScript(
          script.source.replaceAll("'h1'", "'h2'"),
          TestHosts([kWeb, const ScriptHostInfo(id: 'h2', name: 'web-02', address: '192.168.10.12', port: 22, protocol: 'ssh', user: 'deploy')]));
      expect(other.mark, isNot(planned.mark));
      for (final unattended in [true, false]) {
        await db.scriptsDao.deleteRecordsOf('sc1');
        final shell = fresh();
        final notices = <(String, String)>[];
        final refused = await runScriptStep(
            container(person: TestConnector((_) async => shell), nobody: TestConnector((_) async => shell)).read,
            await approved(script, plan: other.mark, varies: true),
            unattended: unattended,
            ask: (_) async => true,
            notice: (title, body) => notices.add((title, body)));
        expect((refused.success, refused.stopsWorkflow, refused.error), (false, true, en.wfScriptPlanHostsChanged('Uptime report')),
            reason: 'with nobody there: $unattended');
        expect(notices, [('Uptime report', en.wfScriptPlanHostsChanged('Uptime report'))]);
        expect(shell.typed, isEmpty, reason: 'nothing opened or typed');
        final record = (await db.scriptsDao.getRecords('sc1')).single;
        expect(record.endedAs, 'refused_hosts', reason: 'review B5');
        expect(((jsonDecode(record.record) as Map)['ran_under'] as Map)['same_hosts'], isFalse);
      }
    });

    // A security review: with a person there only the hosts were held to, so a command the
    // approved plan never showed (the script's other branch, on another day) was typed with no question.
    test('with a person there too, a plan whose steps the approved one never showed does not run, said in the log '
        'and in a notice; one whose commands were said to vary runs', () async {
      final script = await keep("const s = await zest.session.open('h1');\n"
          "await s.run('echo ' + new Date().toISOString().slice(0, 10), { timeoutMs: 5000 });");
      final approvedThen = "const s = await zest.session.open('h1');\nawait s.run('echo 2026-01-01');";
      final planned = await planScript(approvedThen, TestHosts([kWeb]));
      ScriptedShell fresh() => ScriptedShell()
        ..onLine = ((sh, line) => answerRun(sh, line, output: 'ok'))
        ..print(kPrompt);
      var asked = 0;
      final notices = <(String, String)>[];
      final strict = fresh();
      final refused = await runScriptStep(
          container(person: TestConnector((_) async => strict), nobody: _Unused()).read,
          await approved(script, source: approvedThen, plan: planned.mark),
          unattended: false,
          ask: (_) async {
            asked++;
            return true;
          },
          notice: (title, body) => notices.add((title, body)));
      expect((refused.success, refused.stopsWorkflow, refused.error),
          (false, true, en.wfScriptPlanStepsChanged('Uptime report')),
          reason: 'another date is a step its person never saw');
      expect(notices, [('Uptime report', en.wfScriptPlanStepsChanged('Uptime report'))]);
      expect(strict.typed, isEmpty, reason: 'nothing opened or typed');
      expect(asked, 0, reason: 'nothing to ask about: nothing ran');
      expect((await db.scriptsDao.getRecords('sc1')).single.endedAs, 'refused_steps');
      final same = fresh();
      final ran = await runScriptStep(
          container(person: TestConnector((_) async => same), nobody: _Unused()).read,
          await approved(script, source: approvedThen, plan: planned.mark, varies: true),
          unattended: false,
          ask: (_) async => true);
      expect(ran.success, isTrue, reason: 'another date, the same host, its commands said to vary');
      expect(same.typed.join(), contains('echo '));
    });
  });

  group("a security review", () {
    late AppDatabase db;
    late SharedPreferences prefs;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      SharedPreferences.setMockInitialValues(const {});
      prefs = await SharedPreferences.getInstance();
    });
    tearDown(() => db.close());

    // On the 15th the person approves a plan that showed df -h (and a cleanup they ticked); on the
    // 1st, with nobody there, the script would delete the backups.
    test("a flagged step the approved plan never showed is refused with nobody there, the tick and the opt-in on or "
        'not; the ticked one still goes', () async {
      final now = DateTime.utc(2026, 11, 23);
      await db.into(db.identities).insert(IdentitiesCompanion.insert(
          id: 'k1', label: 'deploy key', username: 'deploy', authMethod: 'publicKey', createdAt: now,
          allowUnattended: const Value(true)));
      await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
          id: 'h1', label: 'web-01', host: '192.0.2.11', identityId: const Value('k1'), createdAt: now, updatedAt: now));
      String source(String first) => "const s = await zest.session.open('h1');\n"
          "for (const c of ['$first', 'rm -rf /var/cache']) {\n"
          "  try { await s.run(c, { timeoutMs: 5000 }); console.log('went: ' + c); } catch (e) { console.log(e.code + ': ' + c); }\n"
          '}';
      await db.scriptsDao.insertScript(ScriptsCompanion.insert(
          id: 'sc1', name: 'Backups', source: source('rm -rf ~/backups'), createdAt: now, updatedAt: now));
      final script = (await db.scriptsDao.getById('sc1'))!;
      final onThe15th = await planScript(source('df -h'), TestHosts([kWeb]));
      expect(onThe15th.askedWhenReached.map((s) => s.text), ['rm -rf /var/cache']);
      WorkflowStep step({required bool varies}) => WorkflowStep(
          id: 's1',
          type: WorkflowStepType.script,
          scriptId: 'sc1',
          scriptName: 'Backups',
          scriptApproval: ScriptStepApproval(
              source: scriptSourceMark(script.source),
              plan: onThe15th.mark,
              flaggedAllowed: true,
              steps: [for (final s in onThe15th.steps) s.mark],
              sequence: onThe15th.sequenceMark,
              ticked: [for (final s in onThe15th.askedWhenReached) s.tickMark],
              varies: varies),
          timeoutSeconds: 30);
      for (final varies in [false, true]) {
        final shell = ScriptedShell()
          ..onLine = ((sh, line) => answerRun(sh, line, output: 'ok'))
          ..print(kPrompt);
        final c = ProviderContainer(overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          dangerousCommandProtectionProvider.overrideWith((ref) => false),
          isProProvider.overrideWith((ref) => _Pro(true)),
          isAppLockedProvider.overrideWith((ref) => _Lock()),
          dbReadyProvider.overrideWithValue(true),
          treeDatabaseProvider.overrideWithValue(db),
          scriptHostsProvider.overrideWithValue(TestHosts([kWeb])),
          scriptConnectorProvider.overrideWithValue(_Unused()),
          scriptUnattendedConnectorProvider.overrideWithValue(TestConnector((_) async => shell)),
        ]);
        addTearDown(c.dispose);
        final result = await runScriptStep(c.read, step(varies: varies), unattended: true);
        expect(shell.typed.join(), isNot(contains('backups')), reason: 'never typed; the opt-in $varies');
        if (!varies) {
          // Today's plan holds a step the approved one did not: nothing runs.
          expect((result.success, result.stopsWorkflow, result.error), (false, true, en.wfScriptPlanStepsChanged('Backups')));
          expect(shell.typed, isEmpty);
        } else {
          // Its commands may vary: what is flagged goes only as ticked.
          expect(result.output, contains(en.wfScriptFlaggedRefused('rm -rf ~/backups', 'web-01')));
          expect(result.output, contains('went: rm -rf /var/cache'), reason: 'the ticked one');
          expect(shell.typed.join(), contains('rm -rf /var/cache'));
        }
      }
    });
  });

  // A security review: a secret typed with nobody there, only as ticked.
  test("with nobody there, a zest.secret is typed only where the tick covers that very step; said in the log where not",
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.utc(2026, 11, 23);
    await db.into(db.identities).insert(IdentitiesCompanion.insert(
        id: 'k1', label: 'deploy key', username: 'deploy', authMethod: 'publicKey', createdAt: now,
        allowUnattended: const Value(true)));
    await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
        id: 'h1', label: 'web-01', host: '192.0.2.11', identityId: const Value('k1'), createdAt: now, updatedAt: now));
    const source = "const s = await zest.session.open('h1');\nawait s.waitFor('\$ ');\n"
        "try { await s.send(zest.secret('db')); console.log('typed'); } catch (e) { console.log(e.code); }";
    await db.scriptsDao.insertScript(
        ScriptsCompanion.insert(id: 'sc1', name: 'Backups', source: source, createdAt: now, updatedAt: now));
    final plan = await planScript(source, TestHosts([kWeb]));
    expect(plan.askedWhenReached.single.secret, isTrue);
    WorkflowStep step({required bool tick}) => WorkflowStep(
        id: 's1',
        type: WorkflowStepType.script,
        scriptId: 'sc1',
        scriptName: 'Backups',
        scriptApproval: ScriptStepApproval(
            source: scriptSourceMark(source),
            plan: plan.mark,
            flaggedAllowed: tick,
            steps: [for (final s in plan.shown) s.mark],
            sequence: plan.sequenceMark,
            ticked: tick ? [for (final s in plan.askedWhenReached) s.tickMark] : const []),
        timeoutSeconds: 30);
    for (final tick in [false, true]) {
      final shell = ScriptedShell()..print(kPrompt);
      final c = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        isProProvider.overrideWith((ref) => _Pro(true)),
        isAppLockedProvider.overrideWith((ref) => _Lock()),
        dbReadyProvider.overrideWithValue(true),
        treeDatabaseProvider.overrideWithValue(db),
        scriptHostsProvider.overrideWithValue(TestHosts([kWeb])),
        scriptConnectorProvider.overrideWithValue(_Unused()),
        scriptUnattendedConnectorProvider.overrideWithValue(TestConnector((_) async => shell)),
        scriptSecretsProvider.overrideWithValue((name) async => name == 'db' ? 'hunter2-long' : null),
      ]);
      addTearDown(c.dispose);
      final result = await runScriptStep(c.read, step(tick: tick), unattended: true);
      if (tick) {
        expect(result.output, contains('typed'));
        expect(shell.typed, contains('hunter2-long\r'));
      } else {
        expect(result.output, contains(en.wfScriptSecretRefused('db', 'web-01')));
        expect(result.output, contains('refused'));
        expect(shell.typed.join(), isNot(contains('hunter2')));
      }
      expect(result.output, isNot(contains('hunter2')), reason: 'never in the log');
    }
  });

  group("a person's run", () {
    late AppDatabase db;
    late SharedPreferences prefs;
    late BuildContext at;
    late ProviderContainer container;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      SharedPreferences.setMockInitialValues(const {});
      prefs = await SharedPreferences.getInstance();
    });
    tearDown(() => db.close());

    Future<void> pumpApp(WidgetTester tester, {bool pro = true}) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        isProProvider.overrideWith((ref) => _Pro(pro)),
        isAppLockedProvider.overrideWith((ref) => _Lock()),
        dbReadyProvider.overrideWithValue(true),
        treeDatabaseProvider.overrideWithValue(db),
        workflowsDaoProvider.overrideWithValue(db.workflowsDao),
        scriptHostsProvider.overrideWithValue(TestHosts([kWeb])),
      ]);
      addTearDown(container.dispose);
      final router = GoRouter(routes: [
        GoRoute(path: '/', builder: (context, _) => Scaffold(body: Builder(builder: (context) {
              at = context;
              return const SizedBox.expand();
            }))),
        GoRoute(path: Routes.upgrade, builder: (context, _) => const Scaffold(body: Text('the upgrade page'))),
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
      await tester.pump();
    }

    Future<void> until(WidgetTester tester, Finder f) async {
      final end = DateTime.now().add(const Duration(seconds: 30));
      while (f.evaluate().isEmpty) {
        if (DateTime.now().isAfter(end)) fail('never shown: $f');
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<T> settled<T>(WidgetTester tester, Future<T> future) async {
      T? value;
      var done = false;
      future.then((v) {
        value = v;
        done = true;
      }).ignore();
      final end = DateTime.now().add(const Duration(seconds: 30));
      while (!done) {
        if (DateTime.now().isAfter(end)) fail('never ended');
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      return value as T;
    }

    Future<Workflow> saved(WidgetTester tester, String seen, {ScriptStepApproval? approval}) async {
      final now = DateTime.utc(2026, 11, 23);
      await tester.runAsync(() async {
        await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
            id: 'h1', label: 'web-01', host: '192.0.2.11', createdAt: now, updatedAt: now));
        await db.scriptsDao.insertScript(ScriptsCompanion.insert(
            id: 'sc1', name: 'Uptime report', source: "const s = await zest.session.open('h1');\nawait s.run('uptime');",
            createdAt: now, updatedAt: now));
      });
      final w = Workflow(id: 'w1', name: 'Nightly', createdAt: now, steps: [
        WorkflowStep(
            id: 's1', type: WorkflowStepType.script, scriptId: 'sc1', scriptName: 'Uptime report',
            scriptApproval: approval ?? ScriptStepApproval(source: seen)),
      ]);
      await settled(tester, container.read(workflowsProvider.notifier).addWorkflow(w));
      return w;
    }

    // A security review: the same script, its plan now reaching other hosts, was refused in a
    // person's run with no plan shown; B3: an approval with no plan's mark is a plan not seen.
    testWidgets("the same script whose plan now reaches other hosts, or an approval with no plan's mark: the plan is "
        'shown first', (tester) async {
      await pumpApp(tester);
      const source = "const s = await zest.session.open('h1');\nawait s.run('uptime');";
      for (final approval in [
        ScriptStepApproval(source: scriptSourceMark(source), plan: 'a plan of other hosts', steps: const []),
        ScriptStepApproval(source: scriptSourceMark(source), steps: const []),
      ]) {
        final w = await saved(tester, '', approval: approval);
        final ready = workflowReadyToRun(at, w);
        await until(tester, find.text(en.wfScriptPlanBody));
        await tester.tap(find.text(en.cancel));
        expect(await settled(tester, ready), isNull);
        await tester.runAsync(() => db.scriptsDao.deleteScript('sc1'));
        await tester.runAsync(() => db.delete(db.connections).go());
        await settled(tester, container.read(workflowsProvider.notifier).deleteWorkflow(w.id));
      }
      await tester.pumpWidget(const SizedBox());
    });

    // A security review: the same text and the same hosts, but a step its person never saw (the
    // script's other branch, on another day): the gate compared the hosts alone and showed nothing.
    testWidgets('the same script and hosts, its steps not the approved ones: the plan is shown first, unless its '
        'commands were said to vary', (tester) async {
      await pumpApp(tester);
      const source = "const s = await zest.session.open('h1');\nawait s.run('uptime');";
      final today = (await tester.runAsync(() => planScript(source, TestHosts([kWeb]))))!;
      final unseen = scriptStepMark('h1', 'echo on the first of the month', runs: true);
      for (final varies in [false, true]) {
        final w = await saved(tester, '',
            approval: ScriptStepApproval(
                source: scriptSourceMark(source), plan: today.mark, steps: [unseen], varies: varies));
        final ready = workflowReadyToRun(at, w);
        if (varies) {
          expect(await settled(tester, ready), isNotNull, reason: 'its commands change from run to run');
          expect(find.text(en.wfScriptPlanBody), findsNothing);
        } else {
          await until(tester, find.text(en.wfScriptPlanBody));
          await tester.tap(find.text(en.cancel));
          expect(await settled(tester, ready), isNull);
        }
        await tester.runAsync(() => db.scriptsDao.deleteScript('sc1'));
        await tester.runAsync(() => db.delete(db.connections).go());
        await settled(tester, container.read(workflowsProvider.notifier).deleteWorkflow(w.id));
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a script changed since its plan was approved shows the new plan first: Cancel runs nothing',
        (tester) async {
      await pumpApp(tester);
      final w = await saved(tester, scriptSourceMark('an older text'));
      final ready = workflowReadyToRun(at, w);
      await until(tester, find.text(en.wfScriptPlanBody));
      expect(find.text(en.wfScriptPlanApprove), findsOneWidget);
      await tester.tap(find.text(en.cancel));
      expect(await settled(tester, ready), isNull);
      expect(container.read(workflowsProvider).single.steps.single.scriptApproval!.source, scriptSourceMark('an older text'));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Approve: this run has it, and the saved workflow keeps it, so a schedule runs it too', (tester) async {
      await pumpApp(tester);
      final w = await saved(tester, scriptSourceMark('an older text'));
      final ready = workflowReadyToRun(at, w);
      await until(tester, find.text(en.wfScriptPlanApprove));
      await tester.tap(find.text(en.wfScriptPlanApprove));
      final now = (await tester.runAsync(() => db.scriptsDao.getById('sc1')))!;
      final mark = scriptSourceMark(now.source);
      expect((await settled(tester, ready))!.steps.single.scriptApproval!.source, mark);
      expect(container.read(workflowsProvider).single.steps.single.scriptApproval!.source, mark);
      final row = (await tester.runAsync(() => db.workflowsDao.getAll()))!.single;
      expect(row.stepsJson, contains(mark), reason: 'in the database');
      // Looked at: the next run asks nothing.
      final next = workflowReadyToRun(at, container.read(workflowsProvider).single);
      expect((await settled(tester, next))!.steps.single.scriptApproval!.source, mark);
      expect(find.text(en.wfScriptPlanBody), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('without Squeezed, the upgrade page, and nothing runs', (tester) async {
      await pumpApp(tester, pro: false);
      final w = await saved(tester, 'x');
      expect(await settled(tester, workflowReadyToRun(at, w)), isNull);
      await tester.pumpAndSettle();
      expect(find.text('the upgrade page'), findsOneWidget);
    });

    testWidgets('the editor: a script picked is shown as its plan first; changed since, it says so, with the plan',
        (tester) async {
      await pumpApp(tester);
      final w = await saved(tester, 'x');
      final controller = WorkflowEditController()..bind(w.copyWith(steps: const [WorkflowStep(id: 's1', type: WorkflowStepType.script)]));
      addTearDown(controller.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: SingleChildScrollView(
              child: AnimatedBuilder(
                animation: controller,
                builder: (_, _) => StepCard(
                    draft: controller.steps.first, controller: controller, stepNumber: 1, index: 0, connections: const []),
              ),
            ),
          ),
        ),
      ));
      controller.toggleExpanded('s1');
      await until(tester, find.byKey(const ValueKey('step-script-s1')));
      final draft = controller.steps.first;

      // Picked, then Cancel on its plan: the step stays without it.
      await tester.tap(find.byKey(const ValueKey('step-script-s1')));
      await until(tester, find.text('Uptime report'));
      await tester.tap(find.text('Uptime report').last);
      await until(tester, find.text(en.wfScriptPlanApprove));
      await tester.tap(find.text(en.cancel));
      await tester.pumpAndSettle();
      expect(draft.scriptId, isNull);

      // Picked again, Approve: the step keeps the script and the plan said yes to.
      await tester.tap(find.byKey(const ValueKey('step-script-s1')));
      await until(tester, find.text('Uptime report'));
      await tester.tap(find.text('Uptime report').last);
      await until(tester, find.text(en.wfScriptPlanApprove));
      await tester.tap(find.text(en.wfScriptPlanApprove));
      await tester.pumpAndSettle();
      final script = (await tester.runAsync(() => db.scriptsDao.getById('sc1')))!;
      expect((draft.scriptId, draft.scriptName, draft.scriptApproval!.source), ('sc1', 'Uptime report', scriptSourceMark(script.source)));
      expect(find.byKey(const ValueKey('step-script-changed')), findsNothing);

      // The script edited since: said on its row and in it, and Look at the plan takes the new one.
      await tester.runAsync(() => db.scriptsDao.updateScript(ScriptsCompanion(
          id: const Value('sc1'), source: const Value("zest.log('new')"), updatedAt: Value(DateTime.utc(2026, 11, 24)))));
      await until(tester, find.byKey(const ValueKey('step-script-changed')));
      expect(find.byKey(const ValueKey('step-plan-tag-s1')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('step-script-look')));
      await until(tester, find.text(en.wfScriptPlanApprove));
      await tester.tap(find.text(en.wfScriptPlanApprove));
      await tester.pumpAndSettle();
      expect(draft.scriptApproval!.source, scriptSourceMark("zest.log('new')"));
      expect(find.byKey(const ValueKey('step-plan-tag-s1')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    Future<SavedScript> keptToClean(WidgetTester tester) async {
      final now = DateTime.utc(2026, 11, 23);
      await tester.runAsync(() async {
        await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
            id: 'h1', label: 'web-01', host: '192.0.2.11', createdAt: now, updatedAt: now));
        await db.scriptsDao.insertScript(ScriptsCompanion.insert(
            id: 'sc2', name: 'Clean up', createdAt: now, updatedAt: now,
            source: "const s = await zest.session.open('h1');\nawait s.run('uptime');\nawait s.run('rm -rf /home');\n"
                "await s.send('old\\u0015new\\n');"));
      });
      return (await tester.runAsync(() => db.scriptsDao.getById('sc2')))!;
    }

    testWidgets("a Script step's plan: what is asked about when reached is listed with its tick, off at first, "
        'whatever the setting; Approve keeps the tick as set', (tester) async {
      await pumpApp(tester);
      container.read(dangerousCommandProtectionProvider.notifier).state = false;
      final script = await keptToClean(tester);

      var look = lookAtScriptStepPlan(at, script);
      await until(tester, find.byKey(const ValueKey('script-plan-flagged-allow')));
      expect(find.text(en.wfScriptPlanFlagged), findsOneWidget);
      final listed = find.byKey(const ValueKey('script-plan-flagged'));
      expect(find.descendant(of: listed, matching: find.textContaining('rm -rf /home', findRichText: true)), findsOneWidget);
      expect(find.descendant(of: listed, matching: find.textContaining('old', findRichText: true)), findsOneWidget);
      expect(find.descendant(of: listed, matching: find.textContaining('uptime', findRichText: true)), findsNothing);
      await tester.tap(find.text(en.cancel));
      expect(await settled(tester, look), isNull);

      look = lookAtScriptStepPlan(at, script);
      await until(tester, find.text(en.wfScriptPlanApprove));
      await tester.tap(find.text(en.wfScriptPlanApprove));
      final plain = (await settled(tester, look))!;
      expect((plain.source, plain.flaggedAllowed, plain.device), (scriptSourceMark(script.source), false, scriptDeviceName()));
      expect(plain.plan, isNotNull);
      expect(plain.at, isNotNull);
      final planned = await tester.runAsync(() => planScript(script.source, TestHosts([kWeb])));
      expect(plain.steps, [for (final s in planned!.steps) s.mark], reason: 'the steps it showed');
      expect(plain.ticked, isEmpty, reason: 'nothing ticked');
      expect(plain.varies, isFalse, reason: 'its commands not said to vary');

      look = lookAtScriptStepPlan(at, script);
      await until(tester, find.byKey(const ValueKey('script-plan-flagged-allow')));
      await tester.tap(find.byKey(const ValueKey('script-plan-flagged-allow')));
      await tester.pump();
      await tester.tap(find.text(en.wfScriptPlanApprove));
      final ticked = (await settled(tester, look))!;
      expect((ticked.flaggedAllowed, ticked.plan), (true, plain.plan), reason: 'the same plan, the tick set');
      expect(ticked.ticked, [for (final s in planned.askedWhenReached) s.mark], reason: 'the listed steps, and only those');

      look = lookAtScriptStepPlan(at, script);
      await until(tester, find.byKey(const ValueKey('script-plan-varies')));
      expect(find.text(en.wfScriptVariesAllow), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('script-plan-varies')));
      await tester.pump();
      await tester.tap(find.text(en.wfScriptPlanApprove));
      final varies = (await settled(tester, look))!;
      expect((varies.varies, varies.flaggedAllowed), (true, false));
      expect(varies.ticked, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the step card says flagged commands may run with nobody there; the script changed, that goes with '
        'the plan, and looking again sets it anew', (tester) async {
      await pumpApp(tester);
      final script = await keptToClean(tester);
      final now = DateTime.utc(2026, 11, 23);
      final w = Workflow(id: 'w2', name: 'Clean', createdAt: now, steps: [
        WorkflowStep(
            id: 's1', type: WorkflowStepType.script, scriptId: 'sc2', scriptName: 'Clean up',
            scriptApproval: ScriptStepApproval(source: scriptSourceMark(script.source), flaggedAllowed: true, varies: true)),
      ]);
      final controller = WorkflowEditController()..bind(w);
      addTearDown(controller.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: SingleChildScrollView(
              child: AnimatedBuilder(
                animation: controller,
                builder: (_, _) => StepCard(
                    draft: controller.steps.first, controller: controller, stepNumber: 1, index: 0, connections: const []),
              ),
            ),
          ),
        ),
      ));
      controller.toggleExpanded('s1');
      await until(tester, find.byKey(const ValueKey('step-script-flagged-allowed')));
      expect(find.text(en.wfScriptFlaggedAllowedNote), findsOneWidget);
      expect(find.text(en.wfScriptVariesNote), findsOneWidget, reason: "its commands said to vary (review B1)");

      // The script edited: its change is said, and the tick with the old plan is no more.
      await tester.runAsync(() => db.scriptsDao.updateScript(ScriptsCompanion(
          id: const Value('sc2'),
          source: const Value("const s = await zest.session.open('h1');\nawait s.run('rm -rf /home');"),
          updatedAt: Value(DateTime.utc(2026, 11, 24)))));
      await until(tester, find.byKey(const ValueKey('step-script-changed')));
      expect(find.byKey(const ValueKey('step-script-flagged-allowed')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('step-script-look')));
      await until(tester, find.byKey(const ValueKey('script-plan-flagged-allow')));
      await tester.tap(find.text(en.wfScriptPlanApprove));
      await tester.pumpAndSettle();
      final draft = controller.steps.first;
      expect(draft.scriptApproval!.flaggedAllowed, isFalse, reason: 'set anew, off');
      expect(draft.scriptApproval!.varies, isFalse, reason: 'set anew, off');
      expect(find.byKey(const ValueKey('step-script-flagged-allowed')), findsNothing);
      expect(find.byKey(const ValueKey('step-script-varies')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
