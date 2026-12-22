import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/mcp/widgets/mcp_dialogs.dart' show McpCommandBox;
import 'package:zestssh/features/plugins/marketplace_client.dart';
import 'package:zestssh/features/plugins/plugin_blocklist_sync.dart';
import 'package:zestssh/features/plugins/plugin_host_scope.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_providers.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';
import 'package:zestssh/features/plugins/ui/plugin_panel_renderer.dart';
import 'package:zestssh/features/plugins/ui/plugin_words.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/time_ago.dart' show timeAgoInSentence;
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_empty_state.dart';
import 'package:zestssh/ui/widgets/zest_page_header.dart';
import 'package:zestssh/ui/widgets/zest_section_header.dart';
import 'package:zestssh/ui/widgets/zest_switch.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/hidden_characters.dart' show visibleCommand;
import 'package:zestssh/utils/platform_utils.dart' show isDesktopPlatform;

/// Plugins: what is installed, with what each may do and reach, and the
/// Marketplace.
class PluginsPage extends StatefulWidget {
  const PluginsPage({
    super.key,
    required this.runtime,
    this.marketplace,
    this.approvalBridge,
    this.blocklistSync,
    this.loadPersonalHostCatalog,
    this.onPickSideloadBytes,
    this.onStartConsentOver,
    this.verifyPerson,
    this.entitled = true,
    this.onUpgrade,
    this.titled = false,
    this.active = true,
  });

  final PluginRuntimeManager runtime;
  final MarketplaceClient? marketplace;
  final PluginUiApprovalBridge? approvalBridge;
  final PluginBlocklistSyncService? blocklistSync;

  /// Loads personal-space hosts and groups for the per-plugin host scope picker.
  final Future<PluginHostScopeCatalog> Function()? loadPersonalHostCatalog;

  /// Optional test hook overriding the OS file picker for local `.zestplugin` sideloads.
  final Future<Uint8List?> Function()? onPickSideloadBytes;

  /// Puts a new key in the place of one that is gone for good
  /// ([PluginRuntimeManager.startConsentOver]).
  final Future<void> Function()? onStartConsentOver;

  /// Checks that it is this device's person (its own check or the app's PIN)
  /// before the plugin named is given a permission of the highest risk.
  final Future<bool> Function(BuildContext context, String pluginName)? verifyPerson;

  /// Whether the plan has plugins (Squeezed). Without it the page can be
  /// looked through, and what is installed turned off or removed; installing
  /// and running lead to [onUpgrade].
  final bool entitled;
  final VoidCallback? onUpgrade;

  /// The computer's shell shows the page as one of its own, with its name in
  /// its head; a phone's page has it in the bar above.
  final bool titled;

  /// Whether the page is the one in front. Come back to, it asks the
  /// Marketplace again, with what it knew still shown.
  final bool active;

  @override
  State<PluginsPage> createState() => _PluginsPageState();
}

enum _PluginsTab { installed, marketplace }

class _PluginsPageState extends State<PluginsPage> {
  var _tab = _PluginsTab.installed;

  /// The plugin shown beside the list, where the page is wide.
  String? _selectedId;

  /// The plugins whose last result was put away with Close.
  final _closedResults = <String>{};

  /// Counts the runs: each result starts as one of its own.
  var _runs = 0;

  /// Whether the page has room for the list and one plugin side by side.
  var _wide = false;

  final _searchCtrl = TextEditingController();

  /// The whole catalog, null while it is asked for. Searched here: what is
  /// looked for is not sent anywhere.
  MarketplaceCatalogResult? _catalog;
  ({String text, bool bad})? _status;
  var _busy = false;
  Object? _attached;

  /// The commands allowed for the rest of the run that goes on now, each by
  /// its plugin and its exact text.
  final _allowedForRun = <String>{};

  AppLocalizations get _l10n => AppLocalizations.of(context)!;

  @override
  void initState() {
    super.initState();
    _attached = widget.approvalBridge?.attach(
      confirmAction: _confirmPluginActionDialog,
      personalStepUp: _confirmPersonalStepUpDialog,
    );
    widget.runtime.initializeFromDisk().then((_) {
      if (!mounted) return;
      setState(() {
        // Nothing installed: what there is to install, not an empty list.
        if (widget.marketplace != null && widget.runtime.installedPlugins.isEmpty) _tab = _PluginsTab.marketplace;
      });
    });
    _refreshBlocklistQuietly();
    _loadCatalog();
  }

