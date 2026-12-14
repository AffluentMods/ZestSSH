import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/highlights/highlight_style.dart';
import 'package:zestssh/features/scripting/script_service.dart' show savedScriptsProvider;
import 'package:zestssh/features/triggers/trigger_action.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/ui/widgets/redacted_text.dart' show RedactableDisplay;
import 'package:zestssh/providers/settings_providers.dart' show dangerousCommandProtectionProvider;
import 'package:zestssh/providers/snippet_providers.dart' show snippetsProvider;
import 'package:zestssh/providers/workflow_provider.dart' show workflowsProvider;
import 'package:zestssh/services/dangerous_command_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/utils/number_text.dart' show formatDecimalUpTo;
import 'package:zestssh/ui/widgets/zest_select.dart';
import 'package:zestssh/ui/widgets/zest_switch.dart';

// The parts of an alert's editor for what 5.0 adds: what the alert does when
// it matches (TriggerActEditor) and how its highlight draws its text
// (HighlightStylePicker), shared by a phone's dialog and a computer's pane, and
// the colour behind a highlight set's rule (HighlightBackgroundPicker).

/// Whether [act] can be saved: no action, or one that names what it runs.
bool triggerActReady(TriggerAct act) => act.isNone || act.action!.usable;

/// The colours a highlight's text may take: the app's label palette, which
/// the terminal keeps readable on its background (light or dark).
List<int> get kHighlightTextColours => [for (final c in AppColors.labelPalette) c.toARGB32()];

/// What an alert does when it matches, besides an alert and a highlight: a
/// choice of nothing, a reply, a snippet, a script or a workflow; the reply
/// (and whether Enter follows) or which one it runs; its cooldown and its cap.
class TriggerActEditor extends ConsumerStatefulWidget {
  const TriggerActEditor({super.key, required this.value, required this.onChanged, this.labelWidth = 120});

  final TriggerAct value;
  final ValueChanged<TriggerAct> onChanged;

  /// The width of the names at the left of its rows.
  final double labelWidth;

  @override
  ConsumerState<TriggerActEditor> createState() => _TriggerActEditorState();
}

class _TriggerActEditorState extends ConsumerState<TriggerActEditor> {
  late final TextEditingController _text;

