import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/database/daos/command_history_dao.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/command_history/history_actions.dart';
import 'package:zestssh/features/command_history/history_demo.dart';
import 'package:zestssh/features/command_history/history_table.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/time_ago.dart';
import 'package:zestssh/providers/command_history_providers.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/utils/redactor.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/redacted_text.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/locked_feature_view.dart';
import 'package:zestssh/ui/widgets/zest_empty_state.dart';
import 'package:zestssh/ui/widgets/zest_select.dart';
import 'package:zestssh/utils/line_breaks.dart';
import 'package:zestssh/theme/ui_density.dart';

/// Searchable, synced command history (Squeezed / Pro), filtered by host, by
/// whether a command failed and without the trivial ones, as a computer's
/// page is. Tapping an entry copies it; its menu runs it again, saves it as a
/// snippet or deletes it. The history can be cleared, and recording can be
/// switched off per device.
class CommandHistoryScreen extends ConsumerStatefulWidget {
  const CommandHistoryScreen({super.key, this.embedded = false});

  /// When true, render without a Scaffold/AppBar so the screen can sit inside
  /// a desktop section (the Terminal tools hub). The record + clear actions
  /// move to an inline toolbar row. Mobile keeps the default full screen.
  final bool embedded;

  @override
  ConsumerState<CommandHistoryScreen> createState() =>
      _CommandHistoryScreenState();
}

class _CommandHistoryScreenState extends ConsumerState<CommandHistoryScreen> {
  final _searchController = TextEditingController();
  String _query = '';

  /// The host shown ([historyHostKey]); empty for every host.
  String _host = '';

  /// Off at first: nothing here says what a hidden command was, as a line on
  /// a computer's page does.
  bool _hideTrivial = false;
  bool _failedOnly = false;

  /// The search under way, for [_searchedFor] in [_searchedIn].
  Stream<List<CommandHistoryEntry>>? _found;
  String? _searchedFor;
  CommandHistoryDao? _searchedIn;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final isPro = ref.watch(isProProvider);
    final recording = ref.watch(commandHistoryEnabledProvider);
    final includeSensitive = ref.watch(commandHistoryIncludeSensitiveProvider);
    // Recording mode: Strict hides the history outright; Layout shows the
    // page with every command replaced by a stand-in (Redactable.command).
    final hidden = ref.watch(recordingModeProvider) &&
        ref.watch(recordingRedactLevelProvider) == RedactLevel.strict;
    final content = hidden
        ? ZestEmptyState(
            icon: LucideIcons.eyeOff,
            title: l10n.cmdhHiddenRecordingTitle,
            message: l10n.cmdhHiddenRecordingMessage,
          )
        : isPro
            ? _proBody(recording, includeSensitive)
            : _upgradeBody(context);
    final actions = isPro && !hidden
        ? _actions(recording, includeSensitive)
        : const <Widget>[];

