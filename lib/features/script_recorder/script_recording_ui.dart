import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/script_recorder/script_recordings.dart';
import 'package:zestssh/features/scripting/saved_scripts.dart' show kScriptDraftsKept;
import 'package:zestssh/features/scripting/script_service.dart' show ScriptStore;
import 'package:zestssh/features/scripting/widgets/scripts_view.dart' show DraftScriptPick, ScriptEditorPage;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/purchase_providers.dart' show isProProvider;
import 'package:zestssh/router/router.dart' show routerProvider;
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/theme/zest_typography.dart';
import 'package:zestssh/ui/screens/sharing/share_widgets.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';

/// Record as script (5.0), on screen: the session's menu, a phone's terminal menu and the command
/// palette start and stop it ([toggleScriptRecording]); a strip under the session's header says
/// it is on, with Stop and Discard ([ScriptRecordingStrip]); and the draft it became is shown as
/// it stops ([showRecordedDraft]). Keeping a script is Squeezed's: without it, Record as script
/// opens the upgrade page, as a script's Run does.

/// The menu's words for [sessionId]: Stop recording while it is recorded, else Record as script.
String scriptRecordingMenuLabel(AppLocalizations l10n, WidgetRef ref, String? sessionId) =>
    sessionId != null && ref.read(scriptRecordingsProvider.notifier).recording(sessionId)
        ? l10n.recordStopMenu
        : l10n.recordStart;

String _refusalText(AppLocalizations l10n, ScriptRecordingRefusal why) => switch (why) {
      ScriptRecordingRefusal.notHere => l10n.recordNotHere,
      ScriptRecordingRefusal.notConnected => l10n.recordNotConnected,
      ScriptRecordingRefusal.locked => l10n.recordLocked,
    };

/// Starts recording [sessionId], or where it is recorded, stops it and shows the draft.
Future<void> toggleScriptRecording(BuildContext context, WidgetRef ref, String? sessionId) async {
  if (sessionId == null) return;
  final recordings = ref.read(scriptRecordingsProvider.notifier);
  if (recordings.recording(sessionId)) return stopScriptRecording(context, ref, sessionId);
  final l10n = AppLocalizations.of(context)!;
  if (!ref.read(isProProvider)) {
    unawaited(GoRouter.of(context).push<void>(Routes.upgrade));
    return;
  }
  final why = await recordings.refusal(sessionId);
  if (!context.mounted) return;
  if (why != null) {
    showTopSnackBar(context, _refusalText(l10n, why), isWarning: true);
    return;
  }
  final started = await recordings.start(sessionId);
  if (started && context.mounted) showTopSnackBar(context, l10n.recordStarted, isInfo: true);
}

/// Stops recording [sessionId], keeps it as a draft and shows it.
Future<void> stopScriptRecording(BuildContext context, WidgetRef ref, String sessionId) async {
  final end = await ref.read(scriptRecordingsProvider.notifier).stop(sessionId);
  if (end == null || !context.mounted) return;
  await showScriptRecordingEnd(context, end);
}

/// What a recording became: the draft, or where nothing was typed, a word that says so.
Future<void> showScriptRecordingEnd(BuildContext context, ScriptRecordingEnd end) async {
  final l10n = AppLocalizations.of(context)!;
  if (end.source == null) {
    showTopSnackBar(context, l10n.recordNothing, isInfo: true);
    return;
  }
  await showRecordedDraft(context, end);
}

/// Told of a recording that ended by itself (its session ended, a cap): where it was kept, with
/// Open, which shows the draft.
void showScriptRecordingNotice(Ref ref, ScriptRecordingEnd end) {
  final context = ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
  if (context == null || !context.mounted) return;
  final l10n = AppLocalizations.of(context)!;
  if (end.source == null) return;
  final why = switch (end.reason) {
    ScriptRecordingEndReason.sessionEnded => l10n.recordEndedSession,
    ScriptRecordingEndReason.timeCap => l10n.recordEndedTime(kRecordingMaxTime.inMinutes),
    ScriptRecordingEndReason.lineCap => l10n.recordEndedLines(kRecordingMaxLines),
    ScriptRecordingEndReason.stopped => l10n.recordSaved,
  };
  showTopSnackBar(
    context,
    why,
    isInfo: true,
    duration: const Duration(seconds: 10),
    actionLabel: l10n.recordOpenDraft,
    onAction: () {
      final at = ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
      if (at != null && at.mounted) unawaited(showRecordedDraft(at, end));
    },
  );
}

