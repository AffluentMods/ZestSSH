import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/core/data/os_catalog.dart';
import 'package:zestssh/core/models/host_icon_limits.dart' show hostIconBytes;
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/activity/activity_log.dart' show ActivityActor;
import 'package:zestssh/features/mcp/mcp_scopes.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/mcp/mcp_tokens.dart';
import 'package:zestssh/features/mcp/widgets/mcp_app_mark.dart';
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/ui/widgets/zest_modal.dart' show ZestModalSize;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/host_icon_names.dart' show hostIconName;
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart' show AccountPlan, isProProvider;
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/ui/screens/connection/widgets/host_icon_picker.dart' show HostIconChoice, showHostIconPicker;
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/ui_density.dart' show menuRowHeight;
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/screens/purchase/plan_popover.dart' show PlanChip;
import 'package:zestssh/ui/screens/purchase/pricing_modal.dart' show PricingModal;
import 'package:zestssh/ui/widgets/redacted_text.dart' show RedactableDisplay;
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_switch.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/secret_clipboard.dart';

// The parts of Settings > AI apps (4.1) that are more than a switch:
// whether the server is listening, the person's AI apps (5.0: each with a
// token of its own, its hosts, and the setup to paste into it when it is
// added) and what AI apps did.

/// Whether the server listens, and where; or why it does not.
class McpStatusText extends ConsumerWidget {
  const McpStatusText({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final status = ref.watch(mcpServerProvider);
    final (text, color) = switch (status) {
      McpOff() => (l10n.mcpStatusOff, AppColors.v3TextSecondary),
      McpStarting() => (l10n.mcpStatusStarting, AppColors.v3TextSecondary),
      McpTokensUnread() => (l10n.mcpStatusTokensUnread, AppColors.error),
      McpListening(:final port) => (l10n.mcpStatusListening(mcpUrl(port)), AppColors.success),
      McpFailed(:final port, :final inUse) =>
        (inUse ? l10n.mcpStatusInUse(port) : l10n.mcpStatusFailed, AppColors.error),
    };
    return SelectableText(
      text,
      key: const ValueKey('mcp-status'),
      style: TextStyle(fontSize: 13, color: color),
    );
  }
}

/// Surface card matching the desktop settings row cards (surface fill, border, 10px radius).
class _McpSurfaceCard extends StatelessWidget {
  const _McpSurfaceCard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.v3Surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: ZestTokens.border),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: child,
      ),
    );
  }
}

/// The person's AI apps (5.0, a token per app): each with the name they gave it, when it last
/// called, the hosts it may use with Choose hosts, and Remove; then Add an AI app. An app is its
/// token: nothing here goes by the name an app gives itself.
///
/// The free plan has [kMcpFreeApps] AI app, more are Squeezed's (a team seat has the full app). On
/// the free plan with its app there already, Add an AI app shows a lock and opens the plans; and
/// where more are kept from a paid plan before, the first works and the others say that they need
/// Squeezed, each still with its hosts, Read only and Remove (removing the first makes the next one
/// the free plan's).
/// Below this width an AI app's card puts its hosts and buttons under its name.
const double kMcpAppCardNarrow = 520;

class McpAppsList extends ConsumerWidget {
  const McpAppsList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final read = ref.watch(mcpTokensProvider);
    final apps = read.valueOrNull;
    final scopes = ref.watch(mcpScopesProvider);
    final squeezed = ref.watch(isProProvider);
    // The free plan with its AI app there already: one more is Squeezed's.
    final locked = !squeezed && apps != null && apps.length >= kMcpFreeApps;
    final loc = MaterialLocalizations.of(context);
    final quiet = TextStyle(fontSize: 12, color: AppColors.v3TextSecondary);
    String used(McpAppToken app) {
      final at = app.lastUsedAt?.toLocal();
      if (at == null) return l10n.mcpAppNeverUsed;
      return l10n.mcpAppLastUsed('${loc.formatShortDate(at)} ${loc.formatTimeOfDay(TimeOfDay.fromDateTime(at))}');
    }

