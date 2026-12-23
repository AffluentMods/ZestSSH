import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show BuildContext;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart' show TerminalKey, TerminalTyped, TypedKey, TypedText;
import 'package:zestssh/features/command_history/command_capture.dart' show commandLooksSensitive;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/models/work_tab.dart';
import 'package:zestssh/providers/broadcast_provider.dart' show terminalsOf;
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/security_providers.dart' show isAppLockedProvider;
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/router/router.dart';
import 'package:zestssh/services/dangerous_command_service.dart';
import 'package:zestssh/ui/screens/desktop/widgets/shell_questions.dart';

// The command window (5.0, as SecureCRT has one): a box of a few lines under
// the terminal where a command, or several lines, is written calmly, fixed,
// and sent. On a phone it is a sheet over the row of keys: a long command
// typed on a phone's keyboard straight into a terminal goes wrong easily.
//
// What it sends goes the way typing goes ([ActiveSessionsNotifier.typeAsPerson]):
// each line typed into each target, then its Enter once the line shows there,
// so the session's history and its line (what asks before a broadcast) see it
// as they see what the person types there. Before anything goes, the risky
// command check that Broadcast uses asks once, naming the targets, and a
// Telnet target gets the question every way of opening one asks. Nothing goes
// to a session that is not connected, and one that closes while the lines go
// is left out from then on and named.

/// Where the window's text goes.
enum CommandWindowTargetKind {
  /// The session in front.
  session,

  /// Every terminal of the tab in front (the panes of its grid). A computer's.
  tab,

  /// Every connected session.
  connected,

  /// The sessions ticked in "Choose…".
  chosen,
}

/// The target picked in the window, remembered for each tab (a phone: for
/// each session).
@immutable
class CommandWindowTarget {
  const CommandWindowTarget(this.kind, [this.chosen = const {}]);

  static const thisSession = CommandWindowTarget(CommandWindowTargetKind.session);

  final CommandWindowTargetKind kind;

  /// The sessions ticked, for [CommandWindowTargetKind.chosen].
  final Set<String> chosen;

  @override
  bool operator ==(Object other) =>
      other is CommandWindowTarget && other.kind == kind && setEquals(other.chosen, chosen);

  @override
  int get hashCode => Object.hash(kind, Object.hashAllUnordered(chosen));
}

/// The target picked, by tab id on a computer and by session id on a phone.
/// Kept while the app runs: a tab's choice is the tab's.
final commandWindowTargetsProvider = StateProvider<Map<String, CommandWindowTarget>>((ref) => const {});

/// What was being written in the window when it closed, by what it is for (a
/// phone's session; the one window of a computer, ''), for when it opens again.
/// In memory only, never written down: a command can hold a secret.
class CommandWindowDrafts {
  final _byWindow = <String, String>{};

  String of(String window) => _byWindow[window] ?? '';

  void keep(String window, String text) =>
      text.trim().isEmpty ? _byWindow.remove(window) : _byWindow[window] = text;
}

/// (A change of profile builds it again, empty.)
final commandWindowDraftsProvider = Provider<CommandWindowDrafts>((ref) => CommandWindowDrafts());

/// Whether the command window is open under a computer's terminals.
final commandWindowOpenProvider = StateProvider<bool>((ref) => false);

/// Asked for each time the window is to take the keyboard (it opened again,
/// its key was pressed while it was open).
final commandWindowFocusAskProvider = StateProvider<int>((ref) => 0);

/// How long to wait between two lines: none, 100 ms, 500 ms or a second.
const List<int> kCommandWindowDelays = [0, 100, 500, 1000];

/// This device's wait between lines (`command_window_line_delay`, a setting).
final commandWindowDelayProvider = StateNotifierProvider<CommandWindowDelayNotifier, int>(
  (ref) => CommandWindowDelayNotifier(ref.read(sharedPreferencesProvider)),
);

class CommandWindowDelayNotifier extends StateNotifier<int> {
  CommandWindowDelayNotifier(this._prefs) : super(_read(_prefs));

  final SharedPreferences _prefs;

  static const kDelayKey = 'command_window_line_delay';

  static int _read(SharedPreferences p) {
    final ms = p.getInt(kDelayKey) ?? 0;
    return kCommandWindowDelays.contains(ms) ? ms : 0;
  }

