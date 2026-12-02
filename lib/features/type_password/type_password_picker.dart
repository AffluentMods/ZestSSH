import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/orchards/guardrails.dart' show OrchardAccessRefused;
import 'package:zestssh/features/type_password/type_password.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/desktop_providers.dart' show terminalKeyboardAskProvider;
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_pressable.dart';

/// Why a saved password was not typed, in the person's words.
String typeSecretRefusalText(AppLocalizations l10n, TypeSecretRefusal refusal) => switch (refusal) {
      TypeSecretRefusal.locked => l10n.typePasswordRefusedLocked,
      TypeSecretRefusal.recording => l10n.typePasswordRefusedRecording,
      TypeSecretRefusal.notConnected => l10n.typePasswordRefusedNotConnected,
      TypeSecretRefusal.noShell || TypeSecretRefusal.notSsh => l10n.typePasswordRefusedNotSsh,
      TypeSecretRefusal.telnet => l10n.typePasswordRefusedTelnet,
      TypeSecretRefusal.unusable => l10n.typePasswordRefusedUnusable,
    };

/// "Type a saved password" for the session [sessionId] (5.0): where it may be
/// typed there ([ActiveSessionsNotifier.typeSecretRefusal]; otherwise why not
/// is said and nothing opens), the picker of the saved passwords
/// ([savedPasswordChoices]), and the one picked typed into the session,
/// with Enter where the picker's "And press Enter" is on. The keyboard goes
/// back to the terminal after.
Future<void> showTypeSavedPassword(BuildContext context, WidgetRef ref, String sessionId) async {
  final l10n = AppLocalizations.of(context)!;
  final notifier = ref.read(activeSessionsProvider.notifier);
  final refusal = notifier.typeSecretRefusal(sessionId);
  if (refusal != null) {
    showTopSnackBar(context, typeSecretRefusalText(l10n, refusal), isWarning: true);
    return;
  }
  final found = await savedPasswordChoices(ref.read, sessionId);
  if (!context.mounted) return;
  final picked = await showZestModal<SavedPasswordChoice>(
    context: context,
    size: ZestModalSize.compact,
    child: TypePasswordPicker(choices: found.choices, teamLeftOut: found.teamLeftOut),
  );
  if (picked == null || !context.mounted) return;
  // Asked again: the session, the lock or recording mode may have changed
  // while the list was open.
  final now = notifier.typeSecretRefusal(sessionId);
  if (now != null) {
    showTopSnackBar(context, typeSecretRefusalText(l10n, now), isWarning: true);
    return;
  }
  final String? secret;
  try {
    secret = await readSavedPassword(ref.read, sessionId, picked);
  } on OrchardAccessRefused {
    // A team's password the person chose not to send along a way part of
    // which someone who may not see it set: nothing is typed.
    return;
  }
  if (!context.mounted) return;
  if (secret == null) {
    showTopSnackBar(context, l10n.typePasswordUnreadable, isWarning: true);
    return;
  }
  final outcome = notifier.typeSecret(sessionId, secret, enter: ref.read(typePasswordPressEnterProvider));
  if (outcome != null) {
    showTopSnackBar(context, typeSecretRefusalText(l10n, outcome), isWarning: true);
    return;
  }
  // The keyboard back to the terminal, for the prompt's answer.
  ref.read(terminalKeyboardAskProvider.notifier).state++;
}

/// The saved passwords to type, by name and user (never the password): the
/// host's own first, then the person's others; the note that the password
/// shows where the host shows what is typed; and "And press Enter". A tap
/// on one closes it with that one.
class TypePasswordPicker extends ConsumerWidget {
  const TypePasswordPicker({super.key, required this.choices, this.teamLeftOut = false});

  final List<SavedPasswordChoice> choices;

  /// A team sign-in of the host was left out by its Crate's rules.
  final bool teamLeftOut;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final enter = ref.watch(typePasswordPressEnterProvider);
    final host = [for (final c in choices) if (c.ofThisHost) c];
    final others = [for (final c in choices) if (!c.ofThisHost) c];
    return ZestDialogShell(
      size: ZestModalSize.compact,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.keyRound,
      title: l10n.typePasswordTitle,
      body: Column(
        key: const ValueKey('type-password-picker'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ZestCallout(l10n.typePasswordNote),
          const SizedBox(height: 12),
          if (choices.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(l10n.typePasswordNone, style: TextStyle(fontSize: 13, color: AppColors.v3TextTertiary)),
            ),
          if (host.isNotEmpty) ...[
            _Section(l10n.typePasswordHostSection),
            for (final c in host) _ChoiceRow(choice: c),
          ],
          if (others.isNotEmpty) ...[
            if (host.isNotEmpty) const SizedBox(height: 8),
            _Section(l10n.typePasswordOtherSection),
            for (final c in others) _ChoiceRow(choice: c),
          ],
          if (teamLeftOut)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                l10n.typePasswordTeamLeftOut,
                key: const ValueKey('type-password-team-left-out'),
                style: TextStyle(fontSize: 12, color: AppColors.v3TextTertiary),
              ),
            ),
          const SizedBox(height: 10),
          MergeSemantics(
            child: InkWell(
              key: const ValueKey('type-password-enter'),
              borderRadius: BorderRadius.circular(6),
              onTap: () => ref.read(typePasswordPressEnterProvider.notifier).set(!enter),
              child: Row(
                children: [
                  Checkbox(
                    value: enter,
                    onChanged: (v) => ref.read(typePasswordPressEnterProvider.notifier).set(v ?? true),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(l10n.typePasswordPressEnter,
                        style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      secondaryAction: (label: l10n.cancel, onPressed: () => Navigator.of(context).pop()),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(left: 6, bottom: 4),
        child: Semantics(
          header: true,
          child: Text(
            text,
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.v3TextTertiary),
          ),
        ),
      );
}

class _ChoiceRow extends StatefulWidget {
  const _ChoiceRow({required this.choice});

  final SavedPasswordChoice choice;

  @override
  State<_ChoiceRow> createState() => _ChoiceRowState();
}

class _ChoiceRowState extends State<_ChoiceRow> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.choice;
    final name = Redactable.keyName(c.label).display;
    final user = Redactable.username(c.username).display;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: ZestPressable(
        key: ValueKey('type-password-${c.team ? 'team' : 'tree'}-${c.identityId}'),
        onTap: () => Navigator.of(context).pop(c),
        onHover: (h) => setState(() => _hovering = h),
        semanticLabel: '$name, $user',
        excludeChildSemantics: true,
        borderRadius: 6,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          decoration: BoxDecoration(
            color: _hovering ? ZestTokens.surfaceHover : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 22,
                height: 22,
                child: Icon(c.team ? LucideIcons.users : LucideIcons.keyRound, size: 16, color: ZestTokens.brandInk),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(name,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        style: TextStyle(fontSize: 13, color: ZestTokens.textPrimary)),
                    Text(user,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        style: TextStyle(fontSize: 11.5, fontFamily: 'JetBrainsMono', color: ZestTokens.textTertiary)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
