import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/highlights/highlight_set_providers.dart';
import 'package:zestssh/features/highlights/highlight_sets.dart';
import 'package:zestssh/features/highlights/highlight_style.dart';
import 'package:zestssh/features/triggers/trigger_act_editor.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/ui/widgets/redacted_text.dart' show RedactableDisplay;
import 'package:zestssh/providers/connection_providers.dart' show connectionGroupsProvider;
import 'package:zestssh/providers/trigger_providers.dart' show triggerScopeConnectionsProvider;
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/screens/triggers/widgets/trigger_edit_dialog.dart' show kTriggerHighlightPresets;
import 'package:zestssh/ui/widgets/host_row.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_select.dart';
import 'package:zestssh/ui/widgets/zest_switch.dart';
import 'package:zestssh/ui/widgets/zest_section_header.dart';

// Named highlight sets (5.0): the list of a person's sets, opened from the
// Alerts page on a computer and on a phone, and the editor of one set (its
// name, its highlights, the hosts and groups it is put on).

/// Shows the person's highlight sets, with New set, Edit and Delete.
Future<void> showHighlightSets(BuildContext context) => showZestModal<void>(
      context: context,
      size: ZestModalSize.standard,
      child: const _HighlightSetsDialog(),
    );

class _HighlightSetsDialog extends ConsumerWidget {
  const _HighlightSetsDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final sets = ref.watch(highlightSetsProvider).valueOrNull ?? const <HighlightSet>[];
    return ZestDialogShell(
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.layers,
      title: l10n.hlSetsTitle,
      maxWidth: 560,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l10n.hlSetsIntro, style: TextStyle(fontSize: 12.5, height: 1.4, color: AppColors.textSecondary)),
          const SizedBox(height: 14),
          if (sets.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(l10n.hlSetsEmpty, style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
            )
          else
            for (final s in sets) _SetRow(set: s),
        ],
      ),
      secondaryAction: (label: l10n.close, onPressed: () => Navigator.of(context).pop()),
      primaryKey: const ValueKey('highlight-sets-new'),
      primaryAction: (label: l10n.hlSetsNew, icon: LucideIcons.plus, onPressed: () => showHighlightSetEditor(context)),
    );
  }
}

class _SetRow extends ConsumerWidget {
  const _SetRow({required this.set});

  final HighlightSet set;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    return Container(
      key: ValueKey('highlight-set-${set.id}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.textSecondary.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Icon(LucideIcons.highlighter, size: 16, color: AppColors.accentInk),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  Redactable.freeText(set.name).displayIn(ref),
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.onSurface),
                ),
                const SizedBox(height: 2),
                Text(
                  '${l10n.hlSetRuleCount(set.rules.length)}  ·  ${l10n.hlSetScopeCount(set.scopes.length)}',
                  style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                ),
              ],
            ),
          ),
          IconButton(
            key: ValueKey('highlight-set-edit-${set.id}'),
            tooltip: l10n.edit,
            icon: const Icon(LucideIcons.pencil, size: 16),
            onPressed: () => showHighlightSetEditor(context, set: set),
          ),
          IconButton(
            key: ValueKey('highlight-set-delete-${set.id}'),
            tooltip: l10n.delete,
            icon: Icon(LucideIcons.trash2, size: 16, color: AppColors.error),
            onPressed: () async {
              final ok = await ZestConfirmDialog.show(
                context,
                tone: ZestDialogTone.destructive,
                title: l10n.hlSetDeleteTitle,
                body: l10n.hlSetDeleteBody(Redactable.freeText(set.name).displayIn(ref)),
                confirmLabel: l10n.delete,
              );
              if (ok == true) await ref.read(highlightSetStoreProvider).delete(set.id);
            },
          ),
        ],
      ),
    );
  }
}

/// Opens the editor of [set], or of a new one.
Future<void> showHighlightSetEditor(BuildContext context, {HighlightSet? set}) => showZestModal<void>(
      context: context,
      size: ZestModalSize.large,
      child: _HighlightSetEditor(set: set),
    );

/// One rule as the editor holds it.
class _RuleDraft {
  _RuleDraft(HighlightRule r)
      : pattern = TextEditingController(text: r.pattern),
        caseSensitive = r.caseSensitive,
        look = r.look;

  final TextEditingController pattern;
  bool caseSensitive;
  HighlightLook look;

  HighlightRule get rule => HighlightRule(pattern: pattern.text, caseSensitive: caseSensitive, look: look);
}

class _HighlightSetEditor extends ConsumerStatefulWidget {
  const _HighlightSetEditor({this.set});

  final HighlightSet? set;

  @override
  ConsumerState<_HighlightSetEditor> createState() => _HighlightSetEditorState();
}

