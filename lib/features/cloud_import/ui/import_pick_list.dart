import 'package:flutter/material.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/tick_words.dart';

// The parts of an import's list of hosts, for a list that says which hosts
// are new and which are here already: a box that ticks every row that can be
// ticked with how many are, chips that show or hide each kind of row, and the
// rows themselves, their tick at the left. PuTTY's import is drawn with them.

/// A chip that shows or hides one kind of row of an import's list ("New (3)",
/// "Already here (2)").
class ImportFilterChip extends StatelessWidget {
  const ImportFilterChip({super.key, required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // Neutral, picked or not: the one orange in an import is its main button.
    return Semantics(
      button: true,
      selected: selected,
      excludeSemantics: true,
      label: label,
      onTap: onTap,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Ink(
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: ShapeDecoration(
              color: selected ? ZestTokens.textPrimary.withValues(alpha: 0.08) : Colors.transparent,
              shape: StadiumBorder(side: BorderSide(color: selected ? ZestTokens.borderStrong : ZestTokens.borderSubtle)),
            ),
            child: Center(
              widthFactor: 1,
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: selected ? ZestTokens.textPrimary : ZestTokens.textTertiary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The head of an import's list: a box that ticks or unticks every row that
/// can be ticked (part ticked where some are), [label] saying how many are,
/// and [chips] at the end.
class ImportSelectAllBar extends StatelessWidget {
  const ImportSelectAllBar({
    super.key,
    required this.ticked,
    required this.tickable,
    required this.label,
    required this.onAll,
    this.chips = const [],
  });

  final int ticked;
  final int tickable;
  final String label;

  /// True: tick them all; false: untick them. Null: nothing can be ticked.
  final ValueChanged<bool>? onAll;
  final List<Widget> chips;

  @override
  Widget build(BuildContext context) {
    final all = tickable > 0 && ticked >= tickable;
    return Row(
      children: [
        SizedBox(
          width: 32,
          height: 32,
          child: Checkbox(
            key: const ValueKey('import-pick-all'),
            tristate: true,
            value: ticked == 0 ? false : (all ? true : null),
            activeColor: ZestTokens.brand,
            checkColor: const Color(0xFF1A0D04),
            side: BorderSide(color: ZestTokens.borderStrong),
            onChanged: onAll == null || tickable == 0 ? null : (_) => onAll!(!all),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: TickWords(
            onTap: onAll == null || tickable == 0 ? null : () => onAll!(!all),
            child: Text(label,
                key: const ValueKey('import-pick-count'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: ZestTokens.textSecondary)),
          ),
        ),
        for (final (i, chip) in chips.indexed) ...[
          if (i > 0) const SizedBox(width: 8),
          chip,
        ],
      ],
    );
  }
}

/// One row of an import's list: its tick at the left, its icon, its name over
/// its address, and what is said of it at the right ([trailing]). [onChanged]
/// null: a row that cannot be ticked (a host here already), drawn dimmed and
/// with no box.
class ImportPickRow extends StatelessWidget {
  const ImportPickRow({
    super.key,
    required this.ticked,
    required this.onChanged,
    required this.leading,
    required this.title,
    this.subtitle,
    this.trailing = const [],
    this.divider = true,
  });

  final bool ticked;
  final ValueChanged<bool>? onChanged;
  final Widget leading;
  final Widget title;
  final Widget? subtitle;
  final List<Widget> trailing;

  /// A hairline under it (not under the last row).
  final bool divider;

  @override
  Widget build(BuildContext context) {
    final can = onChanged != null;
    return Opacity(
      opacity: can ? 1 : 0.62,
      child: InkWell(
        onTap: can ? () => onChanged!(!ticked) : null,
        child: Container(
          padding: const EdgeInsets.fromLTRB(0, 7, 4, 7),
          decoration: BoxDecoration(
            border: divider ? Border(bottom: BorderSide(color: ZestTokens.borderSubtle, width: 0.5)) : null,
          ),
          child: Row(
            children: [
              SizedBox(
                width: 32,
                height: 32,
                child: can
                    ? Checkbox(
                        value: ticked,
                        activeColor: ZestTokens.brand,
                        checkColor: const Color(0xFF1A0D04),
                        side: BorderSide(color: ZestTokens.borderStrong),
                        onChanged: (v) => onChanged!(v ?? false),
                      )
                    : null,
              ),
              const SizedBox(width: 8),
              leading,
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    title,
                    if (subtitle != null) ...[const SizedBox(height: 2), subtitle!],
                  ],
                ),
              ),
              for (final t in trailing) ...[const SizedBox(width: 10), t],
            ],
          ),
        ),
      ),
    );
  }
}

/// A short tag at a row's end, in code type: how a host signs in ("key:
/// ci.ppk, found", "password"). [warn]: what is said is a problem.
class ImportPickTag extends StatelessWidget {
  const ImportPickTag(this.text, {super.key, this.warn = false, this.tooltip});

  final String text;
  final bool warn;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final tag = Container(
      constraints: const BoxConstraints(maxWidth: 260),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
      decoration: BoxDecoration(
        color: ZestTokens.textPrimary.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: ZestTokens.borderSubtle, width: 0.5),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontFamily: 'JetBrainsMono',
          fontSize: 11,
          height: 1.1,
          color: warn ? ZestTokens.statusWarning : ZestTokens.textSecondary,
        ),
      ),
    );
    return tooltip == null ? tag : Tooltip(message: tooltip, child: tag);
  }
}
