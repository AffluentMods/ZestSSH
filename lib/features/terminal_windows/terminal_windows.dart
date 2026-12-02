// Terminals in windows of their own, the main window's side. Every session
// stays the main window's: its connection, its terminal and what it feeds
// (logs, the transcript, alerts) are here, where the one database, the one
// sync and the one lock are. A window shows the tabs moved to it and the
// sessions opened for it: it is handed each terminal's screen and then what
// the terminal is given, and what its person types comes back here and is
// typed into the session's own terminal. Closing a window brings its tabs
// back to the main window; no session ends with it.
//
// A window's title names no host.
import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/terminal_windows/terminal_window_protocol.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/models/pane_layout.dart' show settledAfterRemoval;
import 'package:zestssh/models/pane_tree.dart';
import 'package:zestssh/models/work_tab.dart';
import 'package:zestssh/providers/broadcast_provider.dart' show terminalsOf;
import 'package:zestssh/providers/terminal_providers.dart' show SessionState, SessionStatus;
import 'package:zestssh/ui/screens/editor/editor_windows.dart' show EditorWindowBackend, PluginEditorWindowBackend, kMainWindowId;
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/logger.dart';

/// What the windows need of the main window's sessions and tabs: the app's
/// state (TerminalWindowsAppHost), or a test's stand-in.
abstract class TerminalWindowsHost {
  /// Every session, as the main window keeps them.
  Map<String, SessionState> get sessions;

  /// [onChange] is called whenever [sessions] changes; the returned function
  /// stops that.
  VoidCallback listenSessions(VoidCallback onChange);

  /// Whether the app is locked: nothing is typed into a session then.
  bool get locked;

  /// Whether the tab [tabId] can go to a window: every pane of it a
  /// terminal (no files, no remote screen, no SFTP dock).
  bool movable(String tabId);

  /// Takes the tab [tabId] out of the main window's tabs (its sessions go on)
  /// and returns it; null where there is none.
  WorkTab? takeTab(String tabId);

  /// Puts [tab] back among the main window's tabs, in front.
  void returnTab(WorkTab tab);

  /// The sessions [ids] are shown in a window (true) or no longer (false):
  /// the main window leaves them out of its panes and its broadcast.
  void setAway(Iterable<String> ids, bool away);

  /// Types [typed] into the session [sessionId] as its person typed it.
  bool type(String sessionId, TerminalTyped typed);

  /// Sends [bytes] (a report of the mouse) to the session's program.
  bool send(String sessionId, Uint8List bytes);

  /// The session's terminal is [columns] by [rows] now.
  void resize(String sessionId, int columns, int rows);

  /// Ends the sessions, as closing their tab in the main window does.
  Future<void> endSessions(List<String> ids);

  /// Connects a dropped session again.
  void reconnect(String sessionId);

  /// The hosts a window can open, named as recording mode shows them.
  List<TermWindowHost> hosts();

  /// Opens the host [connectionId] in a new session with no tab in the main
  /// window: its id, or what says why none opened.
  Future<({String? sessionId, String? refusal})> openHost(String connectionId);

  /// The terminal settings a window is handed.
  TermWindowLook look();

  /// The app's theme (`theme`, `accent`) and its language (`locale`; none
  /// where it follows the system's) as a window's payload carries them.
  Map<String, Object?> appLook();

  /// [onChange] is called whenever what [look], [appLook] or [themeOf] give
  /// may have changed (a change in Settings); the returned function stops
  /// that.
  VoidCallback listenLook(VoidCallback onChange);

  /// The colours of the terminals of the host [connectionId].
  List<int>? themeOf(String? connectionId);

  /// The button bar the session [sessionId] shows, as a window draws it;
  /// null where none shows (it has none, or the bar is turned off).
  List<TermWindowButton>? barOf(String sessionId);

  /// The lines the main window would show above the terminal of the session
  /// [sessionId] (its logon actions as they run), as a window draws them.
  List<TermWindowStrip> stripsOf(String sessionId);

  /// A press on the button [id] of the strip [kind] of the session
  /// [sessionId]: done as the main window's strip does it, where that strip
  /// offers that button now; what the window says of it. [toMain] brings
  /// the session's tab back to the main window first, for what only the
  /// main window shows (tmux's workspace).
  Future<TermWindowDone> stripAction(String sessionId, String kind, String id, {Future<void> Function()? toMain});

  /// The pinned highlights of the session [sessionId], and the highlight
  /// rules its terminal draws (its host's highlight set, the alerts').
  List<TermWindowPin> pinsOf(String sessionId);
  List<TermWindowMark> marksOf(String sessionId);