  void set(int ms) {
    if (!kCommandWindowDelays.contains(ms)) return;
    state = ms;
    _prefs.setInt(kDelayKey, ms);
  }
}

// ── History ──────────────────────────────────────────────────────────

/// The texts sent from the window, the last first.
final commandWindowHistoryProvider = StateNotifierProvider<CommandWindowHistoryNotifier, List<String>>(
  (ref) => CommandWindowHistoryNotifier(ref, ref.read(sharedPreferencesProvider)),
);

/// The last [kMax] texts sent from the command window, the last first, on
/// this device only (`command_window_history`): never synced, never in a
/// backup, and left as it is by "Reset all settings" (it is no setting).
///
/// It is the person's, not the computer's: a profile's key, so on a computer
/// it lives in the profile's own encrypted store, the next account never
/// reads it, and it goes with every wipe of that person's data. What is
/// typed there can be a secret, so a text that looks like it carries one
/// ([commandLooksSensitive], the test command history uses) and a text that
/// did not show where it was typed (a prompt that hides it: a password's) are
/// never kept; the window's menu clears the rest, and nothing is kept while
/// recording mode is on.
class CommandWindowHistoryNotifier extends StateNotifier<List<String>> {
  CommandWindowHistoryNotifier(this._ref, this._prefs) : super(_read(_prefs));

  final Ref _ref;
  final SharedPreferences _prefs;

  static const kHistoryKey = 'command_window_history';
  static const kMax = 50;

  static List<String> _read(SharedPreferences p) {
    final kept = p.getStringList(kHistoryKey) ?? const [];
    return List.unmodifiable(kept.take(kMax));
  }

  /// Whether what is sent now is kept: not while recording mode is on (the
  /// app's one mode for a screen others see; there is no other privacy mode).
  bool get keeping => !_ref.read(recordingModeProvider);

  /// Whether [text] is one the history never keeps: one of its lines looks
  /// like it carries a secret in its words.
  static bool looksSecret(String text) => commandWindowLines(text).any(commandLooksSensitive);

  /// [text] was sent: it is the last one now (once: an older copy goes).
  /// [shown] is whether every line of it showed where it was typed before its
  /// Enter: one that did not was typed at a prompt that hides it, and is not
  /// kept.
  void add(String text, {bool shown = true}) {
    if (!keeping || !shown || text.trim().isEmpty || looksSecret(text)) return;
    final next = [text, for (final t in state) if (t != text) t].take(kMax).toList();
    state = List.unmodifiable(next);
    _prefs.setStringList(kHistoryKey, next);
  }

  /// Everything kept goes.
  void clear() {
    state = const [];
    _prefs.remove(kHistoryKey);
  }
}

// ── Targets ──────────────────────────────────────────────────────────

/// The sessions [target] names, in order: [front] for this session; the
/// terminals of [tab] for the tab ([terminalsOf], [away] passed over); every
/// session of [sessions] that is connected, shown and has a shell for all
/// ([noShell] passed over); the ones ticked, as they stand in [sessions], for
/// Choose. Whether each is connected now is the sender's to see
/// ([sendFromCommandWindow]): one picked that is not is said.
List<String> commandWindowTargetIds({
  required CommandWindowTarget target,
  required String? front,
  required WorkTab? tab,
  required Map<String, SessionState> sessions,
  Set<String> away = const {},
  Set<String> noShell = const {},
}) {
  switch (target.kind) {
    case CommandWindowTargetKind.session:
      return front == null ? const [] : [front];
    case CommandWindowTargetKind.tab:
      if (tab == null) return front == null ? const [] : [front];
      return terminalsOf(tab, away: {...away, ...noShell});
    case CommandWindowTargetKind.connected:
      return [
        for (final e in sessions.entries)
          if (e.value.status == SessionStatus.connected && !e.value.isHidden && !noShell.contains(e.key)) e.key,
      ];
    case CommandWindowTargetKind.chosen:
      return [
        for (final id in sessions.keys)
          if (target.chosen.contains(id)) id,
        // (One ticked that has gone since is named as not connected.)
        for (final id in target.chosen)
          if (!sessions.containsKey(id)) id,
      ];
  }
}