    if (widget.embedded) {
      return Column(
        children: [
          if (actions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: actions),
            ),
          Expanded(child: content),
        ],
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.cmdhTitle),
        actions: actions.isEmpty ? null : actions,
      ),
      body: content,
    );
  }

  /// The record toggle + overflow (secrets opt-in, clear all), shared by the
  /// AppBar (mobile) and the inline toolbar (embedded desktop).
  List<Widget> _actions(bool recording, bool includeSensitive) {
    final l10n = AppLocalizations.of(context)!;
    return [
      IconButton(
        tooltip: recording ? l10n.cmdhRecordingOn : l10n.cmdhRecordingOff,
        icon: Icon(
          recording ? LucideIcons.circle : LucideIcons.pause,
          color:
              recording ? AppColors.v3AccentInk : AppColors.textSecondary,
        ),
        onPressed: () =>
            ref.read(commandHistoryEnabledProvider.notifier).set(!recording),
      ),
      PopupMenuButton<String>(
        icon: const Icon(LucideIcons.moreHorizontal),
        onSelected: (v) {
          switch (v) {
            case 'sensitive':
              ref
                  .read(commandHistoryIncludeSensitiveProvider.notifier)
                  .set(!includeSensitive);
            case 'suggest':
              ref
                  .read(historySuggestionsProvider.notifier)
                  .set(!ref.read(historySuggestionsProvider));
            case 'clear':
              _confirmClear();
          }
        },
        itemBuilder: (_) => [
          // The secrets opt-in only appears once recording is on.
          if (recording)
            CheckedPopupMenuItem(
              height: menuRowHeight(context),
              value: 'sensitive',
              checked: includeSensitive,
              child: Text(l10n.cmdhSaveSecretCommands),
            ),
          // Suggestions as you type draw on what is recorded (3.0).
          CheckedPopupMenuItem(
            height: menuRowHeight(context),
            key: const ValueKey('cmdh-suggest'),
            value: 'suggest',
            checked: ref.read(historySuggestionsProvider),
            child: Text(l10n.cmdhSuggestAsYouType),
          ),
          PopupMenuItem(height: menuRowHeight(context), value: 'clear', child: Text(l10n.commonClearAll)),
        ],
      ),
    ];
  }

  /// Before Squeezed: the page in use, faded, with made-up commands, and
  /// what it gives (4.0). It was a line and Upgrade.
  Widget _upgradeBody(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final demo = demoHistoryEntries(DateTime.now());
    return LockedFeatureView(
      icon: LucideIcons.history,
      title: l10n.lockedHistoryTitle,
      benefits: lockedHistoryBenefits(l10n),
      preview: ListView.builder(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        itemCount: demo.length,
        itemBuilder: (context, i) => _HistoryTile(demo[i], onCopy: () {}),
      ),
    );
  }

  Widget _proBody(bool recording, bool includeSensitive) {
    final l10n = AppLocalizations.of(context)!;
    return Column(
      children: [
        if (!recording) _banner(
          icon: LucideIcons.pause,
          // Its last two words on one line ("saved." was alone on a
          // phone's: found in a design audit).
          text: noOrphan(l10n.cmdhRecordingOffBanner),
          tone: AppColors.textSecondary,
          action: TextButton(
            onPressed: () =>
                ref.read(commandHistoryEnabledProvider.notifier).set(true),
            child: Text(l10n.cmdhTurnOn),
          ),
        )
        else if (includeSensitive) _banner(
          icon: LucideIcons.alertTriangle,
          text: l10n.cmdhSavingSecretsBanner,
          tone: AppColors.warning,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Semantics(label: l10n.cmdhSearchCommands, child: TextField(
            controller: _searchController,
            onChanged: (v) => setState(() => _query = v),
            decoration: InputDecoration(
              hintText: l10n.cmdhSearchCommands,
              prefixIcon: const Icon(LucideIcons.search, size: 20),
              suffixIcon: _query.isNotEmpty
                  ? IconButton(
                      tooltip: AppLocalizations.of(context)!.emptyClearSearch,
                      icon: const Icon(LucideIcons.x, size: 18),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _query = '');
                      },
                    )
                  : null,
              isDense: true,
              filled: true,
              fillColor: AppColors.surfaceLight,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide.none,
              ),
            ),
          )),
        ),
        _filters(),
        Expanded(
          child: _query.trim().isEmpty ? _recentList() : _searchList(),
        ),
      ],
    );
  }

  /// A computer's filters: the host, Hide trivial and Failed only. None
  /// while there is nothing to filter.
  Widget _filters() {
    final l10n = AppLocalizations.of(context)!;
    final entries = ref.watch(recentCommandHistoryProvider).valueOrNull ?? const <CommandHistoryEntry>[];
    final hosts = historyHostItems(entries);
    // A host the history no longer names is let go.
    if (_host.isNotEmpty && !hosts.any((h) => h.key == _host)) _host = '';
    if (entries.isEmpty) return const SizedBox.shrink();
    Widget toggle(String key, String label, bool value, ValueChanged<bool> onChanged) => FilterChip(
          key: ValueKey(key),
          label: Text(label),
          selected: value,
          onSelected: onChanged,
        );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          SizedBox(
            width: 170,
            child: ZestSelect<String>(
              key: const ValueKey('history-host-filter'),
              value: _host,
              items: [
                ZestSelectItem('', l10n.commonAllHosts),
                for (final h in hosts) ZestSelectItem(h.key, Redactable.host(h.value).displayIn(ref)),
              ],
              onChanged: (v) => setState(() => _host = v),
            ),
          ),
          const SizedBox(width: 8),
          toggle('history-failed-only', l10n.histPageFailedOnly, _failedOnly, (v) => setState(() => _failedOnly = v)),
          const SizedBox(width: 8),
          toggle('history-hide-trivial', l10n.histPageHideTrivial, _hideTrivial, (v) => setState(() => _hideTrivial = v)),
        ],
      ),
    );
  }

  /// [entries] as the filters leave them.
  List<CommandHistoryEntry> _filtered(List<CommandHistoryEntry> entries) => [
        for (final e in entries)
          if ((_host.isEmpty || historyHostKey(e) == _host) &&
              (!_failedOnly || (e.exitCode != null && e.exitCode != 0)) &&
              (!_hideTrivial || !isTrivialCommand(e.command)))
            e,
      ];

  /// The history could not be read.
  Widget _notRead() => Center(
        child: Text(AppLocalizations.of(context)!.cmdhCouldNotLoad,
            style: TextStyle(color: AppColors.textSecondary)),
      );

  Widget _banner({
    required IconData icon,
    required String text,
    required Color tone,
    Widget? action,
  }) {
    return Container(
      width: double.infinity,
      color: tone.withValues(alpha: 0.10),
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      child: Row(
        children: [
          Icon(icon, size: 16, color: tone),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text, style: TextStyle(fontSize: 12.5, color: tone)),
          ),
          ?action,
        ],
      ),
    );
  }

  Widget _recentList() {
    final l10n = AppLocalizations.of(context)!;
    final async = ref.watch(recentCommandHistoryProvider);
    return async.when(
      // A reload (another space) keeps what is shown until its rows come: a spinner here was a flash.
      skipLoadingOnReload: true,
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, _) => _notRead(),
      data: (entries) {
        if (entries.isEmpty) {
          return ZestEmptyState(
            icon: LucideIcons.history,
            title: l10n.cmdhNoHistoryTitle,
            message: l10n.cmdhNoHistoryMessage,
          );
        }
        return _list(entries);
      },
    );
  }

  Widget _searchList() {
    // Under recording mode the DB search would match real commands the
    // screen never shows, so search the stand-in text instead.
    if (ref.watch(recordingModeProvider)) {
      final q = _query.trim().toLowerCase();
      final entries = (ref.watch(recentCommandHistoryProvider).valueOrNull ??
              const <CommandHistoryEntry>[])
          .where((e) => Redactable.command(e.command)
              .displayIn(ref)
              .toLowerCase()
              .contains(q))
          .toList(growable: false);
      return _list(entries);
    }
    // One search per query, followed: a command deleted (or run) while it is
    // shown leaves (or joins) the list.
    final dao = ref.watch(commandHistoryDaoProvider);
    if (_found == null || _searchedFor != _query || !identical(_searchedIn, dao)) {
      _found = dao.watchSearch(_query);
      _searchedFor = _query;
      _searchedIn = dao;
    }
    return StreamBuilder<List<CommandHistoryEntry>>(
      stream: _found,
      builder: (context, snap) {
        if (snap.hasError) return _notRead();
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        return _list(snap.data!);
      },
    );
  }

  Widget _list(List<CommandHistoryEntry> all) {
    final entries = _filtered(all);
    if (entries.isEmpty) {
      return ZestEmptyState(icon: LucideIcons.searchX, title: AppLocalizations.of(context)!.cmdhNoMatches);
    }
    // Copy would carry the REAL command out of a list that only shows
    // stand-ins, so it is off while recording (delete stays).
    final recording = ref.watch(recordingModeProvider);
    // Kept read while the list is up: a row's menu names the host it ran on.
    ref.watch(connectionsWithDetailsProvider);
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
      itemCount: entries.length,
      itemBuilder: (context, i) => _HistoryTile(
        entries[i],
        onCopy: recording ? null : () => _copy(entries[i].command),
        menu: _menu(entries[i], recording: recording),
      ),
    );
  }

  /// What else is done with [e]: run again on its host, or on another, saved
  /// as a snippet, deleted. While recording only Delete, as Copy is off.
  Widget _menu(CommandHistoryEntry e, {required bool recording}) {
    final l10n = AppLocalizations.of(context)!;
    PopupMenuItem<String> item(String value, IconData icon, String label, {bool enabled = true, Color? color}) =>
        PopupMenuItem(
          height: menuRowHeight(context),
          key: ValueKey('history-$value-${e.id}'),
          value: value,
          enabled: enabled,
          child: Row(
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 10),
              Flexible(child: Text(label, style: color == null ? null : TextStyle(color: color))),
            ],
          ),
        );
    return PopupMenuButton<String>(
      key: ValueKey('history-more-${e.id}'),
      tooltip: l10n.zestCommonMoreActions,
      icon: Icon(LucideIcons.moreHorizontal, size: 18, color: AppColors.textSecondary),
      onSelected: (v) {
        switch (v) {
          case 'run-host':
            runHistoryOnItsHost(context, ref, e);
          case 'run-on':
            runHistoryOn(context, ref, e);
          case 'save':
            saveHistoryAsSnippet(context, ref, e);
          case 'delete':
            ref.read(commandHistoryDaoProvider).deleteEntry(e.id);
        }
      },
      itemBuilder: (_) {
        final host = historyHostOf(ref, e);
        return [
          if (host != null)
            item('run-host', LucideIcons.play,
                l10n.histPageRunAgainOn(Redactable.host(host.connection.label).displayIn(ref)), enabled: !recording),
          item('run-on', LucideIcons.server, l10n.zestSnippetsRunOn, enabled: !recording),
          item('save', LucideIcons.code, l10n.historySaveAsSnippet, enabled: !recording),
          item('delete', LucideIcons.trash2, l10n.delete, color: AppColors.error),
        ];
      },
    );
  }

  Future<void> _copy(String command) async {
    if (ref.read(recordingModeProvider)) return;
    final l10n = AppLocalizations.of(context)!;
    await Clipboard.setData(ClipboardData(text: command));
    if (mounted) showTopSnackBar(context, l10n.cmdhCommandCopied);
  }

  Future<void> _confirmClear() async {
    final l10n = AppLocalizations.of(context)!;
    final ok = await ZestConfirmDialog.show(
      context,
      tone: ZestDialogTone.destructive,
      title: l10n.cmdhClearDialogTitle,
      body: l10n.cmdhClearDialogBody,
      confirmLabel: l10n.commonClearAll,
    );
    if (ok == true) {
      await ref.read(commandHistoryDaoProvider).clearAll();
    }
  }
}