  /// Pins [text] in the session [sessionId] as Find's "Pin as highlight"
  /// does; why not, for the window to say, where it is not pinned.
  TermWindowDone pin(String sessionId, String text, {required bool caseSensitive, required bool wholeWord});

  /// Unpins the pin [pinId] of the session [sessionId].
  void unpin(String sessionId, int pinId);

  /// Speech to text for the session [sessionId]: started, or stopped where
  /// it listens, as its key does in the main window; what the window says
  /// of it (why it cannot listen).
  Future<TermWindowDone> dictate(String sessionId);

  /// Sends files to the server of the session [sessionId] as the main
  /// window's terminal does: those at [paths] (dropped), the image on the
  /// clipboard ([image]), or files picked now (neither); what the window
  /// says of it.
  Future<TermWindowDone> sendFiles(String sessionId, {List<String>? paths, bool image = false});

  /// Sends [text] to the sessions [sessionIds] as the main window's command
  /// window does (each line with its Enter, its questions asked first);
  /// whether anything went, and what the window says of it.
  Future<({bool sent, String? say})> sendCommand(List<String> sessionIds, String text);

  /// [onChange] is called whenever what a window shows of a session beside
  /// its terminal may have changed (its button bar, its strips, its
  /// highlights); the returned function stops that.
  VoidCallback listenShown(VoidCallback onChange);

  /// Runs the button [buttonId] of the bar the session [sessionId] shows, as
  /// the main window runs it; what the window does or says of it.
  Future<TermWindowDone> pressButton(String sessionId, String buttonId);

  /// Runs what the key that sends [key] (a ShortcutKey as kept) holds, for
  /// the session [sessionId].
  Future<TermWindowDone> pressSendKey(String sessionId, Map<String, dynamic> key);

  /// [s]'s name as the main window shows it now (masked while recording).
  String labelOf(SessionState s);

  /// [text] (a tab's own name) as the main window shows it now.
  String nameOf(String text);

  /// The dangerous-command question is not asked any more.
  void dangerGuardOff();

  /// The terminals' font a step larger ([step] 1) or smaller (-1), or as it
  /// is by default (0), as the main window's zoom does it.
  void zoom(int step);

  /// Where each kind of window was last ([kTerminalWindowFrames]), as kept.
  String? readFrames();
  void writeFrames(String json);
}

/// Whether [tab] can go to a terminal window: it holds a session, every one
/// of them open and a terminal, none a host that gives files only
/// ([filesOnly]) or a remote screen ([screens], which has a window of its
/// own), none showing tmux's workspace in its terminal's place ([tmux]: the
/// workspace is drawn by the main window alone, and a window would show the
/// terminal as it stood when tmux took over), and no SFTP dock. A tab being
/// closed stays.
bool tabMovableToWindow(
  WorkTab tab,
  Map<String, SessionState> sessions, {
  Set<String> filesOnly = const {},
  Set<String> screens = const {},
  Set<String> tmux = const {},
}) {
  if (tab.pendingClose) return false;
  if (tab.paneTree.allLeaves.any((l) => l.type == 'sftp')) return false;
  final ids = tab.sessionIds.where((s) => s.isNotEmpty).toList();
  return ids.isNotEmpty &&
      ids.every((s) =>
          sessions.containsKey(s) && !filesOnly.contains(s) && !screens.contains(s) && !tmux.contains(s));
}

/// The preference that keeps where each kind of window was last, on this
/// device.
const kTerminalWindowFrames = 'terminal_window_frames';

class _Window {
  _Window(this.id, this.number, this.kind);

  final int id;
  final int number;
  final TermWindowKind kind;
  final List<WorkTab> tabs = [];

  /// Whether the window asked for what it shows: before that, nothing is
  /// sent to it.
  bool ready = false;

  /// The terminal whose screen the window has, by session.
  final Map<String, Terminal> attached = {};

  /// The state it was sent last.
  String? sent;

  /// How it looks ([TerminalWindows._lookOf]) as it was told last.
  String? sentLook;

  Set<String> get sessionIds => {for (final t in tabs) ...t.sessionIds};
}

/// A window a tab can be moved to.
typedef TermWindowTarget = ({int id, int number});

/// The terminal windows, as the main window keeps them.
class TerminalWindows {
  TerminalWindows({EditorWindowBackend? backend, this.watchEvery = const Duration(seconds: 1)})
      : backend = backend ?? const PluginEditorWindowBackend();

