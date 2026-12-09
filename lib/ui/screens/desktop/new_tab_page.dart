import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/database/daos/connections_dao.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/host_list_layout.dart';
import 'package:zestssh/features/hosts/local_terminal.dart';
import 'package:zestssh/features/hosts/quick_target.dart';
import 'package:zestssh/features/workspaces/models/workspace_view.dart';
import 'package:zestssh/features/workspaces/state/workspaces_provider.dart';
import 'package:zestssh/features/workspaces/widgets/workspace_dialog_common.dart';
import 'package:zestssh/features/workspaces/widgets/workspace_identity.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/time_ago.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/models/work_tab.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/screens/desktop/widgets/quick_connect_v3.dart' show newTabRecentHosts;
import 'package:zestssh/ui/widgets/host_row.dart';
import 'package:zestssh/ui/widgets/match_marks.dart';
import 'package:zestssh/ui/widgets/redacted_text.dart';
import 'package:zestssh/utils/fuzzy_search.dart';

// ── Ephemeral New Tab state (never persisted) ────────────────────────

/// Whether the computer New Tab pill is currently open in the tab strip.
final newTabOpenProvider = StateProvider<bool>((ref) => false);

/// Whether the New Tab page is currently shown in front in the desktop shell.
final newTabFrontProvider = StateProvider<bool>((ref) => false);

/// Incremented whenever the user opens or refocuses the New Tab page so its
/// search box takes keyboard focus immediately.
final newTabFocusAskProvider = StateProvider<int>((ref) => 0);

// ── Pure search and ranking helpers (reusing the palette's fuzzy search) ─

const int _kMaxSearchHosts = 8;
const int _kMaxSearchTabs = 6;
const int _kMaxSearchWorkspaces = 6;
const int _kMaxLandingWorkspaces = 6;

String _hostSortName(Connection c) => (c.label.isNotEmpty ? c.label : c.host).toLowerCase();

String _userHost(ConnectionWithDetails c) {
  final u = c.signInUser;
  final h = c.connection.host;
  return (u != null && u.isNotEmpty) ? '$u@$h' : h;
}

/// Saved hosts connected to most recently, newest first, never-connected hosts left out: the history
/// the app keeps (each host's last connection), as Quick connect's recent hosts read it
/// ([newTabRecentHosts]).
List<ConnectionWithDetails> recentConnectionsForNewTab(List<ConnectionWithDetails> hosts) => newTabRecentHosts(hosts);

/// Saved hosts matching [query] using the command palette's [bestFuzzyScore].
List<ConnectionWithDetails> rankNewTabHosts(
  List<ConnectionWithDetails> hosts,
  String query, {
  int limit = _kMaxSearchHosts,
}) {
  final q = query.trim();
  if (q.isEmpty) return const [];
  final scored = <(ConnectionWithDetails, double)>[];
  for (final c in hosts) {
    final conn = c.connection;
    final s = bestFuzzyScore(q, [conn.label, conn.host, _userHost(c)]);
    if (s > 0) scored.add((c, s));
  }
  scored.sort((a, b) {
    final cmp = b.$2.compareTo(a.$2);
    if (cmp != 0) return cmp;
    return _hostSortName(a.$1.connection).compareTo(_hostSortName(b.$1.connection));
  });
  return scored.take(limit).map((e) => e.$1).toList();
}

/// An open session tab matched by search on the New Tab page.
typedef NewTabOpenTabMatch = ({String id, String title, String subtitle});

