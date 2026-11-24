import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/command_history/history_command_picker.dart';
import 'package:zestssh/features/orchards/guardrails.dart' show isOrchardWriteRefused;
import 'package:zestssh/features/snippets/starter_snippets.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/snippet_providers.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/screens/desktop/widgets/snippets_library_view.dart' show buildSnippetCommandSpans;
import 'package:zestssh/ui/screens/help/setup_guide_screen.dart';
import 'package:zestssh/ui/widgets/guide_help_button.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';

/// The Snippets page while there is no snippet yet: what a snippet is and
/// where it runs, how a `${NAME}` asks for a value, starters to tick in
/// their folders and Add N snippets, and Save from your history. No editor is
/// open beside it: New snippet opens one.
class SnippetsStartPage extends ConsumerStatefulWidget {
  const SnippetsStartPage({super.key, required this.onNew, this.editorOpen = false});

  /// Opens the editor on a new snippet.
  final VoidCallback onNew;

  /// The editor is open beside the page (New snippet was chosen): the page
  /// is the list beside it, narrower.
  final bool editorOpen;

  @override
  ConsumerState<SnippetsStartPage> createState() => _SnippetsStartPageState();
}

class _SnippetsStartPageState extends ConsumerState<SnippetsStartPage> {
  final Set<StarterSnippet> _ticked = {for (final s in StarterSnippet.values) if (s.ticked) s};
  bool _adding = false;

  /// Stores [items] as snippets, then says how many were added; where the
  /// space refused or a write failed, that, with what was thrown to copy.
  Future<void> _add(List<({String label, String command, String? category})> items) async {
    if (items.isEmpty || _adding) return;
    final l10n = AppLocalizations.of(context)!;
    final crud = ref.read(snippetCrudProvider);
    setState(() => _adding = true);
    var added = 0;
    try {
      for (final s in items) {
        await crud.create(label: s.label, command: s.command, category: s.category);
        added++;
      }
    } catch (e) {
      if (mounted) {
        final refused = isOrchardWriteRefused(e);
        showTopSnackBar(context, refused ? l10n.orchardWriteNotAllowed : l10n.snippetNotSaved,
            isError: true, details: refused ? null : '$e');
      }
      return;
    } finally {
      if (mounted) setState(() => _adding = false);
    }
    if (mounted) showTopSnackBar(context, l10n.snippetsStartAdded(added), isSuccess: true);
  }

  Future<void> _addTicked() {
    final l10n = AppLocalizations.of(context)!;
    return _add([
      for (final s in StarterSnippet.values)
        if (_ticked.contains(s)) (label: s.label(l10n), command: s.command, category: s.folder.nameIn(l10n)),
    ]);
  }