    return Column(
      key: const ValueKey('mcp-apps'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // The keychain refused to give the tokens: said, with its kind, and read again on Retry.
        if (apps == null && read.hasError && !read.isLoading)
          _McpSurfaceCard(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  SelectableText(l10n.mcpTokensUnread(errorKind(read.error!)),
                      key: const ValueKey('mcp-apps-unread'),
                      style: TextStyle(fontSize: 13, color: AppColors.error)),
                  const SizedBox(height: 6),
                  TextButton(
                    key: const ValueKey('mcp-apps-retry'),
                    onPressed: () => ref.invalidate(mcpTokensProvider),
                    child: Text(l10n.retry),
                  ),
                ],
              ),
            ),
          ),
        if (apps != null && apps.isEmpty)
          _McpSurfaceCard(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              child: Text(l10n.mcpAppsNone,
                  key: const ValueKey('mcp-apps-empty'),
                  style: TextStyle(fontSize: 13, color: AppColors.v3TextSecondary)),
            ),
          ),
        for (final app in apps ?? const <McpAppToken>[])
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _McpSurfaceCard(
              key: ValueKey('mcp-app-card-${app.id}'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Where the card is narrow (the AI room's dock), the hosts and the buttons go under the name.
                  LayoutBuilder(builder: (context, box) {
                    final narrow = box.maxWidth < kMcpAppCardNarrow;
                    // Not one the free plan has: refused until Squeezed, said here in words.
                    final works = mcpAppWorks(app.id, apps ?? const [], everyApp: squeezed);
                    final title = Text(mcpAppName(l10n, app),
                        key: ValueKey('mcp-app-${app.id}'),
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: AppColors.v3TextPrimary),
                        overflow: TextOverflow.ellipsis);
                    final name = Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (works)
                          title
                        else
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(child: title),
                              const SizedBox(width: 8),
                              const PlanChip(plan: AccountPlan.squeezed),
                            ],
                          ),
                        const SizedBox(height: 2),
                        Text(used(app), key: ValueKey('mcp-app-used-${app.id}'), style: quiet),
                        if (!works) ...[
                          const SizedBox(height: 2),
                          Text(l10n.mcpAppNeedsSqueezed,
                              key: ValueKey('mcp-app-needs-squeezed-${app.id}'),
                              style: TextStyle(fontSize: 12, color: AppColors.v3Warning)),
                        ],
                      ],
                    );
                    // The app's mark: the icon the person chose for it, else its name's.
                    final mark = ExcludeSemantics(
                        child: McpAppMark.forToken(app, key: ValueKey('mcp-app-mark-${app.id}'), size: 36));
                    final scope = scopes[mcpTokenScopeKey(app.id)] ?? const HostScope.none();
                    final hosts = [
                      // (None yet: it can connect and reach nothing, so it stands out.)
                      Text(mcpScopeWords(l10n, scope),
                          key: ValueKey('mcp-scope-words-${app.id}'),
                          style: scope.kind == HostScopeKind.none ? quiet.copyWith(color: AppColors.v3Warning) : quiet),
                      TextButton(
                        key: ValueKey('mcp-scope-choose-${app.id}'),
                        onPressed: () =>
                            showMcpScopeDialog(context, ref, mcpTokenScopeKey(app.id), name: mcpAppName(l10n, app)),
                        child: Text(l10n.mcpScopeChoose),
                      ),
                    ];
                    // Its icon (5.5, the same picker as a host's) and Remove: seldom wanted, so a press away.
                    final menu = Builder(
                      builder: (button) => IconButton(
                        key: ValueKey('mcp-app-menu-${app.id}'),
                        tooltip: l10n.zestCommonMoreActions,
                        icon: Icon(LucideIcons.moreHorizontal, size: 16, color: AppColors.v3TextSecondary),
                        onPressed: () => _appMenu(button, context, ref, app),
                      ),
                    );
                    if (narrow) {
                      return Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 6, 6),
                        // The mark beside the name; the hosts start under the name.
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            mark,
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  name,
                                  const SizedBox(height: 4),
                                  Wrap(spacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: hosts),
                                ],
                              ),
                            ),
                            menu,
                          ],
                        ),
                      );
                    }
                    return Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(20, 12, 12, 12),
                      child: Row(
                        children: [
                          mark,
                          const SizedBox(width: 12),
                          Expanded(child: name),
                          const SizedBox(width: 12),
                          hosts[0],
                          const SizedBox(width: 8),
                          hosts[1],
                          menu,
                        ],
                      ),
                    );
                  }),
                  // Read only (5.1.0): offered only the tools that change nothing; the others refused.
                  DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(color: ZestTokens.borderSubtle)),
                    ),
                    child: Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(20, 10, 14, 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(l10n.mcpAppReadOnly,
                                    style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary)),
                                const SizedBox(height: 2),
                                Text(l10n.mcpAppReadOnlyNote,
                                    key: ValueKey('mcp-app-read-only-note-${app.id}'), style: quiet),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          ZestSwitch(
                            key: ValueKey('mcp-app-read-only-${app.id}'),
                            value: app.readOnly,
                            semanticLabel: l10n.mcpAppReadOnly,
                            onChanged: (on) => _setReadOnly(context, ref, app, on),
                          ),
                        ],
                      ),
                    ),
                  ),
                  // The one token every app shared until 5.0, kept working: to be replaced by a token for each.
                  if (app.fromBefore)
                    DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border(top: BorderSide(color: ZestTokens.borderSubtle)),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                        child: Text(l10n.mcpAppFromBeforeNote,
                            key: ValueKey('mcp-app-from-before-${app.id}'), style: quiet),
                      ),
                    ),
                ],
              ),
            ),
          ),
        SizedBox(height: (apps != null && apps.isNotEmpty) ? 2 : 10),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Tooltip(
            message: locked ? l10n.mcpAppsSqueezed : '',
            child: ZestButton(
              key: const ValueKey('mcp-app-add'),
              label: l10n.mcpAppAdd,
              icon: locked ? LucideIcons.lock : LucideIcons.plus,
              size: ZestButtonSize.medium,
              variant: ZestButtonVariant.secondary,
              onPressed: apps == null
                  ? null
                  : locked
                      ? () => PricingModal.show(context)
                      : () => showMcpAddAppDialog(context, ref),
            ),
          ),
        ),
        if (locked)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(l10n.mcpAppsSqueezed, key: const ValueKey('mcp-apps-squeezed'), style: quiet),
          ),
        // (What a token is for: once there is one.)
        if (apps != null && apps.isNotEmpty) Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(l10n.mcpAppsNote, key: const ValueKey('mcp-apps-note'), style: quiet),
        ),
      ],
    );
  }
}

