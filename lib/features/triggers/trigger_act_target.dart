import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:xterm/xterm.dart' show TypedText;
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/activity/activity_log.dart';
import 'package:zestssh/features/automation/workflow_run_gate.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/features/scripting/script_record.dart' show ScriptStarter;
import 'package:zestssh/features/scripting/script_service.dart';
import 'package:zestssh/features/snippets/run_snippet.dart';
import 'package:zestssh/features/snippets/state/snippet_usage_provider.dart';
import 'package:zestssh/features/triggers/trigger_action.dart';
import 'package:zestssh/features/triggers/trigger_actor.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/models/workflow.dart' show Workflow;
import 'package:zestssh/providers/automation_provider.dart' show automationServiceProvider;
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/snippet_providers.dart' show variablesToPrompt;
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/workflow_provider.dart';
import 'package:zestssh/router/router.dart' show routerProvider;
import 'package:zestssh/services/dangerous_command_service.dart';
import 'package:zestssh/services/local_program_failure.dart' show LocalProgramTrust;
import 'package:zestssh/ui/widgets/dangerous_command_dialog.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/utils/command_text.dart';
import 'package:zestssh/utils/error_kind.dart' show errorKind;
import 'package:zestssh/utils/hidden_characters.dart' show visibleCommand;
import 'package:zestssh/utils/logger.dart';

/// Asks whether a trigger that arrived from somewhere else may act on this
/// device (5.0): true for yes. (A provider, so that a test can answer in the
/// person's place.)
typedef TriggerActionConfirm = Future<bool> Function(CompiledTrigger trigger);

/// What [action] does, in [l10n]'s words, every character of a text shown as
/// what it is: the question's line, and the editor's.
String triggerActionWords(AppLocalizations l10n, ZestAction action, {String? name}) => switch (action.kind) {
      ZestActionKind.text => action.enter
          ? l10n.trgActTypesEnter(visibleCommand(action.text))
          : l10n.trgActTypes(visibleCommand(action.text)),
      ZestActionKind.snippet => l10n.trgActRunsSnippet(name ?? ''),
      ZestActionKind.script => l10n.trgActRunsScript(name ?? ''),
      ZestActionKind.workflow => l10n.trgActRunsWorkflow(name ?? ''),
      ZestActionKind.app => '',
    };

final triggerActionConfirmProvider = Provider<TriggerActionConfirm>((ref) {
  return (trigger) async {
    // Providers have no BuildContext of their own: the router's navigator
    // has one.
    final action = trigger.act?.action;
    if (action == null) return false;
    final name = await _nameOf(ref.read, action);
    // A snippet is shown by what it types, not its name alone: that is what
    // is agreed to.
    final snippet = action.kind == ZestActionKind.snippet ? await _snippetById(ref.read, action.id) : null;
    final changed = triggerAgreementRunsChanged(
      LocalProgramTrust(ref.read(sharedPreferencesProvider)).agreedAs(triggerActionTrustKey(trigger.id)),
      trigger.actFingerprint ?? '',
    );
    final ctx = ref.read(triggerActContextProvider)();
    if (ctx == null || !ctx.mounted) return false;
    final l10n = AppLocalizations.of(ctx)!;
    final yes = await ZestConfirmDialog.show(
      ctx,
      tone: ZestDialogTone.warning,
      title: l10n.trgActAskTitle,
      body: changed ? l10n.trgActAskChangedBody(trigger.name) : l10n.trgActAskBody(trigger.name),
      bullets: [
        l10n.trgActAskWatches(visibleCommand(trigger.regex.pattern)),
        triggerActionWords(l10n, action, name: name),
        if (snippet != null)
          ref.read(autoExecuteSnippetsProvider)
              ? l10n.trgActTypesEnter(visibleCommand(snippet.command))
              : l10n.trgActTypes(visibleCommand(snippet.command)),
      ],
      warning: l10n.trgActAskWarning,
      confirmLabel: l10n.trgActAskAllow,
      // Enter, or what was being typed as it came up, answers nothing.
      autofocusConfirm: false,
    );
    return yes == true;
  };
});