  @override
  void didUpdateWidget(PluginsPage old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) {
      _refreshBlocklistQuietly();
      _loadCatalog(quietly: true);
    }
  }

  @override
  void dispose() {
    final attached = _attached;
    if (attached != null) widget.approvalBridge?.detach(attached);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _say(String text, {bool bad = false}) {
    if (mounted) setState(() => _status = (text: text, bad: bad));
  }

  /// [error] in words: ours as it is, another's by its kind.
  String _why(Object error) => switch (error) {
        PluginVerificationException(:final message) => message,
        _ => errorKind(error),
      };

  Future<void> _refreshBlocklistQuietly() async {
    final sync = widget.blocklistSync;
    if (sync == null) return;
    await sync.sync(force: true);
    if (mounted) setState(() {});
  }

  Future<void> _loadCatalog({bool quietly = false}) async {
    final client = widget.marketplace;
    if (client == null) return;
    if (_catalog != null && !quietly) setState(() => _catalog = null);
    final res = await client.fetchCatalog();
    // Asked by itself and not reached: what was known stays.
    if (quietly && res.offline && _catalog != null) return;
    if (mounted) setState(() => _catalog = res);
  }

  // What a plugin asks.

  Future<bool> _confirmPluginActionDialog({
    required String pluginId,
    required String pluginName,
    required PluginTrustTier trustTier,
    required String callName,
    required String hostId,
    required String summary,
  }) async {
    final remembered = '$pluginId\n$callName\n$summary';
    if (_allowedForRun.contains(remembered)) return true;
    // The host by the name and address the person gave it, never its id: the
    // question is which server a command runs on.
    final hostShown = hostId.isEmpty ? '' : await _hostShown(hostId);
    if (!mounted) return false;
    // A command read once is the same command on the next server. Only a
    // command: a change of a host is a question of its own each time.
    final mayRepeat =
        callName == 'commands.run' && (widget.runtime.getPlugin(pluginId)?.grantedHostIds.length ?? 0) > 1;
    var repeat = false;
    final allowed = await ZestConfirmDialog.show(
      context,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.shieldAlert,
      title: _l10n.pluginsAskTitle(pluginName),
      body: callName == 'commands.run' ? _l10n.pluginsAskCommand(hostShown) : _l10n.pluginsAskChange(hostShown),
      detail: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          McpCommandBox(visibleCommand(summary, keepLines: callName != 'commands.run')),
          if (mayRepeat)
            StatefulBuilder(
              builder: (_, set) => CheckboxListTile(
                key: const ValueKey('plugin-ask-repeat'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                dense: true,
                value: repeat,
                onChanged: (v) => set(() => repeat = v ?? false),
                title: Text(_l10n.pluginsAskRepeat, style: TextStyle(color: ZestTokens.textPrimary, fontSize: 13)),
              ),
            ),
        ],
      ),
      cancelLabel: _l10n.cancel,
      confirmLabel: _l10n.pluginsAllowOnceButton,
      autofocusConfirm: false,
    );
    if (allowed == true && repeat) _allowedForRun.add(remembered);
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

  Future<bool> _confirmPersonalStepUpDialog(String pluginId, PluginPermission permission) async {
    if (!mounted) return false;
    final plugin = widget.runtime.getPlugin(pluginId);
    final name = plugin?.manifest.name ?? pluginId;
    final risky = permission.highestRisk;
    final allowed = await ZestConfirmDialog.show(
      context,
      tone: risky ? ZestDialogTone.destructive : ZestDialogTone.neutral,
      icon: risky ? LucideIcons.alertTriangle : LucideIcons.shieldCheck,
      title: permission.titleIn(_l10n),
      body: name,
      detail: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (risky) ...[
            Text(
              _l10n.pluginsHighestRisk,
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: ZestTokens.statusCritical),
            ),
            const SizedBox(height: 4),
          ],
          Text(
            [
              permission.warningIn(_l10n),
              // Where it may send to: that is what is agreed to.
              if (permission == PluginPermission.network && plugin != null)
                _l10n.pluginsDomains(plugin.manifest.domains.join(', ')),
            ].join('\n'),
            key: const ValueKey('plugin-permission-warning'),
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              fontWeight: risky ? FontWeight.w600 : FontWeight.w400,
              color: risky ? ZestTokens.statusCritical : ZestTokens.textSecondary,
            ),
          ),
        ],
      ),
      cancelLabel: _l10n.cancel,
      confirmLabel: _l10n.pluginsGrantPermissionButton,
    );
    if (allowed != true || !mounted) return false;
    if (!risky) return true;
    // Commands on a server, or what a host's entry says: given only by the
    // person whose device this is.
    return await widget.verifyPerson?.call(context, name) ?? true;
  }

  // Running.

  /// True, after leading to the upgrade page, where the plan has no plugins.
  bool _leadsToUpgrade() {
    if (widget.entitled) return false;
    widget.onUpgrade?.call();
    return true;
  }

  Future<void> _runInstalledPlugin(InstalledPlugin plugin) async {
    if (_leadsToUpgrade()) return;
    final name = plugin.manifest.name;
    setState(() => _busy = true);
    _say(_l10n.pluginsRunning(name));
    _allowedForRun.clear();
    try {
      final result = await widget.runtime.runPlugin(plugin.manifest.id);
      if (!mounted) return;
      if (result.status != ScriptRunStatus.ok) {
        _say(_l10n.pluginsRunFailed(name, result.error?.message ?? result.status.name), bad: true);
        return;
      }
      final panel = plugin.renderedPanels['main'];
      if (panel == null) {
        _say(_l10n.pluginsRunNothing(name));
        return;
      }
      _say(_l10n.pluginsRunDone(name));
      _runs++;
      _closedResults.remove(plugin.manifest.id);
      // Shown on the page where it is wide, in a pop-up where it is not.
      if (_wide) return;
      setState(() => _busy = false);
      await showZestModal<void>(
        context: context,
        size: ZestModalSize.large,
        child: _PluginPanelDialog(plugin: plugin, tree: panel, act: (id, payload) => _act(plugin, id, payload)),
      );
    } finally {
      _allowedForRun.clear();
      if (mounted) setState(() => _busy = false);
    }
  }

  /// What the person pressed in a plugin's result: the plugin runs again.
  Future<ScriptRunResult> _act(InstalledPlugin plugin, String actionId, Map<String, Object?> payload) {
    _allowedForRun.clear();
    return widget.runtime.runPlugin(
      plugin.manifest.id,
      dispatchEvent: 'panel.action',
      eventPayload: {'actionId': actionId, 'payload': payload},
    );
  }

  // What a plugin may do.

  Future<void> _editHostScope(InstalledPlugin plugin) async {
    final PluginHostScopeCatalog catalog;
    try {
      catalog = await (widget.loadPersonalHostCatalog?.call() ?? Future.value(const PluginHostScopeCatalog()));
    } catch (e) {
      _say(_l10n.pluginsHostsUnreadable(errorKind(e)), bad: true);
      return;
    }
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
    widget.runtime.setHostScope(plugin.manifest.id, personalOnlyHostIds(picked, catalog));
    await _saved();
  }

  /// After a change: says where it could not be kept.
  Future<void> _saved() async {
    if (mounted) setState(() {});
    await widget.runtime.flushRegistry();
    final error = widget.runtime.saveError;
    if (mounted && error != null) _say(_l10n.pluginsNotSaved(error), bad: true);
  }

  Future<void> _togglePermission(InstalledPlugin plugin, PluginPermission perm, bool enable) async {
    final title = perm.titleIn(_l10n);
    final name = plugin.manifest.name;
    if (!enable) {
      widget.runtime.revokePermission(plugin.manifest.id, perm);
      _say(_l10n.pluginsPermissionOff(title, name));
      return _saved();
    }
    final outcome = await widget.runtime.grantPermission(plugin.manifest.id, perm);
    if (!mounted) return;
    if (outcome.approved) {
      _say(_l10n.pluginsPermissionOn(title, name));
      return _saved();
    }
    setState(() => _status = null);
  }

  // Installing, updating, removing.

  Future<void> _installFromMarketplace(MarketplacePluginListing listing) async {
    if (_leadsToUpgrade()) return;
    final client = widget.marketplace;
    if (client == null) return;
    setState(() => _busy = true);
    try {
      final bytes = await client.downloadPackage(listing.id, listing.version);
      final existing = widget.runtime.getPlugin(listing.id);
      if (existing == null) {
        await widget.runtime.install(bytes, expectId: listing.id);
        if (!mounted) return;
        _say(_l10n.pluginsInstalledNow(listing.name));
        _tab = _PluginsTab.installed;
        _selectedId = listing.id;
      } else {
        await _update(existing, listing, bytes);
      }
      await _saved();
    } catch (e) {
      if (mounted) _say(_l10n.pluginsInstallFailed(listing.name, _why(e)), bad: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Puts the new version in the place of [existing], which keeps its hosts,
  /// its data and what was allowed. Where the new one asks for more, that is
  /// said and asked first, and starts off all the same.
  Future<void> _update(InstalledPlugin existing, MarketplacePluginListing listing, Uint8List bytes) async {
    var said = false;
    Future<bool> ask(PluginUpdateConsentDiff diff) async {
      if (!mounted) return false;
      final ok = await ZestConfirmDialog.show(
        context,
        tone: ZestDialogTone.neutral,
        icon: LucideIcons.shieldAlert,
        title: _l10n.pluginsUpdateAskTitle(listing.name),
        body: _l10n.pluginsUpdateAskBody,
        bullets: [
          if (diff.downgradedFromVerified)
            _l10n.pluginsCardLine(listing.author, PluginTrustTier.unverified.labelIn(_l10n), listing.version),
          for (final p in diff.addedPermissions) p.titleIn(_l10n),
          if (diff.addedDomains.isNotEmpty) _l10n.pluginsDomains(diff.addedDomains.join(', ')),
        ],
        cancelLabel: _l10n.cancel,
        confirmLabel: _l10n.pluginsUpdateTo(listing.version),
      );
      said = ok != true;
      return ok == true;
    }

    try {
      await widget.runtime.update(bytes, askConsent: ask, expectId: listing.id);
    } on PluginVerificationException {
      // The person said no: nothing to tell them.
      if (said) return;
      rethrow;
    }
    if (mounted) _say(_l10n.pluginsUpdated(listing.name, listing.version));
  }

  Future<void> _uninstall(InstalledPlugin plugin) async {
    final name = plugin.manifest.name;
    final ok = await ZestConfirmDialog.show(
      context,
      tone: ZestDialogTone.destructive,
      icon: LucideIcons.trash2,
      title: _l10n.pluginsRemoveTitle(name),
      body: _l10n.pluginsRemoveBody,
      cancelLabel: _l10n.cancel,
      confirmLabel: _l10n.pluginsRemoveButton,
    );
    if (ok != true || !mounted) return;
    widget.runtime.uninstall(plugin.manifest.id);
    _say(_l10n.pluginsRemoved(name));
    await _saved();
  }

  Future<void> _showSideloadWarning() async {
    if (_leadsToUpgrade()) return;
    final ok = await ZestConfirmDialog.show(
      context,
      tone: ZestDialogTone.warning,
      title: _l10n.pluginsSideloadWarningTitle,
      body: '',
      warning: _l10n.pluginsSideloadWarningBody,
      cancelLabel: _l10n.cancel,
      confirmLabel: _l10n.pluginsSideloadConfirm,
    );
    if (ok != true || !mounted) return;
    await _pickAndInstallSideload();
  }

  Future<Uint8List?> _pickLocalPluginBytes() async {
    const extensions = ['zestplugin', 'zip'];
    final picked = await FilePicker.platform.pickFiles(
      // A phone's picker knows no file type for .zestplugin and would grey it
      // out: there every file can be picked, and its name is looked at after.
      type: isDesktopPlatform ? FileType.custom : FileType.any,
      allowedExtensions: isDesktopPlatform ? extensions : null,
      withData: !isDesktopPlatform,
    );
    if (picked == null || picked.files.isEmpty) return null;
    final file = picked.files.first;
    if (!extensions.contains(file.name.split('.').last.toLowerCase())) {
      throw PluginVerificationException('bad_file', _l10n.pluginsNotAPluginFile);
    }
    if (file.size > kPluginArchiveMaxBytes) {
      throw PluginVerificationException('archive_too_large', _l10n.pluginsFileTooLarge);
    }
    final path = file.path;
    return file.bytes ?? (path == null || path.isEmpty ? null : await File(path).readAsBytes());
  }

  Future<void> _pickAndInstallSideload() async {
    setState(() => _busy = true);
    try {
      final bytes = await (widget.onPickSideloadBytes ?? _pickLocalPluginBytes)();
      if (bytes == null || !mounted) return;
      final installed = await widget.runtime.install(bytes, allowSideload: true);
      if (!mounted) return;
      _say(_l10n.pluginsInstalledNow(installed.manifest.name));
      _tab = _PluginsTab.installed;
      _selectedId = installed.manifest.id;
      await _saved();
    } catch (e) {
      if (mounted) _say(_l10n.pluginsFileNotInstalled(_why(e)), bad: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _retryConsent() async {
    setState(() => _busy = true);
    await widget.runtime.retryConsent();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _startConsentOver() async {
    final newKey = widget.onStartConsentOver;
    if (newKey == null) return;
    final ok = await ZestConfirmDialog.show(
      context,
      tone: ZestDialogTone.destructive,
      title: _l10n.pluginsStartOverTitle,
      body: _l10n.pluginsStartOverBody,
      cancelLabel: _l10n.cancel,
      confirmLabel: _l10n.pluginsStartOverButton,
    );
    if (ok != true || !mounted) return;
    try {
      await widget.runtime.startConsentOver(newKey);
      await _saved();
    } catch (e) {
      if (mounted) _say(_l10n.pluginsNotSaved(errorKind(e)), bad: true);
    }
  }

  void _showAiPromptDialog() {
    final prompt = generateAiBuilderPrompt();
    unawaited(showZestModal<void>(
      context: context,
      size: ZestModalSize.standard,
      child: Builder(
        builder: (ctx) => ZestDialogShell(
          size: ZestModalSize.standard,
          tone: ZestDialogTone.neutral,
          icon: LucideIcons.sparkles,
          title: _l10n.pluginsBuildWithAi,
          subtitle: _l10n.pluginsAiPromptIntro,
          primaryAction: (
            label: _l10n.copy,
            icon: LucideIcons.copy,
            onPressed: () {
              Clipboard.setData(ClipboardData(text: prompt));
              Navigator.of(ctx).pop();
              _say(_l10n.pluginsPromptCopied);
            },
          ),
          secondaryAction: (label: _l10n.close, onPressed: () => Navigator.of(ctx).pop()),
          body: SelectableText(
            prompt,
            key: const ValueKey('plugins-ai-prompt'),
            style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: ZestTokens.textPrimary),
          ),
        ),
      ),
    ));
  }

  // The page.

  Widget _notice(String text, Color color, {Key? key, List<Widget> actions = const []}) => Container(
        key: key,
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Wrap(
          spacing: 12,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [Text(text, style: TextStyle(color: ZestTokens.textPrimary, fontSize: 13)), ...actions],
        ),
      );

  /// What the person has to know before anything else on the page.
  List<Widget> _notices(List<InstalledPlugin> installed) {
    final l10n = _l10n;
    final blocklist = widget.runtime.blocklist;
    return [
      if (!widget.entitled)
        _notice(
          l10n.pluginsNeedSqueezed,
          ZestTokens.brand,
          key: const ValueKey('plugins-need-squeezed'),
          actions: [ZestButton(label: l10n.deskUnlockWithSqueezed, onPressed: widget.onUpgrade)],
        ),
      if (widget.runtime.consentUnverified)
        _notice(l10n.pluginsConsentUnverifiedBanner, ZestTokens.statusCritical, actions: [
          ZestButton(
            key: const ValueKey('plugins-consent-retry'),
            label: l10n.retry,
            variant: ZestButtonVariant.secondary,
            onPressed: _busy ? null : _retryConsent,
          ),
          if (widget.onStartConsentOver != null)
            ZestButton(
              key: const ValueKey('plugins-consent-start-over'),
              label: l10n.pluginsStartOverButton,
              variant: ZestButtonVariant.ghost,
              onPressed: _busy ? null : _startConsentOver,
            ),
        ]),
      if (installed.isNotEmpty && blocklist.isCorrupted)
        _notice(l10n.pluginsBlocklistCorruptedBanner, ZestTokens.statusWarning)
      else if (installed.isNotEmpty && blocklist.isStale)
        _notice(l10n.pluginsBlocklistStaleBanner, ZestTokens.statusWarning),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final installed = widget.runtime.installedPlugins;
    return Material(
      color: ZestTokens.surfaceBase,
      child: LayoutBuilder(builder: (context, c) {
        final words = MediaQuery.textScalerOf(context).scale(1);
        final oneLine = c.maxWidth >= 860 * words;
        _wide = oneLine && c.maxHeight >= 420;
        final body = _tab == _PluginsTab.marketplace
            ? _buildMarketplace(installed)
            : _wide && installed.isNotEmpty
                ? _buildSideBySide(installed)
                : _buildInstalledList(installed);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _head(installed.length, oneLine: oneLine),
            _statusLine(),
            Expanded(child: body),
          ],
        );
      }),
    );
  }

  /// The page's head: its name, its two tabs and what adds a plugin of the
  /// person's own.
  Widget _head(int installed, {required bool oneLine}) {
    final l10n = _l10n;
    final tabs = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _HeadTab(
          key: const ValueKey('plugins-tab-installed'),
          label: l10n.pluginsInstalledTab,
          count: installed,
          active: _tab == _PluginsTab.installed,
          onTap: () => setState(() => _tab = _PluginsTab.installed),
        ),
        _HeadTab(
          key: const ValueKey('plugins-tab-marketplace'),
          label: l10n.pluginsMarketplaceTab,
          active: _tab == _PluginsTab.marketplace,
          onTap: () => setState(() => _tab = _PluginsTab.marketplace),
        ),
      ],
    );
    final actions = [
      ZestButton(
        key: const ValueKey('plugins-sideload'),
        label: l10n.pluginsInstallLocalFile,
        icon: LucideIcons.upload,
        variant: ZestButtonVariant.ghost,
        onPressed: _busy ? null : _showSideloadWarning,
      ),
      ZestButton(
        key: const ValueKey('plugins-build-ai'),
        label: l10n.pluginsBuildWithAi,
        icon: LucideIcons.sparkles,
        variant: ZestButtonVariant.secondary,
        onPressed: _showAiPromptDialog,
      ),
    ];
    final title = Text(
      l10n.pluginsTitle,
      style: TextStyle(
        fontSize: 19,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.3,
        color: ZestTokens.textPrimary,
        height: 1.2,
      ),
    );
    return ZestPageBand(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: oneLine ? 24 : 16),
        child: oneLine
            ? ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 60),
                child: Row(
                  children: [
                    if (widget.titled) ...[title, const SizedBox(width: 20)],
                    tabs,
                    const SizedBox(width: 12),
                    Expanded(
                      child: Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 6, children: actions),
                    ),
                  ],
                ),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (widget.titled) Padding(padding: const EdgeInsets.only(top: 12), child: title),
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Wrap(spacing: 8, runSpacing: 6, children: actions.reversed.toList()),
                  ),
                  SingleChildScrollView(scrollDirection: Axis.horizontal, child: tabs),
                ],
              ),
      ),
    );
  }

  /// What was just done, or did not work.
  Widget _statusLine() {
    final status = _status;
    if (status == null) return const SizedBox.shrink();
    final color = status.bad ? ZestTokens.statusCritical : ZestTokens.textSecondary;
    return Container(
      color: status.bad ? ZestTokens.statusCritical.withValues(alpha: 0.1) : ZestTokens.surfaceSunken,
      padding: EdgeInsets.symmetric(horizontal: _wide ? 24 : 16, vertical: 9),
      child: Row(
        children: [
          if (_busy)
            SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2, color: ZestTokens.brand))
          else
            Icon(status.bad ? LucideIcons.alertTriangle : LucideIcons.info, size: 14, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Text(
                status.text,
                key: const ValueKey('plugins-status'),
                style: TextStyle(color: color, fontSize: 13),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// When the signed list of blocked plugins was last taken.
  Widget _blocklistLine() {
    final lastGood = widget.runtime.blocklist.lastGoodAtUtc;
    if (lastGood == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
      child: Text(
        _l10n.pluginsBlocklistLastUpdated(timeAgoInSentence(_l10n, lastGood.toLocal())),
        key: const ValueKey('plugins-blocklist-last-good'),
        style: TextStyle(fontSize: 12, color: ZestTokens.textMuted),
      ),
    );
  }

  // Installed.

  /// The Marketplace's newer version of [plugin], null where there is none.
  MarketplacePluginListing? _newer(InstalledPlugin plugin) {
    if (plugin.trustTier == PluginTrustTier.sideload) return null;
    for (final l in _catalog?.listings ?? const <MarketplacePluginListing>[]) {
      if (l.id == plugin.manifest.id && isNewerPluginVersion(l.version, plugin.manifest.version)) return l;
    }
    return null;
  }

  static bool _wantsHosts(InstalledPlugin plugin) =>
      plugin.grantedHostIds.isEmpty && pluginDeclaresHostScopedPermission(plugin.manifest.permissionSet);

  /// How [plugin] stands, in a word or two.
  (String, Color) _standing(InstalledPlugin plugin) {
    if (plugin.disabledReason != null) return (_l10n.pluginsPaused, ZestTokens.statusCritical);
    if (!plugin.enabled) return (_l10n.pluginsOff, ZestTokens.textMuted);
    if (_wantsHosts(plugin)) return (_l10n.pluginsNeedsHosts, ZestTokens.statusWarning);
    final newer = _newer(plugin);
    if (newer != null) return (_l10n.pluginsUpdateTo(newer.version), ZestTokens.brandInk);
    return (_l10n.pluginsReady, ZestTokens.statusHealthy);
  }

  Widget _nothingInstalled() => ZestEmptyState(
        icon: LucideIcons.puzzle,
        title: _l10n.pluginsEmptyInstalled,
        message: _l10n.pluginsIntro,
        actionLabel: _l10n.pluginsBrowse,
        actionIcon: LucideIcons.store,
        onAction: () => setState(() => _tab = _PluginsTab.marketplace),
      );

  /// A phone, or a narrow window: each plugin a card, one under another.
  Widget _buildInstalledList(List<InstalledPlugin> installed) {
    final notices = _notices(installed);
    if (installed.isEmpty && notices.isEmpty) return _nothingInstalled();
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...notices,
          if (installed.isEmpty) SizedBox(height: 320, child: _nothingInstalled()),
          for (final plugin in installed)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(16),
              decoration: _cardBox(),
              child: _buildPlugin(plugin),
            ),
          if (installed.isNotEmpty) _blocklistLine(),
        ],
      ),
    );
  }

  /// A computer: the plugins at the left, the one picked beside them, with
  /// what its last run found under it.
  Widget _buildSideBySide(List<InstalledPlugin> installed) {
    final selected = installed.firstWhere((p) => p.manifest.id == _selectedId, orElse: () => installed.first);
    final id = selected.manifest.id;
    final panel = _closedResults.contains(id) ? null : selected.renderedPanels['main'];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          width: 280,
          decoration: BoxDecoration(border: BorderDirectional(end: BorderSide(color: ZestTokens.border))),
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              for (final plugin in installed) _buildRow(plugin, selected: identical(plugin, selected)),
              _blocklistLine(),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            key: ValueKey('plugin-detail-$id'),
            padding: const EdgeInsets.fromLTRB(28, 24, 28, 32),
            child: Align(
              alignment: AlignmentDirectional.topStart,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 820),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ..._notices(installed),
                    _buildPlugin(
                      selected,
                      result: panel == null
                          ? null
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _sectionTitle(
                                  _l10n.pluginsResult,
                                  trailing: ZestButton(
                                    key: const ValueKey('plugin-result-close'),
                                    label: _l10n.close,
                                    variant: ZestButtonVariant.ghost,
                                    onPressed: () => setState(() => _closedResults.add(id)),
                                  ),
                                ),
                                Container(
                                  clipBehavior: Clip.antiAlias,
                                  decoration: _cardBox(),
                                  // Over what is in it, which has a ground of its own.
                                  foregroundDecoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: ZestTokens.border),
                                  ),
                                  child: _PluginResult(
                                    key: ValueKey('plugin-result-$id-$_runs'),
                                    plugin: selected,
                                    tree: panel,
                                    act: (actionId, payload) => _act(selected, actionId, payload),
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildRow(InstalledPlugin plugin, {required bool selected}) {
    final (standing, color) = _standing(plugin);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: selected ? ZestTokens.brandSubtle : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          key: ValueKey('plugin-row-${plugin.manifest.id}'),
          borderRadius: BorderRadius.circular(8),
          hoverColor: ZestTokens.surfaceHover,
          onTap: () => setState(() => _selectedId = plugin.manifest.id),
          child: Semantics(
            selected: selected,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                children: [
                  _PluginTile(id: plugin.manifest.id, tier: plugin.trustTier, size: 34),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          plugin.manifest.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                standing,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: ZestTokens.textSecondary),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  static BoxDecoration _cardBox() => BoxDecoration(
        color: ZestTokens.surfaceRaisedAlt,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: ZestTokens.border),
      );

  Widget _sectionTitle(String text, {Widget? trailing}) => ZestSectionHeader(label: text, trailing: trailing);

  /// Settings in one box, a line between each.
  Widget _box(List<Widget> rows, {Key? key}) => Container(
        key: key,
        decoration: BoxDecoration(
          color: ZestTokens.surfaceSunken,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: ZestTokens.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0) Divider(height: 1, thickness: 1, color: ZestTokens.borderSubtle),
              Padding(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12), child: rows[i]),
            ],
          ],
        ),
      );

  /// One installed plugin whole: what it is, Run, what the last run found
  /// ([result]), its hosts and what it may do.
  Widget _buildPlugin(InstalledPlugin plugin, {Widget? result}) {
    final l10n = _l10n;
    final manifest = plugin.manifest;
    final pairs = detectExfiltrationPairs(manifest.permissionSet).map((p) => '${p.$1.titleIn(l10n)} + ${p.$2.titleIn(l10n)}').join(', ');
    final newer = _newer(plugin);
    final wantsHosts = _wantsHosts(plugin);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _PluginTile(id: manifest.id, tier: plugin.trustTier, size: 44),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    manifest.name,
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    l10n.pluginsCardLine(manifest.author, plugin.trustTier.labelIn(l10n), manifest.version),
                    style: TextStyle(fontSize: 12.5, color: ZestTokens.textMuted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            ZestSwitch(
              key: ValueKey('plugin-on-${manifest.id}'),
              value: plugin.enabled,
              semanticLabel: manifest.name,
              onChanged: (v) {
                widget.runtime.setEnabled(manifest.id, v);
                unawaited(_saved());
              },
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(manifest.description, style: TextStyle(fontSize: 13.5, height: 1.45, color: ZestTokens.textSecondary)),
        if (plugin.disabledReason != null) ...[
          const SizedBox(height: 8),
          Text(plugin.disabledReason!, style: TextStyle(color: ZestTokens.statusCritical, fontSize: 13)),
        ],
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ZestButton(
              label: l10n.pluginsRunButton,
              icon: LucideIcons.play,
              // Without a host the next step is to choose one: that is the
              // orange button then.
              variant: wantsHosts ? ZestButtonVariant.secondary : ZestButtonVariant.primary,
              onPressed: (_busy || !plugin.enabled) ? null : () => _runInstalledPlugin(plugin),
            ),
            if (newer != null)
              ZestButton(
                key: ValueKey('plugin-update-${manifest.id}'),
                label: l10n.pluginsUpdateTo(newer.version),
                icon: LucideIcons.download,
                variant: ZestButtonVariant.secondary,
                onPressed: _busy ? null : () => _installFromMarketplace(newer),
              ),
            ZestButton(
              key: ValueKey('plugin-remove-${manifest.id}'),
              label: l10n.pluginsRemoveButton,
              icon: LucideIcons.trash2,
              variant: ZestButtonVariant.ghost,
              onPressed: _busy ? null : () => _uninstall(plugin),
            ),
          ],
        ),
        if (result != null) ...[const SizedBox(height: 22), result],
        if (pluginDeclaresHostScopedPermission(manifest.permissionSet)) ...[
          const SizedBox(height: 22),
          _sectionTitle(l10n.pluginsHostScopeLabel),
          _box(key: ValueKey('plugin-host-scope-${manifest.id}'), [
            // The button goes under the words where both do not fit.
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(LucideIcons.server, size: 16, color: ZestTokens.textSecondary),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        wantsHosts ? l10n.pluginsHostScopeNone : l10n.pluginsHostScopeCount(plugin.grantedHostIds.length),
                        style: TextStyle(fontSize: 13, color: ZestTokens.textPrimary),
                      ),
                    ),
                  ],
                ),
                ZestButton(
                  key: ValueKey('plugin-host-scope-btn-${manifest.id}'),
                  label: l10n.pluginsHostScopeChooseButton,
                  variant: wantsHosts ? ZestButtonVariant.primary : ZestButtonVariant.secondary,
                  onPressed: _busy ? null : () => _editHostScope(plugin),
                ),
              ],
            ),
          ]),
        ],
        if (manifest.permissions.isNotEmpty) ...[
          const SizedBox(height: 22),
          _sectionTitle(l10n.pluginsMayDo),
          if (pairs.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                l10n.pluginsHighRiskCombination(pairs),
                style: TextStyle(color: ZestTokens.statusCritical, fontWeight: FontWeight.w600, fontSize: 12.5),
              ),
            ),
          _box([for (final mp in manifest.permissions) _buildPermission(plugin, mp.permission, mp.reason)]),
        ],
      ],
    );
  }

  Widget _buildPermission(InstalledPlugin plugin, PluginPermission permission, String reason) {
    final l10n = _l10n;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    permission.titleIn(l10n),
                    style: TextStyle(color: ZestTokens.textPrimary, fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                  if (permission.highestRisk && permission.available)
                    Text(
                      l10n.pluginsHighestRisk,
                      style: TextStyle(color: ZestTokens.statusCritical, fontWeight: FontWeight.w700, fontSize: 12),
                    ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                permission.available
                    ? [
                        l10n.pluginsDeclaredReason(reason),
                        if (permission == PluginPermission.network)
                          l10n.pluginsDomains(plugin.manifest.domains.join(', ')),
                      ].join('\n')
                    : l10n.pluginsPermissionNotYet,
                style: TextStyle(color: ZestTokens.textSecondary, fontSize: 12.5, height: 1.4),
              ),
            ],
          ),
        ),
        const SizedBox(width: 16),
        ZestSwitch(
          key: ValueKey('plugin-permission-${plugin.manifest.id}-${permission.name}'),
          value: plugin.grantedPermissions.contains(permission),
          semanticLabel: permission.titleIn(l10n),
          onChanged: permission.available ? (v) => _togglePermission(plugin, permission, v) : null,
        ),
      ],
    );
  }

  // The Marketplace.

  Widget _buildMarketplace(List<InstalledPlugin> installed) {
    final l10n = _l10n;
    final catalog = _catalog;
    final q = _searchCtrl.text.trim().toLowerCase();
    final shown = [
      for (final l in catalog?.listings ?? const <MarketplacePluginListing>[])
        if (q.isEmpty || '${l.name} ${l.description} ${l.author} ${l.id}'.toLowerCase().contains(q)) l,
    ];
    final Widget content;
    if (widget.marketplace == null || (catalog?.offline ?? false)) {
      content = Padding(
        padding: const EdgeInsets.symmetric(vertical: 40),
        child: Column(
          children: [
            Icon(LucideIcons.cloudOff, size: 28, color: ZestTokens.textMuted),
            const SizedBox(height: 12),
            Text(
              l10n.pluginsOfflineNotice,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13.5, color: ZestTokens.textSecondary),
            ),
            if (widget.marketplace != null) ...[
              const SizedBox(height: 14),
              ZestButton(
                key: const ValueKey('plugins-marketplace-retry'),
                label: l10n.retry,
                variant: ZestButtonVariant.secondary,
                onPressed: _loadCatalog,
              ),
            ],
          ],
        ),
      );
    } else if (catalog == null) {
      content = const Padding(
        padding: EdgeInsets.symmetric(vertical: 64),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    } else if (shown.isEmpty) {
      content = Padding(
        padding: const EdgeInsets.symmetric(vertical: 40),
        child: Text(
          l10n.pluginsNoMatch,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13.5, color: ZestTokens.textSecondary),
        ),
      );
    } else {
      content = _buildCards(shown);
    }
    final side = _wide ? 24.0 : 16.0;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(side, 20, side, 32),
      child: Align(
        alignment: AlignmentDirectional.topStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1240),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ..._notices(installed),
              Text(l10n.pluginsIntro, style: TextStyle(fontSize: 13.5, height: 1.45, color: ZestTokens.textSecondary)),
              const SizedBox(height: 14),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (_) => setState(() {}),
                    style: TextStyle(fontSize: 13.5, color: ZestTokens.textPrimary),
                    decoration: InputDecoration(
                      isDense: true,
                      prefixIcon: const Icon(LucideIcons.search, size: 16),
                      hintText: l10n.pluginsSearchHint,
                      hintStyle: TextStyle(fontSize: 13.5, color: ZestTokens.textPlaceholder),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              content,
            ],
          ),
        ),
      ),
    );
  }

  /// The plugins as cards, as many beside each other as there is room for,
  /// those of a row as tall as its tallest.
  Widget _buildCards(List<MarketplacePluginListing> shown) => LayoutBuilder(builder: (context, c) {
        const gap = 14.0;
        final least = MediaQuery.textScalerOf(context).scale(300);
        final across = ((c.maxWidth + gap) / (least + gap)).floor().clamp(1, 3);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < shown.length; i += across)
              Padding(
                padding: const EdgeInsets.only(bottom: gap),
                child: IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var j = 0; j < across; j++) ...[
                        if (j > 0) const SizedBox(width: gap),
                        Expanded(child: i + j < shown.length ? _buildListing(shown[i + j]) : const SizedBox.shrink()),
                      ],
                    ],
                  ),
                ),
              ),
          ],
        );
      });

  Widget _buildListing(MarketplacePluginListing item) {
    final l10n = _l10n;
    final installed = widget.runtime.getPlugin(item.id);
    final newer = installed != null && _newer(installed) != null;
    final have = installed != null && !newer;
    return Container(
      key: ValueKey('plugin-listing-${item.id}'),
      padding: const EdgeInsets.all(16),
      decoration: _cardBox(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _PluginTile(id: item.id, tier: item.trustTier, size: 40),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.name,
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.pluginsCardLine(item.author, item.trustTier.labelIn(l10n), item.version),
                      style: TextStyle(fontSize: 12, color: ZestTokens.textMuted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(item.description, style: TextStyle(fontSize: 13, height: 1.45, color: ZestTokens.textSecondary)),
          if (item.permissions.isNotEmpty) ...[
            const SizedBox(height: 10),
            // Whole, never cut short: it is what the person agrees to.
            Text(
              [
                l10n.pluginsAsksFor(item.permissions.map((p) => p.titleIn(l10n)).join(', ')),
                if (item.domains.isNotEmpty) l10n.pluginsDomains(item.domains.join(', ')),
              ].join('\n'),
              style: TextStyle(fontSize: 12, height: 1.4, color: ZestTokens.textMuted),
            ),
          ],
          const Spacer(),
          const SizedBox(height: 14),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: ZestButton(
              label: newer
                  ? l10n.pluginsUpdateTo(item.version)
                  : have
                      ? l10n.pluginsInstalledTab
                      : l10n.pluginsInstallButton,
              icon: have ? LucideIcons.check : LucideIcons.download,
              variant: have ? ZestButtonVariant.ghost : ZestButtonVariant.primary,
              onPressed: _busy || have ? null : () => _installFromMarketplace(item),
            ),
          ),
        ],
      ),
    );
  }
}

