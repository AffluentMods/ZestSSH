import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/core/theme/zest_colors.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/button_bar/button_bar.dart';
import 'package:zestssh/features/button_bar/button_bar_providers.dart';
import 'package:zestssh/features/button_bar/run_zest_action.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/hosts/data/folder_icon_catalog.dart';
import 'package:zestssh/features/scripting/script_service.dart';
import 'package:zestssh/features/shortcuts/shortcut_words.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/models/workflow.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart' show recordingModeProvider;
import 'package:zestssh/providers/snippet_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/workflow_provider.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/host_row.dart' show HostGlyph;
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_pressable.dart';
import 'package:zestssh/ui/widgets/zest_section_header.dart' show ZestFieldLabel;
import 'package:zestssh/ui/widgets/zest_select.dart';
import 'package:zestssh/ui/widgets/zest_switch.dart';

// What a person sees of button bars (5.0): the thin bar under a session's
// header on a computer ([ButtonBarStrip]), the page of the key row on a phone
// ([ButtonBarKeysPage]), and the editor, a dialog on a computer and a sheet
// on a phone ([showButtonBarEditor]). A button's label is masked in
// recording mode as a snippet's name is.

/// What [a] does, in a few words (a text masked in recording mode as a
/// command is, a name as a snippet's is).
String describeZestAction(AppLocalizations l10n, WidgetRef ref, ZestAction a) {
  switch (a.kind) {
    case ZestActionKind.text:
      final shown = Redactable.command(a.text.replaceAll(RegExp(r'[\r\n]+'), ' ')).display;
      return a.enter ? l10n.buttonBarDescTextEnter(shown) : l10n.buttonBarDescText(shown);
    case ZestActionKind.snippet:
      final s = (ref.read(snippetsProvider).valueOrNull ?? const <Snippet>[]).where((x) => x.id == a.id).firstOrNull;
      return s == null ? l10n.buttonBarDescMissing : l10n.buttonBarDescSnippet(Redactable.freeText(s.label).display);
    case ZestActionKind.script:
      final s =
          (ref.read(savedScriptsProvider).valueOrNull ?? const <SavedScript>[]).where((x) => x.id == a.id).firstOrNull;
      return s == null ? l10n.buttonBarDescMissing : l10n.buttonBarDescScript(Redactable.freeText(s.name).display);
    case ZestActionKind.workflow:
      final w = ref.read(workflowsProvider).where((x) => x.id == a.id).firstOrNull;
      return w == null ? l10n.buttonBarDescMissing : l10n.buttonBarDescWorkflow(Redactable.freeText(w.name).display);
    case ZestActionKind.app:
      return shortcutName(l10n, a.appAction!);
  }
}

/// The name of an action's kind.
String zestActionKindName(AppLocalizations l10n, ZestActionKind k) => switch (k) {
      ZestActionKind.text => l10n.buttonBarKindText,
      ZestActionKind.snippet => l10n.buttonBarKindSnippet,
      ZestActionKind.script => l10n.buttonBarKindScript,
      ZestActionKind.workflow => l10n.buttonBarKindWorkflow,
      ZestActionKind.app => l10n.buttonBarKindApp,
    };

/// A button's colour, where it has one.
Color? buttonColor(BarButton b) {
  final i = b.color;
  if (i == null || i < 0) return null;
  return AppColors.labelPalette[i % AppColors.labelPalette.length];
}

/// A button's label as the screen shows it (masked in recording mode).
String buttonLabelShown(BarButton b) => Redactable.freeText(b.label).display;

/// What a session with no terminal to type into (files only, a remote
/// screen) is: it has no bar.
bool _hasTerminal(WidgetRef ref, String sessionId) {
  final sessions = ref.read(activeSessionsProvider.notifier);
  return !sessions.isFilesOnly(sessionId) && !sessions.isScreen(sessionId);
}

