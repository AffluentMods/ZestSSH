import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/features/logon_actions/logon_actions.dart';
import 'package:zestssh/features/logon_actions/logon_run.dart';
import 'package:zestssh/features/logon_actions/logon_session.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/settings_providers.dart' show recordingModeProvider;
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/ui/screens/sharing/share_widgets.dart';
import 'package:zestssh/ui/widgets/copy_details_button.dart';
import 'package:zestssh/utils/error_report.dart';

/// What the strip says of [view], in [l10n]'s words. A wait's text, a text
/// sent and a saved password's name are masked in recording mode, as a
/// host's name is.
String logonStripText(AppLocalizations l10n, LogonRunView view) {
  final step = view.step;
  String shown(String text) => Redactable.command(text).display;
  String name(String text) => Redactable.keyName(text).display;
  switch (view.phase) {
    case LogonRunPhase.waiting:
      return l10n.logonWaiting(shown(step?.text ?? ''), view.secondsLeft ?? 0);
    case LogonRunPhase.sent:
      return switch (step?.kind) {
        LogonStepKind.password => l10n.logonSentPassword(name(step!.text)),
        LogonStepKind.send => l10n.logonSent(shown(step!.text)),
        _ => l10n.logonPressedEnter,
      };
    case LogonRunPhase.done:
      return l10n.logonDone;
    case LogonRunPhase.stopped:
      final text = switch (view.reason) {
        LogonStopReason.timeout => l10n.logonStoppedTimeout(shown(step?.text ?? ''), step?.timeoutSeconds ?? 0),
        LogonStopReason.byPerson || null => l10n.logonStoppedByPerson,
        LogonStopReason.locked => l10n.logonStoppedLocked,
        LogonStopReason.recording => l10n.logonStoppedRecording,
        LogonStopReason.stepUnusable => l10n.logonStoppedUnusable(view.index + 1),
        LogonStopReason.notConnected => l10n.logonStoppedNotConnected,
        LogonStopReason.nobodyToAsk => l10n.logonNotRunNobody,
        LogonStopReason.declined => l10n.logonNotRunDeclined,
        LogonStopReason.password => switch (view.password) {
            LogonPasswordTyped.missing => l10n.logonStoppedMissing(name(step?.text ?? '')),
            LogonPasswordTyped.ambiguous => l10n.logonStoppedAmbiguous(name(step?.text ?? '')),
            LogonPasswordTyped.team => l10n.logonStoppedTeam,
            LogonPasswordTyped.telnet => l10n.logonStoppedTelnet,
            LogonPasswordTyped.locked => l10n.logonStoppedLocked,
            LogonPasswordTyped.recording => l10n.logonStoppedRecording,
            _ => l10n.logonStoppedRefused,
          },
      };
      final code = view.code;
      return code == null ? text : ErrorCodes.withCode(text, code);
  }
}

/// The logon actions (5.0) of the session [sessionId], as they run: on a
/// computer a thin line under the session's header, on a phone above the
/// terminal. "Waiting for 'Password:' (12 s)", "Sent saved password 'db
/// admin'", "Logon actions done", or why they stopped, with its code, Copy
/// details and Run again. Stop ends them while they run. Nothing while none
/// ran since the session connected.
class LogonActionsStrip extends ConsumerWidget {
  const LogonActionsStrip({super.key, required this.sessionId});

  final String sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(logonRunViewProvider(sessionId));
    if (view == null) return const SizedBox.shrink();
    // (Masked texts follow recording mode as it changes.)
    ref.watch(recordingModeProvider);
    final l10n = AppLocalizations.of(context)!;
    final sessions = ref.read(activeSessionsProvider.notifier);
    final text = logonStripText(l10n, view);
    final code = view.code;
    final stopped = view.phase == LogonRunPhase.stopped;
    return ShareStateStrip(
      key: ValueKey('logon-strip-$sessionId'),
      icon: switch (view.phase) {
        LogonRunPhase.waiting => LucideIcons.hourglass,
        LogonRunPhase.sent => LucideIcons.keyboard,
        LogonRunPhase.done => LucideIcons.check,
        LogonRunPhase.stopped => code == null ? LucideIcons.stopCircle : LucideIcons.alertTriangle,
      },
      text: text,
      tone: stopped && code != null ? ShareStripTone.warning : ShareStripTone.neutral,
      actions: [
        if (view.running)
          shareButton(
            key: ValueKey('logon-stop-$sessionId'),
            label: l10n.logonStop,
            onPressed: () => sessions.stopLogonActions(sessionId),
            dense: true,
          ),
        if (stopped && code != null)
          CopyDetailsButton(
            key: ValueKey('logon-details-$sessionId'),
            detail: ErrorReport.build(what: text, where: 'Logon actions, as a session connected', details: view.details()),
          ),
        if (stopped)
          shareButton(
            key: ValueKey('logon-again-$sessionId'),
            label: l10n.logonRunAgain,
            onPressed: () => sessions.runLogonActionsAgain(sessionId),
            dense: true,
          ),
        if (stopped)
          shareButton(
            key: ValueKey('logon-dismiss-$sessionId'),
            label: l10n.logonDismiss,
            kind: ShareButtonKind.ghost,
            onPressed: () => sessions.dismissLogonActions(sessionId),
            dense: true,
          ),
      ],
    );
  }
}