class _HistoryTile extends StatelessWidget {
  final CommandHistoryEntry entry;

  /// Null while recording mode is on: the tile does not copy.
  final VoidCallback? onCopy;

  /// What else is done with it; none on the made-up ones before Squeezed.
  final Widget? menu;

  const _HistoryTile(this.entry, {required this.onCopy, this.menu});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final host = entry.hostLabel;
    final metaStyle =
        TextStyle(fontSize: 11.5, color: AppColors.textSecondary);

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 3),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onCopy,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Redactable: recording mode masks any fleet host/address
                    // that appears in the command (e.g. `ssh user@host`).
                    RedactedText(
                      Redactable.command(entry.command),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: 'JetBrainsMono',
                        fontSize: 13,
                        height: 1.3,
                        color: AppColors.onSurface,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Row(
                      children: [
                        if (host != null && host.isNotEmpty) ...[
                          Flexible(
                            child: RedactedText(
                              Redactable.host(host),
                              overflow: TextOverflow.ellipsis,
                              style: metaStyle,
                            ),
                          ),
                          Text('  ·  ', style: metaStyle),
                        ],
                        Text(_ago(entry.createdAt, l10n), style: metaStyle),
                      ],
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(LucideIcons.copy, size: 18),
                tooltip: onCopy == null ? l10n.cmdhOffWhileRecording : l10n.copy,
                onPressed: onCopy,
                visualDensity: VisualDensity.compact,
              ),
              ?menu,
            ],
          ),
        ),
      ),
    );
  }

  /// When a command ran, after its host and a dot: the shared compact words
  /// begun small, weeks under five, then its date.
  static String _ago(DateTime t, AppLocalizations l10n) {
    if (DateTime.now().difference(t).inDays < 35) return timeAgoInSentence(l10n, t, keepCounting: true);
    return '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
  }
}
