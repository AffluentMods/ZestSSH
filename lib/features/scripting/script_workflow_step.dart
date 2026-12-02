import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/features/scripting/saved_host_connector.dart' show keyNotAllowedUnattended;
import 'package:zestssh/features/scripting/saved_scripts.dart';
import 'package:zestssh/features/scripting/script_approvals.dart' show ScriptAsk, ScriptCommandQuestion;
import 'package:zestssh/features/scripting/script_plan.dart' show ScriptPlan, scriptStepMark;
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/features/scripting/script_runner.dart' show ScriptRunStatus;
import 'package:zestssh/features/scripting/script_runs.dart'
    show ScriptPlanRefused, ScriptRunOutcome, scriptUnattendedConnectorProvider;
import 'package:zestssh/features/scripting/script_service.dart';
import 'package:zestssh/features/scripting/widgets/script_run_panel.dart' show scriptEndedWords;
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/models/workflow.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/services/workflow_service.dart' show CancellationToken;
import 'package:zestssh/utils/hidden_characters.dart' show commandForQuestion;

/// A workflow's Script step (5.0, step 4): one of the person's kept scripts, run by its id through
/// [runKeptScript] (as the command palette's Run script runs one, with startedBy workflow), its
/// output and how it ended in the workflow's log as a Command step's are.
///
/// Held to the plan its person said yes to: the step keeps what they said yes to when they looked at
/// it (WorkflowStep.scriptApproval: shown when the step was added, and again once the script
/// changed); a script edited since does not run, from anywhere, until they look at the new plan
/// once. The hosts are the boundary (5.0, step 5): a run whose plan opens other hosts than the one
/// approved (a host joined or left a group the script reads) does not run either, said in the run's
/// log and in a notice ([notice]) that asks them to look at the plan; what its commands expand to
/// (a date, a time) may differ. Its record notes that approval (ScriptRanUnder: the plan's mark,
/// when, on this device or not, the tick). With nobody there (a schedule, a link, another app):
/// - it runs only where every host its plan opens is allowed unattended runs (the rule of a
///   Command step's sign-in, AutomationService.unattendedBlocked), checked before anything is
///   opened; and it signs in as such a run does, so a jump host's key, a password or a question
///   on the way stops it too;
/// - nothing is asked, and it sends only what the plan its person approved showed, in that order
///   (a security review: a command as written is not knowable before a run): where today's plan
///   types anything the approved one did not, leaves a piece of it out or types its pieces in
///   another order (ScriptPlan.sequenceMark: approved pieces in another order make a line nobody
///   approved), nothing runs; a step it reaches that its
///   plan did not show is refused. Either is said in the run's log and in a notice that asks them to
///   look at the plan, unless they ticked "Its commands change from run to run" with it; then
///   its steps may differ, on the approved hosts;
/// - what the dangerous command check flags (checked whatever the person's setting) and text with
///   editing keys are refused unless they ticked "Let these run when nobody is there" with the plan
///   (5.0, step 5), and then only the very steps listed next to that tick. Each refused that way is
///   said in the run's log.
///
/// With a person there (Run, Run on…), it too sends only the steps the approved plan showed, unless its
/// commands were said to vary (a security review: the plan is shown again before the run where
/// today's differs, and a run whose plan differs at its turn does not run); what is flagged is asked, as
/// in a run they started themselves.
Future<WorkflowStepResult> runScriptStep(
  T Function<T>(ProviderListenable<T> provider) read,
  WorkflowStep step, {
  required bool unattended,
  ScriptAsk? ask,
  void Function(String title, String body)? notice,
  CancellationToken? cancel,
}) async {
  WorkflowStepResult failed(String why, {bool stops = false, bool needsCredentials = false, String output = ''}) =>
      WorkflowStepResult(
        stepId: step.id,
        stepType: step.type,
        success: false,
        output: output,
        error: why,
        stopsWorkflow: stops,
        needsCredentials: needsCredentials,
      );

  if (!read(isProProvider)) return failed(gl10n.wfScriptNeedsSqueezed);
  final db = read(treeDatabaseProvider);
  final id = step.scriptId;
  if (id == null) return failed(gl10n.wfScriptNotChosen, stops: true);
  final script = await db.scriptsDao.getById(id);
  // Gone, or not what its person said yes to: the workflow is not the one they made, whatever
  // the step is set to do when it fails (as a step whose snippet is gone).
  // Its name as a run's log shows a host's: masked while a screen is recorded.
  if (script == null) return failed(gl10n.wfScriptMissing(Redactable.freeText(step.scriptName ?? '').display), stops: true);
  final approval = step.scriptApproval;
  // An approval with no plan's mark is a plan not seen, never one with no hosts to keep to (a
  // security review: such a step skipped the host boundary).
  if (approval == null || approval.source != scriptSourceMark(script.source) || approval.plan == null) {
    return failed(gl10n.wfScriptPlanNotSeen(Redactable.freeText(script.name).display), stops: true);
  }

  // With nobody there, an approval that names no steps (from before they were kept) is no
  // approval of what a run may send: its plan is looked at again first.
  final approvedSteps = approval.steps;
  if (unattended && approvedSteps == null) {
    return failed(gl10n.wfScriptPlanNotSeen(Redactable.freeText(script.name).display), stops: true);
  }
  final approved = {...?approvedSteps};
  final ticked = {...approval.ticked};

  String? keyNotAllowed;
  var hostsChanged = false;
  var stepsChanged = false;
  ScriptPlan? planned;
  final printed = <String>[];

  /// With nobody there: only what the person let run with nobody there, said in the log where not.
  Future<bool> nobodyThere(ScriptCommandQuestion q) async {
    final host = Redactable.host(q.hostName).display;
    final text = Redactable.freeText(commandForQuestion(q.text, max: 200)).display;
    switch (q.why) {
      case ScriptApprovalWhy.flagged:
        // The tick covers the steps listed next to it, each with what its line held before it as the
        // plan showed it, and nothing else that is flagged.
        if (approval.flaggedAllowed && ticked.contains(scriptStepMark(q.hostId, '${q.pending}${q.text}', runs: q.runs))) {
          return true;
        }
        printed.add(q.dangers.isNotEmpty ? gl10n.wfScriptFlaggedRefused(text, host) : gl10n.wfScriptEditingKeysRefused(text, host));
        return false;
      case ScriptApprovalWhy.secret:
        // Typed only where the tick lets that very step run.
        if (approval.flaggedAllowed && ticked.contains(scriptStepMark(q.hostId, q.text, runs: false, secret: true))) return true;
        printed.add(gl10n.wfScriptSecretRefused(Redactable.freeText(q.text).display, host));
        return false;
      case ScriptApprovalWhy.notInPlan when !q.opens:
        stepsChanged = true;
        printed.add(gl10n.wfScriptStepNotApprovedRefused(text, host));
        return false;
      default:
        return false;
    }
  }

  /// The approval a run of [plan] is held to, as its record notes it.
  ScriptRanUnder ranUnderOf(ScriptPlan? plan) => ScriptRanUnder(
        planMark: approval.plan,
        approvedAt: approval.at,
        onThisDevice: approval.device != null && approval.device!.isNotEmpty && approval.device == scriptDeviceName(),
        flaggedAllowed: approval.flaggedAllowed,
        sameHosts: plan?.mark == approval.plan,
        varies: approval.varies,
      );

  final ScriptRunOutcome outcome;
  void Function()? stopOnCancel;
  try {
    outcome = await runKeptScript(
      read,
      script,
      startedBy: ScriptStarter.workflow,
      timeout: Duration(seconds: step.timeoutSeconds),
      connector: unattended ? read(scriptUnattendedConnectorProvider) : null,
      // With nobody there, what is flagged is found whatever the setting: it is refused unless let run.
      checkDangers: unattended ? true : null,
      // Its person said yes to this plan when they last looked at it (the script is that text).
      approvePlan: (plan, _) async {
        planned = plan;
        // Refused by the app, said as that in the record with the approval it was held to (review B5).
        ScriptPlanRefused refused(String endedAs) => ScriptPlanRefused(endedAs, ranUnder: ranUnderOf(plan));
        // Other hosts than its person approved: nothing runs, with a person there or not.
        if (plan.mark != approval.plan) {
          hostsChanged = true;
          throw refused('refused_hosts');
        }
        // Only what its person approved, in that order (unless its commands may vary), with a person
        // there too: the run is held to today's plan, so today's plan must type what the approved one
        // did. The steps as a set are not enough: an approved piece left out, or pieces in another
        // order, make a line nobody approved. (An approval from before the sequence was kept has
        // none: its plan is looked at again before a run.)
        if (!approval.varies &&
            (plan.sequenceMark != approval.sequence ||
                (approvedSteps != null && plan.steps.any((s) => !approved.contains(s.mark))))) {
          stepsChanged = true;
          throw refused('refused_steps');
        }
        if (!unattended) return true;
        keyNotAllowed = (await keyNotAllowedUnattended(db, plan.hostIds))?.label;
        if (keyNotAllowed != null) throw refused('refused_key');
        return true;
      },
      ask: unattended ? nobodyThere : (ask ?? (_) async => false),
      onOutput: printed.add,
      onRunStarted: (record, stop) {
        // The workflow's Cancel stops the run there and then, its sessions closed (review B2).
        stopOnCancel = cancel?.onCancel(stop);
        record.ranUnder = ranUnderOf(planned);
      },
    );
  } on ScriptsNeedSqueezed {
    return failed(gl10n.wfScriptNeedsSqueezed);
  } finally {
    stopOnCancel?.call();
  }

  final output = printed.join('\n');
  if (hostsChanged) {
    final words = gl10n.wfScriptPlanHostsChanged(Redactable.freeText(script.name).display);
    notice?.call(Redactable.freeText(script.name).display, words);
    return failed(words, stops: true, output: output);
  }
  if (stepsChanged) {
    final words = gl10n.wfScriptPlanStepsChanged(Redactable.freeText(script.name).display);
    notice?.call(Redactable.freeText(script.name).display, words);
    return failed(words, stops: true, output: [output, words].where((s) => s.isNotEmpty).join('\n'));
  }
  final notAllowed = keyNotAllowed;
  if (notAllowed != null) {
    return failed(gl10n.automationSvcUnattendedNotEnabled(notAllowed), needsCredentials: true);
  }
  final result = outcome.result;
  final words = scriptEndedWords(gl10n, outcome.record.endedAs ?? 'error');
  if (result == null) return failed(words, output: output);
  if (result.status == ScriptRunStatus.ok) {
    return WorkflowStepResult(stepId: step.id, stepType: step.type, success: true, output: output);
  }
  final error = result.error;
  return failed(error == null ? words : '$words: $error', output: output);
}
