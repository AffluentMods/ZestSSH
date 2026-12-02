import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';
import 'package:zestssh/core/theme/zest_colors.dart';
import 'package:zestssh/database/database.dart' show Connection;
import 'package:zestssh/features/sftp/sftp_pane_paths.dart';
import 'package:zestssh/features/terminal_windows/terminal_windows.dart' show TerminalWindows;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/pane_tree.dart';
import 'package:zestssh/models/saved_tab_group.dart';
import 'package:zestssh/models/work_tab.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/saved_tab_groups_provider.dart' show sessionLaunchOf;
import 'package:zestssh/providers/sftp_delete_hold_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/update_providers.dart' show QuitUpdate;
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/providers/workspace_providers.dart';
import 'package:zestssh/services/local_state_store.dart';
import 'package:zestssh/services/multi_window_service.dart';
import 'package:zestssh/services/session_persistence_service.dart';
import 'package:zestssh/services/window_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/screens/desktop/widgets/shell_questions.dart';
import 'package:zestssh/utils/logger.dart';

/// The longest the open tabs are waited for as the app closes: they are saved
/// into the app's database, where a sync's writes come first (19 October
/// 2026: closing sometimes took about ten seconds with nothing on screen, and
/// looked like a freeze).
const kClosingSaveLimit = Duration(seconds: 3);

/// The longest the other windows (a session popped out) are waited for: one
/// that did not answer was waited for without end.
const kClosingWindowsLimit = Duration(seconds: 2);

/// One step of closing the app on a computer: its words while it runs, its
/// work, and the longest it is waited for (none: it keeps a limit of its own).
class ClosingStep {
  const ClosingStep(this.name, this.work, {this.limit});

  final String name;
  final FutureOr<void> Function() work;
  final Duration? limit;
}

/// Closes the app step by step, saying each step in [step] while it runs (the
/// shell shows it, [ClosingPanel]). A step that does not finish within its
/// limit, or fails, is left and the next one runs: the app always closes.
Future<void> runClosingSteps(ValueNotifier<String?> step, List<ClosingStep> steps) async {
  for (final s in steps) {
    step.value = s.name;
    try {
      final done = Future<void>.sync(s.work);
      final limit = s.limit;
      await (limit == null ? done : done.timeout(limit));
    } catch (_) {
      // Left behind: the app closes anyway.
    }
  }
}

/// The open tabs saved for the next start, after the question (it was
/// before it: a close answered no saved them for nothing).
///
/// The tabs shown in terminal windows of their own ([inWindows], the app's
/// by default) are kept too, after the main window's, each with its
/// window's number: they are in no tab strip of the main window, and were
/// lost at every close (their sessions ended with the app and no tab of
/// them came back).
Future<void> saveOpenTabs(
  WidgetRef ref,
  Map<String, SessionState> sessions, {
  List<({int number, WorkTab tab})>? inWindows,
}) async {
  // Save sessions for restoration. Two persistence layers:
  //  1) Group-aware: walk WorkTabs and snapshot each tab's pane tree
  //     (with connection ids in place of session ids). This preserves
  //     groups, splits, and duplicates of the same connection within
  //     the same tab.
  //  2) Legacy flat list: kept as a fallback for users with the old
  //     persisted format on disk and for code paths that still consume
  //     it. Both are cleared on a successful group-aware restore.
  final prefs = ref.read(sharedPreferencesProvider);
  final persistence = SessionPersistenceService(
      prefs, ref.read(localStateStoreProvider));
  // An X program's tab (4.0) is not brought back: its program ended
  // with the app, and its host's id would open the host's terminal instead.
  // Nor is a Proxmox console's: it is a session of its machine's own host,
  // and that id would open an SSH terminal to the machine.
  final notifier = ref.read(activeSessionsProvider.notifier);
  bool xProgram(String sessionId) => notifier.isXProgram(sessionId) || notifier.isConsole(sessionId);

  // (1) Group-aware tab snapshots.
  final workTabsState = ref.read(workTabsProvider);
  final panePaths = ref.read(sftpPanePathsProvider);
  final tabSnapshots = <TabSnapshot>[];
  // The tab in front, by its place among the tabs kept: a tab that is not
  // kept moves the ones after it up.
  int? activeTabIndex;
  final windowTabs = inWindows ?? TerminalWindows.instance.tabsInWindows;
  for (final (tab, window) in [
    for (final tab in workTabsState.tabs) (tab, null),
    for (final (:number, :tab) in windowTabs) (tab, number),
  ]) {
    final snapTree = mapPaneTreeIds(tab.paneTree, (sid) {
      final s = sessions[sid];
      if (s == null || s.connectionId == null || xProgram(sid)) return null;
      // Only persist connections in connected state - connecting/error
      // sessions get dropped from the snapshot.
      if (s.status != SessionStatus.connected) return null;
      return s.connectionId;
    }, keepIds: true);
    if (snapTree == null) continue;
    if (window == null && tab.id == workTabsState.activeTabId) activeTabIndex = tabSnapshots.length;
    tabSnapshots.add(TabSnapshot(
      customName: tab.customName,
      colorIndex: tab.colorIndex,
      paneTreeOfConnIds: snapTree,
      // Where every SFTP pane was (remember-last-folder spec): this is
      // what makes "reopen SFTP panes exactly as you left them" true.
      panePaths: collectPanePaths(tab.paneTree, (sid) => panePaths[sid]),
      window: window,
      // Each session signed in as it was (another of its host's accounts),
      // or its files only, as a workspace keeps them.
      launches: collectLaunches(tab.paneTree, (sid) => sessionLaunchOf(notifier, sessions[sid]?.connectionId, sid)),
    ));
  }
  await persistence.saveTabSnapshots(tabSnapshots, activeTabIndex: activeTabIndex);

  // (2) Legacy flat list - still useful for users without WorkTab data.
  final toSave = sessions.entries
      .where((e) =>
          e.value.status == SessionStatus.connected &&
          e.value.connectionId != null &&
          !xProgram(e.key))
      .map((e) => PersistedSession(
            connectionId: e.value.connectionId!,
            label: e.value.connectionLabel,
            host: '',
            port: 22,
            username: '',
          ))
      .toList();
  await persistence.saveOpenSessions(toSave);
}