/// Open session tabs matching [query] via [bestFuzzyScore] on the tab's custom
/// name or the labels/addresses of its contained sessions.
List<NewTabOpenTabMatch> rankNewTabOpenTabs(
  List<WorkTab> tabs,
  Map<String, SessionState> sessions,
  String query, {
  int limit = _kMaxSearchTabs,
}) {
  final q = query.trim();
  if (q.isEmpty) return const [];
  final scored = <(NewTabOpenTabMatch, double)>[];
  for (final tab in tabs) {
    if (tab.pendingClose) continue;
    final names = <String>[];
    final hosts = <String>[];
    for (final sid in tab.sessionIds) {
      final s = sessions[sid];
      if (s == null || s.isHidden) continue;
      if (s.connectionLabel.isNotEmpty) names.add(s.connectionLabel);
      final host = s.host;
      if (host != null && host.isNotEmpty) hosts.add(host);
    }
    final custom = tab.customName?.trim() ?? '';
    final title = custom.isNotEmpty ? custom : names.toSet().join(', ');
    if (title.isEmpty) continue;
    final subtitle = custom.isNotEmpty
        ? names.toSet().join(', ')
        : hosts.toSet().join(', ');
    final score = bestFuzzyScore(q, [title, ...names, ...hosts]);
    if (score > 0) {
      scored.add(((id: tab.id, title: title, subtitle: subtitle), score));
    }
  }
  scored.sort((a, b) => b.$2.compareTo(a.$2));
  return scored.take(limit).map((e) => e.$1).toList();
}

/// Saved workspaces matching [query] via [bestFuzzyScore] on the workspace name
/// or any member host name.
List<WorkspaceView> rankNewTabWorkspaces(
  List<WorkspaceView> workspaces,
  String query, {
  int limit = _kMaxSearchWorkspaces,
}) {
  final q = query.trim();
  if (q.isEmpty) return const [];
  final scored = <(WorkspaceView, double)>[];
  for (final w in workspaces) {
    final s = bestFuzzyScore(q, [w.name, ...w.memberHosts.map((m) => m.name)]);
    if (s > 0) scored.add((w, s));
  }
  scored.sort((a, b) => b.$2.compareTo(a.$2));
  return scored.take(limit).map((e) => e.$1).toList();
}

/// Parses [query] as a direct quick-connect target (`user@host:port`,
/// `host.domain`, IPv4, IPv6, or `host:port`) when it looks like a connection
/// address rather than a plain search word.
QuickTarget? newTabDirectTarget(String query, {int defaultPort = 22}) {
  final q = query.trim();
  if (q.isEmpty) return null;
  final target = parseQuickTarget(q, defaultPort: defaultPort);
  if (target == null) return null;
  final looksDirect = target.user != null ||
      target.portTyped ||
      target.host.contains('.') ||
      target.host.contains(':') ||
      q.toLowerCase().startsWith('ssh://');
  return looksDirect ? target : null;
}

// ── Navigable item model ─────────────────────────────────────────────

enum _ItemKind { openTab, host, recentHost, workspace, quickConnect }

class _NavItem {
  const _NavItem({
    required this.id,
    required this.kind,
    required this.onActivate,
    this.host,
    this.openTab,
    this.workspace,
    this.directTarget,
    this.onOpenInSplit,
  });

  final String id;
  final _ItemKind kind;
  final VoidCallback onActivate;
  final ConnectionWithDetails? host;
  final NewTabOpenTabMatch? openTab;
  final WorkspaceView? workspace;
  final QuickTarget? directTarget;
  final VoidCallback? onOpenInSplit;
}

// ── New Tab Page widget ──────────────────────────────────────────────

/// Computer-only New Tab page shown inside a tab in the desktop shell.
///
/// Opens with a focused search box that searches saved hosts, open session
/// tabs, and saved workspaces via the command palette's fuzzy search, supports
/// arrow keys + Enter + Esc, lists recent connections from existing history and
/// saved workspaces, and offers quick actions (New host, Local terminal, Open
/// SFTP, and Quick connect `user@host:port`).
class NewTabPage extends ConsumerStatefulWidget {
  const NewTabPage({
    super.key,
    required this.onConnectHost,
    required this.onSwitchTab,
    required this.onOpenWorkspace,
    required this.onNewHost,
    required this.onLocalTerminal,
    required this.onOpenSftp,
    required this.onQuickConnect,
    required this.onClose,
    this.onOpenHostInSplit,
  });

  final void Function(ConnectionWithDetails host) onConnectHost;
  final void Function(ConnectionWithDetails host)? onOpenHostInSplit;
  final void Function(String tabId) onSwitchTab;
  final void Function(String workspaceId) onOpenWorkspace;
  final VoidCallback onNewHost;
  final VoidCallback onLocalTerminal;
  final VoidCallback onOpenSftp;
  final void Function(String targetUri) onQuickConnect;
  final VoidCallback onClose;

  @override
  ConsumerState<NewTabPage> createState() => _NewTabPageState();
}

