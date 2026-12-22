import 'dart:async';
import 'package:zestssh/features/activity/activity_log.dart';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/database/tables/scripts.dart';
import 'package:zestssh/features/orchards/spaces.dart' show OrchardSpace;
import 'package:zestssh/features/scripting/crt_script_host.dart' show CrtDialogHandler;
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/features/scripting/saved_scripts.dart';
import 'package:zestssh/features/scripting/script_approvals.dart' show ScriptAsk;
import 'package:zestssh/features/scripting/ssh_script_host.dart' show ScriptConnector;
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/features/scripting/script_runs.dart';
import 'package:zestssh/features/scripting/widgets/crt_dialogs.dart';
import 'package:zestssh/features/scripting/widgets/script_dialogs.dart';
import 'package:zestssh/features/scripting/widgets/script_run_panel.dart';
import 'package:zestssh/features/scripting/script_runner.dart' show ScriptRunStatus;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/workflow.dart' show WorkflowEvent;
import 'package:zestssh/models/workflow_event.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/utils/type_name.dart';
import 'package:zestssh/utils/error_kind.dart' show errorKind;
import 'package:zestssh/utils/logger.dart';

/// Scripts as the person keeps and runs them from the app (5.0, step 3): the list, the records of
/// their last runs here, keeping one (Squeezed), and [startScript], the one way every place in the
/// app runs one. The page that lists and edits them waits for its approved mockup; nothing on
/// screen reaches this yet but the command palette's Run script.

/// The person's scripts (their Tree's), by name; none while ZestSSH is locked.
final savedScriptsProvider = StreamProvider<List<SavedScript>>((ref) {
  if (!ref.watch(dbReadyProvider)) return Stream.value(const []);
  return ref.watch(treeDatabaseProvider).scriptsDao.watchAll();
});

/// Each kept script's text mark (scriptSourceMark), by its id: what a workflow's Script step is
/// held to. Worked out once for each change of the list, not for each look at it.
final scriptMarksProvider = Provider<Map<String, String>>((ref) => {
      for (final s in ref.watch(savedScriptsProvider).valueOrNull ?? const <SavedScript>[])
        s.id: scriptSourceMark(s.source),
    });

/// The drafts AI apps proposed (5.0, step 5), newest first; none while ZestSSH is locked. A draft
/// never runs: the person saves it in the editor ([ScriptStore.keepDraft]) or deletes it.
final scriptDraftsProvider = StreamProvider<List<ScriptDraft>>((ref) {
  if (!ref.watch(dbReadyProvider)) return Stream.value(const []);
  return ref.watch(treeDatabaseProvider).scriptsDao.watchDrafts();
});

/// The records of a script's last runs on this device, newest first.
final scriptRecordsProvider = StreamProvider.family<List<KeptScriptRecord>, String>((ref, scriptId) {
  if (!ref.watch(dbReadyProvider)) return Stream.value(const []);
  return ref.watch(treeDatabaseProvider).scriptsDao.watchRecords(scriptId);
});

/// Keeping, changing or running a script without Squeezed: the app opens the upgrade page instead
/// ([startScript]); a caller that cannot is told so by this.
class ScriptsNeedSqueezed implements Exception, HasTypeName {
  const ScriptsNeedSqueezed();

  @override
  String get typeName => 'ScriptsNeedSqueezed';

  @override
  String toString() => 'ScriptsNeedSqueezed';
}

/// A script that is not one the app keeps: no name, or JavaScript the engine would not take.
class ScriptCannotBeKept implements Exception, HasTypeName {
  const ScriptCannotBeKept(this.why);

  /// name or source.
  final String why;

  @override
  String get typeName => 'ScriptCannotBeKept';

  @override
  String toString() => 'ScriptCannotBeKept($why)';
}

/// The person's scripts and their records here, as the app changes them. [read] is a provider's
/// `ref.read` or a screen's. Keeping and changing a script is Squeezed's ([ScriptsNeedSqueezed]);
/// deleting one, or its records, is anyone's (a person who left Squeezed can still clear them).
class ScriptStore {
  ScriptStore(this.read);

  final T Function<T>(ProviderListenable<T> provider) read;

  AppDatabase get _db => read(treeDatabaseProvider);

  void _needsSqueezed() {
    if (!read(isProProvider)) throw const ScriptsNeedSqueezed();
  }

