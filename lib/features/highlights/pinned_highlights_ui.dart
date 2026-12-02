import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/highlights/pinned_highlights.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_modal.dart';
import 'package:zestssh/ui/widgets/zest_pressable.dart' show minTapTarget;

/// What [refusal] says to the person who asked for the pin.
String pinRefusalText(AppLocalizations l10n, PinRefusal refusal) => switch (refusal) {
      PinRefusal.empty => l10n.pinnedHighlightsFieldHint,
      PinRefusal.invalid => l10n.pinnedHighlightRefusedInvalid,
      PinRefusal.tooSlow => l10n.pinnedHighlightRefusedSlow,
      PinRefusal.full => l10n.pinnedHighlightRefusedFull,
      PinRefusal.duplicate => l10n.pinnedHighlightRefusedDuplicate,
    };

/// Pins what Find looks for in the session [sessionId] (Find's "Pin as
/// highlight"); a notice says why where it is not pinned.
void pinFromFind(BuildContext context, WidgetRef ref, String sessionId, String text,
    {required bool caseSensitive, required bool wholeWord}) {
  final refusal = ref
      .read(pinnedHighlightsProvider.notifier)
      .pin(sessionId, text, caseSensitive: caseSensitive, wholeWord: wholeWord);
  if (refusal != null && context.mounted) {
    showTopSnackBar(context, pinRefusalText(AppLocalizations.of(context)!, refusal), isWarning: true);
  }
}

/// The marks of one pin, as glyphs: Aa matches case, \b a whole word, .* a
/// regular expression.
String _optionGlyphs(PinnedHighlight pin) =>
    [if (pin.caseSensitive) 'Aa', if (pin.wholeWord) r'\b', if (pin.regex) '.*'].join(' ');

/// The pins of the session [sessionId] as chips above its terminal, each with
/// its colour and an x to unpin it, and a button for the Highlights list.
/// Nothing at all while the session has no pins.
class PinnedHighlightChips extends ConsumerWidget {
  const PinnedHighlightChips({super.key, required this.sessionId});

  final String sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pins = ref.watch(sessionPinnedHighlightsProvider(sessionId));
    if (pins.isEmpty) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context)!;
    final side = minTapTarget(context);
    return Semantics(
      container: true,
      label: l10n.pinnedHighlightsTitle,
      child: Container(
        key: const ValueKey('pinned-highlight-chips'),
        height: side + 4,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        color: AppColors.surfaceDark,
        child: Row(
          children: [
            Icon(LucideIcons.highlighter, size: 16, color: AppColors.onSurfaceDim),
            const SizedBox(width: 6),
            Expanded(
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: pins.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (context, i) => Center(child: _PinChip(sessionId: sessionId, pin: pins[i])),
              ),
            ),
            SizedBox(
              width: side,
              height: side,
              child: IconButton(
                key: const ValueKey('pinned-highlight-manage'),
                icon: const Icon(LucideIcons.slidersHorizontal, size: 18),
                tooltip: l10n.pinnedHighlightsTitle,
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                onPressed: () => showPinnedHighlights(context, sessionId: sessionId),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PinChip extends ConsumerWidget {
  const _PinChip({required this.sessionId, required this.pin});

  final String sessionId;
  final PinnedHighlight pin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final glyphs = _optionGlyphs(pin);
    final side = minTapTarget(context);
    return Container(
      key: ValueKey('pinned-highlight-chip-${pin.id}'),
      padding: const EdgeInsets.only(left: 8),
      decoration: BoxDecoration(
        color: pinnedHighlightFill(pin.color),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: pin.color),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 180),
            child: Text(
              Redactable.freeText(pin.text).display,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: AppColors.onSurface),
            ),
          ),
          if (glyphs.isNotEmpty) ...[
            const SizedBox(width: 6),
            ExcludeSemantics(
              child: Text(glyphs,
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppColors.onSurfaceVariant)),
            ),
          ],
          SizedBox(
            width: side * 0.75,
            height: side * 0.75,
            child: IconButton(
              key: ValueKey('pinned-highlight-unpin-${pin.id}'),
              icon: const Icon(LucideIcons.x, size: 14),
              tooltip: l10n.pinnedHighlightUnpin(Redactable.freeText(pin.text).display),
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
              onPressed: () => ref.read(pinnedHighlightsProvider.notifier).unpin(sessionId, pin.id),
            ),
          ),
        ],
      ),
    );
  }
}