/// [text] as the lines it sends, each entered with its own Enter. A line end
/// at the very end is the last line's Enter, not one more empty line.
List<String> commandWindowLines(String text) {
  final lines = text.split(RegExp(r'\r\n|\r|\n'));
  if (lines.length > 1 && lines.last.isEmpty) lines.removeLast();
  return lines;
}

/// A session's name for the questions and the notices: its host's label, else
/// its address.
String commandWindowSessionName(SessionState? s, String id) {
  if (s == null) return id;
  if (s.connectionLabel.isNotEmpty) return s.connectionLabel;
  final host = s.host;
  return host == null || host.isEmpty ? id : host;
}

// ── The questions ────────────────────────────────────────────────────

/// Asks before text is sent over Telnet to [names] (the Telnet targets):
/// true to send it there, false not to, null with no window to ask in.
typedef CommandWindowPlaintextConfirm = Future<bool?> Function(List<String> names);

/// The question every way of opening a Telnet host asks
/// ([confirmUnencryptedConnection]), with the hosts named and "Send anyway".
/// (A provider, so that a test can answer in the person's place.)
final commandWindowPlaintextConfirmProvider = Provider<CommandWindowPlaintextConfirm>((ref) {
  return (names) async {
    final ctx = ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
    if (ctx == null || !ctx.mounted) return null;
    return confirmCommandWindowPlaintext(ctx, names);
  };
});

/// [confirmUnencryptedConnection] for the command window: who is sent to over
/// Telnet, then the question as it always is.
Future<bool> confirmCommandWindowPlaintext(BuildContext context, List<String> names) {
  final l10n = AppLocalizations.of(context)!;
  return confirmUnencryptedConnection(
    context,
    lead: l10n.commandWindowTelnetLead(names.join(', ')),
    confirmLabel: l10n.commandWindowSendAnyway,
  );
}

// ── Sending ──────────────────────────────────────────────────────────

/// What a send did.
@immutable
class CommandWindowSendResult {
  const CommandWindowSendResult({
    this.sent = const [],
    this.notConnected = const [],
    this.closed = const [],
    this.plaintextDeclined = const [],
    this.cancelled = false,
    this.stoppedLockedAfter,
    this.lineCount = 0,
    this.shown = true,
  });

  /// The sessions every line went to.
  final List<String> sent;

  /// The sessions picked that were not connected: nothing went to them.
  final List<String> notConnected;

  /// The sessions that closed while the lines went: the lines before went,
  /// the rest did not.
  final List<String> closed;

  /// The Telnet sessions the person said no for.
  final List<String> plaintextDeclined;

  /// The risky command question was answered no (or could not be asked):
  /// nothing was sent.
  final bool cancelled;

  /// Where ZestSSH locked while the lines went: how many lines went before
  /// it (to every session still connected); the rest were not sent. Null
  /// where it did not lock.
  final int? stoppedLockedAfter;

  /// How many lines the text was ([commandWindowLines]).
  final int lineCount;
  /// Whether every line showed at every target it was typed into before its
  /// Enter went. False where one did not within the wait: a prompt that hides
  /// what is typed (a password's), whose text the history must not keep.
  final bool shown;

  /// Whether anything went anywhere.
  bool get anySent => sent.isNotEmpty || closed.isNotEmpty || (stoppedLockedAfter ?? 0) > 0;
}

