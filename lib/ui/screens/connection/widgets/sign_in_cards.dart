import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/theme/zest_tokens.dart';

/// One sign-in of a host in its editor (5.4): a card that holds who it signs
/// in as and with what, under a line that says whether it is the default
/// and offers what can be done with it. The editor gives the fields
/// ([children]); the card is the frame they share on a computer and a phone.
class SignInCard extends StatelessWidget {
  const SignInCard({
    super.key,
    required this.semanticsLabel,
    required this.children,
    this.defaultBadge,
    this.makeDefaultLabel,
    this.makeDefaultTooltip,
    this.onMakeDefault,
    this.makeDefaultKey,
    this.removeLabel,
    this.removeTooltip,
    this.onRemove,
    this.removeKey,
    this.phone = false,
  });

  /// What a screen reader says the card is ("Sign-in 2 of 3").
  final String semanticsLabel;

  /// "Default", on the sign-in a plain connect uses; null on the others.
  final String? defaultBadge;

  /// "Use by default" with what it does, where the card offers it.
  final String? makeDefaultLabel;
  final String? makeDefaultTooltip;
  final VoidCallback? onMakeDefault;
  final Key? makeDefaultKey;

  /// "Remove" with what it does, where the card offers it.
  final String? removeLabel;
  final String? removeTooltip;
  final VoidCallback? onRemove;
  final Key? removeKey;

  /// A phone's: its actions a finger's height.
  final bool phone;

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final head = <Widget>[
      if (defaultBadge != null)
        Container(
          key: const ValueKey('host-sign-in-default-badge'),
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: ZestTokens.brandBadge,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: ZestTokens.brandBorder),
          ),
          child: Text(
            defaultBadge!,
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, height: 1.2, color: ZestTokens.brandInk),
          ),
        ),
      if (onMakeDefault != null && makeDefaultLabel != null)
        _CardAction(
          key: makeDefaultKey,
          label: makeDefaultLabel!,
          tooltip: makeDefaultTooltip,
          onPressed: onMakeDefault!,
          phone: phone,
        ),
      if (onRemove != null && removeLabel != null)
        _CardAction(
          key: removeKey,
          label: removeLabel!,
          tooltip: removeTooltip,
          onPressed: onRemove!,
          phone: phone,
        ),
    ];
    return Semantics(
      container: true,
      label: semanticsLabel,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: EdgeInsets.fromLTRB(10, head.isEmpty ? 10 : 6, 10, 10),
        decoration: BoxDecoration(
          color: ZestTokens.surfaceElevated,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: defaultBadge != null ? ZestTokens.borderStrong : ZestTokens.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (head.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                // The badge at the start, what can be done at the end; on a
                // line of their own where one line does not hold them (a
                // long language, a large text size).
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: phone && head.length > (defaultBadge != null ? 1 : 0) ? 40 : 28),
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    children: [
                      if (defaultBadge != null) head.first else const SizedBox.shrink(),
                      Wrap(
                        // (Under each other at the end where one line does
                        // not hold the two: a long language, a narrow phone.)
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [for (final w in head.skip(defaultBadge != null ? 1 : 0)) w],
                      ),
                    ],
                  ),
                ),
              ),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// Words to click on a card's first line.
class _CardAction extends StatelessWidget {
  const _CardAction({
    super.key,
    required this.label,
    required this.onPressed,
    required this.phone,
    this.tooltip,
  });

  final String label;
  final String? tooltip;
  final VoidCallback onPressed;
  final bool phone;

  @override
  Widget build(BuildContext context) {
    final button = TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: ZestTokens.textSecondary,
        // A phone's least target, 44 (it was 40).
        minimumSize: Size(0, phone ? 44 : 28),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        // The app's own type (a style of its own here would leave the
        // theme's font behind).
        textStyle: Theme.of(context)
            .textTheme
            .bodyMedium
            ?.copyWith(fontSize: phone ? 13.5 : 12.5, fontWeight: FontWeight.w500),
      ),
      child: Text(label),
    );
    return tooltip == null ? button : Tooltip(message: tooltip, child: button);
  }
}

/// Under a card's User, while a name is typed there: what the key's own
/// user is ([words]), and the action that goes back to it ([actionLabel]).
class SignInKeyUserLine extends StatelessWidget {
  const SignInKeyUserLine({
    super.key,
    required this.words,
    required this.actionLabel,
    required this.onUse,
    this.actionKey,
    this.phone = false,
  });

  final String words;
  final String actionLabel;
  final VoidCallback onUse;
  final Key? actionKey;
  final bool phone;

  @override
  Widget build(BuildContext context) {
    final size = phone ? 12.5 : 11.5;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 4,
      children: [
        Text(words, style: TextStyle(fontSize: size, height: 1.4, color: ZestTokens.textTertiary)),
        TextButton(
          key: actionKey,
          onPressed: onUse,
          style: TextButton.styleFrom(
            foregroundColor: ZestTokens.brandInk,
            minimumSize: Size(0, phone ? 44 : 24),
            padding: const EdgeInsets.symmetric(horizontal: 4),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontSize: size,
                  fontWeight: FontWeight.w500,
                  decoration: TextDecoration.underline,
                ),
          ),
          child: Text(actionLabel),
        ),
      ],
    );
  }
}

/// What a plain connect does, under the cards: one quiet box.
class SignInResultLine extends StatelessWidget {
  const SignInResultLine({super.key, required this.words, this.phone = false});

  final String words;
  final bool phone;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: ZestTokens.surfaceSunken,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: ZestTokens.border),
      ),
      child: Text(
        words,
        style: TextStyle(fontSize: phone ? 13 : 12.5, height: 1.4, color: ZestTokens.textSecondary),
      ),
    );
  }
}

/// What a card that cannot be saved says (two sign-ins that are the same),
/// under its fields.
class SignInCardError extends StatelessWidget {
  const SignInCardError(this.words, {super.key, this.phone = false});

  final String words;
  final bool phone;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(LucideIcons.alertCircle, size: phone ? 16 : 14, color: ZestTokens.statusCritical),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                words,
                style: TextStyle(fontSize: phone ? 12.5 : 11.5, height: 1.35, color: ZestTokens.statusCritical),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