class _NewTabPageState extends ConsumerState<NewTabPage> {
  final _searchController = TextEditingController();
  final _searchFocusNode = FocusNode();
  final _quickConnectController = TextEditingController();
  final _quickConnectFocusNode = FocusNode();
  final _scrollController = ScrollController();
  final _selectedKey = GlobalKey();

  int _selectedIndex = 0;
  bool _quickConnectOpen = false;
  String? _quickConnectError;

  @override
  void initState() {
    super.initState();
    _focusSearchSoon();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    _quickConnectController.dispose();
    _quickConnectFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _focusSearchSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocusNode.requestFocus();
    });
  }

  void _ensureSelectedVisible() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _selectedKey.currentContext;
      if (ctx != null && mounted) {
        Scrollable.ensureVisible(
          ctx,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          duration: const Duration(milliseconds: 90),
        );
      }
    });
  }

  bool get _splitHeld {
    final keys = HardwareKeyboard.instance;
    return defaultTargetPlatform == TargetPlatform.macOS
        ? keys.isMetaPressed || keys.isControlPressed
        : keys.isControlPressed;
  }

  void _toggleQuickConnectInline() {
    setState(() {
      _quickConnectOpen = !_quickConnectOpen;
      _quickConnectError = null;
    });
    if (_quickConnectOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _quickConnectFocusNode.requestFocus();
      });
    } else {
      _focusSearchSoon();
    }
  }

  void _submitQuickConnectInline(AppLocalizations l10n) {
    final input = _quickConnectController.text.trim();
    if (input.isEmpty) {
      setState(() => _quickConnectError = l10n.quickConnectV3SpecifyUserHost);
      return;
    }
    final defaultPort = ref.read(defaultPortProvider);
    final target = parseQuickTarget(input, defaultPort: defaultPort);
    if (target == null) {
      setState(() => _quickConnectError = l10n.quickConnectV3InvalidHostFormat);
      return;
    }
    if (target.user == null) {
      setState(() => _quickConnectError = l10n.quickConnectV3SpecifyUserHost);
      return;
    }
    setState(() => _quickConnectError = null);
    widget.onQuickConnect(target.typed);
  }

  List<_NavItem> _buildNavItems({
    required String query,
    required List<ConnectionWithDetails> hosts,
    required List<WorkTab> tabs,
    required Map<String, SessionState> sessions,
    required List<WorkspaceView> workspaces,
    required int defaultPort,
  }) {
    final items = <_NavItem>[];
    if (query.isEmpty) {
      for (final h in recentConnectionsForNewTab(hosts)) {
        items.add(_NavItem(
          id: 'recent_${h.connection.id}',
          kind: _ItemKind.recentHost,
          host: h,
          onActivate: () => widget.onConnectHost(h),
          onOpenInSplit: widget.onOpenHostInSplit == null ? null : () => widget.onOpenHostInSplit!(h),
        ));
      }
      for (final w in workspaces.take(_kMaxLandingWorkspaces)) {
        items.add(_NavItem(
          id: 'ws_${w.id}',
          kind: _ItemKind.workspace,
          workspace: w,
          onActivate: () => widget.onOpenWorkspace(w.id),
        ));
      }
      return items;
    }

    for (final t in rankNewTabOpenTabs(tabs, sessions, query)) {
      items.add(_NavItem(
        id: 'tab_${t.id}',
        kind: _ItemKind.openTab,
        openTab: t,
        onActivate: () => widget.onSwitchTab(t.id),
      ));
    }
    for (final h in rankNewTabHosts(hosts, query)) {
      items.add(_NavItem(
        id: 'host_${h.connection.id}',
        kind: _ItemKind.host,
        host: h,
        onActivate: () => widget.onConnectHost(h),
        onOpenInSplit: widget.onOpenHostInSplit == null ? null : () => widget.onOpenHostInSplit!(h),
      ));
    }
    for (final w in rankNewTabWorkspaces(workspaces, query)) {
      items.add(_NavItem(
        id: 'ws_${w.id}',
        kind: _ItemKind.workspace,
        workspace: w,
        onActivate: () => widget.onOpenWorkspace(w.id),
      ));
    }
    final direct = newTabDirectTarget(query, defaultPort: defaultPort);
    if (direct != null) {
      items.add(_NavItem(
        id: 'direct_${direct.typed}',
        kind: _ItemKind.quickConnect,
        directTarget: direct,
        onActivate: () => widget.onQuickConnect(direct.typed),
      ));
    }
    return items;
  }

  KeyEventResult _handleKey(KeyEvent event, List<_NavItem> items) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.escape) {
      if (_quickConnectOpen && _quickConnectFocusNode.hasFocus) {
        setState(() {
          _quickConnectOpen = false;
          _quickConnectError = null;
        });
        _focusSearchSoon();
        return KeyEventResult.handled;
      }
      widget.onClose();
      return KeyEventResult.handled;
    }

    // While typing inside the inline quick-connect field, let Enter/arrows
    // stay in that input field.
    if (_quickConnectOpen && _quickConnectFocusNode.hasFocus) {
      return KeyEventResult.ignored;
    }

    final ctrl = HardwareKeyboard.instance.isControlPressed;
    if (key == LogicalKeyboardKey.arrowDown || (ctrl && key == LogicalKeyboardKey.keyN)) {
      if (items.isNotEmpty) {
        setState(() => _selectedIndex = (_selectedIndex + 1) % items.length);
        _ensureSelectedVisible();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp || (ctrl && key == LogicalKeyboardKey.keyP)) {
      if (items.isNotEmpty) {
        setState(() => _selectedIndex = (_selectedIndex - 1 + items.length) % items.length);
        _ensureSelectedVisible();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      if (items.isNotEmpty) {
        final idx = _selectedIndex.clamp(0, items.length - 1);
        final item = items[idx];
        if (_splitHeld && item.onOpenInSplit != null) {
          item.onOpenInSplit!();
        } else {
          item.onActivate();
        }
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(newTabFocusAskProvider, (_, _) => _focusSearchSoon());

    final l10n = AppLocalizations.of(context)!;
    final query = _searchController.text.trim();
    final hosts = ref.watch(connectionsWithDetailsProvider).valueOrNull ?? const <ConnectionWithDetails>[];
    final workTabs = ref.watch(workTabsProvider).tabs;
    final sessions = ref.watch(activeSessionsProvider);
    final workspaces = ref.watch(workspacesProvider);
    final defaultPort = ref.watch(defaultPortProvider);
    final openCounts = openSessionCountsOf(sessions);

    final items = _buildNavItems(
      query: query,
      hosts: hosts,
      tabs: workTabs,
      sessions: sessions,
      workspaces: workspaces,
      defaultPort: defaultPort,
    );
    final selectedIdx = items.isEmpty ? -1 : _selectedIndex.clamp(0, items.length - 1);

    return Focus(
      onKeyEvent: (_, event) => _handleKey(event, items),
      child: Container(
        key: const ValueKey('new-tab-page'),
        color: AppColors.v3Background,
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                controller: _scrollController,
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 740),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // ── Heading ──────────────────────────────────────
                        Row(
                          children: [
                            Text(
                              l10n.newTabTitle,
                              style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w600,
                                color: AppColors.v3TextPrimary,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),

                        // ── Search box (focused at once) ─────────────────
                        _NewTabSearchBox(
                          controller: _searchController,
                          focusNode: _searchFocusNode,
                          hintText: l10n.newTabSearchHint,
                          onChanged: (_) => setState(() => _selectedIndex = 0),
                          onClear: () {
                            _searchController.clear();
                            setState(() => _selectedIndex = 0);
                            _searchFocusNode.requestFocus();
                          },
                          onSubmitted: () {
                            if (items.isNotEmpty && selectedIdx >= 0) {
                              items[selectedIdx].onActivate();
                            }
                          },
                        ),

                        const SizedBox(height: 20),

                        // ── Search results OR default landing sections ───
                        if (query.isNotEmpty)
                          _buildSearchResults(
                            l10n: l10n,
                            query: query,
                            items: items,
                            selectedIdx: selectedIdx,
                            openCounts: openCounts,
                          )
                        else
                          _buildLandingSections(
                            l10n: l10n,
                            items: items,
                            selectedIdx: selectedIdx,
                            openCounts: openCounts,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

            // ── Keyboard footer hint ─────────────────────────────────────
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: AppColors.v3BorderSubtle, width: 0.5),
                ),
              ),
              child: Text(
                l10n.newTabFooterHint,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11.5,
                  color: AppColors.v3TextSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchResults({
    required AppLocalizations l10n,
    required String query,
    required List<_NavItem> items,
    required int selectedIdx,
    required Map<String, int> openCounts,
  }) {
    if (items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 32),
        child: Center(
          child: Text(
            l10n.commandPaletteNoResults,
            style: TextStyle(fontSize: 13.5, color: AppColors.v3TextSecondary),
          ),
        ),
      );
    }

    final children = <Widget>[];
    _ItemKind? lastKind;

    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (item.kind != lastKind) {
        lastKind = item.kind;
        if (children.isNotEmpty) children.add(const SizedBox(height: 16));
        children.add(_SectionHeading(label: _headingFor(item.kind, l10n)));
        children.add(const SizedBox(height: 6));
      }
      children.add(_buildItemTile(
        item: item,
        index: i,
        selected: i == selectedIdx,
        query: query,
        openCounts: openCounts,
        l10n: l10n,
      ));
    }

    return Column(
      key: const ValueKey('new-tab-results'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  Widget _buildLandingSections({
    required AppLocalizations l10n,
    required List<_NavItem> items,
    required int selectedIdx,
    required Map<String, int> openCounts,
  }) {
    final recentItems = <(int, _NavItem)>[];
    final workspaceItems = <(int, _NavItem)>[];
    for (var i = 0; i < items.length; i++) {
      if (items[i].kind == _ItemKind.recentHost) {
        recentItems.add((i, items[i]));
      } else if (items[i].kind == _ItemKind.workspace) {
        workspaceItems.add((i, items[i]));
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // ── Quick actions ────────────────────────────────────────────────
        _SectionHeading(label: l10n.newTabQuickActionsSection),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _QuickActionCard(
              key: const ValueKey('new-tab-action-new-host'),
              icon: LucideIcons.plus,
              label: l10n.hostsNewHost,
              onTap: widget.onNewHost,
            ),
            if (localTerminalOnThisDevice)
              _QuickActionCard(
                key: const ValueKey('new-tab-action-local-terminal'),
                icon: LucideIcons.terminal,
                label: l10n.hostsToolbarTerminal,
                onTap: widget.onLocalTerminal,
              ),
            _QuickActionCard(
              key: const ValueKey('new-tab-action-sftp'),
              icon: LucideIcons.folderOpen,
              label: l10n.sftpOpenPickerTitle,
              onTap: widget.onOpenSftp,
            ),
            _QuickActionCard(
              key: const ValueKey('new-tab-action-quick-connect'),
              icon: LucideIcons.zap,
              label: l10n.desktopQuickConnect,
              subtitle: l10n.newTabQuickConnectHint,
              active: _quickConnectOpen,
              onTap: _toggleQuickConnectInline,
            ),
          ],
        ),

        // ── Inline Quick connect (user@host:port) ────────────────────────
        if (_quickConnectOpen) ...[
          const SizedBox(height: 12),
          _InlineQuickConnectBar(
            controller: _quickConnectController,
            focusNode: _quickConnectFocusNode,
            errorText: _quickConnectError,
            onChanged: (_) {
              if (_quickConnectError != null) {
                setState(() => _quickConnectError = null);
              }
            },
            onSubmit: () => _submitQuickConnectInline(l10n),
          ),
        ],

        // ── Recent connections ───────────────────────────────────────────
        const SizedBox(height: 24),
        _SectionHeading(
          key: const ValueKey('new-tab-section-recent'),
          label: l10n.desktopHomeRecentConnections,
        ),
        const SizedBox(height: 6),
        if (recentItems.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            child: Text(
              l10n.newTabNoRecent,
              style: TextStyle(fontSize: 13, color: AppColors.v3TextSecondary),
            ),
          )
        else
          for (final (idx, item) in recentItems)
            _buildItemTile(
              item: item,
              index: idx,
              selected: idx == selectedIdx,
              query: '',
              openCounts: openCounts,
              l10n: l10n,
            ),

        // ── Workspaces ───────────────────────────────────────────────────
        if (workspaceItems.isNotEmpty) ...[
          const SizedBox(height: 24),
          _SectionHeading(
            key: const ValueKey('new-tab-section-workspaces'),
            label: l10n.workspacesSectionTitle,
          ),
          const SizedBox(height: 6),
          for (final (idx, item) in workspaceItems)
            _buildItemTile(
              item: item,
              index: idx,
              selected: idx == selectedIdx,
              query: '',
              openCounts: openCounts,
              l10n: l10n,
            ),
        ],
      ],
    );
  }

  String _headingFor(_ItemKind kind, AppLocalizations l10n) => switch (kind) {
        _ItemKind.openTab => l10n.newTabOpenTabsSection,
        _ItemKind.host => l10n.zestPaletteConnections,
        _ItemKind.recentHost => l10n.desktopHomeRecentConnections,
        _ItemKind.workspace => l10n.workspacesSectionTitle,
        _ItemKind.quickConnect => l10n.desktopQuickConnect,
      };

  Widget _buildItemTile({
    required _NavItem item,
    required int index,
    required bool selected,
    required String query,
    required Map<String, int> openCounts,
    required AppLocalizations l10n,
  }) {
    final key = selected ? _selectedKey : null;
    switch (item.kind) {
      case _ItemKind.host || _ItemKind.recentHost:
        final host = item.host!;
        final conn = host.connection;
        final open = openCounts[conn.id] ?? 0;
        final openWords = open > 1 ? l10n.paletteOpenCount(open) : l10n.broadcastToHostsIsOpen;
        final time = conn.lastConnected == null ? null : timeAgoShort(l10n, conn.lastConnected!);
        return KeyedSubtree(
          key: key,
          child: MouseRegion(
            onEnter: (_) {
              if (_selectedIndex != index) setState(() => _selectedIndex = index);
            },
            child: HostRow(
              key: ValueKey('new-tab-host-${conn.id}'),
              host: conn,
              user: host.signInUser,
              group: host.group,
              open: open > 0,
              openLabel: open > 0 ? openWords : null,
              showOpenLabel: open > 0,
              highlight: query.isEmpty ? null : query,
              selected: selected,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              trailing: time == null
                  ? null
                  : Text(
                      time,
                      style: TextStyle(fontSize: 11.5, color: ZestTokens.textTertiary),
                    ),
              onTap: () {
                if (_splitHeld && item.onOpenInSplit != null) {
                  item.onOpenInSplit!();
                } else {
                  item.onActivate();
                }
              },
            ),
          ),
        );

      case _ItemKind.openTab:
        final tab = item.openTab!;
        final shownTitle = Redactable.host(tab.title).displayIn(ref);
        final shownSub = tab.subtitle.isEmpty ? '' : Redactable.host(tab.subtitle).displayIn(ref);
        final marks = query.isEmpty
            ? null
            : matchesIn([(text: shownTitle, fuzzy: true), (text: shownSub, fuzzy: true)], query);
        return KeyedSubtree(
          key: key,
          child: _SelectableRow(
            rowKey: ValueKey('new-tab-open-tab-${tab.id}'),
            selected: selected,
            onHover: () {
              if (_selectedIndex != index) setState(() => _selectedIndex = index);
            },
            onTap: item.onActivate,
            leading: Icon(LucideIcons.terminalSquare, size: 17, color: AppColors.v3AccentInk),
            title: marks == null
                ? Text(
                    shownTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: AppColors.v3TextPrimary),
                  )
                : Text.rich(
                    markedText(shownTitle, marks[0]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: AppColors.v3TextPrimary),
                  ),
            trailing: shownSub.isEmpty
                ? null
                : (marks == null
                    ? Text(
                        shownSub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, fontFamily: 'JetBrainsMono', color: ZestTokens.textTertiary),
                      )
                    : Text.rich(
                        markedText(shownSub, marks[1]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, fontFamily: 'JetBrainsMono', color: ZestTokens.textTertiary),
                      )),
          ),
        );

      case _ItemKind.workspace:
        final w = item.workspace!;
        final shownName = Redactable.freeText(w.name).displayIn(ref);
        final marks = query.isEmpty ? null : matchesIn([(text: shownName, fuzzy: true)], query);
        final counts = workspaceCountLabel(l10n, w.tabCount, w.paneCount);
        final colors = [for (final m in w.memberHosts) m.resolvedColor];
        return KeyedSubtree(
          key: key,
          child: _SelectableRow(
            rowKey: ValueKey('new-tab-workspace-${w.id}'),
            selected: selected,
            onHover: () {
              if (_selectedIndex != index) setState(() => _selectedIndex = index);
            },
            onTap: item.onActivate,
            leading: SizedBox(
              height: 22,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  WorkspaceSegmentedBar(memberColors: colors, width: 3),
                  const SizedBox(width: 8),
                  Icon(LucideIcons.layoutGrid, size: 16, color: AppColors.v3TextSecondary),
                ],
              ),
            ),
            title: marks == null
                ? Text(
                    shownName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: AppColors.v3TextPrimary),
                  )
                : Text.rich(
                    markedText(shownName, marks[0]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: AppColors.v3TextPrimary),
                  ),
            trailing: Text(
              counts,
              style: TextStyle(fontSize: 11.5, color: ZestTokens.textTertiary),
            ),
          ),
        );

      case _ItemKind.quickConnect:
        final target = item.directTarget!;
        final shownTarget = Redactable.address(target.typed).displayIn(ref);
        return KeyedSubtree(
          key: key,
          child: _SelectableRow(
            rowKey: const ValueKey('new-tab-direct-connect'),
            selected: selected,
            onHover: () {
              if (_selectedIndex != index) setState(() => _selectedIndex = index);
            },
            onTap: item.onActivate,
            leading: Icon(LucideIcons.zap, size: 17, color: AppColors.v3AccentInk),
            title: Text(
              l10n.newTabQuickConnectAction(shownTarget),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontFamily: 'JetBrainsMono',
                fontWeight: FontWeight.w500,
                color: AppColors.v3TextPrimary,
              ),
            ),
          ),
        );
    }
  }
}