/// What the person called [app] (a label read back empty: an AI app).
String mcpAppName(AppLocalizations l10n, McpAppToken app) => app.label.isEmpty ? l10n.mcpUnknownApp : app.label;

/// An app's menu, under its [button]: Change icon and Remove. ([context]: the list's own, which is
/// still there once the menu is gone.)
Future<void> _appMenu(BuildContext button, BuildContext context, WidgetRef ref, McpAppToken app) async {
  final l10n = AppLocalizations.of(context)!;
  final box = button.findRenderObject() as RenderBox?;
  final overlay = Overlay.of(button).context.findRenderObject() as RenderBox?;
  if (box == null || overlay == null) return;
  final at = box.localToGlobal(Offset(0, box.size.height), ancestor: overlay) & Size(box.size.width, 0);
  final style = TextStyle(fontSize: 13, color: AppColors.v3TextPrimary);
  PopupMenuItem<bool> item(String key, bool value, IconData icon, String words) => PopupMenuItem<bool>(
        key: ValueKey(key),
        value: value,
        height: menuRowHeight(button),
        child: Row(children: [
          Icon(icon, size: 14, color: AppColors.v3TextSecondary),
          const SizedBox(width: 10),
          Flexible(child: Text(words, style: style)),
        ]),
      );
  final remove = await showMenu<bool>(
    context: button,
    position: RelativeRect.fromRect(at, Offset.zero & overlay.size),
    items: [
      item('mcp-app-icon-change-${app.id}', false, LucideIcons.image, l10n.mcpAppChangeIcon),
      item('mcp-app-remove-${app.id}', true, LucideIcons.trash2, l10n.mcpAppRemove),
    ],
  );
  if (remove == null || !context.mounted) return;
  await (remove ? _removeApp(context, ref, app) : _changeIcon(context, ref, app));
}

