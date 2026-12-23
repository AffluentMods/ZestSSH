import 'package:zestssh/ui/screens/settings/widgets/settings_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../../features/automation/automation_switch.dart';
import '../help/setup_guide_screen.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../models/automation_api_key.dart';
import '../../../models/redactable.dart';
import '../../../providers/automation_provider.dart';
import '../../../providers/connection_providers.dart';
import '../../../providers/purchase_providers.dart';
import '../purchase/plan_popover.dart' show PlanChip;
import '../../../providers/settings_providers.dart';
import '../../../router/routes.dart';
import '../../../theme/app_colors.dart';
import '../../../theme/desktop_dimensions.dart';
import '../../../utils/platform_utils.dart';
import '../../widgets/connection_picker_dialog.dart';
import '../../widgets/redacted_text.dart';
import '../../widgets/responsive_scaffold.dart';
import '../../widgets/top_snackbar.dart';
import '../../widgets/zest_dialog.dart';
import '../../widgets/zest_empty_state.dart';
import 'package:zestssh/features/automation/widgets/automation_shared.dart' show automationDate, automationKeyExpiry;
import 'package:zestssh/features/automation/widgets/api_key_once_dialog.dart';
import 'package:zestssh/l10n/time_ago.dart';
import 'package:zestssh/ui/widgets/phone_list.dart';
import 'package:zestssh/ui/widgets/guide_help_button.dart';
import 'package:zestssh/theme/ui_density.dart';

/// Drill-down screen for external automation (Pro). Reached from the mobile
/// settings root (Automation category row). The Triggers / Command History
/// rows live under Terminal now; this screen keeps the external-automation API
/// surface (keys, guide, history, wizard, workflows, scheduled tasks).
class AutomationSettingsScreen extends ConsumerWidget {
  const AutomationSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final isPro = ref.watch(isProProvider);
    final automationEnabled = ref.watch(automationEnabledProvider);

