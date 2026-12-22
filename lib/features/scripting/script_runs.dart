import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/features/scripting/crt_layer.dart';
import 'package:zestssh/features/scripting/crt_script_host.dart';
import 'package:zestssh/features/scripting/script_file_grant.dart';
import 'package:zestssh/features/scripting/script_language.dart';
import 'package:zestssh/features/scripting/script_secrets.dart';
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/features/scripting/saved_host_connector.dart';
import 'package:zestssh/features/scripting/script_approvals.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_plan.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/error_kind.dart' show errorKind;
import 'package:zestssh/utils/type_name.dart' show HasTypeName;

/// Script runs started from the app (5.0, step 2), each as the person approves it: its dry run's
/// plan first ([planScript]), Run or Cancel, then the run itself, whose questions are asked as
/// [ScriptApprovals] has them, and whose record ([ScriptRunRecord]) is kept for whoever started it.
/// Started from Scripts, a button bar's button and an alert that runs a script (startScript,
/// script_service.dart), by an AI app's run_script (mcp_service.dart), by a workflow's Script step
/// (script_workflow_step.dart) and by the developer's command (dev_run_script.dart).
///
/// ZestSSH locking stops every run, as it takes back MCP's questions: its questions are answered
/// No, the plan waiting for an answer is taken back, and its record says it ended as locked. A
/// locked ZestSSH starts none.

/// How a run went: its record, its plan where it had one, and its result where it ran.
class ScriptRunOutcome {
  const ScriptRunOutcome(this.record, {this.plan, this.result});

  final ScriptRunRecord record;
  final ScriptPlan? plan;

  /// Null where it never ran: the plan was cancelled, or ZestSSH was (or became) locked first.
  final ScriptRunResult? result;
}

/// A plan the app refuses before the run, not the person (a security review): thrown by
/// a [ScriptPlanAsk], it ends the record as [endedAs] (refused_hosts, refused_steps, refused_key), never
/// as their Cancel, noting the approval it was held to ([ranUnder]).
class ScriptPlanRefused implements Exception, HasTypeName {
  const ScriptPlanRefused(this.endedAs, {this.ranUnder});

  final String endedAs;
  final ScriptRanUnder? ranUnder;

  @override
  String get typeName => 'ScriptPlanRefused';

  @override
  String toString() => 'ScriptPlanRefused: $endedAs';
}

/// Asks the person about [plan] before the run: true for Run. [takenBack] completes when the
/// question is over without an answer (ZestSSH locked): the question closes itself then.
typedef ScriptPlanAsk = Future<bool> Function(ScriptPlan plan, Future<void> takenBack);

/// The runs going now.
class ScriptRuns {
  ScriptRuns({required this.isLocked, ScriptRunner? runner}) : _runner = runner ?? ScriptRunner();

  /// Whether ZestSSH is locked (or its database closed) now.
  final bool Function() isLocked;
  final ScriptRunner _runner;
  final _going = <_Going>{};

  /// How many runs are going (asking about their plan, or running).
  int get going => _going.length;