/// The Highlights list of the session [sessionId]: its pins, each with an x
/// to unpin it, and a field to pin text or a regular expression. A sheet on
/// a phone (from the terminal's menu), a dialog on a computer.
Future<void> showPinnedHighlights(BuildContext context, {required String sessionId}) {
  return showZestModal<void>(
    context: context,
    size: ZestModalSize.compact,
    child: PinnedHighlightsDialog(sessionId: sessionId),
  );
}

class PinnedHighlightsDialog extends ConsumerStatefulWidget {
  const PinnedHighlightsDialog({super.key, required this.sessionId});

  final String sessionId;

  @override
  ConsumerState<PinnedHighlightsDialog> createState() => _PinnedHighlightsDialogState();
}

class _PinnedHighlightsDialogState extends ConsumerState<PinnedHighlightsDialog> {
  final _text = TextEditingController();
  bool _caseSensitive = false;
  bool _wholeWord = false;
  bool _regex = false;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _pin() {
    final refusal = ref.read(pinnedHighlightsProvider.notifier).pin(
          widget.sessionId,
          _text.text,
          regex: _regex,
          caseSensitive: _caseSensitive,
          wholeWord: _wholeWord,
        );
    setState(() {
      if (refusal == null) {
        _text.clear();
        _error = null;
      } else {
        _error = pinRefusalText(AppLocalizations.of(context)!, refusal);
      }
    });
  }

  Widget _option(String label, bool value, ValueChanged<bool> onChanged, String key) {
    return FilterChip(
      key: ValueKey(key),
      label: Text(label),
      selected: value,
      showCheckmark: true,
      onSelected: (v) => setState(() {
        onChanged(v);
        _error = null;
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final pins = ref.watch(sessionPinnedHighlightsProvider(widget.sessionId));
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (pins.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(l10n.pinnedHighlightsEmpty, style: TextStyle(color: AppColors.onSurfaceVariant)),
          ),
        for (final pin in pins)
          Padding(
            key: ValueKey('pinned-highlight-row-${pin.id}'),
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              children: [
                Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: pinnedHighlightFill(pin.color),
                    border: Border.all(color: pin.color, width: 2),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(Redactable.freeText(pin.text).display,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, color: AppColors.onSurface)),
                ),
                ExcludeSemantics(
                  child: Text(_optionGlyphs(pin),
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppColors.onSurfaceVariant)),
                ),
                IconButton(
                  key: ValueKey('pinned-highlight-remove-${pin.id}'),
                  icon: const Icon(LucideIcons.x, size: 16),
                  tooltip: l10n.pinnedHighlightUnpin(Redactable.freeText(pin.text).display),
                  onPressed: () => ref.read(pinnedHighlightsProvider.notifier).unpin(widget.sessionId, pin.id),
                ),
              ],
            ),
          ),
        const SizedBox(height: 8),
        ZestTextField(
          key: const ValueKey('pinned-highlight-field'),
          controller: _text,
          hintText: l10n.pinnedHighlightsFieldHint,
          autofocus: pins.isEmpty,
          literal: true,
          errorText: _error,
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
          onSubmit: _pin,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _option(l10n.terminalSearchCaseSensitive, _caseSensitive, (v) => _caseSensitive = v,
                'pinned-highlight-case'),
            _option(l10n.terminalSearchWholeWord, _wholeWord, (v) => _wholeWord = v, 'pinned-highlight-word'),
            _option(l10n.editorRegex, _regex, (v) => _regex = v, 'pinned-highlight-regex'),
          ],
        ),
      ],
    );
    return ZestDialogShell(
      size: ZestModalSize.compact,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.highlighter,
      title: l10n.pinnedHighlightsTitle,
      subtitle: l10n.pinnedHighlightsSubtitle,
      body: body,
      primaryKey: const ValueKey('pinned-highlight-add'),
      primaryAction: (
        label: l10n.pinnedHighlightsAdd,
        icon: LucideIcons.pin,
        // (Also when the session has all it can: the field says so.)
        onPressed: _pin,
      ),
      secondaryAction: (label: l10n.done, onPressed: () => zestDialogPop(context)),
    );
  }
}