    return ResponsiveScaffold(
      title: l10n.settingsMobAutomation,
      maxWidth: isDesktopPlatform ? DesktopDimensions.settingsMaxWidth : 680,
      actions: const [SetupGuideButton(SetupTopic.automation)],
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        children: [
          _Section(
            // The page's one section: its name is the page's own.
            title: null,
            child: Column(
              children: [
                // Triggers and Command history moved to their own rows in the
                // Utilities tab, so they are no longer duplicated here.
                SwitchListTile(
                  // The badge after the name, so the name keeps the row's
                  // width (beside it, a long name was cut on a phone).
                  title: Text.rich(TextSpan(
                    text: l10n.settingsMobExternalAutomation,
                    children: [
                      if (!isPro) ...[
                        const TextSpan(text: '\u00A0'),
                        // What it needs, which says what Squeezed is when
                        // tapped (the plan's chip, 4.0).
                        const WidgetSpan(
                          alignment: PlaceholderAlignment.middle,
                          child: PlanChip(
                            key: ValueKey('automation-tier-badge'),
                            plan: AccountPlan.squeezed,
                          ),
                        ),
                      ],
                    ],
                  )),
                  subtitle: Text(l10n.settingsMobExternalAutomationDesc),
                  secondary: const PhoneIconTile(LucideIcons.bot),
                  // Without Squeezed the switch shows off and a tap opens the
                  // plans (setAutomationOn), as the app's other rows of a plan
                  // do. It was greyed out, its icon faded, and a tap did
                  // nothing: nothing said why beyond the chip.
                  value: isPro && automationEnabled,
                  onChanged: (v) => setAutomationOn(context, ref, v),
                ),

                // API Keys: visible when Pro and automation is enabled
                if (isPro && automationEnabled)
                  Builder(
                    builder: (context) {
                      final keys = ref.watch(automationKeysProvider);
                      final count = keys.length;
                      return ListTile(
                        title: Text(l10n.settingsMobApiKeys),
                        subtitle: Text(
                          count == 0
                              ? l10n.settingsMobNoKeys
                              : l10n.settingsMobKeyCount(count),
                          // A count, not a value to copy: the app's own type
                          // on a phone and a tablet (3.0 quick wins).
                          style: TextStyle(
                            fontFamily: isTouchLayout ? null : 'JetBrainsMono',
                            fontSize: 12,
                          ),
                        ),
                        leading: const PhoneIconTile(LucideIcons.keyRound),
                        trailing: const Icon(LucideIcons.chevronRight),
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) => const _ApiKeyManagementScreen(),
                            ),
                          );
                        },
                      );
                    },
                  ),

                // Guide & History: always visible when Pro (regardless of toggle)
                if (isPro)
                  ListTile(
                    title: Text(l10n.settingsMobAutomationGuide),
                    subtitle: Text(l10n.settingsMobAutomationGuideDesc),
                    leading: const PhoneIconTile(LucideIcons.bookOpen),
                    trailing: const Icon(LucideIcons.chevronRight),
                    onTap: () => context.push(Routes.automationGuide),
                  ),

                if (isPro)
                  ListTile(
                    title: Text(l10n.settingsMobAutomationHistory),
                    subtitle: Text(l10n.settingsMobAutomationHistoryDesc),
                    leading: const PhoneIconTile(LucideIcons.history),
                    trailing: const Icon(LucideIcons.chevronRight),
                    onTap: () => context.push(Routes.automationHistory),
                  ),

                // The wizard builds links and intents for other apps: only
                // when automation lets them in.
                if (isPro && automationEnabled)
                  ListTile(
                    title: Text(l10n.settingsMobAutomationWizard),
                    subtitle: Text(l10n.settingsMobAutomationWizardDesc),
                    leading: const PhoneIconTile(LucideIcons.wand2),
                    trailing: const Icon(LucideIcons.chevronRight),
                    onTap: () => context.push(Routes.automationWizard),
                  ),

                // Workflows are run by their person here with Squeezed alone,
                // whatever the switch for other apps says, as a computer runs
                // them (they were hidden while it was off).
                if (isPro)
                  ListTile(
                    key: const ValueKey('automation-workflows-row'),
                    title: Text(l10n.settingsMobWorkflows),
                    subtitle: Text(l10n.settingsMobWorkflowsDesc),
                    leading: const PhoneIconTile(LucideIcons.gitFork),
                    trailing: const Icon(LucideIcons.chevronRight),
                    onTap: () => context.push(Routes.workflowList),
                  ),

                if (isPro && automationEnabled)
                  ListTile(
                    title: Text(l10n.settingsMobScheduledTasks),
                    subtitle: Text(l10n.settingsMobScheduledTasksDesc),
                    leading: const PhoneIconTile(LucideIcons.clock),
                    trailing: const Icon(LucideIcons.chevronRight),
                    onTap: () => context.push(Routes.scheduledTasks),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Section header matching the app's settings sub-screens (orange bar + label).
class _Section extends StatelessWidget {
  final String? title;
  final Widget child;

  const _Section({required this.title, required this.child});

  // The 3.0 look every phone settings page shares (widgets/settings_section.dart).
  @override
  Widget build(BuildContext context) => SettingsSection(title: title, child: child);
}

// ═══════════════════════════════════════════════════════════════════════
// API Key Management Screen (moved from settings_screen.dart - mobile only)
// ═══════════════════════════════════════════════════════════════════════

class _ApiKeyManagementScreen extends ConsumerWidget {
  const _ApiKeyManagementScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final keys = ref.watch(automationKeysProvider);

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: GuideTitle(title: Text(l10n.settingsMobApiKeys), feature: 'api_keys'),
        backgroundColor: Colors.transparent,
        elevation: 0,
        actions: [
          IconButton(
            icon: const Icon(LucideIcons.plus),
            tooltip: l10n.settingsMobCreateApiKey,
            onPressed: () => _showCreateDialog(context),
          ),
        ],
      ),
      body: keys.isEmpty
          ? ZestEmptyState(
              icon: LucideIcons.keyRound,
              title: l10n.apiKeysEmptyTitle,
              message: l10n.apiKeysEmptyMessage,
              actionLabel: l10n.apiKeysEmptyAction,
              onAction: () => _showCreateDialog(context),
            )
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              itemCount: keys.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                final apiKey = keys[index];
                return _ApiKeyCard(apiKey: apiKey);
              },
            ),
    );
  }

  Future<void> _showCreateDialog(BuildContext context) async {
    final dialog = GlobalKey<_CreateApiKeyDialogState>();
    final created = await showZestModal<({AutomationApiKey key, String secret})>(
      context: context,
      size: ZestModalSize.compact,
      onSubmit: () => dialog.currentState?._create(),
      child: _CreateApiKeyDialog(key: dialog),
    );
    if (created == null || !context.mounted) return;
    // The one time the key is shown: only its hash is kept. (The next step,
    // once this one is closed: not a dialog over it.)
    await showApiKeyOnceDialog(context, apiKey: created.key, secret: created.secret);
  }
}

/// Names a new key, with the day it runs out and the host it is kept to, as a
/// computer's dialog does (triggers_view.dart).
class _CreateApiKeyDialog extends ConsumerStatefulWidget {
  const _CreateApiKeyDialog({super.key});

