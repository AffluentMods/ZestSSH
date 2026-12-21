import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/plugins/marketplace_client.dart';
import 'package:zestssh/features/plugins/plugin_blocklist_sync.dart';
import 'package:zestssh/features/plugins/plugin_host_scope.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_providers.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';
import 'package:zestssh/features/plugins/ui/plugin_panel_renderer.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/time_ago.dart' show timeAgoInSentence;
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';

/// Plugins management & Marketplace page (6.0 plan items B4, B8, B13, B14, B15).
class PluginsPage extends StatefulWidget {
  const PluginsPage({
    super.key,
    required this.runtime,
    this.marketplace,
    this.approvalBridge,
    this.blocklistSync,
    this.loadPersonalHostCatalog,
    this.onSideloadRequested,
    this.onPickSideloadBytes,
    this.entitled = true,
    this.onUpgrade,
  });

  final PluginRuntimeManager runtime;
  final MarketplaceClient? marketplace;
  final PluginUiApprovalBridge? approvalBridge;
  final PluginBlocklistSyncService? blocklistSync;

  /// Loads personal-space hosts and groups for the per-plugin host scope picker.
  final Future<PluginHostScopeCatalog> Function()? loadPersonalHostCatalog;
  final VoidCallback? onSideloadRequested;

  /// Optional test hook overriding the OS file picker for local `.zestplugin` sideloads.
  final Future<Uint8List?> Function()? onPickSideloadBytes;

  /// Whether the plan has plugins (Squeezed). Without it the page can be
  /// looked through, and what is installed turned off or removed; installing
  /// and running lead to [onUpgrade].
  final bool entitled;
  final VoidCallback? onUpgrade;

  @override
  State<PluginsPage> createState() => _PluginsPageState();
}

