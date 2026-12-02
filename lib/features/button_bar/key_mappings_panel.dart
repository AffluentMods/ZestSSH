import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/button_bar/button_bar_ui.dart';
import 'package:zestssh/features/button_bar/key_mappings.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/shortcuts/shortcut_hints.dart';
import 'package:zestssh/features/shortcuts/shortcut_key.dart';
import 'package:zestssh/features/shortcuts/shortcut_words.dart';
import 'package:zestssh/features/shortcuts/tablet_shortcuts.dart' show tabletShortcutKeys;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/shortcut_overrides_provider.dart';
import 'package:zestssh/providers/snippet_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_pressable.dart';
import 'package:zestssh/ui/widgets/zest_section_header.dart' show ZestFieldLabel;
import 'package:zestssh/ui/widgets/zest_select.dart';
import 'package:zestssh/ui/widgets/zest_switch.dart';
import 'package:zestssh/utils/platform_utils.dart' show desktopShellInUse;

/// What [refusal] of [key] says.
String keyMappingRefusalText(AppLocalizations l10n, ShortcutKey key, KeyMappingRefusal refusal) => switch (refusal) {
      KeyNeedsModifier() => l10n.keyMapNeedsModifier,
      KeyUsedByShortcut(:final action, :final fixed) => fixed
          ? l10n.keyMapUsedByFixedShortcut(key.displayLabel, shortcutName(l10n, action))
          : l10n.keyMapUsedByShortcut(key.displayLabel, shortcutName(l10n, action)),
      KeyUsedByMapping() => l10n.keyMapUsedByMapping(key.displayLabel),
      KeyReserved() => l10n.keyMapReserved(key.displayLabel),
    };

/// Keys that send (5.0), in Settings > Keyboard shortcuts: each key, what
/// it sends, and the way to change or remove it; Add a key.
class KeyMappingsPanel extends ConsumerWidget {
  const KeyMappingsPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final mappings = ref.watch(keyMappingsProvider);
    // (Watched: a snippet renamed shows its new name.)
    ref.watch(snippetsProvider);
    return Column(
      key: const ValueKey('key-mappings-panel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (mappings.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(l10n.keyMapEmpty, style: TextStyle(color: AppColors.v3TextTertiary, fontSize: 12)),
          ),
        for (final m in mappings)
          Padding(
            key: ValueKey('key-mapping-${m.key.displayLabel}'),
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    describeZestAction(l10n, ref, m.action),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: AppColors.v3TextPrimary, fontSize: 13),
                  ),
                ),
                const SizedBox(width: 12),
                _KeyChip(label: m.key.displayLabel),
                IconButton(
                  icon: const Icon(LucideIcons.pencil, size: 15),
                  tooltip: l10n.edit,
                  onPressed: () => showKeyMappingEditor(context, editing: m),
                ),
                IconButton(
                  icon: const Icon(LucideIcons.x, size: 15),
                  tooltip: l10n.keyMapRemove(m.key.displayLabel),
                  onPressed: () => ref.read(keyMappingsProvider.notifier).remove(m.key),
                ),
              ],
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('key-mapping-add'),
            onPressed: mappings.length >= kKeyMappingsMax ? null : () => showKeyMappingEditor(context),
            icon: const Icon(LucideIcons.plus, size: 16),
            label: Text(l10n.keyMapAdd),
            style: TextButton.styleFrom(foregroundColor: AppColors.accentInk),
          ),
        ),
      ],
    );
  }
}

class _KeyChip extends StatelessWidget {
  const _KeyChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.v3Elevated,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: AppColors.v3BorderSubtle),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: AppColors.v3TextPrimary,
          fontSize: 12,
          fontFamily: 'JetBrainsMono',
        ),
      ),
    );
  }
}

/// The editor of one key that sends: the key (pressed into its box), and
/// what it sends (a text, with Enter or not, or a snippet). A key the app or
/// another key that sends has is refused, saying which.
Future<void> showKeyMappingEditor(BuildContext context, {KeyMapping? editing}) => showZestModal<void>(
      context: context,
      size: ZestModalSize.compact,
      child: KeyMappingEditor(editing: editing),
    );

class KeyMappingEditor extends ConsumerStatefulWidget {
  const KeyMappingEditor({super.key, this.editing});

  final KeyMapping? editing;

  @override
  ConsumerState<KeyMappingEditor> createState() => _KeyMappingEditorState();
}

class _KeyMappingEditorState extends ConsumerState<KeyMappingEditor> {
  final _capture = FocusNode(debugLabel: 'key mapping capture');
  final _text = TextEditingController();
  ShortcutKey? _key;
  ZestActionKind _kind = ZestActionKind.text;
  bool _enter = true;
  String? _snippetId;
  String? _error;