  /// The app's own, for its whole life. A change of profile closes every
  /// window ([closeAll]) before the sessions end.
  static final TerminalWindows instance = TerminalWindows();

  /// How windows are opened and reached: the plugin, the main engine's views
  /// (Windows), or a test's stand-in.
  EditorWindowBackend backend;

  /// The sessions and tabs of the main window (set by the app).
  TerminalWindowsHost? host;

  /// Where window [id] is on the screen, where the backend can say (the
  /// main engine's views can).
  Future<Rect?> Function(int id)? frameOf;

  /// How often it is checked that each window is still open (its person may
  /// close it with its own button).
  Duration watchEvery;

  /// The size a window opens at, where none of its kind was kept.
  static const openSize = Size(1000, 660);

  final Map<int, _Window> _windows = {};

  /// The window that shows each session.
  final Map<String, int> _windowOf = {};

  /// How many pieces of output each session shown in a window was given.
  final Map<String, int> _seq = {};

  VoidCallback? _stopListening;
  VoidCallback? _stopLook;
  VoidCallback? _stopShown;
  Timer? _lookTimer;
  Timer? _watch;

  /// The sessions shown in windows now.
  final ValueNotifier<Set<String>> shown = ValueNotifier(const {});

  /// The windows open now, oldest first, by number.
  final ValueNotifier<List<TermWindowTarget>> windows = ValueNotifier(const []);

  /// The window that shows the session [sessionId]; null where none does.
  int? windowOf(String sessionId) => _windowOf[sessionId];

  /// Every tab shown in a window of its own, with that window's number, the
  /// windows oldest first and each one's tabs in their order: what the app
  /// keeps of them as it closes, for the next start.
  List<({int number, WorkTab tab})> get tabsInWindows => [
        for (final w in _windows.values)
          for (final tab in w.tabs) (number: w.number, tab: tab),
      ];

  /// The title of window [id]: no host's name, and its number to tell
  /// windows apart.
  String titleOf(int id) => 'ZestSSH - ${gl10n.termWindowNumbered(_windows[id]?.number ?? id)}';

  // ── Opening and moving ───────────────────────────────────────────────

  /// Moves the main window's tab [tabId] to window [to], or to a new window
  /// where [to] is null. The window's id; null where the tab did not move
  /// (it stays where it was).
  Future<int?> moveTab(String tabId, {int? to}) async {
    lastFailure = null;
    final h = host;
    if (h == null) return _failed('TW-NO-HOST: the main window has no terminals up');
    if (!h.movable(tabId)) return _failed('TW-NOT-MOVABLE: the tab is not terminals only');
    final target = to == null ? null : _windows[to];
    if (to != null && target == null) return _failed('TW-NO-WINDOW: window $to is closed');
    final tab = h.takeTab(tabId);
    if (tab == null) return _failed('TW-NO-TAB: the tab is gone');
    h.setAway(tab.sessionIds, true);
    if (target != null) {
      _add(target, tab);
      await _focus(target.id);
      return target.id;
    }
    final id = await _open(TermWindowKind.moved, [tab]);
    if (id == null) {
      h.setAway(tab.sessionIds, false);
      h.returnTab(tab);
    }
    return id;
  }

  /// A new window with no tab, to open hosts in. Its id; null where it could
  /// not be opened.
  Future<int?> openWindow() {
    lastFailure = null;
    return _open(TermWindowKind.opened, const []);
  }

  /// Why the last [moveTab] or [openWindow] gave null, with a code (TW-...), for the error's Copy
  /// details; null after one that worked.
  String? lastFailure;

  int? _failed(String why) {
    lastFailure = why;
    return null;
  }

  Future<int?> _open(TermWindowKind kind, List<WorkTab> tabs) async {
    final h = host;
    if (h == null) return _failed('TW-NO-HOST: the main window has no terminals up');
    final number = _nextNumber();
    final int id;
    try {
      id = await backend.createWindow(jsonEncode(<String, Object?>{
        'type': kTerminalWindowType,
        'kind': kind.name,
        'number': number,
        // The new window has no settings of its own: it is handed them.
        ..._lookOf(h),
      }));
    } catch (e, stack) {
      AppLogger.error('A terminal window could not be opened', e, stack);
      return _failed('TW-CREATE: the system did not open the window (${errorKind(e)})');
    }
    final w = _Window(id, number, kind);
    _windows[id] = w;
    for (final tab in tabs) {
      _add(w, tab, push: false);
    }
    _changed();
    try {
      await backend.place(id, _frameFor(kind), titleOf(id));
    } catch (e) {
      AppLogger.warning('A terminal window could not be placed (${errorKind(e)})');
    }
    AppLogger.info('Opened terminal window $id');
    return id;
  }