/// Runs [b] for the session [sessionId] ([runZestAction]).
Future<void> pressBarButton(BuildContext context, WidgetRef ref, String sessionId, BarButton b) =>
    runZestAction(context, ref, b.action, sessionId: sessionId);

/// A button's menu (a right click on a computer, a long press on a phone):
/// Edit, Delete, and the whole bar.
Future<void> _buttonMenu(
  BuildContext context,
  WidgetRef ref, {
  required Offset at,
  required ButtonBarScope scope,
  required BarButton button,
  required String sessionId,
}) async {
  final l10n = AppLocalizations.of(context)!;
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  if (overlay == null) return;
  final local = overlay.globalToLocal(at);
  PopupMenuItem<String> item(String value, IconData icon, String label, {Color? color}) => PopupMenuItem<String>(
        value: value,
        height: 36,
        child: Row(children: [
          Icon(icon, size: 15, color: color ?? ZestColors.textPrimary),
          const SizedBox(width: 10),
          Flexible(child: Text(label, style: TextStyle(fontSize: 13, color: color ?? ZestColors.textPrimary))),
        ]),
      );
  final picked = await showMenu<String>(
    context: context,
    position: RelativeRect.fromLTRB(local.dx, local.dy, overlay.size.width - local.dx, 0),
    color: ZestColors.chromeElevated,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
      side: BorderSide(color: ZestColors.borderDefault),
    ),
    items: [
      item('edit', LucideIcons.pencil, l10n.buttonBarEditButton),
      item('delete', LucideIcons.trash2, l10n.buttonBarDeleteButton, color: ZestColors.statusError),
      const PopupMenuDivider(height: 1),
      item('bar', LucideIcons.slidersHorizontal, l10n.buttonBarEditBar),
    ],
  );
  if (picked == null || !context.mounted) return;
  switch (picked) {
    case 'edit':
      await showButtonBarEditor(context, sessionId: sessionId, scope: scope, editing: button);
    case 'delete':
      await confirmDeleteBarButton(context, ref, scope: scope, button: button);
    case 'bar':
      await showButtonBarEditor(context, sessionId: sessionId, scope: scope);
  }
}

/// Asks before [button] is taken off the bar of [scope], and takes it off on
/// a yes.
Future<void> confirmDeleteBarButton(
  BuildContext context,
  WidgetRef ref, {
  required ButtonBarScope scope,
  required BarButton button,
}) async {
  final l10n = AppLocalizations.of(context)!;
  final store = ref.read(buttonBarStoreProvider);
  final ok = await ZestConfirmDialog.show(
    context,
    tone: ZestDialogTone.destructive,
    title: l10n.buttonBarDeleteTitle(buttonLabelShown(button)),
    body: l10n.buttonBarDeleteBody,
    confirmLabel: l10n.delete,
  );
  if (ok != true) return;
  await store.delete(scope, button.id);
}

/// One button of a bar: its icon, its label, its colour as a stripe at its
/// start. A press runs it; a right click or a long press opens its menu.
class _BarButtonChip extends ConsumerWidget {
  const _BarButtonChip({
    required this.sessionId,
    required this.scope,
    required this.button,
    required this.height,
    this.fontSize = 12,
  });