/// The draft a recording became: what it is, its text to read and copy, and Delete. It never runs
/// from here: a draft is saved as a script in Scripts first, its plan shown before every run.
Future<void> showRecordedDraft(BuildContext context, ScriptRecordingEnd end) async {
  final l10n = AppLocalizations.of(context)!;
  final source = end.source ?? '';
  final container = ProviderScope.containerOf(context, listen: false);
  final draftId = end.draftId;
  void close() => Navigator.of(context, rootNavigator: true).pop();
  await ZestDialogShell.showModal<void>(
    context,
    size: ZestModalSize.large,
    tone: end.draftId == null ? ZestDialogTone.warning : ZestDialogTone.neutral,
    icon: LucideIcons.fileCode,
    title: draftId == null ? l10n.recordDraftNotKeptTitle : l10n.recordDraftTitle,
    subtitle: end.name,
    body: Column(
      key: const ValueKey('recorded-draft'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Not kept: why, in the dialog's one amber sentence.
        if (draftId == null)
          ZestCallout(end.draftsFull ? l10n.recordDraftsFull(kScriptDraftsKept) : l10n.recordDraftNotKept)
        else
          Text(l10n.recordDraftBody, style: TextStyle(fontSize: 13, height: 1.45, color: ZestTokens.textSecondary)),
        if (end.secrets > 0) ...[
          const SizedBox(height: 8),
          Text(
            l10n.recordDraftSecrets(end.secrets),
            key: const ValueKey('recorded-draft-secrets'),
            style: TextStyle(fontSize: 13, height: 1.45, color: ZestTokens.textSecondary),
          ),
        ],
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: ZestTokens.surfaceSunken,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: ZestTokens.border),
          ),
          child: SelectableText(
            source,
            key: const ValueKey('recorded-draft-source'),
            style: ZestTypography.monoSmall.copyWith(color: ZestTokens.textPrimary),
          ),
        ),
      ],
    ),
    // A kept draft opens in Scripts, where it is read, saved as a script or deleted; one that could
    // not be kept is copied from here.
    primaryAction: draftId != null
        ? (
            label: l10n.recordOpenDraft,
            icon: LucideIcons.fileCode,
            onPressed: () {
              close();
              unawaited(Navigator.of(context, rootNavigator: true)
                  .push(MaterialPageRoute<void>(builder: (_) => ScriptEditorPage(pick: DraftScriptPick(draftId)))));
            },
          )
        : (
            label: l10n.copy,
            icon: LucideIcons.copy,
            onPressed: () {
              unawaited(Clipboard.setData(ClipboardData(text: source)));
              showTopSnackBar(context, l10n.recordDraftCopied, isSuccess: true);
            },
          ),
    secondaryAction: (label: l10n.close, onPressed: close),
    tertiaryAction: draftId == null
        ? null
        : (
            label: l10n.recordDraftDelete,
            onPressed: () {
              unawaited(ScriptStore(container.read).deleteDraft(draftId));
              close();
              showTopSnackBar(context, l10n.recordDraftDeleted, isInfo: true);
            },
          ),
  );
}

/// Asks whether to discard the recording of [sessionId]: yes, and nothing of it is kept.
Future<void> discardScriptRecording(BuildContext context, WidgetRef ref, String sessionId) async {
  final l10n = AppLocalizations.of(context)!;
  final yes = await ZestConfirmDialog.show(
    context,
    tone: ZestDialogTone.neutral,
    title: l10n.recordDiscardTitle,
    body: l10n.recordDiscardBody,
    confirmLabel: l10n.recordDiscard,
    autofocusConfirm: false,
  );
  if (yes == true) ref.read(scriptRecordingsProvider.notifier).discard(sessionId);
}

/// While [sessionId] is recorded: a thin strip under the session's header (on a phone above the
/// terminal) that says so and how many lines it took, with Stop and Discard.
class ScriptRecordingStrip extends ConsumerWidget {
  const ScriptRecordingStrip({super.key, required this.sessionId});

  final String sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(scriptRecordingsProvider.select((m) => m[sessionId]));
    if (view == null) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context)!;
    return ShareStateStrip(
      key: ValueKey('record-strip-$sessionId'),
      icon: LucideIcons.circleDot,
      text: view.paused ? l10n.recordStripPaused : l10n.recordStrip(view.lines),
      tone: ShareStripTone.brand,
      actions: [
        shareButton(
          key: ValueKey('record-stop-$sessionId'),
          label: l10n.recordStop,
          onPressed: () => unawaited(stopScriptRecording(context, ref, sessionId)),
          dense: true,
        ),
        shareButton(
          key: ValueKey('record-discard-$sessionId'),
          label: l10n.recordDiscard,
          kind: ShareButtonKind.ghost,
          onPressed: () => unawaited(discardScriptRecording(context, ref, sessionId)),
          dense: true,
        ),
      ],
    );
  }
}