  @override
  void initState() {
    super.initState();
    final m = widget.editing;
    if (m != null) {
      _key = m.key;
      _kind = m.action.kind;
      _text.text = m.action.kind == ZestActionKind.text ? m.action.text : '';
      _enter = m.action.kind == ZestActionKind.text ? m.action.enter : true;
      _snippetId = m.action.kind == ZestActionKind.snippet ? m.action.id : null;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _capture.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _capture.dispose();
    _text.dispose();
    super.dispose();
  }

  KeyMappingRefusal? _refusalOf(ShortcutKey key) => keyMappingRefusal(
        key,
        bindings: ref.read(shortcutBindingsProvider),
        mappings: ref.read(keyMappingsProvider),
        replacing: widget.editing?.key,
        // On a phone's and a tablet's own screens the app's keys are its
        // fixed ones for a keyboard plugged in or paired, not a computer's.
        fixedKeys: desktopShellInUse ? null : tabletShortcutKeys(),
      );

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    // Tab and Shift+Tab move on; Escape (alone) is the dialog's.
    final plain = !keys.isControlPressed && !keys.isAltPressed && !keys.isMetaPressed;
    if (plain && (event.logicalKey == LogicalKeyboardKey.tab || event.logicalKey == LogicalKeyboardKey.escape)) {
      return KeyEventResult.ignored;
    }
    final key = ShortcutKey.fromKeyEvent(event);
    if (key == null) return KeyEventResult.handled;
    final refusal = _refusalOf(key);
    setState(() {
      _key = key;
      _error = refusal == null ? null : keyMappingRefusalText(AppLocalizations.of(context)!, key, refusal);
    });
    return KeyEventResult.handled;
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context)!;
    final key = _key;
    if (key == null) {
      setState(() => _error = l10n.keyMapPressKey);
      return;
    }
    final refusal = _refusalOf(key);
    if (refusal != null) {
      setState(() => _error = keyMappingRefusalText(l10n, key, refusal));
      return;
    }
    final ZestAction action;
    if (_kind == ZestActionKind.text) {
      if (_text.text.trim().isEmpty) {
        setState(() => _error = l10n.buttonBarTextNeeded);
        return;
      }
      final text = _text.text;
      action = ZestAction.text(text.length > kZestActionTextMax ? text.substring(0, kZestActionTextMax) : text,
          enter: _enter);
    } else {
      final id = _snippetId;
      if (id == null) {
        setState(() => _error = l10n.buttonBarPickNeeded);
        return;
      }
      action = ZestAction.snippet(id);
    }
    await ref.read(keyMappingsProvider.notifier).put(KeyMapping(key, action), replacing: widget.editing?.key);
    if (mounted) zestDialogPop(context);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final snippets = ref.watch(snippetsProvider).valueOrNull ?? const <Snippet>[];
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ZestFieldLabel(l10n.keyMapKey, color: AppColors.v3TextSecondary),
        const SizedBox(height: 6),
        Focus(
          focusNode: _capture,
          onKeyEvent: _onKey,
          child: ListenableBuilder(
            listenable: _capture,
            builder: (context, _) => ZestPressable(
              key: const ValueKey('key-mapping-capture'),
              onTap: () => _capture.requestFocus(),
              semanticLabel: _key?.displayLabel ?? l10n.keyMapPressKey,
              borderRadius: 8,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                decoration: BoxDecoration(
                  color: AppColors.v3Elevated,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: _capture.hasFocus ? AppColors.v3AccentPrimary : AppColors.v3BorderSubtle,
                    width: _capture.hasFocus ? 1.5 : 1,
                  ),
                ),
                child: Center(
                  child: Text(
                    _key?.displayLabel ?? l10n.keyMapPressKey,
                    style: TextStyle(
                      color: _key == null ? AppColors.v3TextSecondary : AppColors.v3TextPrimary,
                      fontSize: 15,
                      fontFamily: 'JetBrainsMono',
                      fontStyle: _key == null ? FontStyle.italic : FontStyle.normal,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(l10n.keyboardShortcutsPressToCancel(shortcutEscLabel()),
            style: TextStyle(color: AppColors.v3TextSecondary, fontSize: 11)),
        const SizedBox(height: 12),
        ZestFieldLabel(l10n.buttonBarAction, color: AppColors.v3TextSecondary),
        const SizedBox(height: 6),
        ZestSelect<ZestActionKind>(
          key: const ValueKey('key-mapping-kind'),
          value: _kind,
          items: [for (final k in kKeyMappingKinds) ZestSelectItem(k, zestActionKindName(l10n, k))],
          onChanged: (k) => setState(() {
            _kind = k;
            _error = null;
          }),
        ),
        const SizedBox(height: 12),
        if (_kind == ZestActionKind.text) ...[
          ZestTextField(
            key: const ValueKey('key-mapping-text'),
            controller: _text,
            label: l10n.buttonBarText,
            hintText: l10n.buttonBarTextHint,
            autofocus: false,
            literal: true,
            minLines: 2,
            maxLines: 5,
            maxLength: kZestActionTextMax,
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: Text(l10n.buttonBarPressEnter, style: TextStyle(color: AppColors.v3TextPrimary))),
              ZestSwitch(
                key: const ValueKey('key-mapping-enter'),
                value: _enter,
                semanticLabel: l10n.buttonBarPressEnter,
                onChanged: (v) => setState(() => _enter = v),
              ),
            ],
          ),
        ] else if (snippets.isEmpty)
          Text(l10n.buttonBarNoneToPick, style: TextStyle(color: AppColors.v3TextSecondary, fontSize: 12.5))
        else
          ZestSelect<String>(
            key: const ValueKey('key-mapping-snippet'),
            value: snippets.any((s) => s.id == _snippetId) ? _snippetId : null,
            hint: l10n.buttonBarPickSnippet,
            searchHint: l10n.buttonBarScopeSearch,
            items: [for (final s in snippets) ZestSelectItem(s.id, Redactable.freeText(s.label).display, searchable: true)],
            onChanged: (v) => setState(() {
              _snippetId = v;
              _error = null;
            }),
          ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!,
              key: const ValueKey('key-mapping-error'), style: TextStyle(color: AppColors.v3Error, fontSize: 12.5)),
        ],
      ],
    );
    return ZestDialogShell(
      size: ZestModalSize.compact,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.keyboard,
      title: l10n.keyMapTitle,
      subtitle: l10n.keyMapDesc,
      body: body,
      primaryKey: const ValueKey('key-mapping-save'),
      primaryAction: (label: l10n.keyMapSave, icon: null, onPressed: _save),
      secondaryAction: (label: l10n.cancel, onPressed: () => zestDialogPop(context)),
    );
  }
}