  final String sessionId;
  final ButtonBarScope scope;
  final BarButton button;
  final double height;
  final double fontSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // (Watched: recording mode masks the label at once.)
    ref.watch(recordingModeProvider);
    final color = buttonColor(button);
    final label = buttonLabelShown(button);
    void menu(Offset at) =>
        unawaited(_buttonMenu(context, ref, at: at, scope: scope, button: button, sessionId: sessionId));
    return ZestPressable(
      key: ValueKey('button-bar-button-${button.id}'),
      onTap: () => unawaited(pressBarButton(context, ref, sessionId, button)),
      onSecondaryTapUp: (d) => menu(d.globalPosition),
      onLongPress: () {
        final box = context.findRenderObject() as RenderBox?;
        menu(box == null ? Offset.zero : box.localToGlobal(Offset(0, box.size.height)));
      },
      onContextMenu: () {
        final box = context.findRenderObject() as RenderBox?;
        menu(box == null ? Offset.zero : box.localToGlobal(Offset(0, box.size.height)));
      },
      semanticLabel: label,
      excludeChildSemantics: true,
      borderRadius: 6,
      minSize: 0,
      child: Container(
        height: height,
        padding: const EdgeInsets.only(right: 10),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: AppColors.surfaceLight,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Its colour, a stripe at its start.
            Container(width: 3, color: color ?? Colors.transparent),
            const SizedBox(width: 7),
            if (button.icon != null) ...[
              Icon(folderIconFor(button.icon), size: fontSize + 3, color: color ?? AppColors.textSecondary),
              const SizedBox(width: 6),
            ],
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 180),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: fontSize, color: AppColors.onSurface, fontWeight: FontWeight.w500),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The + at a bar's end: a new button on the bar the session shows (the
/// default bar where it shows none).
class _AddButtonKey extends ConsumerWidget {
  const _AddButtonKey({required this.sessionId, required this.scope, required this.size});

  final String sessionId;
  final ButtonBarScope? scope;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    return SizedBox(
      width: size,
      height: size,
      child: IconButton(
        key: const ValueKey('button-bar-add'),
        icon: const Icon(LucideIcons.plus, size: 16),
        tooltip: l10n.buttonBarAddButton,
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        onPressed: () => showButtonBarEditor(context,
            sessionId: sessionId, scope: scope ?? ButtonBarScope.defaultBar, addNew: true),
      ),
    );
  }
}

/// The button bar of the session [sessionId] under its header, on a
/// computer: shown where the person turned it on, and by itself while it has
/// buttons until they turned it off ([buttonBarShows]). Nothing while ZestSSH
/// is locked, nor for a session with no terminal.
class ButtonBarStrip extends ConsumerWidget {
  const ButtonBarStrip({super.key, required this.sessionId});

  final String sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bar = ref.watch(sessionButtonBarProvider(sessionId));
    final shown = buttonBarShows(ref.watch(buttonBarShownProvider), hasButtons: bar.buttons.isNotEmpty);
    if (!shown || ref.watch(isAppLockedProvider) || !_hasTerminal(ref, sessionId)) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context)!;
    final side = minTapTarget(context);
    final scope = bar.scope;
    return Semantics(
      container: true,
      label: l10n.buttonBarTitle,
      child: Container(
        key: const ValueKey('button-bar-strip'),
        height: side + 6,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: ZestColors.chromeElevated,
          border: Border(bottom: BorderSide(color: ZestColors.borderDefault)),
        ),
        child: Row(
          children: [
            Expanded(
              child: bar.buttons.isEmpty
                  ? Align(
                      alignment: Alignment.centerLeft,
                      child: Text(l10n.buttonBarEmpty,
                          style: TextStyle(fontSize: 12, color: ZestColors.textTertiary)),
                    )
                  : ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: bar.buttons.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 6),
                      itemBuilder: (context, i) => Center(
                        child: _BarButtonChip(
                          sessionId: sessionId,
                          scope: scope ?? ButtonBarScope.defaultBar,
                          button: bar.buttons[i],
                          height: side - 4,
                        ),
                      ),
                    ),
            ),
            _AddButtonKey(sessionId: sessionId, scope: scope, size: side),
          ],
        ),
      ),
    );
  }
}

/// The page of a phone's key row that holds the session's button bar: its
/// buttons, scrolled sideways, and a + at the end. [height] is the rows'.
class ButtonBarKeysPage extends ConsumerWidget {
  const ButtonBarKeysPage({super.key, required this.sessionId, required this.height});