  void _add(_Window w, WorkTab tab, {bool push = true}) {
    w.tabs.add(tab);
    for (final sid in tab.sessionIds) {
      _windowOf[sid] = w.id;
    }
    if (push) {
      _attachAll(w);
      _push(w);
    }
    _changed();
  }

  /// The tab [tabId] of window [from] back in the main window. A window with
  /// no tab left closes, but a window opened empty, which shows its hosts.
  Future<void> moveBack(int from, String tabId) async {
    final w = _windows[from];
    final h = host;
    if (w == null || h == null) return;
    final tab = _remove(w, tabId);
    if (tab == null) return;
    h.returnTab(tab);
    await _afterLeaving(w);
  }

  /// The tab [tabId] of window [from] to window [to], or a new one.
  Future<void> moveBetween(int from, String tabId, {int? to}) async {
    final w = _windows[from];
    final h = host;
    if (w == null || h == null || to == from) return;
    if (to == kMainWindowId) return moveBack(from, tabId);
    final target = to == null ? null : _windows[to];
    if (to != null && target == null) return;
    final tab = _remove(w, tabId, away: true);
    if (tab == null) return;
    if (target != null) {
      _add(target, tab);
      await _focus(target.id);
    } else {
      final id = await _open(TermWindowKind.moved, [tab]);
      if (id == null) _add(w, tab);
    }
    await _afterLeaving(w);
  }

  /// Takes [tabId] out of [w]; its sessions stay away from the main window
  /// where [away] (they go to another window).
  WorkTab? _remove(_Window w, String tabId, {bool away = false}) {
    final i = w.tabs.indexWhere((t) => t.id == tabId);
    if (i < 0) return null;
    final tab = w.tabs.removeAt(i);
    for (final sid in tab.sessionIds) {
      _windowOf.remove(sid);
      w.attached.remove(sid);
    }
    if (!away) host?.setAway(tab.sessionIds, false);
    _changed();
    return tab;
  }

  Future<void> _afterLeaving(_Window w) async {
    if (w.tabs.isEmpty && w.kind == TermWindowKind.moved) {
      _windows.remove(w.id);
      _changed();
      await _close(w.id);
    } else {
      _push(w);
    }
  }

  /// The windows a tab of window [from] can go to.
  List<TermWindowTarget> targetsFrom(int from) => [
        for (final w in _windows.values)
          if (w.id != from) (id: w.id, number: w.number),
      ];

  /// Brings the window that shows [sessionId] to the front; false where none
  /// does.
  Future<bool> focusSession(String sessionId) async {
    final id = _windowOf[sessionId];
    if (id == null) return false;
    await _focus(id);
    return true;
  }

  Future<void> _focus(int id) async {
    try {
      await backend.focus(id);
    } catch (_) {
      // Closed a moment ago: the watch brings its tabs back.
    }
  }

  Future<void> _close(int id) async {
    try {
      await backend.close(id);
    } catch (_) {
      // Closed already.
    }
  }

  int _nextNumber() {
    var n = 2;
    while (_windows.values.any((w) => w.number == n)) {
      n++;
    }
    return n;
  }

  // ── What the windows are told ────────────────────────────────────────

  /// The terminal of [sessionId] was just given [text] and shows it (called
  /// for every session; a cheap nothing for one in no window).
  static void output(String sessionId, String text) => instance.received(sessionId, text);

  /// What [output] does for these windows.
  void received(String sessionId, String text) {
    final id = _windowOf[sessionId];
    if (id == null) return;
    final n = _seq[sessionId] = (_seq[sessionId] ?? 0) + 1;
    final w = _windows[id];
    if (w == null || !w.ready) return;
    final terminal = host?.sessions[sessionId]?.session?.terminal;
    if (terminal == null) return;
    if (!identical(w.attached[sessionId], terminal)) {
      // A terminal the window has not seen yet (it connected again): its
      // screen, which holds this.
      _attach(w, sessionId, terminal);
      return;
    }
    _send(w.id, kTermWindowOutput, TermWindowOutput(sessionId, text, n).toJson());
  }

  void _send(int id, String method, Object? json) {
    unawaited(backend.invoke(id, method, jsonEncode(json)).then<void>((_) {}, onError: (Object _) {
      // A window closing as this goes: the watch brings its tabs back.
    }));
  }