  @override
  void initState() {
    super.initState();
    final a = widget.value.action;
    _text = TextEditingController(text: a?.kind == ZestActionKind.text ? a!.text : '');
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  TriggerAct get _v => widget.value;

  void _kind(String kind) {
    final ZestAction? action = switch (kind) {
      'text' => ZestAction.text(_text.text, enter: _v.action?.enter ?? false),
      'snippet' => const ZestAction.snippet(''),
      'script' => const ZestAction.script(''),
      'workflow' => const ZestAction.workflow(''),
      _ => null,
    };
    widget.onChanged(_v.copyWith(action: () => action));
  }

  /// [ms] in seconds, as the person's language writes a number ("0,5" in
  /// German).
  String _seconds(int ms) => formatDecimalUpTo(ms / 1000, maxDigits: 1);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final action = _v.action;
    final kind = action?.kind.name ?? 'none';
    final rows = <Widget>[
      _row(
        l10n.trgActLabel,
        ZestSelect<String>(
          key: const ValueKey('alert-act-kind'),
          value: kind,
          items: [
            ZestSelectItem('none', l10n.trgActKindNone),
            ZestSelectItem('text', l10n.trgActKindText, icon: LucideIcons.keyboard),
            ZestSelectItem('snippet', l10n.trgActKindSnippet, icon: LucideIcons.code),
            ZestSelectItem('script', l10n.trgActKindScript, icon: LucideIcons.fileCode),
            ZestSelectItem('workflow', l10n.trgActKindWorkflow, icon: LucideIcons.workflow),
          ],
          onChanged: _kind,
        ),
      ),
    ];
    if (action != null) {
      switch (action.kind) {
        case ZestActionKind.text:
          rows.add(_row(
            l10n.trgActTextLabel,
            Semantics(label: l10n.trgActTextHint, child: TextField(
              key: const ValueKey('alert-act-text'),
              controller: _text,
              maxLength: kZestActionTextMax,
              buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
              style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
              decoration: InputDecoration(
                hintText: l10n.trgActTextHint,
                isDense: true,
                filled: true,
                fillColor: AppColors.surfaceLight,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
              ),
              onChanged: (t) => widget.onChanged(_v.copyWith(action: () => ZestAction.text(t, enter: action.enter))),
            )),
          ));
          rows.add(_switchRow(l10n.trgActPressEnter, action.enter,
              (v) => widget.onChanged(_v.copyWith(action: () => ZestAction.text(_text.text, enter: v))),
              key: 'alert-act-enter'));
          final risky = ref.watch(dangerousCommandProtectionProvider) &&
              action.text.isNotEmpty &&
              DangerousCommandService.checkFilled(action.text).isNotEmpty;
          if (risky) rows.add(_note(l10n.trgActRisky, warning: true));
        case ZestActionKind.snippet:
          final snippets = ref.watch(snippetsProvider).valueOrNull ?? const [];
          rows.add(_row(
            l10n.trgActPickSnippet,
            _pick([for (final s in snippets) ZestSelectItem(s.id, Redactable.freeText(s.label).displayIn(ref))], action,
                (id) => ZestAction.snippet(id), l10n),
          ));
        case ZestActionKind.script:
          final scripts = ref.watch(savedScriptsProvider).valueOrNull ?? const [];
          rows.add(_row(
            l10n.trgActPickScript,
            _pick([for (final s in scripts) ZestSelectItem(s.id, Redactable.freeText(s.name).displayIn(ref))], action,
                (id) => ZestAction.script(id), l10n),
          ));
        case ZestActionKind.workflow:
          final workflows = ref.watch(workflowsProvider);
          rows.add(_row(
            l10n.trgActPickWorkflow,
            _pick([for (final w in workflows) ZestSelectItem(w.id, Redactable.freeText(w.name).displayIn(ref))], action,
                (id) => ZestAction.workflow(id), l10n),
          ));
        case ZestActionKind.app:
          break;
      }
      rows.add(_row(
        l10n.trgActCooldown,
        ZestSelect<int>(
          key: const ValueKey('alert-act-cooldown'),
          value: _v.cooldownMs,
          items: [
            for (final ms in {...kTriggerCooldownChoicesMs, _v.cooldownMs}.toList()..sort())
              ZestSelectItem(ms, l10n.trgActSeconds(_seconds(ms))),
          ],
          onChanged: (ms) => widget.onChanged(_v.copyWith(cooldownMs: ms)),
        ),
      ));
      rows.add(_row(
        l10n.trgActCap,
        ZestSelect<int>(
          key: const ValueKey('alert-act-cap'),
          value: _v.perMinute,
          items: [
            for (final n in {...kTriggerPerMinuteChoices, _v.perMinute}.toList()..sort()) ZestSelectItem(n, l10n.trgActPerMinute(n)),
          ],
          onChanged: (n) => widget.onChanged(_v.copyWith(perMinute: n)),
        ),
      ));
      rows.add(_note(l10n.trgActHelp));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: rows);
  }

  /// A choice of what an action runs, among [items]; one saved and since
  /// deleted shows as not chosen.
  Widget _pick(List<ZestSelectItem<String>> items, ZestAction action, ZestAction Function(String id) make, AppLocalizations l10n) {
    if (items.isEmpty) return _note(l10n.trgActNothingSaved);
    final chosen = items.any((i) => i.value == action.id) ? action.id : null;
    return ZestSelect<String>(
      key: const ValueKey('alert-act-target'),
      value: chosen,
      hint: l10n.trgActPickNone,
      items: items,
      onChanged: (id) => widget.onChanged(_v.copyWith(action: () => make(id))),
    );
  }

  Widget _row(String label, Widget child) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SizedBox(
              width: widget.labelWidth,
              child: Text(label, style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary)),
            ),
            Expanded(child: child),
          ],
        ),
      );

  Widget _switchRow(String title, bool value, ValueChanged<bool> onChanged, {required String key}) => Padding(
        padding: EdgeInsets.only(left: widget.labelWidth, top: 2, bottom: 2),
        child: Row(
          children: [
            Expanded(child: Text(title, style: TextStyle(fontSize: 13, color: AppColors.onSurface))),
            ZestSwitch(key: ValueKey(key), value: value, semanticLabel: title, onChanged: onChanged),
          ],
        ),
      );

  Widget _note(String text, {bool warning = false}) => Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text(
          text,
          style: TextStyle(fontSize: 11.5, height: 1.4, color: warning ? AppColors.warning : AppColors.textSecondary),
        ),
      );
}