  final String sessionId;
  final double height;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bar = ref.watch(sessionButtonBarProvider(sessionId));
    final scope = bar.scope ?? ButtonBarScope.defaultBar;
    final rowHeight = height > 60 ? (height - 12) / 2 : height - 8;
    return SizedBox(
      key: const ValueKey('button-bar-keys-page'),
      height: height,
      child: Row(
        children: [
          Expanded(
            child: bar.buttons.isEmpty
                ? Center(
                    child: Text(AppLocalizations.of(context)!.buttonBarEmpty,
                        style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                  )
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                    child: Wrap(
                      direction: Axis.vertical,
                      spacing: 4,
                      runSpacing: 4,
                      children: [
                        for (final b in bar.buttons)
                          _BarButtonChip(sessionId: sessionId, scope: scope, button: b, height: rowHeight, fontSize: 12),
                      ],
                    ),
                  ),
          ),
          _AddButtonKey(sessionId: sessionId, scope: bar.scope, size: 44),
        ],
      ),
    );
  }
}

// ── The editor ─────────────────────────────────────────────────────────

/// The editor of button bars: the buttons of one bar to add, change, move
/// and delete, and which bar it is (the default bar, a group's, a host's).
/// From a session ([sessionId]) it opens on the bar the session shows, else
/// on [scope] (the default bar where none is given). With [editing] it opens
/// on that button, with [addNew] on a new one; saving it closes the editor.
Future<void> showButtonBarEditor(
  BuildContext context, {
  String? sessionId,
  ButtonBarScope? scope,
  BarButton? editing,
  bool addNew = false,
}) {
  return showZestModal<void>(
    context: context,
    size: ZestModalSize.standard,
    child: ButtonBarEditor(sessionId: sessionId, scope: scope, editing: editing, addNew: addNew),
  );
}

class ButtonBarEditor extends ConsumerStatefulWidget {
  const ButtonBarEditor({super.key, this.sessionId, this.scope, this.editing, this.addNew = false});

  final String? sessionId;
  final ButtonBarScope? scope;
  final BarButton? editing;
  final bool addNew;

  @override
  ConsumerState<ButtonBarEditor> createState() => _ButtonBarEditorState();
}

class _ButtonBarEditorState extends ConsumerState<ButtonBarEditor> {
  late ButtonBarScope _scope;

  /// The button being edited (in place of the list), and whether it is new.
  BarButton? _editing;
  bool _isNew = false;

  /// Opened on one button: saving it, or Cancel, closes the editor.
  late final bool _oneButton = widget.editing != null || widget.addNew;

  // The button form.
  final _label = TextEditingController();
  final _text = TextEditingController();
  ZestActionKind _kind = ZestActionKind.text;
  bool _enter = true;
  String? _pickedId;
  int? _icon;
  int? _color;
  String? _error;

  @override
  void initState() {
    super.initState();
    final sessionId = widget.sessionId;
    _scope = widget.scope ??
        (sessionId == null ? null : ref.read(sessionButtonBarProvider(sessionId)).scope) ??
        ButtonBarScope.defaultBar;
    final editing = widget.editing;
    if (editing != null) {
      _startEdit(editing, isNew: false);
    } else if (widget.addNew) {
      _startEdit(null, isNew: true);
    }
  }

  @override
  void dispose() {
    _label.dispose();
    _text.dispose();
    super.dispose();
  }

  ButtonBarStore get _store => ref.read(buttonBarStoreProvider);

  void _startEdit(BarButton? b, {required bool isNew}) {
    _isNew = isNew;
    _editing = b ?? BarButton(id: newButtonId(), label: '', action: const ZestAction.text('', enter: true));
    final a = _editing!.action;
    _label.text = b?.label ?? '';
    _kind = a.kind;
    _text.text = a.kind == ZestActionKind.text ? a.text : '';
    _enter = a.kind == ZestActionKind.text ? a.enter : true;
    _pickedId = switch (a.kind) {
      ZestActionKind.app => a.appAction?.name,
      ZestActionKind.text => null,
      _ => a.id.isEmpty ? null : a.id,
    };
    _icon = b?.icon;
    _color = b?.color;
    _error = null;
  }