/// A plugin's picture. Ours have one each; any other has the puzzle piece, so
/// none can look like ours.
IconData pluginIcon(String id, PluginTrustTier tier) => tier != PluginTrustTier.official
    ? LucideIcons.puzzle
    : switch (id) {
        'com.affluentlabs.ssh-access-auditor' => LucideIcons.shieldCheck,
        'com.affluentlabs.server-health' => LucideIcons.activity,
        'com.affluentlabs.certificate-expiry' => LucideIcons.calendarClock,
        'com.affluentlabs.containers' => LucideIcons.box,
        _ => LucideIcons.puzzle,
      };

class _PluginTile extends StatelessWidget {
  const _PluginTile({required this.id, required this.tier, required this.size});

  final String id;
  final PluginTrustTier tier;
  final double size;

  @override
  Widget build(BuildContext context) {
    final ours = tier == PluginTrustTier.official;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: ours ? ZestTokens.brandIconBg : ZestTokens.surfaceChip,
        borderRadius: BorderRadius.circular(size / 4),
        border: Border.all(color: ours ? ZestTokens.brandBorder : ZestTokens.border),
      ),
      child: Icon(pluginIcon(id, tier), size: size / 2, color: ours ? ZestTokens.brandInk : ZestTokens.textSecondary),
    );
  }
}