/// The name of what [action] runs (a snippet's, a script's, a workflow's),
/// or null.
Future<String?> _nameOf(T Function<T>(ProviderListenable<T> provider) read, ZestAction action) async {
  try {
    switch (action.kind) {
      case ZestActionKind.snippet:
        return (await _snippetById(read, action.id))?.label;
      case ZestActionKind.script:
        return (await read(treeDatabaseProvider).scriptsDao.getById(action.id))?.name;
      case ZestActionKind.workflow:
        return (await read(workflowsProvider.notifier).findLoaded(action.id))?.name;
      case ZestActionKind.text || ZestActionKind.app:
        return null;
    }
  } catch (_) {
    return null;
  }
}

/// The snippet [id]: the person's own (their Tree's), else the space's on
/// screen (a team's vault). Null where there is none.
Future<Snippet?> _snippetById(T Function<T>(ProviderListenable<T> provider) read, String id) async {
  final own = await read(treeDatabaseProvider).snippetsDao.getById(id);
  if (own != null) return own;
  return read(databaseProvider).snippetsDao.getById(id);
}

/// What [action] runs that is kept elsewhere, read now, for
/// [triggerAgreement]: a snippet's command and whether it asks first, a
/// workflow's steps with the commands they type. Null for an action that
/// holds all it does (a text, a script, whose plan is asked about at every
/// run).
Future<Object?> triggerActionRunsOf(T Function<T>(ProviderListenable<T> provider) read, ZestAction action) async {
  switch (action.kind) {
    case ZestActionKind.snippet:
      return _snippetRuns(await _snippetById(read, action.id));
    case ZestActionKind.workflow:
      // Once the list has been read: before it, every workflow would read as
      // gone, and what was agreed to would never match it again.
      return _workflowRuns(read, await read(workflowsProvider.notifier).findLoaded(action.id));
    case ZestActionKind.text || ZestActionKind.script || ZestActionKind.app:
      return null;
  }
}

Object _snippetRuns(Snippet? snippet) => snippet == null ? const ['gone'] : [snippet.command, snippet.confirmBeforeRun];

Future<Object> _workflowRuns(T Function<T>(ProviderListenable<T> provider) read, Workflow? workflow) async {
  if (workflow == null) return const ['gone'];
  final service = read(automationServiceProvider);
  return [
    for (final step in workflow.steps)
      [step.toJson(), for (final c in await workflowStepCommands(service, step)) c.runs],
  ];
}

/// Where a trigger's questions are asked: the router's navigator, the app's
/// screen in front. (A provider, so that a test can give its own.)
final triggerActContextProvider = Provider<BuildContext? Function()>((ref) => () {
      try {
        return ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
      } catch (_) {
        return null;
      }
    });

/// The app's way of running a trigger's action.
final triggerActTargetProvider = Provider<TriggerActTarget>((ref) => AppTriggerActTarget(ref));

class AppTriggerActTarget implements TriggerActTarget {
  AppTriggerActTarget(this._ref);

  final Ref _ref;

  /// The alerts already told, in this run of the app, that what they run needs Squeezed.
  final Set<String> _saidNeedsSqueezed = {};

  BuildContext? get _context {
    final ctx = _ref.read(triggerActContextProvider)();
    return ctx != null && ctx.mounted ? ctx : null;
  }

  @override
  bool get locked => _ref.read(isAppLockedProvider);

  LocalProgramTrust get _trust => LocalProgramTrust(_ref.read(sharedPreferencesProvider));

  @override
  Future<String> agreement(CompiledTrigger trigger) async =>
      triggerAgreement(trigger.actFingerprint!, await triggerActionRunsOf(_ref.read, trigger.act!.action!));

  @override
  bool agreed(CompiledTrigger trigger, String agreement) => _trust.agreed(triggerActionTrustKey(trigger.id), agreement);

  @override
  Future<void> agree(CompiledTrigger trigger, String agreement) => _trust.agree(triggerActionTrustKey(trigger.id), agreement);

  /// Whether what is about to run, [runs], is still what was agreed to.
  bool _stillAgreed(CompiledTrigger trigger, String agreement, Object runs) =>
      triggerAgreement(trigger.actFingerprint!, runs) == agreement;