  TermWindowAttach _attachOf(_Window w, String sessionId, Terminal terminal) {
    w.attached[sessionId] = terminal;
    return TermWindowAttach(
      sessionId: sessionId,
      screen: terminalWindowSnapshot(terminal),
      columns: terminal.viewWidth,
      rows: terminal.viewHeight,
      seq: _seq[sessionId] ??= 0,
    );
  }

  void _attach(_Window w, String sessionId, Terminal terminal) {
    _send(w.id, kTermWindowAttach, _attachOf(w, sessionId, terminal).toJson());
  }

  /// Every session of [w] with a terminal the window has not seen: its screen.
  void _attachAll(_Window w) {
    if (!w.ready) return;
    final sessions = host?.sessions ?? const {};
    for (final sid in w.sessionIds) {
      final terminal = sessions[sid]?.session?.terminal;
      if (terminal != null && !identical(w.attached[sid], terminal)) _attach(w, sid, terminal);
    }
  }

  TermWindowState _stateOf(_Window w) {
    final h = host!;
    final sessions = h.sessions;
    final shown = <String, TermWindowSession>{};
    for (final sid in w.sessionIds) {
      final s = sessions[sid];
      if (s == null) continue;
      shown[sid] = TermWindowSession(
        id: sid,
        label: h.labelOf(s),
        status: switch (s.status) {
          SessionStatus.connecting => TermWindowStatus.connecting,
          SessionStatus.connected => s.session == null ? TermWindowStatus.connecting : TermWindowStatus.connected,
          SessionStatus.disconnected || SessionStatus.error => TermWindowStatus.disconnected,
        },
        theme: h.themeOf(s.connectionId),
        bar: h.barOf(sid),
        strips: h.stripsOf(sid),
        pins: h.pinsOf(sid),
        marks: h.marksOf(sid),
      );
    }
    return TermWindowState(
      tabs: [
        for (final t in w.tabs) TermWindowTab(id: t.id, label: _tabLabel(t, shown), tree: t.paneTree.toJson()),
      ],
      sessions: shown,
      locked: h.locked,
    );
  }

  String _tabLabel(WorkTab tab, Map<String, TermWindowSession> shown) {
    final custom = tab.customName;
    if (custom != null) return host!.nameOf(custom);
    final members = [for (final sid in tab.sessionIds) ?shown[sid]];
    if (members.isEmpty) return '';
    if (members.length == 1) return members.first.label;
    if (members.length == 2) return '${members[0].label}, ${members[1].label}';
    return '${members.first.label} +${members.length - 1}';
  }

  void _push(_Window w, {bool force = false}) {
    if (!w.ready || host == null) return;
    final state = jsonEncode(_stateOf(w).toJson());
    if (!force && state == w.sent) return;
    w.sent = state;
    unawaited(backend.invoke(w.id, kTermWindowState, state).then<void>((_) {}, onError: (Object _) {}));
  }

  /// How a window looks: the terminal settings, the app's theme and its
  /// language. In a new window's payload, and sent to an open one when it
  /// changes ([kTermWindowLook]).
  Map<String, Object?> _lookOf(TerminalWindowsHost h) => {...h.appLook(), 'look': h.look().toJson()};

  /// Something of Settings that the windows show changed in the main
  /// window: every open window is told how it looks now, once for the
  /// changes of a moment and only where that differs from what it has. (A
  /// window was told how it looks as it opened and never again: a change of
  /// font, theme, key or language showed in the next window opened.)
  void lookChanged() {
    _lookTimer ??= Timer(Duration.zero, () {
      _lookTimer = null;
      final h = host;
      if (h == null) return;
      final look = jsonEncode(_lookOf(h));
      for (final w in _windows.values) {
        if (!w.ready || w.sentLook == look) continue;
        w.sentLook = look;
        unawaited(backend.invoke(w.id, kTermWindowLook, look).then<void>((_) {}, onError: (Object _) {}));
      }
      // Each host's terminal colours are in the state.
      refresh();
    });
  }

  /// Everything a window shows sent again where it changed: recording mode
  /// or the lock changed in the main window.
  void refresh() {
    for (final w in _windows.values) {
      _push(w);
    }
  }