  static ({String name, String? description, String? targets}) _checked(
      String name, String source, String? description, ScriptTargets targets) {
    final kept = name.trim();
    if (kept.isEmpty || kept.length > kScriptNameMax) throw const ScriptCannotBeKept('name');
    if (!scriptSourceFits(source)) throw const ScriptCannotBeKept('source');
    final about = description?.trim();
    return (
      name: kept,
      description: about == null || about.isEmpty
          ? null
          : (about.length > kScriptDescriptionMax ? about.substring(0, kScriptDescriptionMax) : about),
      targets: ScriptTargets.decode({'hosts': targets.hosts, 'group': targets.group}).encode(),
    );
  }

  /// Keeps a new script, and gives its id.
  Future<String> add({
    required String name,
    required String source,
    String? description,
    ScriptTargets targets = const ScriptTargets(),
  }) async {
    _needsSqueezed();
    final c = _checked(name, source, description, targets);
    final id = const Uuid().v4();
    final now = DateTime.now();
    await _db.scriptsDao.insertScript(ScriptsCompanion(
      id: Value(id),
      name: Value(c.name),
      source: Value(source),
      description: Value(c.description),
      targets: Value(c.targets),
      createdAt: Value(now),
      updatedAt: Value(now),
    ));
    return id;
  }

  /// Writes [id]'s name, JavaScript and description, and its hint where [targets] is given (left as
  /// it is otherwise): a change of it, which syncs.
  Future<void> change(
    String id, {
    required String name,
    required String source,
    String? description,
    ScriptTargets? targets,
  }) async {
    _needsSqueezed();
    final c = _checked(name, source, description, targets ?? const ScriptTargets());
    await _db.scriptsDao.updateScript(ScriptsCompanion(
      id: Value(id),
      name: Value(c.name),
      source: Value(source),
      description: Value(c.description),
      targets: targets == null ? const Value.absent() : Value(c.targets),
      updatedAt: Value(DateTime.now()),
    ));
  }

  /// Deletes [id] and its records here; the delete syncs.
  Future<void> delete(String id) => _db.scriptsDao.deleteScript(id);

  /// Sets which hosts [id] may reach (5.0, step 5.4); null: the hosts its plan names. A change of the
  /// script, which syncs. Squeezed's, as changing a script is.
  Future<void> setScope(String id, HostScope? scope) async {
    _needsSqueezed();
    await _db.scriptsDao.updateScript(ScriptsCompanion(
      id: Value(id),
      scope: Value(scope?.encode()),
      updatedAt: Value(DateTime.now()),
    ));
  }

  /// Keeps the draft [draftId] as the person saved it in the editor ([name], [source] and the rest as
  /// they left them): from then on a kept script (synced, and run as any is, its plan shown first),
  /// and the draft goes. Squeezed's, as keeping any script is.
  Future<String> keepDraft(
    String draftId, {
    required String name,
    required String source,
    String? description,
    ScriptTargets targets = const ScriptTargets(),
  }) async {
    final id = await add(name: name, source: source, description: description, targets: targets);
    await _db.scriptsDao.deleteDraft(draftId);
    return id;
  }

  /// Deletes an AI app's draft: anyone's to do.
  Future<void> deleteDraft(String draftId) => _db.scriptsDao.deleteDraft(draftId);

  Future<void> deleteRecord(String recordId) => _db.scriptsDao.deleteRecord(recordId);

  Future<void> deleteRecordsOf(String scriptId) => _db.scriptsDao.deleteRecordsOf(scriptId);