  @override
  ConsumerState<_CreateApiKeyDialog> createState() => _CreateApiKeyDialogState();
}

class _CreateApiKeyDialogState extends ConsumerState<_CreateApiKeyDialog> {
  final _labelController = TextEditingController();

  /// Days until it runs out; null: never, or [_customExpiry].
  int? _expiresInDays;

  /// The day picked with Custom.
  DateTime? _customExpiry;

  /// The one host it works for; null: every host.
  String? _scopeConnectionId;
  String? _scopeLabel;

  /// What is wrong with the name, under its field.
  String? _labelError;
  var _closing = false;

  @override
  void dispose() {
    _labelController.dispose();
    super.dispose();
  }

  Future<void> _pickExpiry() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _customExpiry ?? now.add(const Duration(days: 30)),
      firstDate: now.add(const Duration(days: 1)),
      lastDate: now.add(const Duration(days: 365)),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _customExpiry = picked;
      _expiresInDays = null;
    });
  }

  Future<void> _pickScope() async {
    final res = await ConnectionPickerDialog.show(
      context,
      title: AppLocalizations.of(context)!.zestAutoScopeChoose,
    );
    final picked = res.connection;
    if (picked == null || !mounted) return;
    setState(() {
      _scopeConnectionId = picked.connection.id;
      _scopeLabel = picked.connection.label;
    });
  }

  void _create() {
    if (_closing) return;
    final l10n = AppLocalizations.of(context)!;
    final label = _labelController.text.trim();
    if (label.isEmpty) {
      setState(() => _labelError = l10n.triggersViewLabelRequired);
      return;
    }
    _closing = true;
    final days = _expiresInDays;
    final created = ref.read(automationKeysProvider.notifier).createKey(
          label,
          expiresAt: days == null ? _customExpiry : DateTime.now().add(Duration(days: days)),
          scopeConnectionId: _scopeConnectionId,
        );
    Navigator.of(context).pop(created);
  }

  Widget _chip(String label, {required bool selected, required VoidCallback onTap, Key? key}) => ChoiceChip(
        key: key,
        label: Text(label, style: const TextStyle(fontSize: 12)),
        selected: selected,
        onSelected: (_) => onTap(),
        showCheckmark: false,
        visualDensity: VisualDensity.compact,
      );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final custom = _customExpiry;
    final small = TextStyle(fontSize: 12, color: AppColors.textSecondary);
    final heading = TextStyle(fontSize: 13, color: AppColors.textSecondary);
    return ZestDialogShell(
      size: ZestModalSize.compact,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.keyRound,
      title: l10n.settingsMobCreateApiKey,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _labelController,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            inputFormatters: [LengthLimitingTextInputFormatter(64)],
            onChanged: (_) {
              if (_labelError != null) setState(() => _labelError = null);
            },
            onSubmitted: (_) => _create(),
            decoration: InputDecoration(
              labelText: l10n.settingsMobLabel,
              hintText: l10n.settingsMobApiKeyLabelHint,
              errorText: _labelError,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          Text(l10n.settingsMobExpiration, style: heading),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final days in const [null, 30, 60, 90])
                _chip(
                  days == null ? l10n.settingsMobNever : l10n.settingsMobExpiryDays(days),
                  selected: custom == null && _expiresInDays == days,
                  onTap: () => setState(() {
                    _expiresInDays = days;
                    _customExpiry = null;
                  }),
                ),
              _chip(
                l10n.settingsMobCustom,
                key: const ValueKey('create-api-key-custom'),
                selected: custom != null,
                onTap: _pickExpiry,
              ),
            ],
          ),
          if (custom != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(l10n.settingsMobExpiresOn(automationDate(l10n, custom)), style: small),
            ),
          const SizedBox(height: 16),
          Text(l10n.zestAutoScopeLabel, style: heading),
          const SizedBox(height: 2),
          Text(l10n.zestAutoScopeHelp, style: small),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _chip(
                l10n.zestAutoScopeAll,
                selected: _scopeConnectionId == null,
                onTap: () => setState(() {
                  _scopeConnectionId = null;
                  _scopeLabel = null;
                }),
              ),
              _chip(
                _scopeLabel == null ? l10n.zestAutoScopeSpecific : Redactable.host(_scopeLabel!).displayIn(ref),
                key: const ValueKey('create-api-key-one-host'),
                selected: _scopeConnectionId != null,
                onTap: _pickScope,
              ),
            ],
          ),
        ],
      ),
      secondaryAction: (label: l10n.cancel, onPressed: () => Navigator.of(context).pop()),
      primaryAction: (label: l10n.create, icon: null, onPressed: _create),
    );
  }
}