/// A tab in the page's head: its word, with the accent's line under the one
/// in front, as the other pages' tabs.
class _HeadTab extends StatelessWidget {
  const _HeadTab({super.key, required this.label, required this.active, required this.onTap, this.count = 0});

  final String label;
  final bool active;
  final VoidCallback onTap;
  final int count;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        selected: active,
        child: InkWell(
          onTap: onTap,
          hoverColor: ZestTokens.surfaceHover,
          child: Container(
            constraints: const BoxConstraints(minHeight: 59),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: active ? ZestTokens.brand : Colors.transparent, width: 2)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                    color: active ? ZestTokens.textPrimary : ZestTokens.textSecondary,
                  ),
                ),
                if (count > 0) ...[
                  const SizedBox(width: 6),
                  Text('$count', style: TextStyle(fontSize: 12, color: ZestTokens.textMuted)),
                ],
              ],
            ),
          ),
        ),
      );
}

/// A plugin's result in a pop-up, where the page has no room beside its list.
class _PluginPanelDialog extends StatelessWidget {
  const _PluginPanelDialog({required this.plugin, required this.tree, required this.act});

  final InstalledPlugin plugin;
  final Map<String, Object?> tree;
  final Future<ScriptRunResult> Function(String actionId, Map<String, Object?> payload) act;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ZestDialogShell(
      size: ZestModalSize.large,
      tone: ZestDialogTone.neutral,
      icon: pluginIcon(plugin.manifest.id, plugin.trustTier),
      title: plugin.manifest.name,
      subtitle: l10n.pluginsPanelBy(plugin.trustTier.labelIn(l10n)),
      secondaryAction: (label: l10n.close, onPressed: () => Navigator.of(context).pop()),
      body: _PluginResult(plugin: plugin, tree: tree, act: act),
    );
  }
}