  /// Keeps how a run of [scriptId] went: its record (the newest [kScriptRecordsKept] are kept,
  /// each cut to [kScriptRecordStoredMax]) and, where it [ran], on the script, its last outcome. A
  /// plan nobody ran (Cancel, or ZestSSH locked before Run) is a record that says so and by whom,
  /// and says nothing of whether the script works: the last outcome is the last run that started.
  /// Not a change of the script. Nothing is kept of a script that is gone meanwhile.
  Future<void> keepRun(String scriptId, ScriptRunRecord record, {required bool ran}) async {
    final dao = _db.scriptsDao;
    final script = await dao.getById(scriptId);
    if (script == null) return;
    final started = record.started;
    final ms = (record.ended ?? DateTime.now()).difference(started).inMilliseconds;
    final endedAs = record.endedAs ?? 'error';
    await dao.keepRecord(ScriptRecordsCompanion(
      id: Value(const Uuid().v4()),
      scriptId: Value(scriptId),
      startedAt: Value(started),
      endedAs: Value(endedAs),
      durationMs: Value(ms < 0 ? 0 : ms),
      startedBy: Value(record.toJson()['started_by'] as String),
      record: Value(storedRecordJson(record)),
    ));
    if (ran) await dao.noteLastRun(scriptId, endedAs: endedAs, at: started, ms: ms < 0 ? 0 : ms);
    // The one activity log (5.0, step 5.7): each call of a host, the first kScriptActivityCalls.
    final actor = record.starter == ScriptStarter.aiApp ? ActivityActor.aiApp : actorNow(ActivityActor.script);
    final planned = record.plan?.given == true ? ActivityApproval.plan : ActivityApproval.none;
    for (final c in record.calls.where((c) => c.hostId != null).take(kScriptActivityCalls)) {
      final asked = c.approval;
      await logActivity(
        _db,
        actor: actor,
        actorName: script.name,
        hostId: c.hostId,
        hostName: c.hostName,
        action: c.call.replaceFirst('session.', ''),
        command: c.sent,
        approval: asked == null ? (record.ranUnder != null ? ActivityApproval.plan : planned) : (asked.given ? ActivityApproval.asked : ActivityApproval.none),
        outcome: c.outcome == 'ok' ? 'ok' : (const {'refused', 'not_in_plan', 'out_of_scope', 'blocked'}.contains(c.outcome) ? 'refused' : 'failed'),
      );
    }
  }
}

/// The most of one run's calls the activity log notes.
const kScriptActivityCalls = 200;

/// [record] as a device keeps it: its JSON, and where that is over [kScriptRecordStoredMax], as
/// many of its first calls as fit, the rest counted in `calls_not_kept`.
String storedRecordJson(ScriptRunRecord record) {
  final json = record.toJson();
  final whole = jsonEncode(json);
  if (whole.length <= kScriptRecordStoredMax) return whole;
  final calls = json['calls'] as List;
  String withFirst(int n) => jsonEncode({...json, 'calls': calls.sublist(0, n), 'calls_not_kept': calls.length - n});
  // The most calls that fit, found by halves: a record of 10,000 calls is not written 10,000 times.
  var fits = 0, over = calls.length;
  while (over - fits > 1) {
    final mid = (fits + over) ~/ 2;
    if (withFirst(mid).length <= kScriptRecordStoredMax) {
      fits = mid;
    } else {
      over = mid;
    }
  }
  return withFirst(fits);
}

/// Why a script cannot run from here now, or null where it can: a run is on the person's own
/// hosts, so from Personal alone (as a workflow's).
String? scriptRunRefusal(T Function<T>(ProviderListenable<T> provider) read, AppLocalizations l10n) =>
    read(activeSpaceProvider) is OrchardSpace ? l10n.scriptRunTeamSpace : null;

/// What [script]'s hint names, as the person reads it: its hosts' and group's names, where they
/// are still saved. [within]: only those in that scope (an AI app's, which never learns the name of a
/// host or group outside it: a security review); a group only where the scope holds all of it.
Future<List<String>> scriptMeantFor(AppDatabase db, SavedScript script, {HostScope? within}) async {
  final targets = ScriptTargets.decode(script.targets);
  final out = <String>[];
  for (final id in targets.hosts) {
    final host = await db.connectionsDao.getById(id);
    if (host != null && (within == null || within.allows(host.id, host.groupId))) out.add(host.label);
  }
  final group = targets.group;
  final groupWithin = within == null ||
      within.kind == HostScopeKind.all ||
      (within.kind == HostScopeKind.groups && group != null && within.ids.contains(group));
  if (group != null && groupWithin) {
    final g = await db.connectionGroupsDao.getById(group);
    if (g != null) out.add(g.name);
  }
  return out;
}