/// The open tabs kept at the last close ([saveOpenTabs]) opened again: each
/// tab's pane tree with a new session for every host in it (two panes on one
/// host are two sessions), started by [start] as the tab's
/// [TabSnapshot.launches] say it was opened (null: as its host opens), and
/// each SFTP pane's folders handed to [seedPaths] under its new session.
///
/// A host that is gone ([hostOf] null) leaves its pane, the split it was in
/// giving its room to the other side; an empty place stays one; a tab left
/// with no session is not among [tabs], and the tabs after it still open.
/// Each tab comes with its [index] in [snapshots]. Where [start] gives no
/// session (the plan's session limit) nothing more is started, what opened
/// stays, and [limitReached] says so.
Future<({List<({int index, PaneNode tree})> tabs, bool limitReached})> openKeptTabs(
  List<TabSnapshot> snapshots, {
  required Future<Connection?> Function(String connectionId) hostOf,
  required String? Function(Connection host, SessionLaunch? launch) start,
  void Function(String sessionId, SftpPanePaths paths)? seedPaths,
}) async {
  var limitReached = false;

  Future<PaneNode?> walk(PaneNode node, TabSnapshot snap) async {
    if (node is PaneLeaf) {
      if (node.isPlaceholder) return PaneLeaf.placeholder(type: node.type);
      if (limitReached) return null;
      final launches = [...?snap.launches[node.id]];
      SessionLaunch? launchFor(String cid) {
        final at = launches.indexWhere((l) => l.host == cid);
        if (at < 0) return null;
        final launch = launches.removeAt(at);
        return launch.isDefault ? null : launch;
      }

      final sids = <String>[];
      for (final cid in node.sessionIds) {
        final launch = launchFor(cid);
        final conn = await hostOf(cid);
        if (conn == null) continue;
        final sid = start(conn, launch);
        if (sid == null) {
          limitReached = true;
          break;
        }
        sids.add(sid);
      }
      if (sids.isEmpty) return null;
      final paths = snap.panePaths[node.id];
      if (node.type == 'sftp' && paths != null) seedPaths?.call(sids.first, paths);
      return PaneLeaf(sessionIds: sids, activeIndex: node.activeIndex.clamp(0, sids.length - 1), type: node.type);
    }
    if (node is PaneSplit) {
      final first = await walk(node.first, snap);
      final second = await walk(node.second, snap);
      if (first == null) return second;
      if (second == null) return first;
      return PaneSplit(first: first, second: second, axis: node.axis, ratio: node.ratio);
    }
    return null;
  }

  final out = <({int index, PaneNode tree})>[];
  for (var i = 0; i < snapshots.length && !limitReached; i++) {
    final tree = await walk(snapshots[i].paneTreeOfConnIds, snapshots[i]);
    if (tree == null || tree.allLeaves.every((l) => l.isPlaceholder)) continue;
    out.add((index: i, tree: tree));
  }
  return (tabs: out, limitReached: limitReached);
}