  /// Runs [source] on [hosts] through [connector], as the person approves it: [approvePlan] is
  /// asked with its dry run's plan, and [ask] with each question while it runs. A run started by an
  /// AI app ([startedBy]) asks before every command and before the first session on each host,
  /// whatever [askEveryCommand] says; one the person started, where [askEveryCommand] is true.
  /// [checkDangers]: the dangerous command check is on. [onRunStarted] is told once the run
  /// itself starts (the plan said Run), with its record as it fills and what stops it.
  Future<ScriptRunOutcome> run(
    String source, {
    required ScriptHostDirectory hosts,
    required ScriptConnector connector,
    required ScriptPlanAsk approvePlan,
    required ScriptAsk ask,
    ScriptStarter startedBy = ScriptStarter.person,
    bool? askEveryCommand,
    bool checkDangers = true,
    Duration timeout = const Duration(minutes: 5),
    void Function(String line)? onOutput,
    void Function(ScriptRunRecord record, void Function() stop)? onRunStarted,
    HostScope? scope,
    HostScope Function()? outerScope,
    ScriptSecretOf? secrets,
    ShellService? attachedShell,
    ScriptHostInfo? attachedHost,
    bool Function(Uint8List bytes)? onAttachedSend,
    ScriptScreen Function()? attachedScreen,
    ScriptFileGrant? fileGrant,
    CrtDialogHandler? crtDialogs,
  }) async {
    // The hosts it may reach (5.0, step 5.4), before anything is asked: an AI app's ([outerScope], read
    // at every call), then the script's own ([scope]): the dry run reads them as the run will; the run
    // is held to the script's scope, or where it has none, to the hosts its plan names.
    final within = outerScope == null ? hosts : ScopedHostDirectory(hosts, outerScope);
    final planned = scope == null ? within : ScopedHostDirectory(within, () => scope);
    // A run an AI app started asks before every command and before each host is opened, whatever
    // its caller asks for (the second review: an AI app could otherwise turn its own questions off).
    final byAiApp = startedBy == ScriptStarter.aiApp;
    final every = byAiApp || (askEveryCommand ?? false);
    final record = ScriptRunRecord(source: source, starter: startedBy, askEveryCommand: every);
    if (isLocked()) {
      record.finish('locked');
      return ScriptRunOutcome(record);
    }
    // Two scripts typing into one session, each at the other's prompts, would mix what they type: the second
    // is not run.
    if (attachedShell != null && _going.any((g) => identical(g.attachedTo, attachedShell))) {
      record.finish(kScriptSessionBusy);
      return ScriptRunOutcome(record);
    }
    final going = _Going(record, attachedTo: attachedShell);
    _going.add(going);
    // The session on screen is the script's to use where the script's own hosts let it be: with none set, as
    // its person started it there; a host that is not saved, only where the script may use every host.
    Future<bool> attachedAllowed() async {
      final id = attachedHost?.id;
      if (outerScope == null && (scope == null || scope.kind == HostScopeKind.all)) return true;
      return (await planned.list()).any((h) => h.id == id);
    }

    try {
      final plan = await planScript(source, planned,
          runner: _runner,
          checkDangers: checkDangers,
          askEveryCommand: every,
          attachedHost: attachedHost,
          attachedAllowed: attachedAllowed,
          started: (dry) => going.run = dry);
      if (going.stopped || isLocked()) {
        record.finish('locked');
        return ScriptRunOutcome(record, plan: plan);
      }
      final asked = ScriptApprovalNote(ScriptApprovalWhy.plan, record.now());
      record.plan = asked;
      bool yes;
      String? refusedAs;
      try {
        yes = await approvePlan(plan, going.takenBack.future);
      } on ScriptPlanRefused catch (e) {
        yes = false;
        refusedAs = e.endedAs;
        if (e.ranUnder != null) record.ranUnder = e.ranUnder;
      } catch (e) {
        // What asked failed (never the person's answer): said by its kind, and the run ends as an error.
        AppLogger.warning('Scripts: the question about a plan failed (${errorKind(e)})');
        yes = false;
        refusedAs = 'error';
      }
      asked
        ..answered = record.now()
        ..answer = going.stopped
            ? ScriptApprovalAnswer.stopped
            : yes
                ? ScriptApprovalAnswer.yes
                : ScriptApprovalAnswer.no;
      if (going.stopped || isLocked()) {
        record.finish('locked');
        return ScriptRunOutcome(record, plan: plan);
      }
      if (!yes) {
        record.finish(refusedAs ?? 'cancelled');
        return ScriptRunOutcome(record, plan: plan);
      }
      // Held to the plan the person approved: what it did not show is asked about.
      final approvals = ScriptApprovals(
          ask: ask, askEveryCommand: every, askEveryOpen: byAiApp, checkDangers: checkDangers, plan: plan);
      final reach = ScopedHostDirectory(within, () => scope ?? HostScope.hosts(plan.hostIds));
      final slots = ScriptSessionSlots();
      final sshHost =
          SshScriptHost(
              hosts: reach, connector: connector, approvals: approvals, byAiApp: byAiApp, secrets: secrets, slots: slots);
      final lang = scriptLanguageOf(source) ?? ScriptLanguage.javascript;
      final usesCrt = attachedShell != null ||
          lang == ScriptLanguage.python ||
          lang == ScriptLanguage.jscript ||
          source.contains('crt.');
      final ScriptHost host = usesCrt
          ? CrtScriptHost(
              hosts: reach,
              connector: connector,
              inner: sshHost,
              approvals: approvals,
              attachedShell: attachedShell,
              attachedHost: attachedHost,
              onAttachedSend: onAttachedSend,
              attachedScreen: attachedScreen,
              attachedAllowed: attachedAllowed,
              fileGrant: fileGrant,
              // Shown to the person who started it, never for a run an AI app started.
              dialogs: startedBy == ScriptStarter.person ? crtDialogs : null,
              byAiApp: byAiApp,
              slots: slots,
            )
          : sshHost;
      going
        ..approvals = approvals
        ..run = _runner.start(source, host,
            timeout: timeout,
            onOutput: onOutput,
            record: record,
            extraPrelude: (usesCrt && lang != ScriptLanguage.python && lang != ScriptLanguage.jscript)
                ? crtApiLayer(includeJScript: false)
                : null,
            extraCalls: usesCrt ? kCrtCompatCallsByName : null,
            // A call that comes while ZestSSH is locked is refused (the lock also stops the run).
            blocked: () => isLocked() ? 'ZestSSH is locked.' : null);
      onRunStarted?.call(record, () => going.stop('stopped'));
      final result = await going.run!.done;
      return ScriptRunOutcome(record, plan: plan, result: result);
    } finally {
      _going.remove(going);
    }
  }