  void _sessionsChanged() {
    final h = host;
    if (h == null) return;
    final sessions = h.sessions;
    for (final w in _windows.values.toList()) {
      // A session that ended and was taken away: out of its tab, and a tab
      // with nothing left goes.
      var changed = false;
      for (var i = w.tabs.length - 1; i >= 0; i--) {
        final tab = w.tabs[i];
        PaneNode? tree = tab.paneTree;
        var gone = false;
        for (final sid in tab.sessionIds) {
          if (sessions.containsKey(sid)) continue;
          _windowOf.remove(sid);
          w.attached.remove(sid);
          _seq.remove(sid);
          h.setAway([sid], false);
          tree = tree == null ? null : removeSessionFromPanes(tree, sid);
          gone = true;
        }
        if (!gone) continue;
        changed = true;
        if (tree == null) {
          w.tabs.removeAt(i);
        } else {
          w.tabs[i] = tab.copyWith(paneTree: settledAfterRemoval(tab.paneTree, tree));
        }
      }
      if (changed) _changed();
      if (w.tabs.isEmpty && w.kind == TermWindowKind.moved && changed) {
        _windows.remove(w.id);
        _changed();
        unawaited(_close(w.id));
        continue;
      }
      _attachAll(w);
      _push(w);
    }
  }

  // ── What the windows ask ─────────────────────────────────────────────