/// A row of round swatches: [none] first (where given, for no colour), then
/// [colours]; the chosen one ringed.
class HighlightSwatches extends StatelessWidget {
  const HighlightSwatches({
    super.key,
    required this.colours,
    required this.value,
    required this.onChanged,
    required this.keyPrefix,
    this.none,
  });

  final List<int> colours;
  final int? value;
  final ValueChanged<int?> onChanged;
  final String keyPrefix;

  /// The name of the first swatch, for no colour (the terminal's own, or
  /// none behind the text); null for no such swatch.
  final String? none;

  @override
  Widget build(BuildContext context) {
    Widget swatch({required int? argb, required String label}) {
      final selected = value == argb;
      return Tooltip(
        message: label,
        child: Semantics(
          button: true,
          selected: selected,
          label: label,
          child: GestureDetector(
            key: ValueKey('$keyPrefix-${argb?.toRadixString(16) ?? 'none'}'),
            onTap: () => onChanged(argb),
            child: Container(
              width: 26,
              height: 26,
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: selected ? AppColors.onSurface : Colors.transparent, width: 1.5),
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: argb == null ? AppColors.surfaceLight : Color(argb),
                  shape: BoxShape.circle,
                  border: argb == null ? Border.all(color: AppColors.textSecondary.withValues(alpha: 0.5)) : null,
                ),
                child: argb == null ? Icon(LucideIcons.ban, size: 12, color: AppColors.textSecondary) : null,
              ),
            ),
          ),
        ),
      );
    }

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (none != null) swatch(argb: null, label: none!),
        for (final c in colours) swatch(argb: c, label: '#${(c & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}'),
      ],
    );
  }
}

/// How a highlight draws its text, beyond the colour behind it: a text colour
/// (the terminal's own, or one of the palette), bold, underline, reverse, and
/// (where [showNoBackground]) no colour behind the text at all.
class HighlightStylePicker extends StatelessWidget {
  const HighlightStylePicker({
    super.key,
    required this.value,
    required this.onChanged,
    this.showNoBackground = true,
  });

  final TriggerHighlightStyle value;
  final ValueChanged<TriggerHighlightStyle> onChanged;
  final bool showNoBackground;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    Widget toggle(String label, bool on, ValueChanged<bool> set, String key, {TextStyle? look}) => FilterChip(
          key: ValueKey(key),
          label: Text(label, style: (look ?? const TextStyle()).copyWith(fontSize: 12.5)),
          selected: on,
          showCheckmark: false,
          onSelected: set,
          selectedColor: AppColors.accentInk.withValues(alpha: 0.16),
          side: BorderSide(color: on ? AppColors.accentInk : AppColors.textSecondary.withValues(alpha: 0.35)),
          visualDensity: VisualDensity.compact,
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(l10n.trgStyleTextColour, style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
        const SizedBox(height: 6),
        HighlightSwatches(
          keyPrefix: 'alert-text-colour',
          colours: kHighlightTextColours,
          value: value.foreground,
          none: l10n.trgStyleDefault,
          onChanged: (c) => onChanged(value.copyWith(foreground: () => c)),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            toggle(l10n.trgStyleBold, value.bold, (v) => onChanged(value.copyWith(bold: v)), 'alert-style-bold',
                look: const TextStyle(fontWeight: FontWeight.w700)),
            toggle(l10n.trgStyleUnderline, value.underline, (v) => onChanged(value.copyWith(underline: v)),
                'alert-style-underline',
                look: const TextStyle(decoration: TextDecoration.underline)),
            toggle(l10n.trgStyleReverse, value.reverse, (v) => onChanged(value.copyWith(reverse: v)), 'alert-style-reverse'),
          ],
        ),
        if (showNoBackground)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(l10n.trgStyleNoBackground, style: TextStyle(fontSize: 13, color: AppColors.onSurface)),
                ),
                ZestSwitch(
                  key: const ValueKey('alert-style-no-background'),
                  value: value.noBackground,
                  semanticLabel: l10n.trgStyleNoBackground,
                  onChanged: (v) => onChanged(value.copyWith(noBackground: v)),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