/// Sends [text] from the command window to [targets]: each of its lines
/// ([commandWindowLines]) is typed into each target that is connected, with
/// Enter, line after line, [delay] between two lines.
///
/// First the Telnet targets are asked about (one question that names them; a
/// no leaves them out), then, with the risky command check on, the text is
/// checked once and the question Broadcast asks names every target (a no, or
/// no window to ask in, sends nothing). A target that is not connected is
/// sent nothing; one that closes between two lines gets no more. Where
/// ZestSSH locks while the lines go, no line after it is sent, as nothing an
/// alert or a logon action would type is: the result says how many went
/// ([CommandWindowSendResult.stoppedLockedAfter]). [wait] is
/// how a delay is waited (a test's own); [echoWait] the longest a line waits
/// for its echo before its Enter. [read] is a ref's or a container's read.
Future<CommandWindowSendResult> sendFromCommandWindow(
  T Function<T>(ProviderListenable<T> provider) read, {
  required String text,
  required List<String> targets,
  int delayMs = 0,
  Future<void> Function(Duration delay)? wait,
  Duration echoWait = const Duration(milliseconds: 600),
}) async {
  final lines = commandWindowLines(text);
  final sessions = read(activeSessionsProvider);
  final notifier = read(activeSessionsProvider.notifier);
  final notConnected = <String>[];
  var live = <String>[];
  for (final id in targets) {
    final s = sessions[id];
    if (s == null || s.status != SessionStatus.connected || s.session == null || s.isHidden) {
      notConnected.add(id);
    } else if (!live.contains(id)) {
      live.add(id);
    }
  }
  if (live.isEmpty) return CommandWindowSendResult(notConnected: notConnected);

  // Telnet: what is sent crosses the network as it is.
  final telnet = [for (final id in live) if (notifier.isTelnet(id)) id];
  final declined = <String>[];
  if (telnet.isNotEmpty) {
    // (Named as they are painted: masked while recording.)
    final names = [for (final id in telnet) Redactable.host(commandWindowSessionName(sessions[id], id)).display];
    final ok = await read(commandWindowPlaintextConfirmProvider)(names);
    if (ok != true) {
      declined.addAll(telnet);
      live = [for (final id in live) if (!telnet.contains(id)) id];
      if (live.isEmpty) {
        return CommandWindowSendResult(notConnected: notConnected, plaintextDeclined: declined);
      }
    }
  }

  // The risky command check, once, for every target by name.
  if (read(dangerousCommandProtectionProvider)) {
    final matches = DangerousCommandService.checkFilled(text);
    if (matches.isNotEmpty) {
      final now = read(activeSessionsProvider);
      final ok = await read(broadcastConfirmProvider)(
        text.trim(),
        matches,
        [for (final id in live) commandWindowSessionName(now[id], id)],
        [for (final id in live) now[id]?.connectionId],
      );
      if (ok != true) {
        return CommandWindowSendResult(notConnected: notConnected, plaintextDeclined: declined, cancelled: true);
      }
    }
  }

  final closed = <String>[];
  var allShown = true;
  final pause = wait ?? (d) => Future<void>.delayed(d);
  // Each line is typed, then entered once its text shows at each target's
  // prompt, as a person's Enter comes after the echo of what they typed:
  // command history keeps a line only where it was echoed (a password at a
  // hidden prompt never is), and it is read off the screen at Enter. Where it
  // does not show within [echoWait] (no echo there), Enter goes all the same.
  void type(int line, TerminalTyped typed) {
    for (final id in [...live]) {
      if (!read(activeSessionsProvider.notifier).typeAsPerson(id, typed)) {
        live.remove(id);
        // (Nothing at all went to one that had closed before the first line:
        // it was not connected.)
        (line == 0 && !closed.contains(id) ? notConnected : closed).add(id);
      }
    }
  }

  for (var i = 0; i < lines.length; i++) {
    if (i > 0 && delayMs > 0) await pause(Duration(milliseconds: delayMs));
    // A line begun is finished (its Enter goes); none starts under the lock.
    if (read(isAppLockedProvider)) {
      return CommandWindowSendResult(
        notConnected: notConnected,
        closed: closed,
        plaintextDeclined: declined,
        stoppedLockedAfter: i,
        lineCount: lines.length,
      );
    }
    final line = lines[i];
    if (line.isNotEmpty) {
      type(i, TypedText(line));
      final shown = line.trim();
      if (shown.isNotEmpty) {
        bool echoed() => live.every((id) =>
            read(activeSessionsProvider.notifier).cursorLine(id)?.trimRight().endsWith(shown) ?? true);
        const step = Duration(milliseconds: 10);
        for (var waited = Duration.zero; live.isNotEmpty && !echoed() && waited < echoWait; waited += step) {
          await Future<void>.delayed(step);
        }
        if (live.isNotEmpty && !echoed()) allShown = false;
      }
    }
    type(i, const TypedKey(TerminalKey.enter));
    if (live.isEmpty) break;
  }
  return CommandWindowSendResult(
    sent: live,
    notConnected: notConnected,
    closed: closed,
    plaintextDeclined: declined,
    lineCount: lines.length,
    shown: allShown,
  );
}
