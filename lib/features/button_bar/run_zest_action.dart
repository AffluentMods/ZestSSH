import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/automation/workflow_run_gate.dart';
import 'package:zestssh/features/button_bar/button_bar_providers.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/scripting/script_service.dart';
import 'package:zestssh/features/shortcuts/shortcut_words.dart';
import 'package:zestssh/features/snippets/run_snippet.dart';
import 'package:zestssh/features/snippets/state/snippet_usage_provider.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/workflow_provider.dart';
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/utils/command_text.dart';
import 'package:zestssh/utils/error_kind.dart' show errorKind;
import 'package:zestssh/utils/logger.dart';

/// Runs [action], a button's of a button bar or a key's that sends (5.0), for
/// the session [sessionId], each kind the way the app already runs it:
///
/// - a text is typed into the session as a snippet picked there is
///   ([typePickedSnippet]'s way: through its terminal, so a broadcast, its
///   line and its history see it), after the risky command check a snippet
///   gets (commandReadyToRun; the text goes as written, nothing in it taken
///   for a variable), with Enter after it where the action says so;
/// - a snippet runs as the palette and the Inspector run one ([runSnippetIn]:
///   its variables, the risky command check, its own question);
/// - a script runs through [startScript] (Squeezed, its plan, its questions);
/// - a workflow through the questions a person's run asks ([workflowReadyToRun]);
/// - one of the app's own actions through the screen in front
///   ([AppActionRunner]).
///
/// Nothing runs while ZestSSH is locked. What cannot run says why in a
/// notice, or to [onRefused] where one is given (a button pressed in a
/// terminal window of its own: the notice is that window's to show). True
/// where it ran or was handed on to run.
Future<bool> runZestAction(
  BuildContext context,
  WidgetRef ref,
  ZestAction action, {
  required String sessionId,
  void Function(String why)? onRefused,
}) async {
  if (ref.read(isAppLockedProvider)) return false;
  // Read before any await: the bar that asked may be gone by the time a
  // question is answered.
  final rootContext = Navigator.of(context, rootNavigator: true).context;
  final l10n = AppLocalizations.of(context)!;
  final container = ProviderScope.containerOf(context, listen: false);
  final sessions = container.read(activeSessionsProvider.notifier);

  void say(String text) {
    if (onRefused != null) return onRefused(text);
    if (rootContext.mounted) showTopSnackBar(rootContext, text, isWarning: true);
  }

  switch (action.kind) {
    case ZestActionKind.text:
      if (sessions.typingTerminalOf(sessionId) == null) {
        say(l10n.buttonBarNotConnected);
        return false;
      }
      final ready = await commandReadyToRun(rootContext, ref, command: action.text, literal: true);
      if (ready == null || container.read(isAppLockedProvider)) return false;
      // The session may have gone while the question was open.
      final terminal = sessions.typingTerminalOf(sessionId);
      if (terminal == null) {
        say(l10n.buttonBarNotConnected);
        return false;
      }
      terminal.textInput(action.enter ? CommandText.entered(ready.command) : CommandText.typed(ready.command));
      return true;

    case ZestActionKind.snippet:
      final snippet = await _snippetById(container, action.id);
      if (snippet == null) {
        say(l10n.buttonBarSnippetGone);
        return false;
      }
      final terminal = sessions.typingTerminalOf(sessionId);
      if (terminal == null) {
        say(l10n.buttonBarNotConnected);
        return false;
      }
      if (!rootContext.mounted) return false;
      final ran = await runSnippetIn(rootContext, ref, snippet, terminal,
          listOptions: listOptionsFrom(container.read(activeSessionsProvider)[sessionId]));
      if (ran) container.read(snippetUsageProvider.notifier).recordRun(snippet.id);
      return ran;

    case ZestActionKind.script:
      SavedScript? script;
      try {
        script = await container.read(treeDatabaseProvider).scriptsDao.getById(action.id);
      } catch (e) {
        AppLogger.warning('Button bar: a script could not be read (${errorKind(e)})');
      }
      if (script == null) {
        say(l10n.buttonBarScriptGone);
        return false;
      }
      if (!rootContext.mounted) return false;
      unawaited(startScript(rootContext, script, attachedSessionId: sessionId));
      return true;

    case ZestActionKind.workflow:
      // Asked first: in a team's space the list is the team's, and the workflow is not in it.
      final refused = workflowRunRefusal(container.read, l10n);
      if (refused != null) {
        say(refused);
        return false;
      }
      final workflow = await container.read(workflowsProvider.notifier).findLoaded(action.id);
      if (workflow == null) {
        say(l10n.buttonBarWorkflowGone);
        return false;
      }
      if (!container.read(isProProvider)) {
        if (rootContext.mounted) unawaited(GoRouter.of(rootContext).push<void>(Routes.upgrade));
        return false;
      }
      if (!rootContext.mounted) return false;
      final ready = await workflowReadyToRun(rootContext, workflow);
      if (ready == null || container.read(isAppLockedProvider)) return false;
      final name = Redactable.freeText(workflow.name).display;
      if (rootContext.mounted) {
        showTopSnackBar(rootContext, l10n.workflowListRunning(name), duration: const Duration(seconds: 2));
      }
      unawaited(container.read(workflowsProvider.notifier).runWorkflow(workflow.id, thisRun: ready).then((result) {
        if (!rootContext.mounted || result.cancelled) return;
        showTopSnackBar(
          rootContext,
          result.success ? l10n.buttonBarWorkflowDone(name) : l10n.buttonBarWorkflowFailed(name),
          isWarning: !result.success,
          duration: const Duration(seconds: 3),
        );
      }));
      return true;

    case ZestActionKind.app:
      final app = action.appAction!;
      if (container.read(appActionRunnerProvider).run(app, sessionId: sessionId)) return true;
      say(l10n.buttonBarActionUnavailable(shortcutName(l10n, app)));
      return false;
  }
}

/// The snippet [id]: the person's own (their Tree's), else the space's on
/// screen (a team's vault). Null where there is none.
Future<Snippet?> _snippetById(ProviderContainer container, String id) async {
  try {
    final own = await container.read(treeDatabaseProvider).snippetsDao.getById(id);
    if (own != null) return own;
    return await container.read(databaseProvider).snippetsDao.getById(id);
  } catch (e) {
    AppLogger.warning('Button bar: a snippet could not be read (${errorKind(e)})');
    return null;
  }
}