class _HighlightSetEditorState extends ConsumerState<_HighlightSetEditor> {
  late final TextEditingController _name;
  late final List<_RuleDraft> _rules;
  late Set<String> _scopes;
  bool _saving = false;

  static const _newRule = HighlightRule(pattern: '', look: HighlightLook(background: kTriggerDefaultHighlightArgb));

  @override
  void initState() {
    super.initState();
    final s = widget.set;
    _name = TextEditingController(text: s?.name ?? '')..addListener(_changed);
    _rules = [for (final r in s?.rules ?? const [_newRule]) _RuleDraft(r)..pattern.addListener(_changed)];
    _scopes = {...?s?.scopes};
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    _name.dispose();
    for (final r in _rules) {
      r.pattern.dispose();
    }
    super.dispose();
  }

  String? _patternError(AppLocalizations l10n, _RuleDraft r) {
    final p = r.pattern.text;
    if (p.isEmpty) return null;
    if (triggerPatternRefused(p, caseSensitive: r.caseSensitive)) return l10n.trgPatternRefused;
    final e = triggerPatternError(p);
    return e == null ? null : (e.isEmpty ? l10n.trgInvalidRegex : e);
  }

  bool _canSave(AppLocalizations l10n) =>
      !_saving &&
      _name.text.trim().isNotEmpty &&
      _rules.isNotEmpty &&
      _rules.every((r) => r.pattern.text.isNotEmpty && _patternError(l10n, r) == null && !r.look.isEmpty);