Future<void> _removeApp(BuildContext context, WidgetRef ref, McpAppToken app) async {
  final l10n = AppLocalizations.of(context)!;
  final yes = await ZestConfirmDialog.show(
    context,
    tone: ZestDialogTone.destructive,
    title: l10n.mcpAppRemoveTitle(mcpAppName(l10n, app)),
    body: l10n.mcpAppRemoveBody,
    confirmLabel: l10n.mcpAppRemove,
  );
  if (yes != true) return;
  try {
    await ref.read(mcpTokensProvider.notifier).remove(app.id);
  } catch (e) {
    if (context.mounted) _notKept(context, l10n, e);
  }
}

Future<void> _setReadOnly(BuildContext context, WidgetRef ref, McpAppToken app, bool value) async {
  final l10n = AppLocalizations.of(context)!;
  try {
    await ref.read(mcpTokensProvider.notifier).setReadOnly(app.id, value);
  } catch (e) {
    if (context.mounted) _notKept(context, l10n, e);
  }
}

/// The icon picker of a host's, opened for an AI app the person calls [label] (5.5): the AI apps'
/// marks first, a picture of one's own, Auto for the mark [label] gives. Null where it was closed
/// without a choice.
Future<HostIconChoice?> showMcpAppIconPicker(
  BuildContext context, {
  required String label,
  String? iconId,
  String? customIcon,
}) =>
    showHostIconPicker(
      context,
      currentIconId: iconId,
      currentCustomIcon: customIcon,
      forAiApp: true,
      preview: (id, picture) => McpAppMark(
        key: const ValueKey('mcp-app-icon-preview'),
        markId: aiAppMarkIdForLabel(label),
        initials: aiAppInitials(label),
        iconId: id,
        customIcon: picture,
        size: 40,
      ),
    );

Future<void> _changeIcon(BuildContext context, WidgetRef ref, McpAppToken app) async {
  final l10n = AppLocalizations.of(context)!;
  final choice = await showMcpAppIconPicker(context, label: app.label, iconId: app.iconId, customIcon: app.customIcon);
  if (choice == null || !context.mounted) return;
  try {
    await ref.read(mcpTokensProvider.notifier).setIcon(app.id, iconId: choice.iconId, customIcon: choice.customIcon);
  } catch (e) {
    if (context.mounted) _notKept(context, l10n, e);
  }
}

/// An AI app's Icon, as a host's editor has it: what it is (Auto, the icon's name, Custom image)
/// and Change, which opens the picker ([onChange]). [preview]: the mark drawn before it, where
/// nothing else on screen shows it (Add an AI app).
class McpAppIconField extends StatelessWidget {
  const McpAppIconField({
    super.key,
    required this.iconId,
    required this.customIcon,
    required this.onChange,
    this.changeKey,
    this.preview,
  });