  /// A call from window [from] whose name starts with "termWindow".
  Future<Object?> handle(String method, Object? arguments, int from) async {
    final w = _windows[from];
    final h = host;
    // Only a window of these speaks here, whatever it says.
    if (w == null || h == null) return '';
    final data = _decode(arguments);
    String? sid() {
      final s = data?['s'];
      // Only for a session that window shows.
      return s is String && _windowOf[s] == from ? s : null;
    }

    switch (method) {
      case kTermWindowInit:
        w.ready = true;
        w.attached.clear();
        final state = _stateOf(w);
        w.sent = jsonEncode(state.toJson());
        final sessions = h.sessions;
        // How it looks now: what its payload held is from before it opened.
        final look = _lookOf(h);
        w.sentLook = jsonEncode(look);
        return jsonEncode({
          'state': state.toJson(),
          'look': look,
          'attach': [
            for (final s in w.sessionIds)
              if (sessions[s]?.session?.terminal case final Terminal t) _attachOf(w, s, t).toJson(),
          ],
        });

      case kTermWindowTyped:
        final s = sid();
        final typed = decodeTyped(data?['t']);
        // Nothing is typed into a session while the app is locked.
        if (s == null || typed == null || h.locked) return '';
        h.type(s, typed);

      case kTermWindowMouse:
        final s = sid();
        final d = data?['d'];
        if (s == null || d is! String || h.locked) return '';
        h.send(s, Uint8List.fromList(utf8.encode(d)));

      case kTermWindowResize:
        // Also while the app is locked: the window's own frame can still be
        // resized under its cover, and the session's size follows it (nothing
        // is shown or typed).
        final s = sid();
        final c = data?['c'], r = data?['r'];
        if (s == null || c is! int || r is! int || c < 1 || r < 1 || c > 2000 || r > 1000) return '';
        h.resize(s, c, r);

      case kTermWindowBack:
        // (Tabs are not moved about from under the lock's cover.)
        final tab = data?['tab'];
        if (tab is String && !h.locked) await moveBack(from, tab);

      case kTermWindowMove:
        final tab = data?['tab'];
        final to = data?['to'];
        if (tab is String && !h.locked) await moveBetween(from, tab, to: to is int && to >= 0 ? to : null);

      case kTermWindowTargets:
        if (h.locked) return '[]';
        return jsonEncode([
          for (final t in targetsFrom(from)) [t.id, t.number],
        ]);

      case kTermWindowCloseTab:
        // Also while the app is locked: closing a tab only ends its sessions,
        // which reveals nothing and sends nothing to them.
        final tabId = data?['tab'];
        if (tabId is! String) return '';
        final tab = _remove(w, tabId);
        if (tab == null) return '';
        await h.endSessions(tab.sessionIds);
        await _afterLeaving(w);

      case kTermWindowReconnect:
        final s = sid();
        if (s != null && !h.locked) h.reconnect(s);

      case kTermWindowHosts:
        if (h.locked) return '[]';
        return jsonEncode([for (final host in h.hosts()) host.toJson()]);

      case kTermWindowConnect:
        final id = data?['id'];
        if (id is! String || h.locked) return '';
        // As the main window opens a host: only one the window is offered (a
        // terminal's protocol), and a Telnet host only once its person agreed
        // to what crosses the network as it is (the window asks first).
        final offered = h.hosts().where((x) => x.id == id).firstOrNull;
        if (offered == null || (offered.unencrypted && data?['unencryptedConfirmed'] != true)) {
          return jsonEncode({'refusal': ''});
        }
        final (:sessionId, :refusal) = await h.openHost(id);
        // The window may have closed meanwhile: the session is then the
        // main window's, in a tab of its own.
        final still = _windows[from];
        if (sessionId == null) return jsonEncode({'refusal': refusal ?? ''});
        if (still == null) {
          h.returnTab(WorkTab(paneTree: PaneLeaf.single(sessionId: sessionId)));
          return '';
        }
        final tab = WorkTab(paneTree: PaneLeaf.single(sessionId: sessionId));
        h.setAway([sessionId], true);
        _add(still, tab);
        return jsonEncode({'tab': tab.id});

      case kTermWindowNew:
        if (!h.locked) await openWindow();

      case kTermWindowSize:
        final width = data?['w'], height = data?['h'];
        if (width is num && height is num) _keepSize(w.kind, Size(width.toDouble(), height.toDouble()));

      case kTermWindowDangerOff:
        if (!h.locked) h.dangerGuardOff();

      case kTermWindowButton:
        final s = sid();
        final id = data?['id'];
        // Nothing runs while the app is locked, and only a button of a
        // session that window shows.
        if (s == null || id is! String || h.locked) return '';
        return jsonEncode((await h.pressButton(s, id)).toJson());

      case kTermWindowSendKey:
        final s = sid();
        final key = data?['key'];
        if (s == null || key is! Map<String, dynamic> || h.locked) return '';
        return jsonEncode((await h.pressSendKey(s, key)).toJson());

      case kTermWindowStrip:
        final s = sid();
        final kind = data?['kind'], id = data?['id'];
        if (s == null || kind is! String || id is! String || h.locked) return '';
        return jsonEncode((await h.stripAction(s, kind, id, toMain: () async {
          // The tab that shows the session, as that window has it now.
          final tab = _windows[from]?.tabs.where((t) => t.sessionIds.contains(s)).firstOrNull;
          if (tab != null) await moveBack(from, tab.id);
        }))
            .toJson());

      case kTermWindowDictate:
        final s = sid();
        if (s == null || h.locked) return '';
        return jsonEncode((await h.dictate(s)).toJson());

      case kTermWindowSendFiles:
        final s = sid();
        if (s == null || h.locked) return '';
        final raw = data?['paths'];
        List<String>? paths;
        if (raw != null) {
          // Paths as a drop gives them: some, not too many, each a path.
          if (raw is! List || raw.isEmpty || raw.length > kTermWindowSendFilesMax) return '';
          if (raw.any((p) => p is! String || p.isEmpty || p.length > 4096 || p.contains('\x00'))) return '';
          paths = raw.cast<String>();
        }
        return jsonEncode((await h.sendFiles(s, paths: paths, image: paths == null && data?['image'] == true)).toJson());

      case kTermWindowCommand:
        final s = sid();
        final text = data?['text'];
        final tabId = data?['tab'];
        // Only into sessions of a tab that window shows, the one its person
        // is in among them; nothing while the app is locked.
        final tab = w.tabs.where((t) => t.id == tabId).firstOrNull;
        if (s == null || tab == null || !tab.sessionIds.contains(s) || h.locked) return '';
        if (text is! String || text.trim().isEmpty || text.length > kTermWindowCommandMax) return '';
        final targets = data?['to'] == 'tab' ? terminalsOf(tab) : [s];
        final (:sent, :say) = await h.sendCommand(targets, text);
        return jsonEncode({'sent': sent, 'say': ?say});

      case kTermWindowPin:
        final s = sid();
        final text = data?['text'];
        if (s == null || text is! String || h.locked) return '';
        return jsonEncode(
            h.pin(s, text, caseSensitive: data?['cs'] == true, wholeWord: data?['ww'] == true).toJson());

      case kTermWindowUnpin:
        final s = sid();
        final id = data?['id'];
        if (s != null && id is int && !h.locked) h.unpin(s, id);

      case kTermWindowZoom:
        final step = data?['d'];
        // (A setting is not changed from under the lock's cover.)
        if (step is int && step >= -1 && step <= 1 && !h.locked) h.zoom(step);
    }
    return '';
  }