/// Held remote deletes made as the app quits, with a hard 5s limit so a stalled
/// server can never hang the quit (delete safety spec §3). What does not finish
/// is noted for a notice at the next start, and is never tried again unasked.
Future<void> commitHeldDeletes(WidgetRef ref) async {
  final failures = await ref.read(sftpDeleteHoldProvider).commitAllReporting(const Duration(seconds: 5));
  if (failures.isEmpty) return;
  final prefs = ref.read(sharedPreferencesProvider);
  final byHost = <String, int>{};
  for (final f in failures) {
    byHost[f.hostLabel] = (byHost[f.hostLabel] ?? 0) + f.count;
  }
  final existing = prefs.getStringList('sftp_delete_failures') ?? [];
  await prefs.setStringList('sftp_delete_failures', [
    ...existing,
    for (final e in byHost.entries) '${e.value}|${e.key}',
  ]);
}

/// Closes the app from where the shell is not: the lock screen, after the app
/// locked or where it started locked (the shell goes with the lock). It ends as
/// the shell ends it (close-to-tray, the question where sessions are open, the
/// tabs saved, the other windows closed, held deletes made, the sessions ended),
/// and whatever fails is left: the window goes all the same. With the app locked
/// nothing else is asked or shown, and the question says only how many sessions.
/// [quit] is the tray's Quit, which goes straight on as it does in the shell.
Future<void> closeWithoutShell(
  WidgetRef ref, {
  required ValueNotifier<String?> step,
  required AppLocalizations l10n,
  required BuildContext? Function() question,
  bool quit = false,
  Future<void> Function() hide = _hideWindow,
  Future<void> Function() destroy = destroyAppWindow,
  Future<bool> Function(BuildContext context, int count) ask = confirmCloseWithSessions,
  Future<void> Function() applyUpdate = QuitUpdate.run,
}) async {
  try {
    if (!quit && ref.read(desktopMinimizeToTrayProvider)) {
      try {
        await hide();
        return;
      } catch (e) {
        // Close for real, so that a broken hide can still be closed.
        AppLogger.warning('Hide-to-tray failed: $e');
      }
    }
    final sessions = ref.read(activeSessionsProvider);
    final open = openSessionCount(sessions);
    if (!quit && open > 0 && ref.read(desktopConfirmCloseWithSessionsProvider)) {
      final context = question();
      if (context != null && context.mounted && !await ask(context, open)) return;
    }
    await runClosingSteps(step, [
      if (open > 0)
        ClosingStep(l10n.desktopClosingSaving, () async {
          await saveOpenTabs(ref, sessions);
          await autoSaveLastSession(ref);
        }, limit: kClosingSaveLimit),
      ClosingStep(l10n.desktopClosingWindows, MultiWindowService.instance.closeAllWindows, limit: kClosingWindowsLimit),
      ClosingStep(l10n.desktopClosingSessions, () => commitHeldDeletes(ref)),
      ClosingStep(l10n.desktopClosingSessions, () async {
        unawaited(ref.read(activeSessionsProvider.notifier).endAllSessions());
      }),
    ]);
  } catch (e) {
    AppLogger.warning('Closing without the shell: $e');
  }
  // An update made ready in the background goes in once the app is gone.
  await applyUpdate();
  await destroy();
}

Future<void> _hideWindow() => windowManager.hide();

/// While the app closes, over the whole window: that it is closing and the
/// step it is at, so a close that takes a few seconds is not taken for a
/// freeze. Nothing while [step] is null.
class ClosingPanel extends StatelessWidget {
  const ClosingPanel({super.key, required this.step});

  final ValueListenable<String?> step;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: step,
      builder: (context, now, _) {
        if (now == null) return const SizedBox.shrink();
        final l10n = AppLocalizations.of(context)!;
        return AbsorbPointer(
          key: const ValueKey('app-closing'),
          child: ColoredBox(
            color: Colors.black.withValues(alpha: 0.55),
            child: Center(
              child: Container(
                constraints: const BoxConstraints(maxWidth: 360),
                margin: const EdgeInsets.all(24),
                padding: const EdgeInsets.fromLTRB(20, 18, 24, 18),
                decoration: BoxDecoration(
                  color: AppColors.v3Surface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.v3BorderSubtle),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2.2, color: AppColors.accentInk),
                    ),
                    const SizedBox(width: 16),
                    Flexible(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.desktopClosingTitle,
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: ZestColors.textPrimary),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            now,
                            key: const ValueKey('app-closing-step'),
                            style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