  /// Stops every run ([endedAs] in its record: locked, where ZestSSH locked): its questions are
  /// answered No, a plan waiting for an answer is taken back, and what it opened is closed.
  void stopAll({String endedAs = 'locked'}) {
    for (final g in _going.toList()) {
      g.stop(endedAs);
    }
  }
}

/// How the record of a run says it did not start: another script is using the session it was to run on.
const kScriptSessionBusy = 'session_busy';

class _Going {
  _Going(this.record, {this.attachedTo});

  /// The shell of the session on screen it was started on.
  final ShellService? attachedTo;

  final ScriptRunRecord record;
  final takenBack = Completer<void>();
  ScriptApprovals? approvals;
  ScriptRun? run;
  var stopped = false;

  void stop(String endedAs) {
    if (stopped) return;
    stopped = true;
    record.finish(endedAs);
    if (!takenBack.isCompleted) takenBack.complete();
    approvals?.stop();
    run?.stop();
  }
}

/// The app's script runs: stopped, every one, when ZestSSH locks or its database closes.
final scriptRunsProvider = Provider<ScriptRuns>((ref) {
  final runs = ScriptRuns(isLocked: () => ref.read(isAppLockedProvider) || !ref.read(dbReadyProvider));
  ref.listen<bool>(isAppLockedProvider, (_, locked) {
    if (locked) runs.stopAll();
  });
  ref.listen<bool>(dbReadyProvider, (_, ready) {
    if (!ready) runs.stopAll();
  });
  ref.onDispose(runs.stopAll);
  return runs;
});

/// The hosts a script run from the app reads: the person's own (Personal, [TreeScriptHosts]).
final scriptHostsProvider = Provider<ScriptHostDirectory>((ref) => TreeScriptHosts(ref.watch(treeDatabaseProvider)));