  static Map<String, dynamic>? _decode(Object? arguments) {
    if (arguments is! String || arguments.isEmpty) return null;
    try {
      final decoded = jsonDecode(arguments);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  // ── Where windows go ─────────────────────────────────────────────────

  Map<String, List<double>> _frames() {
    final raw = host?.readFrames();
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return {
        for (final e in decoded.entries)
          if (e.key is String && e.value is List && (e.value as List).length == 4 && (e.value as List).every((v) => v is num))
            e.key as String: [for (final v in e.value as List) (v as num).toDouble()],
      };
    } on FormatException {
      return {};
    }
  }

  /// Where a new window of [kind] opens: where the last one was, each of the
  /// others a step aside; else a place of its own.
  Rect _frameFor(TermWindowKind kind) {
    final kept = _frames()[kind.name];
    final open = _windows.values.where((w) => w.kind == kind).length - 1;
    final step = 28.0 * (open < 0 ? 0 : open);
    if (kept == null) return Rect.fromLTWH(140 + step, 110 + step, openSize.width, openSize.height);
    final size = Size(kept[2].clamp(360, 6000), kept[3].clamp(240, 4000));
    return Rect.fromLTWH(kept[0] + step, kept[1] + step, size.width, size.height);
  }

  void _keep(TermWindowKind kind, Rect frame) {
    final h = host;
    if (h == null) return;
    final all = _frames()..[kind.name] = [frame.left, frame.top, frame.width, frame.height];
    h.writeFrames(jsonEncode(all));
  }

  void _keepSize(TermWindowKind kind, Size size) {
    if (size.width < 200 || size.height < 150) return;
    final kept = _frames()[kind.name];
    final at = kept == null ? const Offset(140, 110) : Offset(kept[0], kept[1]);
    _keep(kind, at & size);
  }

  // ── Keeping watch ────────────────────────────────────────────────────

  void _changed() {
    final ids = <String>{};
    for (final w in _windows.values) {
      ids.addAll(w.sessionIds);
    }
    shown.value = Set.unmodifiable(ids);
    windows.value = List.unmodifiable([
      for (final w in _windows.values) (id: w.id, number: w.number),
    ]);
    if (_windows.isEmpty) {
      _watch?.cancel();
      _watch = null;
      _stopListening?.call();
      _stopListening = null;
      _stopLook?.call();
      _stopLook = null;
      _stopShown?.call();
      _stopShown = null;
      _lookTimer?.cancel();
      _lookTimer = null;
    } else {
      _watch ??= Timer.periodic(watchEvery, (_) => unawaited(_look()));
      _stopListening ??= host?.listenSessions(_sessionsChanged);
      _stopLook ??= host?.listenLook(lookChanged);
      _stopShown ??= host?.listenShown(refresh);
    }
  }

  /// A window its person closed with its own button: its tabs are back in
  /// the main window. Where the backend says where windows are, each one's
  /// place is kept for the next of its kind.
  Future<void> _look() async {
    // The windows known as the system is asked: one opened while it answers
    // is not in its answer, and is not taken for closed.
    final known = {..._windows.values};
    final List<int> open;
    try {
      open = await backend.windowIds();
    } catch (_) {
      return;
    }
    for (final w in _windows.values.toList()) {
      if (!known.contains(w)) continue;
      if (open.contains(w.id)) {
        final frame = await frameOf?.call(w.id).catchError((Object _) => null);
        if (frame != null && frame.width >= 200 && frame.height >= 150) _keep(w.kind, frame);
        continue;
      }
      // Forgotten meanwhile (every window closed at a change of profile):
      // its tabs are not brought back.
      if (!identical(_windows[w.id], w)) continue;
      _windows.remove(w.id);
      final h = host;
      for (final tab in w.tabs) {
        for (final sid in tab.sessionIds) {
          _windowOf.remove(sid);
        }
        h?.setAway(tab.sessionIds, false);
        h?.returnTab(tab);
      }
      AppLogger.info('Terminal window ${w.id} closed: its tabs are back in the main window');
    }
    _changed();
  }

  /// Every window closed and forgotten (the profile changing, the app
  /// closing): their sessions end just after with every other, so their
  /// tabs are not brought back. Never throws.
  Future<void> closeAll() async {
    final ids = _windows.keys.toList();
    final away = _windowOf.keys.toList();
    _windows.clear();
    _windowOf.clear();
    _seq.clear();
    if (away.isNotEmpty) host?.setAway(away, false);
    _changed();
    for (final id in ids) {
      try {
        await backend.close(id).timeout(const Duration(seconds: 2));
      } catch (e) {
        AppLogger.warning('A terminal window was not closed (${errorKind(e)})');
      }
    }
  }
}