  /// A script a trigger started, its plan open or its run going: one at a
  /// time, so that a host printing the line again cannot stack plan on plan.
  bool _scriptGoing = false;

  @override
  Future<bool> ask(CompiledTrigger trigger) => _ref.read(triggerActionConfirmProvider)(trigger);

  @override
  Future<TriggerActOutcome> run(
    CompiledTrigger trigger,
    ZestAction action, {
    required String sessionId,
    required String agreement,
    bool Function()? stillThere,
  }) async {
    if (locked) return TriggerActOutcome.refused;
    final sessions = _ref.read(activeSessionsProvider.notifier);
    switch (action.kind) {
      case ZestActionKind.text:
        if (sessions.typingTerminalOf(sessionId) == null) return TriggerActOutcome.failed;
        // The risky command check, as a snippet gets it.
        if (_ref.read(dangerousCommandProtectionProvider)) {
          final dangers = DangerousCommandService.checkFilled(action.text);
          if (dangers.isNotEmpty) {
            final ctx = _context;
            if (ctx == null || !ctx.mounted) return TriggerActOutcome.refused;
            final answer = await showDangerousCommandDialog(ctx, command: action.text, matches: dangers);
            if (answer.dontAskAgain) await _ref.read(settingsUpdaterProvider).setDangerousCommandProtection(false);
            if (!answer.proceed) return TriggerActOutcome.refused;
          }
        }
        // (The prompt it answers may be gone while it was asked about.)
        if (locked || (stillThere != null && !stillThere())) return TriggerActOutcome.refused;
        // Into this session alone (never on through a broadcast): the prompt
        // it answers is this session's.
        final typed = action.enter ? CommandText.entered(action.text) : CommandText.typed(action.text);
        return sessions.typeAsPerson(sessionId, TypedText(typed)) ? TriggerActOutcome.done : TriggerActOutcome.failed;

      case ZestActionKind.snippet:
        final Snippet? snippet;
        try {
          snippet = await _snippetById(_ref.read, action.id);
        } catch (e) {
          AppLogger.warning('Trigger: a snippet could not be read (${errorKind(e)})');
          return TriggerActOutcome.failed;
        }
        if (snippet == null) {
          say(trigger, TriggerActStop.gone);
          return TriggerActOutcome.failed;
        }
        // Changed since it was agreed to (a team-mate's edit, sync): not
        // typed; the next match asks again.
        if (!_stillAgreed(trigger, agreement, _snippetRuns(snippet))) return TriggerActOutcome.refused;
        // Values it asks for have nobody to give them; its defaults are used.
        if (variablesToPrompt(snippet.command).isNotEmpty) {
          say(trigger, TriggerActStop.needsValues);
          return TriggerActOutcome.refused;
        }
        if (sessions.typingTerminalOf(sessionId) == null) return TriggerActOutcome.failed;
        final ctx = _context;
        if (ctx == null || !ctx.mounted) return TriggerActOutcome.refused;
        final ready = await commandReadyToRunWith(
          ctx,
          _ref.read,
          command: snippet.command,
          label: snippet.label,
          confirmFirst: snippet.confirmBeforeRun,
        );
        if (ready == null || locked || (stillThere != null && !stillThere())) return TriggerActOutcome.refused;
        final typed =
            _ref.read(autoExecuteSnippetsProvider) ? CommandText.entered(ready.command) : CommandText.typed(ready.command);
        if (!sessions.typeAsPerson(sessionId, TypedText(typed))) return TriggerActOutcome.failed;
        _ref.read(snippetUsageProvider.notifier).recordRun(snippet.id);
        return TriggerActOutcome.done;

      case ZestActionKind.script:
        final SavedScript? script;
        try {
          script = await _ref.read(treeDatabaseProvider).scriptsDao.getById(action.id);
        } catch (e) {
          AppLogger.warning('Trigger: a script could not be read (${errorKind(e)})');
          return TriggerActOutcome.failed;
        }
        if (script == null) {
          say(trigger, TriggerActStop.gone);
          return TriggerActOutcome.failed;
        }
        // Without Squeezed it is said in a notice, not with the upgrade page over what the person
        // is doing at every match.
        if (!_ref.read(isProProvider)) {
          say(trigger, TriggerActStop.needsSqueezed);
          return TriggerActOutcome.refused;
        }
        final ctx = _context;
        if (ctx == null || !ctx.mounted || _scriptGoing) return TriggerActOutcome.refused;
        // Through its own run: Squeezed, its plan, its questions; waited for,
        // so the trigger runs it again only once this run is over.
        _scriptGoing = true;
        try {
          final outcome = await startScript(ctx, script, startedBy: ScriptStarter.alert, attachedSessionId: sessionId);
          return outcome?.result == null ? TriggerActOutcome.refused : TriggerActOutcome.done;
        } finally {
          _scriptGoing = false;
        }

      case ZestActionKind.workflow:
        final ctx = _context;
        if (ctx == null || !ctx.mounted) return TriggerActOutcome.refused;
        final l10n = AppLocalizations.of(ctx)!;
        // Asked first: in a team's space the list is the team's, and the workflow is not in it.
        final refused = workflowRunRefusal(_ref.read, l10n);
        if (refused != null) return TriggerActOutcome.refused;
        final workflow = await _ref.read(workflowsProvider.notifier).findLoaded(action.id);
        if (workflow == null) {
          say(trigger, TriggerActStop.gone);
          return TriggerActOutcome.failed;
        }
        if (!_stillAgreed(trigger, agreement, await _workflowRuns(_ref.read, workflow))) return TriggerActOutcome.refused;
        if (!_ref.read(isProProvider)) {
          say(trigger, TriggerActStop.needsSqueezed);
          return TriggerActOutcome.refused;
        }
        if (!ctx.mounted) return TriggerActOutcome.refused;
        // Through the questions a person's run asks.
        final ready = await workflowReadyToRun(ctx, workflow);
        if (ready == null || locked) return TriggerActOutcome.refused;
        unawaited(_ref.read(workflowsProvider.notifier).runWorkflow(workflow.id, thisRun: ready));
        return TriggerActOutcome.done;

      case ZestActionKind.app:
        return TriggerActOutcome.refused;
    }
  }