  final String? iconId;
  final String? customIcon;
  final VoidCallback onChange;
  final Key? changeKey;
  final Widget? preview;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final value = hostIconBytes(customIcon) != null
        ? l10n.hostIconCustomSubtitle
        : OsCatalog.has(iconId)
            ? hostIconName(OsCatalog.get(iconId), l10n)
            : l10n.phoneUiFormIconAuto;
    return Row(
      children: [
        if (preview != null) ...[ExcludeSemantics(child: preview!), const SizedBox(width: 12)],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l10n.hostIconLabel, style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary)),
              const SizedBox(height: 2),
              Text(value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: AppColors.v3TextSecondary)),
            ],
          ),
        ),
        const SizedBox(width: 8),
        TextButton(
          key: changeKey,
          onPressed: onChange,
          child: Text(l10n.hostIconChange),
        ),
      ],
    );
  }
}

/// The keychain did not take a change to the AI apps: nothing was changed, and the person is told.
void _notKept(BuildContext context, AppLocalizations l10n, Object error) {
  AppLogger.warning('MCP: the AI apps were not kept (${errorKind(error)})');
  showTopSnackBar(context, l10n.mcpTokensNotKept, isError: true, details: 'mcp_tokens: ${errorKind(error)}');
}

/// Add an AI app: asks what to call it, makes its token, and hands the token over the one time it
/// is known (Copy token, or the setup with it in for Claude Code and for the apps that take JSON).
/// The token is never drawn on screen, as before 5.0: it is copied, and the clipboard clears it.
Future<void> showMcpAddAppDialog(BuildContext context, WidgetRef ref) async {
  final l10n = AppLocalizations.of(context)!;
  var typed = '';
  // The icon chosen for it as it is added, if any (5.5).
  HostIconChoice? icon;
  void submit() {
    final label = cleanMcpTokenLabel(typed);
    if (label.isNotEmpty) Navigator.of(context, rootNavigator: true).pop(label);
  }

  final label = await ZestDialogShell.showModal<String>(
    context,
    size: ZestModalSize.compact,
    tone: ZestDialogTone.neutral,
    icon: LucideIcons.bot,
    title: l10n.mcpAppAdd,
    body: _McpAppNameField(onChanged: (v) => typed = v, onSubmit: submit, onIcon: (v) => icon = v),
    onSubmit: submit,
    primaryAction: (label: l10n.mcpAppAdd, onPressed: submit, icon: LucideIcons.plus),
    secondaryAction: (label: l10n.cancel, onPressed: () => Navigator.of(context, rootNavigator: true).pop()),
  );
  if (label == null) return;
  final ({McpAppToken app, String token})? made;
  try {
    made = await ref
        .read(mcpTokensProvider.notifier)
        .add(label, iconId: icon?.iconId, customIcon: icon?.customIcon);
  } on McpAppsNeedSqueezed {
    // The plan ended while the dialog was open: nothing was added, and the plans say why.
    if (context.mounted) PricingModal.show(context);
    return;
  } catch (e) {
    if (context.mounted) _notKept(context, l10n, e);
    return;
  }
  if (made == null || !context.mounted) return;
  final url = mcpUrl(ref.read(mcpPortProvider));
  final name = mcpAppName(l10n, made.app);
  Widget copy(String key, String text, IconData icon, String what) => ZestButton(
        key: ValueKey(key),
        label: text,
        icon: icon,
        size: ZestButtonSize.medium,
        variant: ZestButtonVariant.secondary,
        onPressed: () => _copy(context, l10n, what),
      );
  final chooseHosts = await ZestDialogShell.showModal<bool>(
    context,
    size: ZestModalSize.standard,
    tone: ZestDialogTone.neutral,
    icon: LucideIcons.keyRound,
    title: l10n.mcpAppAddedTitle(name),
    // Not by a click beside it: the token cannot be had again.
    barrierDismissible: false,
    body: Column(
      key: const ValueKey('mcp-app-added'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(l10n.mcpAppAddedBody, style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary)),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            copy('mcp-copy-token', l10n.mcpCopyToken, LucideIcons.copy, made.token),
            copy('mcp-copy-claude-code', l10n.mcpCopyClaudeCode, LucideIcons.terminal,
                mcpClaudeCodeCommand(url, made.token)),
            copy('mcp-copy-json', l10n.mcpCopyJson, LucideIcons.braces, mcpJsonConfig(url, made.token)),
          ],
        ),
      ],
    ),
    primaryAction: (
      label: l10n.mcpScopeChoose,
      onPressed: () => Navigator.of(context, rootNavigator: true).pop(true),
      icon: null,
    ),
    secondaryAction: (label: l10n.done, onPressed: () => Navigator.of(context, rootNavigator: true).pop(false)),
  );
  if (chooseHosts == true && context.mounted) {
    await showMcpScopeDialog(context, ref, mcpTokenScopeKey(made.app.id), name: name);
  }
}