  Future<void> _fromHistory() async {
    final l10n = AppLocalizations.of(context)!;
    final picked = await pickHistoryCommands(
      context,
      title: l10n.histPickSnippetsTitle,
      body: l10n.histPickSnippetsBody,
      actionLabel: l10n.histPickSnippetsAction,
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    await _add([
      for (final e in picked) (label: snippetLabelFromCommand(e.command), command: e.command.trim(), category: null),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final count = _ticked.length;
    final open = widget.editorOpen;
    final head = Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 16, 10),
      child: Row(
        children: [
          GuideTitle(
            feature: 'snippets',
            title: Text(
              l10n.zestSnippetsTitle,
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary),
            ),
          ),
          const SizedBox(width: 16),
          // Add N snippets is the page's one orange button.
          ZestButton(
            key: const ValueKey('snippets-new'),
            label: l10n.zestSnippetsNewLabel,
            icon: LucideIcons.plus,
            variant: ZestButtonVariant.secondary,
            onPressed: widget.onNew,
          ),
          const Spacer(),
          const SetupGuideButton(SetupTopic.snippets),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        head,
        Expanded(
          child: SingleChildScrollView(
            key: const ValueKey('snippets-start-page'),
            padding: EdgeInsets.fromLTRB(open ? 24 : 40, 12, open ? 24 : 40, 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.snippetsStartTitle,
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, letterSpacing: -0.2, color: ZestTokens.textPrimary),
                ),
                const SizedBox(height: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 820),
                  child: Text.rich(
                    _withVariable(l10n.snippetsStartBody(_kVariable)),
                    style: TextStyle(fontSize: 14, height: 1.5, color: ZestTokens.textTertiary),
                  ),
                ),
                const SizedBox(height: 22),
                Text(
                  l10n.snippetsStartPick.toUpperCase(),
                  style: TextStyle(
                      fontSize: 10.5, fontWeight: FontWeight.w600, letterSpacing: 1.2, color: ZestTokens.textTertiary),
                ),
                const SizedBox(height: 10),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1000),
                  child: Container(
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      color: ZestTokens.surfaceRaised,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: ZestTokens.border),
                    ),
                    child: Column(
                      children: [
                        for (final (i, s) in StarterSnippet.values.indexed)
                          _StarterRow(
                            starter: s,
                            ticked: _ticked.contains(s),
                            last: i == StarterSnippet.values.length - 1,
                            compact: open,
                            onChanged: (v) => setState(() => v ? _ticked.add(s) : _ticked.remove(s)),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ZestButton(
                      key: const ValueKey('snippets-start-add'),
                      label: l10n.snippetsStartAdd(count),
                      variant: open ? ZestButtonVariant.secondary : ZestButtonVariant.primary,
                      isLoading: _adding,
                      onPressed: count == 0 ? null : _addTicked,
                    ),
                    Text(l10n.emptyStartOr, style: TextStyle(fontSize: 12.5, color: ZestTokens.textTertiary)),
                    ZestButton(
                      key: const ValueKey('snippets-from-history'),
                      label: l10n.snippetsFromHistory,
                      icon: LucideIcons.history,
                      variant: ZestButtonVariant.ghost,
                      onPressed: _adding ? null : _fromHistory,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// The variable the page's words show.
const String _kVariable = r'${NAME}';

/// [text] with [_kVariable] in the command font, in the variables' colour.
TextSpan _withVariable(String text) {
  final at = text.indexOf(_kVariable);
  if (at < 0) return TextSpan(text: text);
  return TextSpan(children: [
    TextSpan(text: text.substring(0, at)),
    TextSpan(
      // A word joiner after the "$": a line may break before an opening
      // brace, and broke "${NAME}" in two at the end of a line.
      text: _kVariable.replaceFirst(r'${', '\$⁠{'),
      style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, color: ZestTokens.varHighlight),
    ),
    TextSpan(text: text.substring(at + _kVariable.length)),
  ]);
}

/// A starter to tick: its name, what it runs and its folder.
class _StarterRow extends StatelessWidget {
  const _StarterRow({
    required this.starter,
    required this.ticked,
    required this.last,
    required this.compact,
    required this.onChanged,
  });

  final StarterSnippet starter;
  final bool ticked;
  final bool last;
  final bool compact;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final mono = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5, color: ZestTokens.textSecondary);
    final name = Text(
      starter.label(l10n),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary),
    );
    final command = Text.rich(
      TextSpan(children: buildSnippetCommandSpans(starter.command, baseStyle: mono)),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    return Semantics(
      checked: ticked,
      child: InkWell(
        key: ValueKey('snippets-starter-${starter.name}'),
        onTap: () => onChanged(!ticked),
        child: Container(
          padding: const EdgeInsets.fromLTRB(8, 6, 16, 6),
          decoration: BoxDecoration(
            border: last ? null : Border(bottom: BorderSide(color: ZestTokens.borderSubtle)),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 36,
                height: 36,
                child: Checkbox(
                  value: ticked,
                  activeColor: ZestTokens.brand,
                  checkColor: ZestTokens.onBrand,
                  side: BorderSide(color: ZestTokens.borderStrong),
                  onChanged: (v) => onChanged(v ?? false),
                ),
              ),
              const SizedBox(width: 8),
              if (compact)
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [name, const SizedBox(height: 2), command],
                  ),
                )
              else ...[
                SizedBox(width: 230, child: name),
                const SizedBox(width: 12),
                Expanded(child: command),
              ],
              const SizedBox(width: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(color: ZestTokens.surfaceChip, borderRadius: BorderRadius.circular(5)),
                child: Text(
                  starter.folder.nameIn(l10n),
                  style: TextStyle(fontSize: 11, color: ZestTokens.textSecondary),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