class _PluginsPageState extends State<PluginsPage> with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  final _searchCtrl = TextEditingController();
  MarketplaceCatalogResult? _catalog;
  String? _statusMessage;
  var _busy = false;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    widget.approvalBridge?.attach(
      confirmAction: _confirmPluginActionDialog,
      personalStepUp: _confirmPersonalStepUpDialog,
    );
    widget.runtime.initializeFromDisk().then((_) {
      if (mounted) setState(() {});
    });
    _refreshBlocklistQuietly();
    _loadCatalog();
  }

  Future<void> _refreshBlocklistQuietly() async {
    final sync = widget.blocklistSync;
    if (sync == null) return;
    await sync.sync(force: true);
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.approvalBridge?.detach();
    _tabs.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<bool> _confirmPluginActionDialog({
    required String pluginId,
    required String pluginName,
    required PluginTrustTier trustTier,
    required String callName,
    required String hostId,
    required String summary,
  }) async {
    // The host by the name and address the person gave it, never its id: the
    // question is which server a command runs on.
    final hostShown = hostId.isEmpty ? '' : await _hostShown(hostId);
    if (!mounted) return false;
    final l10n = AppLocalizations.of(context);
    final allowed = await ZestConfirmDialog.show(
      context,
      tone: ZestDialogTone.warning,
      icon: LucideIcons.shieldAlert,
      title: l10n?.pluginsTitle ?? 'Plugins',
      body: '$pluginName ($pluginId) - ${trustTier.label}',
      bullets: [
        callName,
        if (hostShown.isNotEmpty) hostShown,
      ],
      warning: summary,
      cancelLabel: l10n?.cancel ?? 'Cancel',
      confirmLabel: l10n?.pluginsAllowOnceButton ?? 'Allow once',
    );
    return allowed ?? false;
  }

  Future<String> _hostShown(String hostId) async {
    try {
      final catalog = await widget.loadPersonalHostCatalog?.call();
      for (final h in catalog?.hosts ?? const <PluginScopeHost>[]) {
        if (h.id == hostId) return '${h.label} (${h.address})';
      }
    } catch (_) {
      // Shown by its id below.
    }
    return hostId;
  }

  /// True, after leading to the upgrade page, where the plan has no plugins.
  bool _leadsToUpgrade() {
    if (widget.entitled) return false;
    widget.onUpgrade?.call();
    return true;
  }

  Future<bool> _confirmPersonalStepUpDialog(String pluginId, PluginPermission permission) async {
    if (!mounted) return false;
    final l10n = AppLocalizations.of(context);
    final allowed = await ZestConfirmDialog.show(
      context,
      tone: permission.highestRisk ? ZestDialogTone.destructive : ZestDialogTone.warning,
      icon: permission.highestRisk ? LucideIcons.alertTriangle : LucideIcons.shieldCheck,
      title: permission.title,
      body: '$pluginId (${permission.id})',
      warning: permission.highestRisk ? null : permission.warning,
      detail: permission.highestRisk
          ? Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: ZestTokens.statusCritical.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: ZestTokens.statusCritical.withValues(alpha: 0.55)),
              ),
              child: Text(
                permission.warning,
                style: TextStyle(
                  fontFamily: 'GeistSans',
                  fontSize: 13,
                  height: 1.45,
                  fontWeight: FontWeight.w700,
                  color: ZestTokens.statusCritical,
                ),
              ),
            )
          : null,
      cancelLabel: l10n?.cancel ?? 'Cancel',
      confirmLabel: l10n?.pluginsGrantPermissionButton ?? 'Grant permission',
    );
    return allowed ?? false;
  }

  Future<void> _runInstalledPlugin(InstalledPlugin plugin) async {
    if (_leadsToUpgrade()) return;
    setState(() {
      _busy = true;
      _statusMessage = '${plugin.manifest.name}...';
    });
    try {
      final result = await widget.runtime.runPlugin(plugin.manifest.id);
      if (!mounted) return;
      final panel = plugin.renderedPanels['main'];
      setState(() {
        _statusMessage = result.status.name == 'ok'
            ? '${plugin.manifest.name}: OK'
            : '${plugin.manifest.name}: ${result.error ?? result.status.name}';
      });
      if (panel != null && mounted) {
        // What an action of the panel renders again is drawn in place.
        final shown = ValueNotifier<Map<String, Object?>>(panel);
        var open = true;
        await showZestModal<void>(
          context: context,
          size: ZestModalSize.large,
          child: SizedBox(
            width: 720,
            height: 540,
            child: ValueListenableBuilder<Map<String, Object?>>(
              valueListenable: shown,
              builder: (_, tree, _) => PluginPanelRenderer(
                pluginName: plugin.manifest.name,
                trustTier: plugin.trustTier,
                tree: tree,
                onAction: (actionId, payload) async {
                  await widget.runtime.runPlugin(
                    plugin.manifest.id,
                    dispatchEvent: 'panel.action',
                    eventPayload: {'actionId': actionId, 'payload': payload},
                  );
                  final next = plugin.renderedPanels['main'];
                  if (open && next != null) shown.value = next;
                },
              ),
            ),
          ),
        );
        open = false;
        shown.dispose();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadCatalog() async {
    final client = widget.marketplace;
    if (client == null) return;
    final res = await client.fetchCatalog(query: _searchCtrl.text);
    if (!mounted) return;
    setState(() => _catalog = res);
  }

  Future<void> _editHostScope(InstalledPlugin plugin) async {
    final catalog = widget.loadPersonalHostCatalog != null
        ? await widget.loadPersonalHostCatalog!()
        : const PluginHostScopeCatalog();
    if (!mounted) return;
    final picked = await showZestModal<Set<String>>(
      context: context,
      size: ZestModalSize.standard,
      child: _PluginHostScopeDialog(
        pluginName: plugin.manifest.name,
        catalog: catalog,
        initialSelectedIds: plugin.grantedHostIds,
      ),
    );
    if (picked == null || !mounted) return;
    final allowed = personalOnlyHostIds(picked, catalog);
    widget.runtime.setHostScope(plugin.manifest.id, allowed);
    setState(() {});
  }

  Future<void> _togglePermission(InstalledPlugin plugin, PluginPermission perm, bool enable) async {
    if (!enable) {
      widget.runtime.revokePermission(plugin.manifest.id, perm);
      setState(() => _statusMessage = 'Revoked ${perm.id} from ${plugin.manifest.name}.');
      return;
    }
    final outcome = await widget.runtime.grantPermission(plugin.manifest.id, perm);
    if (!mounted) return;
    setState(() {
      _statusMessage = outcome.approved
          ? 'Granted ${perm.id} to ${plugin.manifest.name}.'
          : (outcome.refusalReason ?? 'Permission grant declined.');
    });
  }

  Future<void> _installFromMarketplace(MarketplacePluginListing listing) async {
    if (_leadsToUpgrade()) return;
    final client = widget.marketplace;
    if (client == null) return;
    setState(() => _busy = true);
    try {
      final bytes = await client.downloadPackage(listing.id, listing.version);
      await widget.runtime.install(bytes);
      if (!mounted) return;
      setState(() => _statusMessage = 'Installed ${listing.name} (${listing.trustTier.label}). All risky permissions start OFF.');
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMessage = 'Install failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showAiPromptDialog() {
    final prompt = generateAiBuilderPrompt();
    final l10n = AppLocalizations.of(context);
    showZestModal<void>(
      context: context,
      size: ZestModalSize.standard,
      child: Builder(
        builder: (ctx) => Material(
          color: ZestTokens.surfaceRaised,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: ZestTokens.border),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(LucideIcons.sparkles, color: ZestTokens.brand, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${l10n?.pluginsBuildWithAi ?? 'Build with AI'} (v$kPluginApiVersion)',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    l10n?.pluginsAiPromptIntro ??
                        'Copy this schema-verified prompt into ZestSSH AI or any AI coding assistant:',
                    style: TextStyle(color: ZestTokens.textSecondary, fontSize: 13),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    constraints: const BoxConstraints(maxHeight: 280),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: ZestTokens.surfaceSunken,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: SingleChildScrollView(
                      child: SelectableText(
                        prompt,
                        style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: ZestTokens.textPrimary),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      ZestButton(
                        label: l10n?.copy ?? 'Copy',
                        variant: ZestButtonVariant.secondary,
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: prompt));
                          Navigator.of(ctx).pop();
                          setState(() => _statusMessage = l10n?.copy ?? '');
                        },
                      ),
                      const SizedBox(width: 8),
                      ZestButton(
                        label: l10n?.close ?? 'Close',
                        variant: ZestButtonVariant.primary,
                        onPressed: () => Navigator.of(ctx).pop(),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showSideloadWarning() async {
    if (_leadsToUpgrade()) return;
    final l10n = AppLocalizations.of(context);
    final ok = await ZestConfirmDialog.show(
      context,
      tone: ZestDialogTone.warning,
      title: l10n?.pluginsSideloadWarningTitle ?? 'Install local plugin file?',
      body: '',
      warning: l10n?.pluginsSideloadWarningBody ??
          'Warning: Nobody has reviewed or signed this local .zestplugin file.',
      cancelLabel: l10n?.cancel ?? 'Cancel',
      confirmLabel: l10n?.pluginsSideloadConfirm ?? 'I understand, choose file',
    );
    if (ok != true || !mounted) return;
    if (widget.onSideloadRequested != null) {
      widget.onSideloadRequested!.call();
      return;
    }
    await _pickAndInstallSideload();
  }

  Future<Uint8List?> _pickLocalPluginBytes() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['zestplugin', 'zip'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return null;
    final file = picked.files.first;
    if (file.size > kPluginArchiveMaxBytes) {
      throw const PluginVerificationException('archive_too_large', 'Archive exceeds 4 MiB ceiling.');
    }
    if (file.bytes != null) return file.bytes!;
    final path = file.path;
    if (path == null || path.isEmpty) return null;
    final diskFile = File(path);
    if (await diskFile.length() > kPluginArchiveMaxBytes) {
      throw const PluginVerificationException('archive_too_large', 'Archive exceeds 4 MiB ceiling.');
    }
    return diskFile.readAsBytes();
  }

  Future<void> _pickAndInstallSideload() async {
    setState(() => _busy = true);
    try {
      final bytes = widget.onPickSideloadBytes != null
          ? await widget.onPickSideloadBytes!()
          : await _pickLocalPluginBytes();
      if (bytes == null || !mounted) return;
      final installed = await widget.runtime.install(bytes, allowSideload: true);
      if (!mounted) return;
      setState(() {
        _statusMessage = '${installed.manifest.name} (${installed.trustTier.label})';
      });
    } on PluginVerificationException catch (e) {
      if (!mounted) return;
      setState(() => _statusMessage = e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMessage = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final installed = widget.runtime.installedPlugins;
    final staleBlocklist = widget.runtime.blocklist.isStale;
    final corruptedBlocklist = widget.runtime.blocklist.isCorrupted;
    final lastGoodBlocklistAt = widget.runtime.blocklist.lastGoodAtUtc;

    return Material(
      color: ZestTokens.surfaceBase,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  l10n?.pluginsTitle ?? 'Plugins',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: ZestTokens.textPrimary),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ZestButton(
                      key: const ValueKey('plugins-build-ai'),
                      label: l10n?.pluginsBuildWithAi ?? 'Build with AI',
                      icon: LucideIcons.sparkles,
                      variant: ZestButtonVariant.secondary,
                      onPressed: _showAiPromptDialog,
                    ),
                    ZestButton(
                      key: const ValueKey('plugins-sideload'),
                      label: l10n?.pluginsInstallLocalFile ?? 'Install local file',
                      icon: LucideIcons.upload,
                      variant: ZestButtonVariant.ghost,
                      onPressed: _showSideloadWarning,
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (lastGoodBlocklistAt != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Text(
                l10n != null
                    ? l10n.pluginsBlocklistLastUpdated(timeAgoInSentence(l10n, lastGoodBlocklistAt.toLocal()))
                    : 'Revocation list updated ${lastGoodBlocklistAt.toUtc().toIso8601String()}',
                key: const ValueKey('plugins-blocklist-last-good'),
                style: TextStyle(fontSize: 11.5, color: ZestTokens.textMuted),
              ),
            ),
          if (!widget.entitled)
            Container(
              key: const ValueKey('plugins-need-squeezed'),
              margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: ZestTokens.surfaceRaised,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: ZestTokens.border),
              ),
              child: Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    l10n?.pluginsNeedSqueezed ?? 'Using plugins needs Personal Pro - Squeezed. Every plugin is free.',
                    style: TextStyle(color: ZestTokens.textPrimary, fontSize: 13),
                  ),
                  ZestButton(
                    label: l10n?.deskUnlockWithSqueezed ?? 'Unlock with Personal Pro - Squeezed',
                    onPressed: widget.onUpgrade,
                  ),
                ],
              ),
            ),
          if (widget.runtime.consentUnverified)
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: ZestTokens.statusCritical.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: ZestTokens.statusCritical.withValues(alpha: 0.45)),
              ),
              child: Text(
                l10n?.pluginsConsentUnverifiedBanner ??
                    'Plugin consent could not be verified. Saved records were preserved and plugins are paused with zero permissions until your keychain is unlocked.',
                style: TextStyle(color: ZestTokens.textPrimary, fontSize: 13),
              ),
            ),
          if (staleBlocklist || corruptedBlocklist)
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: ZestTokens.statusWarning.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: ZestTokens.statusWarning.withValues(alpha: 0.45)),
              ),
              child: Text(
                corruptedBlocklist
                    ? (l10n?.pluginsBlocklistCorruptedBanner ??
                        'Revocation list is corrupted: community plugins are paused until the next signed refresh.')
                    : (l10n?.pluginsBlocklistStaleBanner ??
                        'Revocation list is out of date while offline. Installed plugins still run locally.'),
                style: TextStyle(color: ZestTokens.textPrimary, fontSize: 13),
              ),
            ),
          if (_statusMessage != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(_statusMessage!, style: TextStyle(color: ZestTokens.brandInk, fontSize: 12.5)),
            ),
          TabBar(
            controller: _tabs,
            tabs: [
              Tab(text: '${AppLocalizations.of(context)?.pluginsInstalledTab ?? 'Installed'} (${installed.length})'),
              Tab(text: AppLocalizations.of(context)?.pluginsMarketplaceTab ?? 'Marketplace'),
            ],
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                _buildInstalledTab(installed),
                _buildMarketplaceTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInstalledTab(List<InstalledPlugin> installed) {
    final l10n = AppLocalizations.of(context);
    if (installed.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            l10n?.pluginsEmptyInstalled ?? 'No plugins installed yet. Browse the Marketplace or click Build with AI.',
            textAlign: TextAlign.center,
            style: TextStyle(color: ZestTokens.textSecondary),
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: installed.length,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (_, idx) => _buildInstalledCard(installed[idx]),
    );
  }

  Widget _buildInstalledCard(InstalledPlugin plugin) {
    final l10n = AppLocalizations.of(context);
    final exfilPairs = detectExfiltrationPairs(plugin.manifest.permissionSet);
    final exfilPairText = exfilPairs.map((p) => '${p.$1.id} + ${p.$2.id}').join(', ');
    return Material(
      color: ZestTokens.surfaceRaised,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: ZestTokens.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${plugin.manifest.name}  v${plugin.manifest.version}',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary),
                    ),
                    Text(
                      '${plugin.manifest.id} (${plugin.trustTier.label}) by ${plugin.manifest.author}',
                      style: TextStyle(fontSize: 12, color: ZestTokens.textSecondary),
                    ),
                  ],
                ),
              ),
              ZestButton(
                label: l10n?.pluginsRunButton ?? 'Run',
                icon: LucideIcons.play,
                variant: ZestButtonVariant.secondary,
                onPressed: (_busy || !plugin.enabled) ? null : () => _runInstalledPlugin(plugin),
              ),
              const SizedBox(width: 8),
              Switch(
                value: plugin.enabled,
                onChanged: (v) {
                  widget.runtime.setEnabled(plugin.manifest.id, v);
                  setState(() {});
                },
              ),
              IconButton(
                tooltip: l10n?.pluginsUninstallTooltip ?? 'Uninstall plugin',
                icon: Icon(LucideIcons.trash2, size: 18, color: ZestTokens.statusCritical),
                onPressed: () {
                  widget.runtime.uninstall(plugin.manifest.id);
                  setState(() => _statusMessage = 'Uninstalled ${plugin.manifest.name} and wiped its local storage.');
                },
              ),
            ],
          ),
          if (plugin.disabledReason != null) ...[
            const SizedBox(height: 6),
            Text(plugin.disabledReason!, style: TextStyle(color: ZestTokens.statusCritical, fontSize: 12.5)),
          ],
          if (exfilPairs.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              l10n?.pluginsHighRiskCombination(exfilPairText) ?? 'HIGH RISK COMBINATION: $exfilPairText',
              style: TextStyle(color: ZestTokens.statusCritical, fontWeight: FontWeight.w700, fontSize: 12.5),
            ),
          ],
          if (pluginDeclaresHostScopedPermission(plugin.manifest.permissionSet)) ...[
            const SizedBox(height: 10),
            Container(
              key: ValueKey('plugin-host-scope-${plugin.manifest.id}'),
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: ZestTokens.surfaceSunken,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: ZestTokens.border),
              ),
              child: Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(LucideIcons.server, size: 16, color: ZestTokens.textSecondary),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              l10n?.pluginsHostScopeLabel ?? 'Host access',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: ZestTokens.textPrimary,
                              ),
                            ),
                            Text(
                              plugin.grantedHostIds.isEmpty
                                  ? (l10n?.pluginsHostScopeNone ?? 'No hosts allowed')
                                  : (l10n?.pluginsHostScopeCount(plugin.grantedHostIds.length) ??
                                      '${plugin.grantedHostIds.length} host(s) allowed'),
                              style: TextStyle(fontSize: 12, color: ZestTokens.textSecondary),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  ZestButton(
                    key: ValueKey('plugin-host-scope-btn-${plugin.manifest.id}'),
                    label: l10n?.pluginsHostScopeChooseButton ?? 'Choose hosts',
                    variant: ZestButtonVariant.secondary,
                    onPressed: _busy ? null : () => _editHostScope(plugin),
                  ),
                ],
              ),
            ),
          ],
          if (plugin.manifest.permissions.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final mp in plugin.manifest.permissions)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: plugin.grantedPermissions.contains(mp.permission),
                onChanged: (v) => _togglePermission(plugin, mp.permission, v),
                title: Text(
                  '${mp.permission.title} (${mp.permission.id})',
                  style: TextStyle(color: ZestTokens.statusCritical, fontWeight: FontWeight.w700, fontSize: 13),
                ),
                subtitle: Text(
                  '${mp.permission.warning}\n${l10n?.pluginsDeclaredReason(mp.reason) ?? 'Declared reason: ${mp.reason}'}',
                  style: TextStyle(color: ZestTokens.textSecondary, fontSize: 12),
                ),
              ),
          ],
        ],
      ),
      ),
    );
  }

  Widget _buildMarketplaceTab() {
    final l10n = AppLocalizations.of(context);
    final catalog = _catalog;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(14),
          child: TextField(
            controller: _searchCtrl,
            onChanged: (_) => _loadCatalog(),
            decoration: InputDecoration(
              prefixIcon: const Icon(LucideIcons.search, size: 18),
              hintText: l10n?.pluginsSearchHint ?? 'Search Marketplace plugins...',
            ),
          ),
        ),
        if (catalog == null)
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  l10n?.pluginsOfflineNotice ??
                      'Marketplace is unreachable right now. Installed plugins continue working offline.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: ZestTokens.textSecondary),
                ),
              ),
            ),
          )
        else if (catalog.offline)
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  catalog.notice ??
                      l10n?.pluginsOfflineNotice ??
                      'Marketplace is unreachable right now. Installed plugins continue working offline.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: ZestTokens.textSecondary),
                ),
              ),
            ),
          )
        else
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              itemCount: catalog.listings.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (_, idx) {
                final item = catalog.listings[idx];
                final already = widget.runtime.getPlugin(item.id) != null;
                final actionLabel = already
                    ? (l10n?.pluginsInstalledTab ?? 'Installed')
                    : (l10n?.pluginsInstallButton ?? 'Install');
                return Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: ZestTokens.surfaceRaised,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: ZestTokens.border),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${item.name}  v${item.version}  [${item.trustTier.label}]',
                              style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary),
                            ),
                            const SizedBox(height: 4),
                            Text(item.description, style: TextStyle(fontSize: 12.5, color: ZestTokens.textSecondary)),
                            const SizedBox(height: 4),
                            Text(
                              'By ${item.author} - ${item.aggregateDownloads} downloads',
                              style: TextStyle(fontSize: 11.5, color: ZestTokens.textMuted),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      ZestButton(
                        label: actionLabel,
                        variant: already ? ZestButtonVariant.ghost : ZestButtonVariant.primary,
                        onPressed: (already || _busy) ? null : () => _installFromMarketplace(item),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}

class _PluginHostScopeDialog extends StatefulWidget {
  const _PluginHostScopeDialog({
    required this.pluginName,
    required this.catalog,
    required this.initialSelectedIds,
  });

  final String pluginName;
  final PluginHostScopeCatalog catalog;
  final Set<String> initialSelectedIds;

  @override
  State<_PluginHostScopeDialog> createState() => _PluginHostScopeDialogState();
}

class _PluginHostScopeDialogState extends State<_PluginHostScopeDialog> {
  late final Set<String> _selectedIds;
  final _searchCtrl = TextEditingController();
  var _query = '';

  @override
  void initState() {
    super.initState();
    _selectedIds = personalOnlyHostIds(widget.initialSelectedIds, widget.catalog);
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _toggleGroup(String groupId, Set<String> memberIds) {
    setState(() {
      final allSelected = memberIds.isNotEmpty && memberIds.every(_selectedIds.contains);
      if (allSelected) {
        _selectedIds.removeAll(memberIds);
      } else {
        _selectedIds.addAll(memberIds);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final personalHosts = widget.catalog.personalHosts;
    final groupNames = widget.catalog.groupNamesById;
    final q = _query.trim().toLowerCase();

    final visibleGroups = <(PluginScopeGroup, Set<String>)>[];
    for (final g in widget.catalog.groups) {
      final members = hostIdsInGroup(g.id, widget.catalog);
      if (members.isEmpty) continue;
      if (q.isNotEmpty && !g.name.toLowerCase().contains(q)) continue;
      visibleGroups.add((g, members));
    }

    final visibleHosts = [
      for (final h in personalHosts)
        if (q.isEmpty ||
            h.label.toLowerCase().contains(q) ||
            h.address.toLowerCase().contains(q) ||
            (h.groupId != null && (groupNames[h.groupId!] ?? '').toLowerCase().contains(q)))
          h,
    ];

    final maxHeight = MediaQuery.sizeOf(context).height * 0.8;

    return Material(
      color: ZestTokens.surfaceRaised,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: ZestTokens.border),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 540, maxHeight: maxHeight),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(LucideIcons.server, color: ZestTokens.brand, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n?.pluginsHostScopeDialogTitle(widget.pluginName) ?? 'Hosts for ${widget.pluginName}',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                l10n?.pluginsHostScopePersonalOnly ??
                    'Only hosts in your personal space can be shared with plugins. Team hosts are not included.',
                style: TextStyle(fontSize: 12.5, color: ZestTokens.textSecondary),
              ),
              if (personalHosts.isNotEmpty) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _searchCtrl,
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(LucideIcons.search, size: 18),
                    hintText: l10n?.pluginsHostScopeSearchHint ?? 'Filter hosts or groups\u2026',
                    isDense: true,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Flexible(
                child: personalHosts.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24),
                        child: Text(
                          l10n?.pluginsHostScopeNoPersonalHosts ?? 'No personal hosts saved yet.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: ZestTokens.textSecondary, fontSize: 13),
                        ),
                      )
                    : ListView(
                        shrinkWrap: true,
                        children: [
                          if (visibleGroups.isNotEmpty) ...[
                            Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: Text(
                                l10n?.pluginsHostScopeGroupsSection ?? 'Groups',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: ZestTokens.textMuted,
                                ),
                              ),
                            ),
                            for (final entry in visibleGroups)
                              Builder(
                                builder: (_) {
                                  final g = entry.$1;
                                  final members = entry.$2;
                                  final selectedCount = members.where(_selectedIds.contains).length;
                                  final bool? triValue = selectedCount == 0
                                      ? false
                                      : (selectedCount == members.length ? true : null);
                                  return CheckboxListTile(
                                    key: ValueKey('host-scope-group-${g.id}'),
                                    contentPadding: EdgeInsets.zero,
                                    dense: true,
                                    tristate: true,
                                    value: triValue,
                                    onChanged: (_) => _toggleGroup(g.id, members),
                                    title: Text(g.name, style: TextStyle(color: ZestTokens.textPrimary, fontSize: 13.5)),
                                    subtitle: Text(
                                      l10n?.pluginsHostScopeGroupCount(members.length) ?? '${members.length} host(s)',
                                      style: TextStyle(color: ZestTokens.textSecondary, fontSize: 12),
                                    ),
                                  );
                                },
                              ),
                            const SizedBox(height: 8),
                          ],
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Text(
                              l10n?.pluginsHostScopeHostsSection ?? 'Hosts',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: ZestTokens.textMuted,
                              ),
                            ),
                          ),
                          for (final host in visibleHosts)
                            CheckboxListTile(
                              key: ValueKey('host-scope-host-${host.id}'),
                              contentPadding: EdgeInsets.zero,
                              dense: true,
                              value: _selectedIds.contains(host.id),
                              onChanged: (checked) {
                                setState(() {
                                  if (checked == true) {
                                    _selectedIds.add(host.id);
                                  } else {
                                    _selectedIds.remove(host.id);
                                  }
                                });
                              },
                              title: Text(host.label, style: TextStyle(color: ZestTokens.textPrimary, fontSize: 13.5)),
                              subtitle: Text(
                                host.groupId != null && groupNames[host.groupId!] != null
                                    ? '${host.address} - ${groupNames[host.groupId!]!}'
                                    : host.address,
                                style: TextStyle(color: ZestTokens.textSecondary, fontSize: 12),
                              ),
                            ),
                        ],
                      ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_selectedIds.isNotEmpty)
                    ZestButton(
                      key: const ValueKey('host-scope-clear'),
                      label: l10n?.pluginsHostScopeClearButton ?? 'Clear all',
                      variant: ZestButtonVariant.ghost,
                      onPressed: () => setState(_selectedIds.clear),
                    ),
                  ZestButton(
                    label: l10n?.cancel ?? 'Cancel',
                    variant: ZestButtonVariant.ghost,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  ZestButton(
                    key: const ValueKey('host-scope-save'),
                    label: l10n?.save ?? 'Save',
                    variant: ZestButtonVariant.primary,
                    onPressed: () => Navigator.of(context).pop(Set<String>.of(_selectedIds)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