/// The name field of Add an AI app, which keeps its own controller (the dialog is still drawn as it
/// closes).
class _McpAppNameField extends StatefulWidget {
  const _McpAppNameField({required this.onChanged, required this.onSubmit, required this.onIcon});

  final ValueChanged<String> onChanged;
  final VoidCallback onSubmit;

  /// The icon chosen for the app, each time it changes.
  final ValueChanged<HostIconChoice> onIcon;

  @override
  State<_McpAppNameField> createState() => _McpAppNameFieldState();
}

class _McpAppNameFieldState extends State<_McpAppNameField> {
  final _name = TextEditingController();
  String? _iconId;
  String? _customIcon;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _pickIcon() async {
    final choice = await showMcpAppIconPicker(context, label: _name.text, iconId: _iconId, customIcon: _customIcon);
    if (choice == null || !mounted) return;
    setState(() {
      _iconId = choice.iconId;
      _customIcon = choice.customIcon;
    });
    widget.onIcon(choice);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(l10n.mcpAppAddBody, style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary)),
        const SizedBox(height: 12),
        ZestTextField(
          key: const ValueKey('mcp-app-name'),
          controller: _name,
          label: l10n.mcpAppNameLabel,
          maxLength: kMcpTokenLabelMax,
          onChanged: (v) {
            // (The mark beside Icon follows the name as it is typed.)
            setState(() {});
            widget.onChanged(v);
          },
          onSubmit: widget.onSubmit,
        ),
        const SizedBox(height: 8),
        McpAppIconField(
          key: const ValueKey('mcp-app-add-icon'),
          changeKey: const ValueKey('mcp-app-add-icon-change'),
          iconId: _iconId,
          customIcon: _customIcon,
          onChange: _pickIcon,
          preview: McpAppMark(
            markId: aiAppMarkIdForLabel(_name.text),
            initials: aiAppInitials(_name.text),
            iconId: _iconId,
            customIcon: _customIcon,
            size: 36,
          ),
        ),
      ],
    );
  }
}

/// The command that adds ZestSSH to Claude Code.
String mcpClaudeCodeCommand(String url, String token) =>
    'claude mcp add --transport http zestssh $url --header "Authorization: Bearer $token"';

/// The JSON most AI apps take (Cursor, VS Code, Windsurf and others): a
/// server by its URL, with the token as a header.
String mcpJsonConfig(String url, String token) => const JsonEncoder.withIndent('  ').convert({
      'mcpServers': {
        'zestssh': {
          'type': 'http',
          'url': url,
          'headers': {'Authorization': 'Bearer $token'},
        },
      },
    });

Future<void> _copy(BuildContext context, AppLocalizations l10n, String text) async {
  await SecretClipboard.copy(text, life: const Duration(minutes: 3));
  if (context.mounted) {
    showTopSnackBar(context, clearsSoon(l10n, l10n.mcpCopied, note: l10n.mcpCopiedNote));
  }
}

