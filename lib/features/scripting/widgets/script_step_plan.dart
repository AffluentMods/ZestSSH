import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/database/database.dart' show SavedScript;
import 'package:zestssh/features/scripting/saved_scripts.dart';
import 'package:zestssh/features/scripting/script_plan.dart';
import 'package:zestssh/features/scripting/script_runs.dart';
import 'package:zestssh/features/scripting/script_service.dart';
import 'package:zestssh/features/scripting/widgets/script_dialogs.dart';
import 'package:zestssh/models/workflow.dart' show ScriptStepApproval;
import 'package:zestssh/providers/core_providers.dart';

/// [script]'s plan, as its person says yes to it for a workflow's Script step (5.0, steps 4 and 5):
/// when the step gets the script, and again once the script changed (the step card's Look at the
/// plan, or a person's run of the workflow). Its dry run on the person's own hosts, every step the
/// dangerous command check flags marked whatever their setting (a run with nobody there refuses
/// those unless they tick "Let these run when nobody is there"), in the plan's dialog with Approve
/// and Cancel ([showScriptStepPlan]). Gives what they said yes to (the script's text, the plan,
/// when, on this device, the ticks, the steps it showed), or null for Cancel.
Future<ScriptStepApproval?> lookAtScriptStepPlan(BuildContext context, SavedScript script) async {
  final read = ProviderScope.containerOf(context, listen: false).read;
  // Read once: what asked may be gone by the time the plan is ready.
  final navigator = Navigator.of(context, rootNavigator: true);
  final source = script.source;
  final meantFor = await scriptMeantFor(read(treeDatabaseProvider), script);
  final plan = await planScript(source, read(scriptHostsProvider));
  if (!navigator.mounted) return null;
  final answer = await showScriptStepPlan(navigator.context, plan, meantFor: meantFor);
  if (answer == null) return null;
  return ScriptStepApproval(
    source: scriptSourceMark(source),
    plan: plan.mark,
    at: DateTime.now(),
    device: scriptDeviceName(),
    flaggedAllowed: answer.flaggedAllowed,
    // The steps shown (C3: not those only counted), and of them those the tick let run (a
    // security review).
    steps: [...{for (final s in plan.shown) s.mark}],
    // What it types, in order: a later run is held to this very sequence.
    sequence: plan.sequenceMark,
    ticked: answer.flaggedAllowed ? [...{for (final s in plan.askedWhenReached) s.tickMark}] : const [],
    varies: answer.varies,
  );
}