  void _backToList() {
    if (_oneButton) {
      zestDialogPop(context);
      return;
    }
    setState(() => _editing = null);
  }

  /// The form as an action, or null where it is not complete (the reason in
  /// [_error]).
  ZestAction? _actionOfForm(AppLocalizations l10n) {
    switch (_kind) {
      case ZestActionKind.text:
        final text = _text.text;
        if (text.trim().isEmpty) {
          _error = l10n.buttonBarTextNeeded;
          return null;
        }
        return ZestAction.text(text.length > kZestActionTextMax ? text.substring(0, kZestActionTextMax) : text,
            enter: _enter);
      case ZestActionKind.app:
        final a = kZestAppActions.where((x) => x.name == _pickedId).firstOrNull;
        if (a == null) {
          _error = l10n.buttonBarPickNeeded;
          return null;
        }
        return ZestAction.app(a);
      case ZestActionKind.snippet || ZestActionKind.script || ZestActionKind.workflow:
        final id = _pickedId;
        if (id == null || id.isEmpty) {
          _error = l10n.buttonBarPickNeeded;
          return null;
        }
        return switch (_kind) {
          ZestActionKind.snippet => ZestAction.snippet(id),
          ZestActionKind.script => ZestAction.script(id),
          _ => ZestAction.workflow(id),
        };
    }
  }

  Future<void> _saveButton() async {
    final l10n = AppLocalizations.of(context)!;
    final label = _label.text.trim();
    if (label.isEmpty) {
      setState(() => _error = l10n.buttonBarLabelNeeded);
      return;
    }
    final action = _actionOfForm(l10n);
    if (action == null) {
      setState(() {});
      return;
    }
    final button = BarButton(
      id: _editing!.id,
      label: label.length > kButtonLabelMax ? label.substring(0, kButtonLabelMax) : label,
      action: action,
      icon: _icon,
      color: _color,
    );
    final buttons = await _store.buttonsOf(_scope);
    if (_isNew && buttons.length >= kButtonBarMax) {
      setState(() => _error = l10n.buttonBarFull);
      return;
    }
    if (_isNew) {
      await _store.add(_scope, button);
    } else {
      await _store.replace(_scope, button);
    }
    if (!mounted) return;
    // A computer that hid the bar is shown it again once a button is added to it.
    if (_isNew && ref.read(buttonBarShownProvider) == false) ref.read(buttonBarShownProvider.notifier).set(true);
    _backToList();
  }

  Future<void> _move(List<BarButton> buttons, int from, int to) async {
    if (to < 0 || to >= buttons.length) return;
    final next = [...buttons];
    final b = next.removeAt(from);
    next.insert(to, b);
    await _store.save(_scope, next);
  }

  Future<void> _removeBar() async {
    final l10n = AppLocalizations.of(context)!;
    final ok = await ZestConfirmDialog.show(
      context,
      tone: ZestDialogTone.destructive,
      title: l10n.buttonBarRemoveBar,
      body: l10n.buttonBarRemoveBarBody,
      confirmLabel: l10n.buttonBarRemoveBar,
    );
    if (ok != true) return;
    await _store.remove(_scope);
    if (mounted) setState(() => _scope = ButtonBarScope.defaultBar);
  }