/// How a script run from the app signs in to them: as the app signs in ([SavedHostScriptConnector]).
final scriptConnectorProvider = Provider<ScriptConnector>((ref) =>
    SavedHostScriptConnector(db: ref.watch(treeDatabaseProvider), sessions: ref.watch(activeSessionsProvider.notifier)));

/// How a script run with nobody there signs in (a workflow's Script step from a schedule, a link or
/// another app): as such a run of a Command step does, only with keys allowed unattended runs, and
/// what it would ask anyone stops it.
final scriptUnattendedConnectorProvider = Provider<ScriptConnector>((ref) => SavedHostScriptConnector(
    db: ref.watch(treeDatabaseProvider), sessions: ref.watch(activeSessionsProvider.notifier), unattended: true));

/// Runs [source] on the person's saved hosts ([scriptHostsProvider], signed in as the app signs in,
/// [scriptConnectorProvider], or by [connector] where given), as [ScriptRuns.run] does. [read] is a
/// provider's `ref.read` or a screen's. The dangerous command check is as the person's setting has
/// it, where [checkDangers] does not say.
Future<ScriptRunOutcome> runScriptOnSavedHosts(
  T Function<T>(ProviderListenable<T> provider) read,
  String source, {
  required ScriptPlanAsk approvePlan,
  required ScriptAsk ask,
  ScriptStarter startedBy = ScriptStarter.person,
  bool? askEveryCommand,
  bool? checkDangers,
  ScriptConnector? connector,
  Duration timeout = const Duration(minutes: 5),
  void Function(String line)? onOutput,
  void Function(ScriptRunRecord record, void Function() stop)? onRunStarted,
  HostScope? scope,
  HostScope Function()? outerScope,
  String? attachedSessionId,
  CrtDialogHandler? crtDialogs,
}) {
  final runs = read(scriptRunsProvider);
  if (runs.isLocked()) {
    final record = ScriptRunRecord(source: source, starter: startedBy)..finish('locked');
    return Future.value(ScriptRunOutcome(record));
  }
  ShellService? attachedShell;
  ScriptHostInfo? attachedHost;
  bool Function(Uint8List bytes)? onAttachedSend;
  ScriptScreen Function()? attachedScreen;
  if (attachedSessionId != null) {
    final lang = scriptLanguageOf(source) ?? ScriptLanguage.javascript;
    final wantsCrt = lang == ScriptLanguage.python || lang == ScriptLanguage.jscript || source.contains('crt.');
    if (wantsCrt) {
      final active = read(activeSessionsProvider)[attachedSessionId];
      final shell = active?.session?.shell;
      if (active != null && shell != null) {
        attachedShell = shell;
        final terminal = active.session!.terminal;
        attachedScreen = () => ScriptScreen.of(terminal);
        attachedHost = ScriptHostInfo(
          id: active.connectionId ?? attachedSessionId,
          name: active.connectionLabel.isNotEmpty ? active.connectionLabel : (active.host ?? attachedSessionId),
          address: active.host ?? '',
          port: active.port ?? 22,
          protocol: 'ssh',
          user: active.username,
        );
        onAttachedSend = (bytes) => read(activeSessionsProvider.notifier).sendInput(attachedSessionId, bytes);
      }
    }
  }
  return runs.run(
    source,
    hosts: read(scriptHostsProvider),
    connector: connector ?? read(scriptConnectorProvider),
    approvePlan: approvePlan,
    ask: ask,
    startedBy: startedBy,
    askEveryCommand: askEveryCommand,
    checkDangers: checkDangers ?? read(dangerousCommandProtectionProvider),
    timeout: timeout,
    onOutput: onOutput,
    onRunStarted: onRunStarted,
    scope: scope,
    outerScope: outerScope,
    secrets: read(scriptSecretsProvider),
    attachedShell: attachedShell,
    attachedHost: attachedHost,
    onAttachedSend: onAttachedSend,
    attachedScreen: attachedScreen,
    crtDialogs: crtDialogs,
  );
}