/// What AI apps did, newest first: the last 20 entries, and the way to all of it in the one activity log
/// (5.0, step 5.7), showing AI apps'.
class McpActivityList extends ConsumerWidget {
  const McpActivityList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final entries = ref.watch(mcpActivityProvider).valueOrNull ?? const <AutomationHistoryData>[];
    if (entries.isEmpty) {
      return _McpSurfaceCard(
        key: const ValueKey('mcp-activity-card'),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: Text(l10n.mcpActivityEmpty,
              key: const ValueKey('mcp-activity-empty'),
              style: TextStyle(fontSize: 13, color: AppColors.v3TextSecondary)),
        ),
      );
    }
    final loc = MaterialLocalizations.of(context);
    final recent = entries.take(20).toList(growable: false);
    return _McpSurfaceCard(
      key: const ValueKey('mcp-activity-card'),
      child: Column(
        key: const ValueKey('mcp-activity'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final e in recent)
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: ZestTokens.borderSubtle)),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(e.success ? LucideIcons.check : LucideIcons.x,
                          size: 14, color: e.success ? AppColors.success : AppColors.v3TextSecondary),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        [
                          '${loc.formatShortDate(e.timestamp)} ${loc.formatTimeOfDay(TimeOfDay.fromDateTime(e.timestamp))}',
                          e.snippetName ?? l10n.mcpUnknownApp,
                          mcpActionText(l10n, e.action, success: e.success, reason: e.stderr),
                          // Masked while a screen is recorded: a command as Command history masks one, a
                          // script's name as free text.
                          if (e.command.isNotEmpty)
                            (e.action == 'mcp_run_command'
                                    ? Redactable.command(e.command)
                                    : Redactable.freeText(e.command))
                                .displayIn(ref),
                        ].join('  ·  '),
                        style: TextStyle(fontSize: 12, color: AppColors.v3TextPrimary),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: ZestButton(
                key: const ValueKey('mcp-activity-all'),
                label: l10n.activitySeeAiApps,
                icon: LucideIcons.history,
                size: ZestButtonSize.medium,
                variant: ZestButtonVariant.ghost,
                onPressed: () => context.push('${Routes.automationHistory}?who=${ActivityActor.aiApp.key}'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// What an activity entry says was done; one refused because the app is read only says so (5.2).
String mcpActionText(AppLocalizations l10n, String action, {required bool success, String reason = ''}) {
  final what = switch (action) {
    'mcp_list_hosts' => l10n.mcpActListHosts,
    'mcp_list_sessions' => l10n.mcpActListSessions,
    'mcp_open_session' => l10n.mcpActOpen,
    'mcp_read_output' => l10n.mcpActRead,
    'mcp_run_command' => l10n.mcpActRun,
    'mcp_list_scripts' => l10n.mcpActListScripts,
    'mcp_run_script' => l10n.mcpActRunScript,
    'mcp_read_script' => l10n.mcpActReadScript,
    'mcp_propose_script' => l10n.mcpActProposeScript,
    _ => action,
  };
  if (success) return what;
  return reason == kMcpReadOnlyRefused ? l10n.mcpActReadOnly(what) : l10n.mcpActNotDone(what);
}

/// What AI apps did: the entries of the Tree's automation history that are
/// theirs, newest first.
final mcpActivityProvider = StreamProvider<List<AutomationHistoryData>>((ref) {
  final db = ref.watch(treeDatabaseProvider);
  return db.automationHistoryDao
      .watchAll()
      .map((all) => [for (final e in all) if (e.action.startsWith('mcp_')) e]);
});


/// What [scope] says, in a few words.
String mcpScopeWords(AppLocalizations l10n, HostScope scope) => switch (scope.kind) {
      HostScopeKind.none => l10n.mcpScopeNone,
      HostScopeKind.all => l10n.mcpScopeAll,
      HostScopeKind.groups => l10n.mcpScopeGroupsCount(scope.ids.length),
      HostScopeKind.hosts => l10n.mcpScopeHostsCount(scope.ids.length),
    };

/// Which hosts the app whose scope is kept under [key] (mcpTokenScopeKey for an AI app, the in-app
/// AI's own name for it) may reach: none, all, the hosts of chosen groups, or chosen hosts, of the
/// person's own (Personal) list; kept on Save. [name] is what the person knows the app by.
Future<void> showMcpScopeDialog(BuildContext context, WidgetRef ref, String key, {required String name}) async {
  final l10n = AppLocalizations.of(context)!;
  final db = ref.read(treeDatabaseProvider);
  final groups = await db.connectionGroupsDao.getAll();
  final hosts = await db.connectionsDao.getAll();
  if (!context.mounted) return;
  final choice = ValueNotifier<HostScope>(ref.read(mcpScopesProvider.notifier).of(key));
  try {
    final chosen = await ZestDialogShell.showModal<HostScope>(
      context,
      size: ZestModalSize.standard,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.bot,
      title: l10n.mcpScopeTitle(name),
      body: _McpScopeChooser(choice: choice, groups: groups, hosts: hosts),
      primaryAction: (label: l10n.save, onPressed: () => Navigator.of(context, rootNavigator: true).pop(choice.value), icon: null),
      secondaryAction: (label: l10n.cancel, onPressed: () => Navigator.of(context, rootNavigator: true).pop()),
    );
    if (chosen != null) await ref.read(mcpScopesProvider.notifier).set(key, chosen);
  } finally {
    choice.dispose();
  }
}

class _McpScopeChooser extends StatelessWidget {
  const _McpScopeChooser({required this.choice, required this.groups, required this.hosts});

  final ValueNotifier<HostScope> choice;
  final List<ConnectionGroup> groups;
  final List<Connection> hosts;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ValueListenableBuilder<HostScope>(
      valueListenable: choice,
      builder: (context, scope, _) {
        Widget option(HostScopeKind kind, String label) => RadioListTile<HostScopeKind>(
              key: ValueKey('mcp-scope-${kind.name}'),
              dense: true,
              value: kind,
              groupValue: scope.kind,
              title: Text(label),
              onChanged: (k) => choice.value = switch (k) {
                HostScopeKind.all => const HostScope.all(),
                HostScopeKind.groups => HostScope.groups(scope.kind == HostScopeKind.groups ? scope.ids : const []),
                HostScopeKind.hosts => HostScope.hosts(scope.kind == HostScopeKind.hosts ? scope.ids : const []),
                _ => const HostScope.none(),
              },
            );
        void toggle(String id, bool on) {
          final ids = {...scope.ids};
          on ? ids.add(id) : ids.remove(id);
          choice.value = scope.kind == HostScopeKind.groups ? HostScope.groups(ids) : HostScope.hosts(ids);
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            option(HostScopeKind.none, l10n.mcpScopeNone),
            option(HostScopeKind.all, l10n.mcpScopeAll),
            option(HostScopeKind.groups, l10n.mcpScopeInGroups),
            if (scope.kind == HostScopeKind.groups)
              for (final g in groups)
                CheckboxListTile(
                  key: ValueKey('mcp-scope-group-${g.id}'),
                  dense: true,
                  contentPadding: const EdgeInsets.only(left: 40),
                  value: scope.ids.contains(g.id),
                  title: Text(g.name),
                  onChanged: (on) => toggle(g.id, on ?? false),
                ),
            option(HostScopeKind.hosts, l10n.mcpScopeTheseHosts),
            if (scope.kind == HostScopeKind.hosts)
              for (final h in hosts)
                CheckboxListTile(
                  key: ValueKey('mcp-scope-host-${h.id}'),
                  dense: true,
                  contentPadding: const EdgeInsets.only(left: 40),
                  value: scope.ids.contains(h.id),
                  title: Text(h.label.isNotEmpty ? h.label : h.host),
                  onChanged: (on) => toggle(h.id, on ?? false),
                ),
          ],
        );
      },
    );
  }
}