/// Runs the kept [script] on the person's saved hosts, as [runScriptOnSavedHosts] does, and keeps
/// how it went here: its record, and where it ran, its last outcome ([ScriptStore.keepRun]). What
/// every place that runs a kept script goes through: [startScript] (a person's run, with its plan
/// and panel) and a workflow's Script step (script_workflow_step.dart: its output in the workflow's
/// log). Without Squeezed, nothing runs: [ScriptsNeedSqueezed].
Future<ScriptRunOutcome> runKeptScript(
  T Function<T>(ProviderListenable<T> provider) read,
  SavedScript script, {
  required ScriptPlanAsk approvePlan,
  required ScriptAsk ask,
  ScriptStarter startedBy = ScriptStarter.person,
  bool? checkDangers,
  ScriptConnector? connector,
  Duration timeout = const Duration(minutes: 5),
  void Function(String line)? onOutput,
  void Function(ScriptRunRecord record, void Function() stop)? onRunStarted,
  HostScope Function()? outerScope,
  String? attachedSessionId,
  CrtDialogHandler? crtDialogs,
}) async {
  if (!read(isProProvider)) throw const ScriptsNeedSqueezed();
  final outcome = await runScriptOnSavedHosts(
    read,
    script.source,
    startedBy: startedBy,
    timeout: timeout,
    checkDangers: checkDangers,
    connector: connector,
    approvePlan: approvePlan,
    ask: ask,
    onOutput: onOutput,
    onRunStarted: onRunStarted,
    // Its own scope, where its person set one; else the hosts its plan names.
    scope: script.scope == null ? null : HostScope.decode(script.scope),
    outerScope: outerScope,
    attachedSessionId: attachedSessionId,
    crtDialogs: crtDialogs,
  );
  // Another script had its session: it never started, and there is nothing to keep of it.
  if (outcome.record.endedAs == kScriptSessionBusy) return outcome;
  // A script that ran and failed is an event (5.0, step 5.5), of the first host its plan opened.
  final result = outcome.result;
  if (result != null && result.status != ScriptRunStatus.ok) {
    WorkflowEvents.fire(WorkflowEventData(WorkflowEvent.commandFailed, hostId: outcome.plan?.hostIds.firstOrNull));
  }
  try {
    await ScriptStore(read).keepRun(script.id, outcome.record, ran: outcome.result != null);
  } catch (e) {
    // ZestSSH locked meanwhile (the database closed): nothing to keep it in. Anything else is said, by
    // its kind (a security review: every failure was swallowed).
    if (read(dbReadyProvider)) AppLogger.warning('Scripts: a run\'s record was not kept (${errorKind(e)})');
  }
  return outcome;
}

/// Runs [script] as the app runs every script: without Squeezed, the upgrade page opens instead;
/// in a team's space it says it runs from Personal. Then its dry run's plan (with what it is meant
/// for), Run or Cancel; the run in a panel with its output and Stop (a sheet on a phone), each
/// question as step 2 asks it; then its record and last outcome kept here. [startedBy]: an AI
/// app's run asks before every command and each host. Gives how it went, or null where it did
/// not start.
Future<ScriptRunOutcome?> startScript(
  BuildContext context,
  SavedScript script, {
  ScriptStarter startedBy = ScriptStarter.person,
  Duration timeout = const Duration(minutes: 5),
  String? attachedSessionId,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final read = container.read;
  final l10n = AppLocalizations.of(context)!;
  if (!read(isProProvider)) {
    unawaited(GoRouter.of(context).push<void>(Routes.upgrade));
    return null;
  }
  final refused = scriptRunRefusal(read, l10n);
  if (refused != null) {
    showTopSnackBar(context, refused, isWarning: true);
    return null;
  }
  // Read once: what started it may be gone by the time a question is answered.
  final navigator = Navigator.of(context, rootNavigator: true);
  final meantFor = await scriptMeantFor(read(treeDatabaseProvider), script);
  final panel = ScriptRunPanelController(name: script.name);
  ScriptRunRecord? started;
  // The script's own dialogs, for the person who started it.
  final dialogs = startedBy == ScriptStarter.person ? AppCrtDialogs(navigator, scriptName: script.name) : null;
  final ScriptRunOutcome outcome;
  try {
    outcome = await runKeptScript(
      read,
      script,
      startedBy: startedBy,
      timeout: timeout,
      attachedSessionId: attachedSessionId,
      crtDialogs: dialogs,
      approvePlan: (plan, takenBack) =>
          navigator.mounted ? showScriptPlan(navigator.context, plan, closeWhen: takenBack, meantFor: meantFor) : Future.value(false),
      ask: (q) => navigator.mounted ? showScriptCommandQuestion(navigator.context, q) : Future.value(null),
      onOutput: panel.add,
      onRunStarted: (record, stop) {
        started = record;
        dialogs?.stop = stop;
        panel.start(record, stop);
        if (navigator.mounted) unawaited(showScriptRunPanel(navigator.context, panel));
      },
    );
  } catch (_) {
    // The run threw after its panel opened: the panel says it ended (as an error), and its clock
    // stops; it does not go on saying the script runs, with a Stop that stops nothing.
    final record = started;
    if (record != null) panel.end(record);
    rethrow;
  }
  panel.end(outcome.record);
  if (outcome.record.endedAs == kScriptSessionBusy && navigator.mounted) {
    showTopSnackBar(navigator.context, l10n.scriptSessionBusy, isWarning: true);
  }
  return outcome;
}
