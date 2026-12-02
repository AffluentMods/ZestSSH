// What the main window's menus, the palette and the keys call to put a tab
// in a window of its own, or to open a new window.
import 'package:flutter/widgets.dart';
import 'package:zestssh/features/terminal_windows/terminal_windows.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/work_tab.dart';
import 'package:zestssh/providers/terminal_providers.dart' show ActiveSessionsNotifier;
import 'package:zestssh/ui/widgets/top_snackbar.dart';

/// Moves the main window's tab [tabId] to window [to], or a new window where
/// [to] is null. Where it could not go, the tab stays and that is said.
Future<void> moveTabToWindow(BuildContext context, String tabId, {int? to}) async {
  final windows = TerminalWindows.instance;
  final id = await windows.moveTab(tabId, to: to);
  if (id == null && context.mounted) {
    showTopSnackBar(context, AppLocalizations.of(context)!.termWindowNotOpened,
        isError: true, details: windows.lastFailure);
  }
}

/// The sessions of [tab] that show tmux's workspace in their terminal's
/// place: such a tab stays in the main window ([tabMovableToWindow]).
Set<String> tmuxSessionsOf(WorkTab tab, ActiveSessionsNotifier sessions) =>
    {for (final s in tab.sessionIds) if (sessions.tmuxActive(s)) s};

/// Puts tabs back into windows of their own as the app starts: each of
/// [tabs] is a tab of the main window (just brought back) with the number of
/// the window it was in as the app closed. Tabs with the same number share a
/// window again, in their order. One that cannot go (no window could be
/// opened, a tab with files beside its terminal) stays in the main window:
/// nothing is lost, and nothing is said of it.
Future<void> restoreTabsToWindows(TerminalWindows windows, List<({String tabId, int window})> tabs) async {
  final opened = <int, int>{};
  for (final (:tabId, :window) in tabs) {
    final id = await windows.moveTab(tabId, to: opened[window]);
    if (id != null) opened[window] = id;
  }
}

/// Opens a new terminal window, with no tab yet; where it could not be
/// opened, that is said.
Future<void> openNewTerminalWindow(BuildContext context) async {
  final windows = TerminalWindows.instance;
  final id = await windows.openWindow();
  if (id == null && context.mounted) {
    showTopSnackBar(context, AppLocalizations.of(context)!.termWindowNotOpened,
        isError: true, details: windows.lastFailure);
  }
}