// ── Sub-widgets ──────────────────────────────────────────────────────

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Text(
          label.toUpperCase(),
          semanticsLabel: label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: ZestTokens.textTertiary,
            letterSpacing: 1.2,
          ),
        ),
      ),
    );
  }
}

class _NewTabSearchBox extends StatefulWidget {
  const _NewTabSearchBox({
    required this.controller,
    required this.focusNode,
    required this.hintText,
    required this.onChanged,
    required this.onClear,
    required this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String hintText;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;
  final VoidCallback onSubmitted;

  @override
  State<_NewTabSearchBox> createState() => _NewTabSearchBoxState();
}

class _NewTabSearchBoxState extends State<_NewTabSearchBox> {
  bool _hasFocus = false;

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocus);
    _hasFocus = widget.focusNode.hasFocus;
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocus);
    super.dispose();
  }

  void _onFocus() {
    if (mounted) setState(() => _hasFocus = widget.focusNode.hasFocus);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: AppColors.v3Surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: _hasFocus ? AppColors.v3AccentPrimary : AppColors.v3BorderDefault,
          width: _hasFocus ? 1.2 : 0.8,
        ),
      ),
      alignment: Alignment.center,
      child: Row(
        children: [
          Icon(
            LucideIcons.search,
            size: 16,
            color: _hasFocus ? AppColors.v3AccentInk : AppColors.v3TextTertiary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              key: const ValueKey('new-tab-search'),
              controller: widget.controller,
              focusNode: widget.focusNode,
              onChanged: widget.onChanged,
              onSubmitted: (_) => widget.onSubmitted(),
              style: TextStyle(fontSize: 14, color: AppColors.v3TextPrimary),
              decoration: InputDecoration(
                hintText: widget.hintText,
                hintStyle: TextStyle(fontSize: 14, color: AppColors.v3TextTertiary),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                errorBorder: InputBorder.none,
                focusedErrorBorder: InputBorder.none,
                filled: false,
                isDense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
          ),
          if (widget.controller.text.isNotEmpty)
            Tooltip(
              message: l10n.close,
              child: GestureDetector(
                key: const ValueKey('new-tab-search-clear'),
                onTap: widget.onClear,
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(LucideIcons.x, size: 14, color: AppColors.v3TextSecondary),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _QuickActionCard extends StatefulWidget {
  const _QuickActionCard({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.subtitle,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_QuickActionCard> createState() => _QuickActionCardState();
}

class _QuickActionCardState extends State<_QuickActionCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Semantics(
        button: true,
        label: widget.label,
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            constraints: const BoxConstraints(minWidth: 162, minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: widget.active
                  ? AppColors.v3AccentPrimary.withValues(alpha: 0.14)
                  : _hover
                      ? AppColors.v3Hover
                      : AppColors.v3Surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: widget.active
                    ? AppColors.v3AccentPrimary.withValues(alpha: 0.55)
                    : AppColors.v3BorderSubtle,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  widget.icon,
                  size: 16,
                  color: widget.active ? AppColors.v3AccentInk : AppColors.v3TextSecondary,
                ),
                const SizedBox(width: 10),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.label,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: AppColors.v3TextPrimary,
                      ),
                    ),
                    if (widget.subtitle != null)
                      Text(
                        widget.subtitle!,
                        style: TextStyle(
                          fontSize: 11,
                          fontFamily: 'JetBrainsMono',
                          color: AppColors.v3TextSecondary,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _InlineQuickConnectBar extends StatelessWidget {
  const _InlineQuickConnectBar({
    required this.controller,
    required this.focusNode,
    required this.errorText,
    required this.onChanged,
    required this.onSubmit,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String? errorText;
  final ValueChanged<String> onChanged;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Container(
      key: const ValueKey('new-tab-quick-connect-bar'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.v3Surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: errorText != null ? AppColors.v3Error : AppColors.v3BorderDefault,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.zap, size: 15, color: AppColors.v3AccentInk),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  key: const ValueKey('new-tab-quick-connect-input'),
                  controller: controller,
                  focusNode: focusNode,
                  onChanged: onChanged,
                  onSubmitted: (_) => onSubmit(),
                  style: TextStyle(
                    fontSize: 13.5,
                    fontFamily: 'JetBrainsMono',
                    color: AppColors.v3TextPrimary,
                  ),
                  decoration: InputDecoration(
                    hintText: l10n.newTabQuickConnectHint,
                    hintStyle: TextStyle(
                      fontSize: 13.5,
                      fontFamily: 'JetBrainsMono',
                      color: AppColors.v3TextTertiary,
                    ),
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    disabledBorder: InputBorder.none,
                    errorBorder: InputBorder.none,
                    focusedErrorBorder: InputBorder.none,
                    filled: false,
                    isDense: true,
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton(
                key: const ValueKey('new-tab-quick-connect-submit'),
                onPressed: onSubmit,
                child: Text(l10n.commonConnect),
              ),
            ],
          ),
          if (errorText != null) ...[
            const SizedBox(height: 6),
            Text(
              errorText!,
              style: TextStyle(fontSize: 11.5, color: AppColors.v3Error),
            ),
          ],
        ],
      ),
    );
  }
}

class _SelectableRow extends StatefulWidget {
  const _SelectableRow({
    required this.rowKey,
    required this.selected,
    required this.onHover,
    required this.onTap,
    required this.leading,
    required this.title,
    this.trailing,
  });

  final Key rowKey;
  final bool selected;
  final VoidCallback onHover;
  final VoidCallback onTap;
  final Widget leading;
  final Widget title;
  final Widget? trailing;

  @override
  State<_SelectableRow> createState() => _SelectableRowState();
}

class _SelectableRowState extends State<_SelectableRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final bg = widget.selected
        ? AppColors.v3AccentPrimary.withValues(alpha: 0.12)
        : _hover
            ? AppColors.v3Hover
            : Colors.transparent;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        setState(() => _hover = true);
        widget.onHover();
      },
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        key: widget.rowKey,
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          margin: const EdgeInsets.only(bottom: 2),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(8),
            border: widget.selected
                ? Border.all(color: AppColors.v3AccentPrimary.withValues(alpha: 0.4))
                : null,
          ),
          child: Row(
            children: [
              widget.leading,
              const SizedBox(width: 10),
              Expanded(child: widget.title),
              if (widget.trailing != null) ...[
                const SizedBox(width: 12),
                Flexible(flex: 0, child: widget.trailing!),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