class _ApiKeyCard extends ConsumerWidget {
  final AutomationApiKey apiKey;

  const _ApiKeyCard({required this.apiKey});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    // The one host it works for, or every host, as a computer's row says.
    final scopeId = apiKey.scopeConnectionId;
    final scopeHost = scopeId == null
        ? null
        : ref
            .watch(connectionsWithDetailsProvider)
            .valueOrNull
            ?.where((c) => c.connection.id == scopeId)
            .firstOrNull;
    final scope = scopeId == null
        ? l10n.zestAutoScopeAll
        : scopeHost == null
            ? l10n.schedHostGone
            : Redactable.host(scopeHost.connection.label).displayIn(ref);
    return Card(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppColors.divider),
      ),
      elevation: 0,
      // No tap to copy: a key is shown once, when it is made, and only its
      // hash and last 4 characters are kept.
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    apiKey.label,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppColors.onSurface,
                    ),
                  ),
                  const SizedBox(height: 4),
                  RedactedText(
                    Redactable.password(apiKey.displayHint),
                    key: ValueKey('api-key-hint-${apiKey.id}'),
                    style: TextStyle(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 12,
                      color: AppColors.onSurfaceDim,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Text(
                        l10n.settingsMobCreatedTime(
                            timeAgoInSentence(l10n, apiKey.createdAt)),
                        style: TextStyle(
                          fontSize: 11,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        apiKey.lastUsedAt != null
                            ? l10n.settingsMobUsedTime(
                                timeAgoInSentence(l10n, apiKey.lastUsedAt!))
                            : l10n.settingsMobNeverUsed,
                        style: TextStyle(
                          fontSize: 11,
                          color: apiKey.lastUsedAt != null
                              ? AppColors.textSecondary
                              : AppColors.onSurfaceDim,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    automationKeyExpiry(l10n, apiKey),
                    style: TextStyle(
                      fontSize: 11,
                      color: apiKey.isExpired
                          ? AppColors.error
                          : (apiKey.daysUntilExpiry != null &&
                                  apiKey.daysUntilExpiry! <= 7)
                              ? AppColors.warning
                              : AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    scope,
                    key: ValueKey('api-key-scope-${apiKey.id}'),
                    style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
                  ),
                ],
              ),
            ),
            PopupMenuButton<String>(
              icon: Icon(LucideIcons.moreVertical,
                  size: 20, color: AppColors.onSurfaceVariant),
              onSelected: (action) {
                switch (action) {
                  case 'rename':
                    _showRenameDialog(context, ref);
                  case 'delete':
                    _showDeleteConfirmation(context, ref);
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  height: menuRowHeight(context),
                  value: 'rename',
                  child: Row(
                    children: [
                      const Icon(LucideIcons.pencil, size: 18),
                      const SizedBox(width: 8),
                      Text(l10n.commonRename),
                    ],
                  ),
                ),
                PopupMenuItem(
                  height: menuRowHeight(context),
                  value: 'delete',
                  child: Row(
                    children: [
                      Icon(LucideIcons.trash2,
                          size: 18, color: AppColors.error),
                      const SizedBox(width: 8),
                      Text(l10n.delete,
                          style: TextStyle(color: AppColors.error)),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showRenameDialog(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context)!;
    // One field: the shell's input dialog, an empty name said under it.
    final newLabel = await showZestInputDialog(
      context: context,
      title: l10n.settingsMobRenameApiKey,
      subtitle: l10n.settingsMobRenameApiKeySubtitle(apiKey.label),
      icon: LucideIcons.pencil,
      fieldLabel: l10n.settingsMobLabel,
      hintText: l10n.settingsMobRenameApiKeyHint,
      initialValue: apiKey.label,
      confirmLabel: l10n.commonRename,
      validator: (v) => v.trim().isEmpty ? l10n.settingsMobRequired : null,
    );
    if (newLabel == null) return;
    ref.read(automationKeysProvider.notifier).renameKey(apiKey.id, newLabel.trim());
  }

  Future<void> _showDeleteConfirmation(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context)!;
    // The app's own question (it was a plain dialog built here).
    final sure = await ZestConfirmDialog.show(
      context,
      tone: ZestDialogTone.destructive,
      title: l10n.settingsMobDeleteKey,
      body: l10n.settingsMobDeleteKeyBody(apiKey.label),
      confirmLabel: l10n.delete,
    );
    if (sure != true) return;
    ref.read(automationKeysProvider.notifier).deleteKey(apiKey.id);
    if (context.mounted) showTopSnackBar(context, l10n.settingsMobKeyDeleted(apiKey.label));
  }
}