  Future<void> _save() async {
    setState(() => _saving = true);
    final store = ref.read(highlightSetStoreProvider);
    final id = widget.set?.id ?? newHighlightSetId();
    final before = widget.set?.scopes ?? const <String>{};
    await store.save(HighlightSet(
      id: id,
      name: _name.text.trim().length > kHighlightSetNameMax
          ? _name.text.trim().substring(0, kHighlightSetNameMax)
          : _name.text.trim(),
      rules: [for (final r in _rules) r.rule],
      scopes: _scopes,
    ));
    // A host or a group carries one set: one put here is taken off any other.
    for (final scope in _scopes.difference(before)) {
      await store.putOn(scope, id);
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final hosts = ref.watch(triggerScopeConnectionsProvider).valueOrNull ?? const <Connection>[];
    final groups = ref.watch(connectionGroupsProvider).valueOrNull ?? const <ConnectionGroup>[];
    return ZestDialogShell(
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.layers,
      title: widget.set == null ? l10n.hlSetNewTitle : l10n.hlSetEditTitle,
      maxWidth: 620,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _label(l10n.hlSetName),
          TextField(
            key: const ValueKey('highlight-set-name'),
            controller: _name,
            maxLength: kHighlightSetNameMax,
            buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
            decoration: _decoration(l10n.hlSetNameHint),
          ),
          const SizedBox(height: 16),
          _label(l10n.hlSetRules),
          for (final (i, r) in _rules.indexed) _ruleBox(l10n, i, r),
          if (_rules.length < kHighlightSetRulesMax)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('highlight-set-add-rule'),
                onPressed: () => setState(() => _rules.add(_RuleDraft(_newRule)..pattern.addListener(_changed))),
                icon: const Icon(LucideIcons.plus, size: 16),
                label: Text(l10n.hlSetAddRule),
                style: TextButton.styleFrom(foregroundColor: AppColors.accentInk),
              ),
            ),
          const SizedBox(height: 12),
          _label(l10n.hlSetUsedOn),
          if (_scopes.isEmpty)
            Text(l10n.hlSetUsedOnNone, style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary))
          else
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final scope in _scopes.toList()..sort()) _scopeChip(l10n, scope, hosts, groups),
              ],
            ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: ZestSelect<String>(
                  key: const ValueKey('highlight-set-add-host'),
                  value: null,
                  hint: l10n.hlSetAddHost,
                  searchHint: l10n.hlSetAddHost,
                  items: [
                    for (final h in hosts)
                      if (!_scopes.contains(highlightHostScope(h.id)))
                        ZestSelectItem(
                          h.id,
                          h.label.isNotEmpty ? Redactable.host(h.label).displayIn(ref) : Redactable.address(h.host).displayIn(ref),
                          leading: HostGlyph(host: h, size: 16),
                        ),
                  ],
                  onChanged: (id) => setState(() => _scopes = {..._scopes, highlightHostScope(id)}),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ZestSelect<String>(
                  key: const ValueKey('highlight-set-add-group'),
                  value: null,
                  hint: l10n.hlSetAddGroup,
                  items: [
                    for (final g in groups)
                      if (!_scopes.contains(highlightGroupScope(g.id)))
                        ZestSelectItem(g.id, Redactable.freeText(g.name).displayIn(ref), icon: LucideIcons.folder),
                  ],
                  onChanged: (id) => setState(() => _scopes = {..._scopes, highlightGroupScope(id)}),
                ),
              ),
            ],
          ),
        ],
      ),
      secondaryAction: (label: l10n.cancel, onPressed: () => Navigator.of(context).pop()),
      primaryKey: const ValueKey('highlight-set-save'),
      primaryAction: (
        label: widget.set == null ? l10n.create : l10n.save,
        icon: null,
        onPressed: _canSave(l10n) ? _save : null,
      ),
    );
  }

  Widget _ruleBox(AppLocalizations l10n, int i, _RuleDraft r) {
    final style = TriggerHighlightStyle(
      foreground: r.look.foreground,
      bold: r.look.bold,
      underline: r.look.underline,
      reverse: r.look.reverse,
    );
    return Container(
      key: ValueKey('highlight-set-rule-$i'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.textSecondary.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ZestLabelled(label: l10n.hlSetPattern, child: TextField(
                  key: ValueKey('highlight-set-pattern-$i'),
                  controller: r.pattern,
                  style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
                  decoration: _decoration(r'e.g. \b(down|err-disabled)\b').copyWith(
                    errorText: _patternError(l10n, r),
                  ),
                )),
              ),
              Padding(
                // Beside the field, not beside its name above it.
                padding: const EdgeInsets.only(top: 20),
                child: IconButton(
                  key: ValueKey('highlight-set-remove-rule-$i'),
                  tooltip: l10n.commonRemove,
                  icon: Icon(LucideIcons.trash2, size: 16, color: AppColors.textSecondary),
                  onPressed: _rules.length <= 1
                      ? null
                      : () => setState(() {
                            _rules.removeAt(i).pattern.dispose();
                          }),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(right: 6, top: 4),
            child: Row(
              children: [
                Expanded(child: Text(l10n.alertsAnyCase, style: TextStyle(fontSize: 13, color: AppColors.onSurface))),
                ZestSwitch(
                  value: !r.caseSensitive,
                  semanticLabel: l10n.alertsAnyCase,
                  onChanged: (v) => setState(() => r.caseSensitive = !v),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(l10n.trgStyleBackground, style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
          const SizedBox(height: 6),
          HighlightSwatches(
            keyPrefix: 'highlight-set-bg-$i',
            colours: kTriggerHighlightPresets,
            value: r.look.background,
            none: l10n.trgStyleNone,
            onChanged: (c) => setState(() => r.look = HighlightLook(
                  foreground: r.look.foreground,
                  background: c,
                  bold: r.look.bold,
                  underline: r.look.underline,
                  reverse: r.look.reverse,
                )),
          ),
          const SizedBox(height: 10),
          HighlightStylePicker(
            value: style,
            showNoBackground: false,
            onChanged: (s) => setState(() => r.look = HighlightLook(
                  foreground: s.foreground,
                  background: r.look.background,
                  bold: s.bold,
                  underline: s.underline,
                  reverse: s.reverse,
                )),
          ),
        ],
      ),
    );
  }

  Widget _scopeChip(AppLocalizations l10n, String scope, List<Connection> hosts, List<ConnectionGroup> groups) {
    final colon = scope.indexOf(':');
    final id = scope.substring(colon + 1);
    final isHost = scope.startsWith('host:');
    final host = isHost ? hosts.where((h) => h.id == id).firstOrNull : null;
    final group = isHost ? null : groups.where((g) => g.id == id).firstOrNull;
    final String label;
    if (isHost) {
      label = host == null
          ? l10n.trgUnknownHost
          : host.label.isNotEmpty
              ? Redactable.host(host.label).displayIn(ref)
              : Redactable.address(host.host).displayIn(ref);
    } else {
      label = group == null ? l10n.hlSetUnknownGroup : Redactable.freeText(group.name).displayIn(ref);
    }
    return InputChip(
      key: ValueKey('highlight-set-scope-$scope'),
      avatar: host != null ? HostGlyph(host: host, size: 16) : Icon(LucideIcons.folder, size: 14, color: AppColors.textSecondary),
      label: Text(label, style: const TextStyle(fontSize: 12.5)),
      onDeleted: () => setState(() => _scopes = {..._scopes}..remove(scope)),
      deleteButtonTooltipMessage: l10n.commonRemove,
      visualDensity: VisualDensity.compact,
    );
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.textSecondary)),
      );

  InputDecoration _decoration(String hint) => InputDecoration(
        hintText: hint,
        isDense: true,
        filled: true,
        fillColor: AppColors.surfaceLight,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
      );
}