/// A plugin's panel after a run. An action of it runs the plugin again: one at
/// a time, with a line that says so, and what went wrong said here.
class _PluginResult extends StatefulWidget {
  const _PluginResult({super.key, required this.plugin, required this.tree, required this.act});

  final InstalledPlugin plugin;
  final Map<String, Object?> tree;
  final Future<ScriptRunResult> Function(String actionId, Map<String, Object?> payload) act;

  @override
  State<_PluginResult> createState() => _PluginResultState();
}

class _PluginResultState extends State<_PluginResult> {
  late var _tree = widget.tree;
  var _running = false;
  String? _failed;

  Future<void> _act(String actionId, Map<String, Object?> payload) async {
    if (_running) return;
    setState(() {
      _running = true;
      _failed = null;
    });
    final result = await widget.act(actionId, payload);
    if (!mounted) return;
    setState(() {
      _running = false;
      if (result.status != ScriptRunStatus.ok) _failed = result.error?.message ?? result.status.name;
      _tree = widget.plugin.renderedPanels['main'] ?? _tree;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final name = widget.plugin.manifest.name;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_running) ...[
          const LinearProgressIndicator(),
          const SizedBox(height: 10),
        ],
        if (_failed != null) ...[
          Text(
            l10n.pluginsRunFailed(name, _failed!),
            key: const ValueKey('plugin-panel-failed'),
            style: TextStyle(color: ZestTokens.statusCritical, fontSize: 13),
          ),
          const SizedBox(height: 10),
        ],
        AbsorbPointer(
          absorbing: _running,
          child: PluginPanelRenderer(
            pluginName: name,
            trustTier: widget.plugin.trustTier,
            tree: _tree,
            onAction: _act,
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

    return ZestDialogShell(
      size: ZestModalSize.standard,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.server,
      title: l10n?.pluginsHostScopeDialogTitle(widget.pluginName) ?? 'Hosts for ${widget.pluginName}',
      bodyScrolls: false,
      primaryKey: const ValueKey('host-scope-save'),
      primaryAction: (
        label: l10n?.save ?? 'Save',
        icon: null,
        onPressed: () => Navigator.of(context).pop(Set<String>.of(_selectedIds)),
      ),
      secondaryAction: (label: l10n?.cancel ?? 'Cancel', onPressed: () => Navigator.of(context).pop()),
      tertiaryKey: const ValueKey('host-scope-clear'),
      tertiaryAction: _selectedIds.isEmpty
          ? null
          : (label: l10n?.pluginsHostScopeClearButton ?? 'Clear all', onPressed: () => setState(_selectedIds.clear)),
      body: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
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
            ],
      ),
    );
  }
}