  /// The bars a person can pick: the default bar, the groups', the hosts'.
  List<ZestSelectItem<String>> _scopeItems(AppLocalizations l10n) {
    final groups = ref.watch(connectionGroupsProvider).valueOrNull ?? const <ConnectionGroup>[];
    final hosts = ref.watch(allConnectionsProvider).valueOrNull ?? const <Connection>[];
    final items = <ZestSelectItem<String>>[
      ZestSelectItem(ButtonBarScope.defaultBar.id, l10n.buttonBarScopeDefault, icon: LucideIcons.layoutGrid),
      for (final g in [...groups]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())))
        ZestSelectItem(ButtonBarScope.group(g.id).id, Redactable.group(g.name).display,
            icon: LucideIcons.folder, section: l10n.buttonBarScopeGroups, searchable: true),
      for (final h in [...hosts]..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase())))
        ZestSelectItem(ButtonBarScope.host(h.id).id, Redactable.host(h.label.isEmpty ? h.host : h.label).display,
            leading: HostGlyph(host: h, size: 16), section: l10n.buttonBarScopeHosts, searchable: true),
    ];
    // A bar whose host or group is not in this space (another space's) stays pickable while it is open.
    if (!items.any((i) => i.value == _scope.id)) {
      items.add(ZestSelectItem(_scope.id, _scope.id));
    }
    return items;
  }

  Widget _list(AppLocalizations l10n, List<BarButton> buttons) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ZestFieldLabel(l10n.buttonBarScopeLabel, color: AppColors.v3TextSecondary),
        const SizedBox(height: 6),
        ZestSelect<String>(
          key: const ValueKey('button-bar-scope'),
          value: _scope.id,
          items: _scopeItems(l10n),
          searchHint: l10n.buttonBarScopeSearch,
          onChanged: (id) => setState(() => _scope = ButtonBarScope.parse(id) ?? ButtonBarScope.defaultBar),
        ),
        const SizedBox(height: 14),
        if (buttons.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(l10n.buttonBarEmpty, style: TextStyle(color: AppColors.v3TextSecondary)),
          ),
        for (final (i, b) in buttons.indexed)
          Padding(
            key: ValueKey('button-bar-row-${b.id}'),
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              children: [
                Container(
                  width: 4,
                  height: 28,
                  decoration: BoxDecoration(
                    color: buttonColor(b) ?? AppColors.v3BorderSubtle,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                if (b.icon != null) ...[
                  Icon(folderIconFor(b.icon), size: 16, color: AppColors.v3TextSecondary),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(buttonLabelShown(b),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary, fontWeight: FontWeight.w500)),
                      Text(describeZestAction(l10n, ref, b.action),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: AppColors.v3TextSecondary)),
                    ],
                  ),
                ),
                IconButton(
                  key: ValueKey('button-bar-up-${b.id}'),
                  icon: const Icon(LucideIcons.arrowUp, size: 16),
                  tooltip: l10n.buttonBarMoveUp,
                  onPressed: i == 0 ? null : () => _move(buttons, i, i - 1),
                ),
                IconButton(
                  key: ValueKey('button-bar-down-${b.id}'),
                  icon: const Icon(LucideIcons.arrowDown, size: 16),
                  tooltip: l10n.buttonBarMoveDown,
                  onPressed: i == buttons.length - 1 ? null : () => _move(buttons, i, i + 1),
                ),
                IconButton(
                  key: ValueKey('button-bar-edit-${b.id}'),
                  icon: const Icon(LucideIcons.pencil, size: 16),
                  tooltip: l10n.buttonBarEditButton,
                  onPressed: () => setState(() => _startEdit(b, isNew: false)),
                ),
                IconButton(
                  key: ValueKey('button-bar-delete-${b.id}'),
                  icon: const Icon(LucideIcons.trash2, size: 16),
                  tooltip: l10n.buttonBarDeleteButton,
                  onPressed: () => _store.delete(_scope, b.id),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _pickSelect<T>(String label, List<ZestSelectItem<String>> items, AppLocalizations l10n) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ZestFieldLabel(label, color: AppColors.v3TextSecondary),
        const SizedBox(height: 6),
        if (items.isEmpty)
          Text(l10n.buttonBarNoneToPick, style: TextStyle(color: AppColors.v3TextSecondary, fontSize: 12.5))
        else
          ZestSelect<String>(
            key: const ValueKey('button-bar-pick'),
            value: items.any((i) => i.value == _pickedId) ? _pickedId : null,
            hint: label,
            items: items,
            searchHint: l10n.buttonBarScopeSearch,
            onChanged: (v) => setState(() {
              _pickedId = v;
              _error = null;
            }),
          ),
      ],
    );
  }

  Widget _form(AppLocalizations l10n) {
    final snippets = ref.watch(snippetsProvider).valueOrNull ?? const <Snippet>[];
    final scripts = ref.watch(savedScriptsProvider).valueOrNull ?? const <SavedScript>[];
    final workflows = ref.watch(workflowsProvider);
    final actionField = switch (_kind) {
      ZestActionKind.text => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ZestTextField(
              key: const ValueKey('button-bar-text'),
              controller: _text,
              label: l10n.buttonBarText,
              hintText: l10n.buttonBarTextHint,
              autofocus: false,
              literal: true,
              minLines: 2,
              maxLines: 5,
              maxLength: kZestActionTextMax,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(child: Text(l10n.buttonBarPressEnter, style: TextStyle(color: AppColors.v3TextPrimary))),
                ZestSwitch(
                  key: const ValueKey('button-bar-enter'),
                  value: _enter,
                  semanticLabel: l10n.buttonBarPressEnter,
                  onChanged: (v) => setState(() => _enter = v),
                ),
              ],
            ),
          ],
        ),
      ZestActionKind.snippet => _pickSelect<Snippet>(l10n.buttonBarPickSnippet, [
          for (final s in snippets) ZestSelectItem(s.id, Redactable.freeText(s.label).display, searchable: true),
        ], l10n),
      ZestActionKind.script => _pickSelect<SavedScript>(l10n.buttonBarPickScript, [
          for (final s in scripts) ZestSelectItem(s.id, Redactable.freeText(s.name).display, searchable: true),
        ], l10n),
      ZestActionKind.workflow => _pickSelect<Workflow>(l10n.buttonBarPickWorkflow, [
          for (final w in workflows) ZestSelectItem(w.id, Redactable.freeText(w.name).display, searchable: true),
        ], l10n),
      ZestActionKind.app => _pickSelect<String>(l10n.buttonBarPickApp, [
          for (final a in kZestAppActions) ZestSelectItem(a.name, shortcutName(l10n, a), searchable: true),
        ], l10n),
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ZestTextField(
          key: const ValueKey('button-bar-label'),
          controller: _label,
          label: l10n.buttonBarLabel,
          hintText: l10n.buttonBarLabelHint,
          maxLength: kButtonLabelMax,
          autofocus: _isNew,
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
        ),
        const SizedBox(height: 12),
        ZestFieldLabel(l10n.buttonBarAction, color: AppColors.v3TextSecondary),
        const SizedBox(height: 6),
        ZestSelect<ZestActionKind>(
          key: const ValueKey('button-bar-kind'),
          value: _kind,
          items: [for (final k in ZestActionKind.values) ZestSelectItem(k, zestActionKindName(l10n, k))],
          onChanged: (k) => setState(() {
            if (k != _kind) _pickedId = null;
            _kind = k;
            _error = null;
          }),
        ),
        const SizedBox(height: 12),
        actionField,
        const SizedBox(height: 12),
        ZestFieldLabel(l10n.buttonBarIcon, color: AppColors.v3TextSecondary),
        const SizedBox(height: 6),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            _choiceBox(
              key: const ValueKey('button-bar-icon-none'),
              selected: _icon == null,
              label: l10n.none,
              onTap: () => setState(() => _icon = null),
              child: Icon(LucideIcons.ban, size: 14, color: AppColors.v3TextTertiary),
            ),
            for (final icon in folderIconChoices)
              _choiceBox(
                key: ValueKey('button-bar-icon-${icon.codePoint}'),
                selected: _icon == icon.codePoint,
                onTap: () => setState(() => _icon = icon.codePoint),
                child: Icon(icon, size: 15, color: AppColors.v3TextSecondary),
              ),
          ],
        ),
        const SizedBox(height: 12),
        ZestFieldLabel(l10n.buttonBarColor, color: AppColors.v3TextSecondary),
        const SizedBox(height: 6),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            _choiceBox(
              key: const ValueKey('button-bar-color-none'),
              selected: _color == null,
              label: l10n.none,
              onTap: () => setState(() => _color = null),
              child: Icon(LucideIcons.ban, size: 14, color: AppColors.v3TextTertiary),
            ),
            for (final (i, c) in AppColors.labelPalette.indexed)
              _choiceBox(
                key: ValueKey('button-bar-color-$i'),
                selected: _color == i,
                onTap: () => setState(() => _color = i),
                child: Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(color: c, shape: BoxShape.circle),
                ),
              ),
          ],
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!,
              key: const ValueKey('button-bar-error'), style: TextStyle(color: AppColors.v3Error, fontSize: 12.5)),
        ],
      ],
    );
  }

  Widget _choiceBox({
    required Key key,
    required bool selected,
    required VoidCallback onTap,
    required Widget child,
    String? label,
  }) {
    return ZestPressable(
      key: key,
      onTap: onTap,
      selected: selected,
      inGroup: true,
      semanticLabel: label,
      borderRadius: 6,
      child: Container(
        width: 30,
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: selected ? AppColors.v3AccentPrimary : AppColors.v3BorderSubtle,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final bars = ref.watch(buttonBarsProvider).valueOrNull ?? const <String, List<BarButton>>{};
    final buttons = bars[_scope.id] ?? const <BarButton>[];
    if (_editing != null) {
      return ZestDialogShell(
        size: ZestModalSize.standard,
        tone: ZestDialogTone.neutral,
        icon: LucideIcons.layoutGrid,
        title: _isNew ? l10n.buttonBarAddButton : l10n.buttonBarEditButton,
        body: _form(l10n),
        primaryKey: const ValueKey('button-bar-save'),
        primaryAction: (label: l10n.buttonBarSave, icon: null, onPressed: _saveButton),
        secondaryAction: (label: l10n.cancel, onPressed: _backToList),
      );
    }
    final removable = _scope != ButtonBarScope.defaultBar && bars.containsKey(_scope.id);
    return ZestDialogShell(
      size: ZestModalSize.standard,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.layoutGrid,
      title: l10n.buttonBarEditBar,
      subtitle: l10n.buttonBarEditorSubtitle,
      body: _list(l10n, buttons),
      primaryKey: const ValueKey('button-bar-new'),
      primaryAction: (
        label: l10n.buttonBarAddButton,
        icon: LucideIcons.plus,
        onPressed: buttons.length >= kButtonBarMax
            ? null
            : () => setState(() => _startEdit(null, isNew: true)),
      ),
      secondaryAction: (label: l10n.done, onPressed: () => zestDialogPop(context)),
      tertiaryAction: removable ? (label: l10n.buttonBarRemoveBar, onPressed: _removeBar) : null,
    );
  }
}

/// Says that the bar shows or hides now (a computer's session menu, the
/// palette, View).
void toggleButtonBar(BuildContext context, WidgetRef ref, {String? sessionId}) {
  final bar = sessionId == null ? null : ref.read(sessionButtonBarProvider(sessionId));
  final shown = buttonBarShows(ref.read(buttonBarShownProvider), hasButtons: bar?.buttons.isNotEmpty ?? false);
  ref.read(buttonBarShownProvider.notifier).set(!shown);
  if (context.mounted) {
    final l10n = AppLocalizations.of(context)!;
    showTopSnackBar(context, shown ? l10n.buttonBarHidden : l10n.buttonBarShownNotice,
        duration: const Duration(seconds: 2));
  }
}