  @override
  void note(CompiledTrigger trigger, {required String? connectionId, required TriggerActOutcome outcome, required bool asked}) {
    final AppDatabase tree;
    try {
      tree = _ref.read(treeDatabaseProvider);
    } catch (_) {
      return; // (Locked: no log is open.)
    }
    unawaited(logActivity(
      tree,
      actor: ActivityActor.trigger,
      // The trigger by its name; never what it typed.
      actorName: trigger.name,
      hostId: connectionId,
      action: switch (trigger.act?.action?.kind) {
        ZestActionKind.snippet => 'snippet',
        ZestActionKind.script => 'run_script',
        ZestActionKind.workflow => 'workflow',
        _ => 'send',
      },
      approval: asked ? ActivityApproval.asked : ActivityApproval.none,
      outcome: switch (outcome) {
        TriggerActOutcome.done => 'ok',
        TriggerActOutcome.refused => 'refused',
        TriggerActOutcome.failed => 'failed',
      },
    ));
  }

  @override
  void say(CompiledTrigger trigger, TriggerActStop why) {
    final String body;
    switch (why) {
      case TriggerActStop.capped:
        body = gl10n.trgActStoppedCapped(trigger.act?.perMinute ?? 0);
      case TriggerActStop.gone:
        body = gl10n.trgActGone;
      case TriggerActStop.needsValues:
        body = gl10n.trgActNeedsValues;
      case TriggerActStop.needsSqueezed:
        // Once for each alert while ZestSSH runs: every match the cooldown lets through would say it again.
        if (!_saidNeedsSqueezed.add(trigger.id)) return;
        body = gl10n.trgActNeedsSqueezed;
      case TriggerActStop.notConnected:
        return;
    }
    try {
      _ref.read(notificationCenterProvider.notifier).warning(trigger.name, body: body, dismissAfter: const Duration(seconds: 10));
    } catch (_) {/* No notification center (a test without one). */}
  }
}
