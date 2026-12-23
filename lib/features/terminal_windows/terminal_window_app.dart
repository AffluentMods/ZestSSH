// Terminals in windows of their own, the window's side. It may be another
// engine of the process with its own memory: every session it shows is the
// main window's, and it draws each from what the main window hands it (the
// terminal's screen, then what the terminal is given), in a terminal of its
// own that sends what its person types back as what they did. It ends no
// session by closing: the main window takes its tabs back.
//
// What a tab in the main window has and a tab here does too: the keys of a
// terminal (copy, paste, select all, as Settings binds them), Find, copy on
// select, a right or middle click's paste where Settings has them, the
// questions a paste asks (lines that would run, a command that looks
// dangerous), links, the app lock's cover, the main window's theme and its
// terminal's look, as they are now (a change in Settings reaches an open
// window), font zoom by its keys, the button bar of the session its person
// is in and the keys that send (what a button or a key does is the main
// window's to run: its questions are asked there, and what it types is
// never handed here), the logon actions' line of each session of the tab
// in front, and the highlights: the rules of a host's highlight set and the
// alerts', and what Find pinned (Pin as highlight, the chips above the
// terminal), drawn by the terminal here from the rules the main window
// names, and the command window (its key, the tab's menu): what it sends
// goes to the session its person is in or to every terminal of the tab,
// sent by the main window, which asks its questions; files for a session's
// server (dropped on its terminal, picked from the tab's menu, an image
// pasted), sent by the main window, and ZMODEM's line (the question, the
// file under way, how it ended); and speech to text (its key, the tab's
// menu): the main window listens and types, a line here says what it hears,
// with Stop listening. What stays with the main window's tabs: tmux's
// workspace (the question whether to start tmux mode is asked here, and a
// yes takes the tab back to the main window, which draws the workspace).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/screens/window/view_windows.dart' show ProvidersOfItsOwn;
import 'package:zestssh/features/shortcuts/shortcut_action.dart';
import 'package:zestssh/features/highlights/highlight_style.dart' show HighlightLook;
import 'package:zestssh/features/highlights/pinned_highlight_binder.dart';
import 'package:zestssh/features/highlights/pinned_highlights.dart'
    show PinnedHighlight, kPinnedHighlightPalette, pinnedHighlightFill;
import 'package:zestssh/features/hosts/data/folder_icon_catalog.dart' show folderIconFor;
import 'package:zestssh/features/shortcuts/shortcut_key.dart' show ShortcutKey, numberPadTwin;
import 'package:zestssh/features/terminal_windows/terminal_window_protocol.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart' show CompiledTrigger, triggerPatternRefused;
import 'package:zestssh/features/triggers/trigger_highlight_binder.dart';
import 'package:zestssh/features/triggers/trigger_pattern_check.dart' show kTriggerMaxLineChars;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/pane_tree.dart';
import 'package:zestssh/providers/shortcut_overrides_provider.dart' show ShortcutBindings;
import 'package:zestssh/services/dangerous_command_service.dart';
import 'package:zestssh/services/settings_service.dart' show terminalScrollbackLines;
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/screens/desktop/widgets/shell_questions.dart' show confirmUnencryptedConnection;
import 'package:zestssh/ui/screens/editor/editor_windows.dart' show EditorWindowBackend, kMainWindowId;
import 'package:zestssh/ui/screens/sharing/share_widgets.dart'
    show ShareButtonKind, ShareStateStrip, ShareStripTone, shareButton;
import 'package:zestssh/ui/screens/terminal/widgets/terminal_search_bar.dart';
import 'package:zestssh/ui/widgets/dangerous_command_dialog.dart';
import 'package:zestssh/ui/widgets/desktop_drop_target.dart';
import 'package:zestssh/ui/widgets/words_row.dart';
import 'package:zestssh/utils/command_text.dart' show CommandText;
import 'package:zestssh/ui/widgets/pane_tree_view.dart';
import 'package:zestssh/ui/widgets/paste_question.dart';
import 'package:zestssh/ui/widgets/pop_out_window_guard.dart';
import 'package:zestssh/ui/widgets/terminal_link_open.dart';
import 'package:zestssh/ui/widgets/terminal_paste.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_modal.dart' show ZestModalSize;
import 'package:zestssh/ui/windows/secondary_window_app.dart';
import 'package:zestssh/theme/ui_density.dart';

/// The icons a strip names ([TermWindowStrip.icon]).
const Map<String, IconData> termWindowStripIcons = {
  'hourglass': LucideIcons.hourglass,
  'keyboard': LucideIcons.keyboard,
  'check': LucideIcons.check,
  'stop': LucideIcons.stopCircle,
  'warning': LucideIcons.alertTriangle,
  'download': LucideIcons.download,
  'upload': LucideIcons.upload,
  'mic': LucideIcons.mic,
  'grid': LucideIcons.layoutGrid,
};

/// What answers the main window's calls in a terminal window
/// ([TerminalWindowHome] registers itself here), by window id.
final Map<int, Future<Object?> Function(String method, Object? arguments)> terminalWindowHandlers = {};

/// A call from the main window to terminal window [windowId]; null where it
/// shows nothing (yet). Only the main window speaks for its sessions.
Future<Object?> answerTerminalWindowCall(int windowId, String method, Object? arguments, {int from = kMainWindowId}) async =>
    from == kMainWindowId ? terminalWindowHandlers[windowId]?.call(method, arguments) : null;

/// The app of a terminal window, from what the main window handed it
/// ([payload]), reaching the main window through [backend].
Widget terminalWindowApp({
  required int windowId,
  required Map<String, dynamic> payload,
  required EditorWindowBackend backend,
  required ValueListenable<bool> locked,
  required VoidCallback onActivity,
}) =>
    // Providers of its own (the panes' focus): nothing of the main window's.
    ProvidersOfItsOwn(
      child: _TerminalWindowApp(
        windowId: windowId,
        payload: payload,
        backend: backend,
        locked: locked,
        onActivity: onActivity,
      ),
    );

/// The window's app: in the main window's theme and language, as its
/// payload named them and as the main window says they are since
/// ([kTermWindowLook]).
class _TerminalWindowApp extends StatefulWidget {
  const _TerminalWindowApp({
    required this.windowId,
    required this.payload,
    required this.backend,
    required this.locked,
    required this.onActivity,
  });

  final int windowId;
  final Map<String, dynamic> payload;
  final EditorWindowBackend backend;
  final ValueListenable<bool> locked;
  final VoidCallback onActivity;

  @override
  State<_TerminalWindowApp> createState() => _TerminalWindowAppState();
}

class _TerminalWindowAppState extends State<_TerminalWindowApp> {
  late String? _locale = widget.payload['locale'] is String ? widget.payload['locale'] as String : null;
  late Object? _theme = widget.payload['theme'];
  late int? _accent = widget.payload['accent'] is int ? widget.payload['accent'] as int : null;

  /// The app's theme and language changed in the main window.
  void _appLook(Map<dynamic, dynamic> look) {
    if (!mounted) return;
    setState(() {
      _locale = look['locale'] is String ? look['locale'] as String : null;
      _theme = look['theme'];
      _accent = look['accent'] is int ? look['accent'] as int : null;
    });
  }

  @override
  Widget build(BuildContext context) => secondaryWindowApp(
        title: 'ZestSSH',
        localeName: _locale,
        theme: _theme,
        accent: _accent,
        // The app lock covers all of the window, a question open over it too.
        over: (context, child) => PopOutWindowGuard(locked: widget.locked, onActivity: widget.onActivity, child: child),
        home: TerminalWindowHome(
          windowId: widget.windowId,
          backend: widget.backend,
          look: TermWindowLook.fromJson(widget.payload['look']),
          number: widget.payload['number'] is int ? widget.payload['number'] as int : widget.windowId,
          onAppLook: _appLook,
        ),
      );
}

/// One session's terminal here.
class _Mirror {
  _Mirror(int scrollback) : terminal = Terminal(maxLines: terminalScrollbackLines(scrollback));

  final Terminal terminal;
  final TerminalController controller = TerminalController();
  final FocusNode focus = FocusNode(debugLabel: 'TerminalWindowPane');
  final GlobalKey<TerminalViewState> view = GlobalKey<TerminalViewState>();
  final CopyOnRelease copyOnRelease = CopyOnRelease();

  /// What the terminal had been given when its screen came.
  int base = 0;

  void dispose() {
    controller.dispose();
    focus.dispose();
  }
}

class TerminalWindowHome extends StatefulWidget {
  const TerminalWindowHome({
    super.key,
    required this.windowId,
    required this.backend,
    required this.look,
    required this.number,
    this.onAppLook,
  });

  final int windowId;
  final EditorWindowBackend backend;
  final TermWindowLook look;
  final int number;

  /// The app's theme and language as the main window says they are now
  /// (`theme`, `accent`, `locale`): the window's app shows them.
  final void Function(Map<dynamic, dynamic> look)? onAppLook;

  @override
  State<TerminalWindowHome> createState() => TerminalWindowHomeState();
}

class TerminalWindowHomeState extends State<TerminalWindowHome> {
  TermWindowState _state = const TermWindowState();
  final Map<String, _Mirror> _mirrors = {};

  /// The terminal shown here for [sessionId]; null where none is (yet).
  @visibleForTesting
  Terminal? terminalOf(String sessionId) => _mirrors[sessionId]?.terminal;

  /// The pins and the highlight rules of each session, compiled from what
  /// the main window said of them: anew only when that changed, so that a
  /// terminal's marks are matched again only then.
  final Map<String, ({String told, List<PinnedHighlight> pins, List<CompiledTrigger> rules})> _highlights = {};

  /// What came for a session before its screen did.
  final Map<String, List<TermWindowOutput>> _early = {};
  String? _activeTab;

  /// The session last typed into or clicked: Find and the menu act on it.
  String? _current;

  /// Whether the command window is open under the terminals, where its
  /// text goes ("session" or "tab"), and whether a send is under way.
  bool _commandOpen = false;
  String _commandTo = 'session';
  bool _commandSending = false;
  final TextEditingController _commandText = TextEditingController();
  late final FocusNode _commandFocus = FocusNode(debugLabel: 'TerminalWindowCommand', onKeyEvent: _commandKey);

  /// The session Find is open for.
  String? _findFor;
  final FocusNode _findFocus = FocusNode(debugLabel: 'TerminalWindowFind');
  late TermWindowLook _look = widget.look;
  late ShortcutBindings _bindings = ShortcutBindings.fromRaw(widget.look.shortcuts);
  bool _started = false;
  Timer? _sizeTimer;
  Size? _sizeSent;

  /// The hosts this window can open, once asked for.
  List<TermWindowHost>? _hosts;

  /// Tabs closed a moment ago, hidden while their Undo is offered: their
  /// sessions end only when it is gone (as in the main window).
  final Set<String> _closing = {};

  /// The tabs shown: every one but those being closed.
  List<TermWindowTab> get _tabs => [for (final t in _state.tabs) if (!_closing.contains(t.id)) t];

  @override
  void initState() {
    super.initState();
    terminalWindowHandlers[widget.windowId] = _answer;
    unawaited(_start());
  }

  @override
  void dispose() {
    if (terminalWindowHandlers[widget.windowId] == _answer) terminalWindowHandlers.remove(widget.windowId);
    _sizeTimer?.cancel();
    _noticeTimer?.cancel();
    _findFocus.dispose();
    _commandText.dispose();
    _commandFocus.dispose();
    for (final m in _mirrors.values) {
      m.dispose();
    }
    super.dispose();
  }

  Future<Object?> _ask(String method, [Map<String, Object?>? args]) async {
    try {
      return await widget.backend.invoke(kMainWindowId, method, args == null ? null : jsonEncode(args));
    } catch (_) {
      return null; // The main window is going (the app closing).
    }
  }

  void _tell(String method, Map<String, Object?> args) => unawaited(_ask(method, args));

  Future<void> _start() async {
    final answer = await _ask(kTermWindowInit);
    if (!mounted) return;
    Object? decoded;
    try {
      decoded = answer is String && answer.isNotEmpty ? jsonDecode(answer) : null;
    } on FormatException {
      decoded = null;
    }
    if (decoded is Map) {
      _applyLook(decoded['look']);
      _apply(TermWindowState.fromJson(decoded['state']));
      final attach = decoded['attach'];
      if (attach is List) {
        for (final a in attach.map(TermWindowAttach.fromJson).nonNulls) {
          _attach(a);
        }
      }
    }
    setState(() => _started = true);
    if (_state.tabs.isEmpty) unawaited(_loadHosts());
  }

  Future<Object?> _answer(String method, Object? arguments) async {
    Object? json;
    try {
      json = arguments is String && arguments.isNotEmpty ? jsonDecode(arguments) : null;
    } on FormatException {
      return '';
    }
    switch (method) {
      case kTermWindowOutput:
        final o = TermWindowOutput.fromJson(json);
        if (o != null) _output(o);
      case kTermWindowAttach:
        final a = TermWindowAttach.fromJson(json);
        if (a != null) setState(() => _attach(a));
      case kTermWindowState:
        setState(() => _apply(TermWindowState.fromJson(json)));
        if (_state.tabs.isEmpty && _hosts == null) unawaited(_loadHosts());
      case kTermWindowLook:
        setState(() => _applyLook(json));
    }
    return '';
  }

  /// How the window looks now ([kTermWindowLook]): its terminals' settings
  /// and keys here, the app's theme and language in the window's app.
  /// Nothing where [json] is not that (an older main window's answer).
  void _applyLook(Object? json) {
    if (json is! Map || json['look'] is! Map) return;
    _look = TermWindowLook.fromJson(json['look']);
    _bindings = ShortcutBindings.fromRaw(_look.shortcuts);
    widget.onAppLook?.call(json);
  }

  void _apply(TermWindowState state) {
    _state = state;
    _closing.retainAll({for (final t in state.tabs) t.id});
    final ids = {for (final t in _tabs) t.id};
    if (_activeTab == null || !ids.contains(_activeTab)) _activeTab = _tabs.firstOrNull?.id;
    _stopDictationOutOfSight();
    _highlights.removeWhere((sid, _) => !state.sessions.containsKey(sid));
    for (final s in state.sessions.values) {
      final told = jsonEncode([
        [for (final p in s.pins) p.toJson()],
        [for (final m in s.marks) m.toJson()],
      ]);
      if (_highlights[s.id]?.told == told) continue;
      _highlights[s.id] = (
        told: told,
        pins: List.unmodifiable([
          for (final p in s.pins)
            ?PinnedHighlight.told(
              id: p.id,
              text: p.text,
              regex: p.regex,
              caseSensitive: p.caseSensitive,
              wholeWord: p.wholeWord,
              colorIndex: p.color,
            ),
        ]),
        rules: List.unmodifiable([for (final (i, m) in s.marks.indexed) ?termWindowRuleOf(m, i)]),
      );
    }
    // A session no longer here: its terminal goes.
    for (final sid in _mirrors.keys.where((s) => !state.sessions.containsKey(s)).toList()) {
      _mirrors.remove(sid)?.dispose();
      _early.remove(sid);
      if (_findFor == sid) _findFor = null;
    }
  }

  /// A session's screen: a terminal of its own size with it written in, and
  /// what came after it.
  void _attach(TermWindowAttach a) {
    final old = _mirrors[a.sessionId];
    final m = _Mirror(_look.scrollback)..base = a.seq;
    m.terminal.resize(a.columns, a.rows);
    m.terminal.write(a.screen);
    for (final o in _early.remove(a.sessionId) ?? const <TermWindowOutput>[]) {
      if (o.seq > m.base) m.terminal.write(o.text);
    }
    m.base = a.seq;
    final sid = a.sessionId;
    m.terminal.onOutput = (data) {
      switch (m.terminal.outputOrigin) {
        case TerminalOutputOrigin.reply:
          // The session's own terminal answers its program: one answer.
          return;
        case TerminalOutputOrigin.mouse:
          _tell(kTermWindowMouse, {'s': sid, 'd': data});
        case TerminalOutputOrigin.typed:
          final typed = m.terminal.outputTyped;
          _tell(kTermWindowTyped, {'s': sid, 't': typed == null ? {'k': 'text', 't': data} : encodeTyped(typed)});
      }
    };
    // Only now: the size the screen came at is the session's already.
    m.terminal.onResize = (width, height, _, _) => _tell(kTermWindowResize, {'s': sid, 'c': width, 'r': height});
    _mirrors[sid] = m;
    if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
  }

  void _output(TermWindowOutput o) {
    final m = _mirrors[o.sessionId];
    if (m == null) {
      (_early[o.sessionId] ??= []).add(o);
      return;
    }
    if (o.seq <= m.base) return;
    m.base = o.seq;
    m.terminal.write(o.text);
  }

  // ── Keys ──────────────────────────────────────────────────────────────

  /// The key Settings binds [action] to; null where it has none.
  SingleActivator? _keyOf(ShortcutAction action) {
    final key = _bindings.bindingFor(action);
    if (key == null) return null;
    return SingleActivator(
      LogicalKeyboardKey.findKeyByKeyId(key.keyId) ?? LogicalKeyboardKey(key.keyId),
      control: key.ctrl,
      shift: key.shift,
      alt: key.alt,
      meta: key.meta,
    );
  }

  /// The window's own keys, as Settings binds them: Find, and a new window
  /// (a Mac's menu bar, the whole app's, has that one itself). Taken in the
  /// window's widgets, before a terminal types them: a window drawn by the
  /// main window's engine shares its keyboard with the others, and a key
  /// caught there would act in every window.
  Map<ShortcutActivator, VoidCallback> get _windowKeys => {
        ?_keyOf(ShortcutAction.findInTerminal): _openFind,
        ?_keyOf(ShortcutAction.commandWindow): _toggleCommand,
        // Speech to text, where this computer can listen: for the terminal
        // its person is in. Escape stops it while it listens for a session
        // here (the one Esc is taken for that, as in the main window).
        if (_look.voice) ?_keyOf(ShortcutAction.dictate): _dictate,
        if (_dictatingHere != null) const SingleActivator(LogicalKeyboardKey.escape): _stopDictation,
        if (defaultTargetPlatform != TargetPlatform.macOS)
          ?_keyOf(ShortcutAction.newWindow): () => _tell(kTermWindowNew, const {}),
        // Font zoom: the app's font size, changed in the main window, which
        // then tells every window how it looks.
        for (final (action, step) in const [
          (ShortcutAction.zoomIn, 1),
          (ShortcutAction.zoomOut, -1),
          (ShortcutAction.resetZoom, 0),
        ])
          for (final key in [_keyOf(action), _padTwinOf(action)].nonNulls) key: () => _tell(kTermWindowZoom, {'d': step}),
      };

  /// The number pad's twin of [action]'s key, with the same other keys held
  /// ([numberPadTwin]); null where its key has none.
  SingleActivator? _padTwinOf(ShortcutAction action) {
    final key = _bindings.bindingFor(action);
    final twin = numberPadTwin(key?.keyId);
    if (key == null || twin == null) return null;
    return SingleActivator(twin, control: key.ctrl, shift: key.shift, alt: key.alt, meta: key.meta);
  }

  // ── What the person does ──────────────────────────────────────────────

  TermWindowTab? get _tab => _tabs.where((t) => t.id == _activeTab).firstOrNull;

  /// The sessions of the tab in front.
  List<String> get _sessionsHere {
    final tab = _tab;
    if (tab == null) return const [];
    final tree = PaneNode.fromJson(tab.tree);
    return [for (final l in tree?.allLeaves ?? const <PaneLeaf>[]) ?l.sessionIdOrNull];
  }

  String? get _currentHere {
    final ids = _sessionsHere;
    if (_current != null && ids.contains(_current)) return _current;
    return ids.firstOrNull;
  }

  void _openFind() {
    final sid = _currentHere;
    if (sid == null || _mirrors[sid] == null) return;
    setState(() => _findFor = sid);
    WidgetsBinding.instance.addPostFrameCallback((_) => _findFocus.requestFocus());
  }

  void _closeFind() {
    final sid = _findFor;
    setState(() => _findFor = null);
    if (sid != null) _mirrors[sid]?.focus.requestFocus();
  }

  /// What the main window answered for the window to say (why nothing ran,
  /// that a question is open there), on a line under the tabs for as long as
  /// it takes to read: not over the bottom of the window, where the command
  /// window is written in.
  String? _notice;
  Timer? _noticeTimer;

  void _say(String text) {
    _noticeTimer?.cancel();
    setState(() => _notice = text);
    _noticeTimer = Timer(Duration(milliseconds: (2500 + 60 * text.length).clamp(4000, 15000)), () {
      if (mounted) setState(() => _notice = null);
    });
  }

  // ── Speech to text ───────────────────────────────────────────────────

  /// The session of this window speech to text listens for, where it does
  /// (its strip is among the session's).
  String? get _dictatingHere {
    for (final s in _state.sessions.values) {
      if (s.strips.any((strip) => strip.kind == 'dictation')) return s.id;
    }
    return null;
  }

  /// Speech to text for the terminal its person is in: the main window
  /// listens and types what it hears there; where it listens already, it
  /// stops.
  void _dictate() {
    final sid = _currentHere;
    if (sid != null) unawaited(_pressed(sid, kTermWindowDictate, {'s': sid}));
  }

  void _stopDictation() {
    final sid = _dictatingHere;
    if (sid != null) _tell(kTermWindowStrip, {'s': sid, 'kind': 'dictation', 'id': 'stop'});
  }

  /// Speech to text stops when its session leaves the screen here (another
  /// tab of this window in front): its words would go where they are not
  /// seen.
  void _stopDictationOutOfSight() {
    final sid = _dictatingHere;
    if (sid != null && !_sessionsHere.contains(sid)) _stopDictation();
  }

  // ── The command window ───────────────────────────────────────────────

  /// Opens the command window under the terminals and gives it the
  /// keyboard; with the keyboard in it already, closes it.
  void _toggleCommand() {
    if (_tab == null) return;
    if (_commandOpen && _commandFocus.hasFocus) return _closeCommand();
    setState(() => _commandOpen = true);
    WidgetsBinding.instance.addPostFrameCallback((_) => _commandFocus.requestFocus());
  }

  void _closeCommand() {
    setState(() => _commandOpen = false);
    // The keyboard back to the terminal its person was in.
    final sid = _currentHere;
    if (sid != null) _mirrors[sid]?.focus.requestFocus();
  }

  /// Ctrl+Enter sends (Cmd+Enter on a Mac); Escape closes.
  KeyEventResult _commandKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    final key = event.logicalKey;
    final enter = key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter;
    if (enter && (keys.isControlPressed || keys.isMetaPressed)) {
      unawaited(_sendCommand());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      _closeCommand();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// The box's text goes to the session its person is in, or to every
  /// terminal of the tab in front: sent by the main window, which asks what
  /// its own command window asks first (a Telnet target, a risky command).
  /// What went is taken out of the box; what did not is said.
  Future<void> _sendCommand() async {
    final text = _commandText.text;
    final tab = _tab;
    final sid = _currentHere;
    if (_commandSending || tab == null || sid == null || text.trim().isEmpty) return;
    setState(() => _commandSending = true);
    final answer = await _ask(kTermWindowCommand, {'tab': tab.id, 's': sid, 'to': _commandTo, 'text': text});
    if (!mounted) return;
    Object? decoded;
    try {
      decoded = answer is String && answer.isNotEmpty ? jsonDecode(answer) : null;
    } on FormatException {
      decoded = null;
    }
    setState(() => _commandSending = false);
    if (decoded is Map && decoded['sent'] == true && _commandText.text == text) _commandText.clear();
    final say = decoded is Map ? decoded['say'] : null;
    if (say is String && say.isNotEmpty) _say(say);
    _commandFocus.requestFocus();
  }

  Future<void> _paste(_Mirror m) async {
    final raw = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (!mounted) return;
    if (raw == null || raw.isEmpty) {
      // No text: an image on the clipboard goes to the session's server and
      // its path there is typed, as in a tab. The main window reads the
      // clipboard for it; nothing of it is read here.
      final sid = _mirrors.entries.where((e) => identical(e.value, m)).map((e) => e.key).firstOrNull;
      if (sid != null) await _pressed(sid, kTermWindowSendFiles, {'s': sid, 'image': true});
      return;
    }
    await _pasteText(m, raw);
  }

  /// [raw] pasted as every paste of the app is: what a paste may type, asked
  /// first where its lines would run as they come and, where Settings has
  /// it on, where it looks dangerous.
  Future<void> _pasteText(_Mirror m, String raw) async {
    final text = Terminal.pasteable(raw);
    if (text.isEmpty || !mounted || !await askBeforeLinesRun(context, m.terminal, text)) return;
    if (_look.dangerGuard) {
      final matches = DangerousCommandService.checkFilled(text);
      if (matches.isNotEmpty && mounted) {
        final result = await showDangerousCommandDialog(context, command: text, matches: matches, isPaste: true);
        if (result.dontAskAgain) {
          _look = TermWindowLook.fromJson({..._look.toJson(), 'dangerGuard': false});
          _tell(kTermWindowDangerOff, const {});
        }
        if (!result.proceed) return;
      }
    }
    m.terminal.paste(text);
  }

  Future<void> _contextMenu(_Mirror m, Offset at) async {
    final l10n = AppLocalizations.of(context)!;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final hasSelection = m.controller.selection != null;
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        PopupMenuItem(value: 'copy', enabled: hasSelection, height: menuRowHeight(context), child: Text(l10n.copy)),
        PopupMenuItem(value: 'paste', height: menuRowHeight(context), child: Text(l10n.terminalPaste)),
        PopupMenuItem(value: 'all', height: menuRowHeight(context), child: Text(l10n.terminalSelectAll)),
        PopupMenuItem(value: 'find', height: menuRowHeight(context), child: Text(l10n.terminalFind)),
      ],
    );
    if (!mounted) return;
    switch (choice) {
      case 'copy':
        copySelectionAndClear(m.terminal, m.controller);
      case 'paste':
        await _paste(m);
      case 'all':
        m.controller.setSelection(
          m.terminal.buffer.createAnchor(0, 0),
          m.terminal.buffer.createAnchor(m.terminal.viewWidth, m.terminal.buffer.height - 1),
        );
      case 'find':
        _openFind();
    }
  }

  Future<void> _tabMenu(TermWindowTab tab, Offset at) async {
    final l10n = AppLocalizations.of(context)!;
    final targets = await _targets();
    if (!mounted) return;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final choice = await showMenu<String>(
      context: context,
      // Room for longer languages; a row that still does not fit ellipsizes.
      constraints: const BoxConstraints(minWidth: 240, maxWidth: 380),
      position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        PopupMenuItem(value: 'find', height: menuRowHeight(context), child: _MenuRow(LucideIcons.search, l10n.terminalFind)),
        PopupMenuItem(
            value: 'command', height: menuRowHeight(context), child: _MenuRow(LucideIcons.textCursorInput, l10n.commandWindowTitle)),
        PopupMenuItem(value: 'send', height: menuRowHeight(context), child: _MenuRow(LucideIcons.paperclip, l10n.terminalSendFile)),
        if (_look.voice)
          PopupMenuItem(value: 'dictate', height: menuRowHeight(context), child: _MenuRow(LucideIcons.mic, l10n.terminalSpeechToText)),
        const PopupMenuDivider(height: 9),
        PopupMenuItem(value: 'back', height: menuRowHeight(context), child: _MenuRow(LucideIcons.arrowLeftToLine, l10n.termWindowMoveBack)),
        for (final (id, number) in targets)
          PopupMenuItem(
              value: 'to:$id', height: menuRowHeight(context), child: _MenuRow(LucideIcons.appWindow, l10n.termWindowMoveToNumbered(number))),
        PopupMenuItem(value: 'toNew', height: menuRowHeight(context), child: _MenuRow(LucideIcons.externalLink, l10n.termWindowMoveToNew)),
        const PopupMenuDivider(height: 9),
        PopupMenuItem(value: 'window', height: menuRowHeight(context), child: _MenuRow(LucideIcons.copyPlus, l10n.termWindowNewWindow)),
        const PopupMenuDivider(height: 9),
        PopupMenuItem(value: 'close', height: menuRowHeight(context), child: _MenuRow(LucideIcons.x, l10n.desktopShortcutCloseTab)),
      ],
    );
    if (!mounted || choice == null) return;
    if (choice == 'find') {
      setState(() => _activeTab = tab.id);
      _openFind();
    } else if (choice == 'dictate') {
      setState(() => _activeTab = tab.id);
      _dictate();
    } else if (choice == 'send') {
      // A file or a photo to the server of the session its person is in,
      // picked in the main window.
      setState(() => _activeTab = tab.id);
      final sid = _currentHere;
      if (sid != null) await _pressed(sid, kTermWindowSendFiles, {'s': sid});
    } else if (choice == 'command') {
      setState(() => _activeTab = tab.id);
      if (!_commandOpen || !_commandFocus.hasFocus) _toggleCommand();
    } else if (choice == 'back') {
      _tell(kTermWindowBack, {'tab': tab.id});
    } else if (choice == 'toNew') {
      _tell(kTermWindowMove, {'tab': tab.id, 'to': -1});
    } else if (choice.startsWith('to:')) {
      _tell(kTermWindowMove, {'tab': tab.id, 'to': int.tryParse(choice.substring(3)) ?? -1});
    } else if (choice == 'window') {
      _tell(kTermWindowNew, const {});
    } else if (choice == 'close') {
      await _closeTab(tab);
    }
  }

  /// Closes [tab] as the main window closes one: it goes at once, and its
  /// sessions end when the Undo offered for five seconds is gone unused.
  Future<void> _closeTab(TermWindowTab tab) async {
    final l10n = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) {
      _tell(kTermWindowCloseTab, {'tab': tab.id});
      return;
    }
    final n = {for (final l in PaneNode.fromJson(tab.tree)?.allLeaves ?? const <PaneLeaf>[]) ?l.sessionIdOrNull}.length;
    setState(() {
      _closing.add(tab.id);
      if (_activeTab == tab.id) _activeTab = _tabs.firstOrNull?.id;
    });
    if (_tabs.isEmpty && _hosts == null) unawaited(_loadHosts());
    var undone = false;
    messenger.clearSnackBars();
    final controller = messenger.showSnackBar(SnackBar(
      content: Text(n <= 1 ? l10n.desktopShellTabClosed : l10n.desktopShellTabClosedWithSessions(n)),
      duration: const Duration(seconds: 5),
      // A bar with an action stays until dismissed unless told otherwise.
      persist: false,
      action: SnackBarAction(
        label: l10n.desktopShellUndo,
        onPressed: () {
          undone = true;
          if (!mounted) return;
          setState(() {
            _closing.remove(tab.id);
            _activeTab = tab.id;
          });
        },
      ),
    ));
    await controller.closed;
    if (undone || !_closing.contains(tab.id)) return;
    // The window may be gone meanwhile: its tabs are then back in the main
    // window, and nothing ends.
    _tell(kTermWindowCloseTab, {'tab': tab.id});
  }

  /// A button of [sessionId]'s bar or a key that sends was pressed: the main
  /// window runs it and answers what is left for this window
  /// ([TermWindowDone]): one of its own actions, or something to say.
  Future<void> _pressed(String sessionId, String method, Map<String, Object?> args) async {
    final answer = await _ask(method, args);
    if (!mounted) return;
    Object? decoded;
    try {
      decoded = answer is String && answer.isNotEmpty ? jsonDecode(answer) : null;
    } on FormatException {
      decoded = null;
    }
    final done = TermWindowDone.fromJson(decoded);
    final say = done.say;
    if (say != null && say.isNotEmpty) _say(say);
    final act = ShortcutAction.values.asNameMap()[done.act];
    if (act != null) await _appAction(act, sessionId);
  }

  /// One of the window's own actions, asked for by a button of a bar: done
  /// for the tab in front and the terminal of [sessionId].
  Future<void> _appAction(ShortcutAction action, String sessionId) async {
    final m = _mirrors[sessionId];
    switch (action) {
      case ShortcutAction.findInTerminal:
        if (m != null) setState(() => _current = sessionId);
        _openFind();
      case ShortcutAction.copySelection:
        if (m != null) copySelectionAndClear(m.terminal, m.controller);
      case ShortcutAction.paste:
        if (m != null) await _paste(m);
      case ShortcutAction.commandWindow:
        _toggleCommand();
      case ShortcutAction.closeTab:
        final tab = _tab;
        if (tab != null) await _closeTab(tab);
      case ShortcutAction.nextTab || ShortcutAction.previousTab:
        final tabs = _tabs;
        final at = tabs.indexWhere((t) => t.id == _activeTab);
        if (tabs.length < 2 || at < 0) return;
        final step = action == ShortcutAction.nextTab ? 1 : -1;
        setState(() => _activeTab = tabs[(at + step) % tabs.length].id);
      default:
    }
  }

  Future<List<(int, int)>> _targets() async {
    final answer = await _ask(kTermWindowTargets);
    try {
      final list = answer is String ? jsonDecode(answer) : null;
      if (list is! List) return const [];
      return [
        for (final t in list)
          if (t is List && t.length == 2 && t[0] is int && t[1] is int) (t[0] as int, t[1] as int),
      ];
    } on FormatException {
      return const [];
    }
  }

  Future<void> _loadHosts() async {
    final answer = await _ask(kTermWindowHosts);
    List<TermWindowHost> hosts = const [];
    try {
      final list = answer is String && answer.isNotEmpty ? jsonDecode(answer) : null;
      if (list is List) hosts = [for (final h in list.map(TermWindowHost.fromJson).nonNulls) h];
    } on FormatException {
      hosts = const [];
    }
    if (mounted) setState(() => _hosts = hosts);
  }

  /// Opens [host] in a new tab here; false where it did not open (and why
  /// was said).
  Future<bool> _openHost(TermWindowHost host) async {
    if (host.unencrypted && !await confirmUnencryptedConnection(context)) return false;
    // The main window opens a Telnet host only where its person agreed here.
    final answer = await _ask(kTermWindowConnect, {'id': host.id, if (host.unencrypted) 'unencryptedConfirmed': true});
    if (!mounted) return false;
    Object? decoded;
    try {
      decoded = answer is String && answer.isNotEmpty ? jsonDecode(answer) : null;
    } on FormatException {
      decoded = null;
    }
    if (decoded case {'tab': final String tab}) {
      setState(() => _activeTab = tab);
      return true;
    }
    final refusal = decoded is Map && decoded['refusal'] is String ? decoded['refusal'] as String : '';
    if (refusal.isNotEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(refusal)));
    }
    return false;
  }

  Future<void> _pickHostInDialog() async {
    if (_hosts == null) await _loadHosts();
    if (!mounted) return;
    final l10n = AppLocalizations.of(context)!;
    await ZestDialogShell.showModal<void>(
      context,
      size: ZestModalSize.standard,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.plus,
      title: l10n.termWindowNewTab,
      body: Builder(
        builder: (context) => SizedBox(
          height: 420,
          child: _HostPicker(
            hosts: _hosts ?? const [],
            onPick: (h) async {
              final navigator = Navigator.of(context);
              if (await _openHost(h)) navigator.pop();
            },
          ),
        ),
      ),
    );
  }

  void _noteSize(Size size) {
    if (_sizeSent == size) return;
    _sizeTimer?.cancel();
    _sizeTimer = Timer(const Duration(milliseconds: 700), () {
      _sizeSent = size;
      _tell(kTermWindowSize, {'w': size.width, 'h': size.height});
    });
  }

  // ── What it shows ─────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    _noteSize(MediaQuery.sizeOf(context));
    final l10n = AppLocalizations.of(context)!;
    final tab = _tab;
    final tree = tab == null ? null : PaneNode.fromJson(tab.tree);
    // The button bar of the session its person is in, as the main window
    // shows one under a session's header.
    final barOf = _currentHere;
    final bar = barOf == null ? null : _state.sessions[barOf]?.bar;
    // (Where the keyboard is in no terminal: Find's field, the hosts' search.)
    return CallbackShortcuts(
      bindings: _windowKeys,
      child: Scaffold(
      backgroundColor: AppColors.v3Background,
      body: Column(
        children: [
          _TabStrip(
            tabs: _tabs,
            sessions: _state.sessions,
            active: _activeTab,
            onSelect: (id) {
              setState(() => _activeTab = id);
              _stopDictationOutOfSight();
            },
            onMenu: _tabMenu,
            onNewTab: _pickHostInDialog,
            onWindowMenu: (at) {
              final current = _tab;
              if (current != null) unawaited(_tabMenu(current, at));
            },
            newTabTooltip: l10n.termWindowNewTab,
            menuTooltip: l10n.termWindowMenu,
          ),
          if (_notice case final notice?)
            Semantics(
              liveRegion: true,
              child: ShareStateStrip(
                key: const ValueKey('term-window-notice'),
                icon: LucideIcons.info,
                text: notice,
                actions: [
                  IconButton(
                    key: const ValueKey('term-window-notice-close'),
                    tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                    icon: Icon(LucideIcons.x, size: 16, color: AppColors.v3TextSecondary),
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      _noticeTimer?.cancel();
                      setState(() => _notice = null);
                    },
                  ),
                ],
              ),
            ),
          // What the main window shows above a tab's terminals of each of
          // its sessions: the logon actions as they run, why they stopped.
          if (_started)
            for (final sid in _sessionsHere)
              for (final strip in _state.sessions[sid]?.strips ?? const <TermWindowStrip>[])
                ...[
                  ShareStateStrip(
                    key: ValueKey('term-window-strip-${strip.kind}-$sid'),
                    icon: termWindowStripIcons[strip.icon] ?? LucideIcons.info,
                    text: strip.text,
                    tone: strip.warning ? ShareStripTone.warning : ShareStripTone.neutral,
                    actions: [
                      for (final a in strip.actions)
                        shareButton(
                          key: ValueKey('term-window-strip-${strip.kind}-${a.id}-$sid'),
                          label: a.label,
                          kind: a.quiet
                              ? ShareButtonKind.ghost
                              : a.primary
                                  ? ShareButtonKind.primary
                                  : a.danger
                                      ? ShareButtonKind.danger
                                      : ShareButtonKind.secondary,
                          dense: true,
                          onPressed: () =>
                              unawaited(_pressed(sid, kTermWindowStrip, {'s': sid, 'kind': strip.kind, 'id': a.id})),
                        ),
                    ],
                  ),
                  // How far a file is (ZMODEM), as under the main window's strip.
                  if (strip.progress case final progress?)
                    LinearProgressIndicator(
                      key: ValueKey('term-window-strip-progress-${strip.kind}-$sid'),
                      value: progress < 0 ? null : progress.clamp(0.0, 1.0),
                      minHeight: 2,
                      color: AppColors.brandOrange,
                      backgroundColor: AppColors.surfaceLight,
                    ),
                ],
          if (_started && barOf != null && bar != null && bar.isNotEmpty)
            _ButtonBar(
              label: l10n.buttonBarTitle,
              buttons: bar,
              onPress: (b) => unawaited(_pressed(barOf, kTermWindowButton, {'s': barOf, 'id': b.id})),
            ),
          Expanded(
            child: !_started
                ? const Center(child: CircularProgressIndicator())
                : tree == null
                    ? _HostPicker(
                        hosts: _hosts,
                        title: l10n.termWindowOpenHostTitle,
                        onPick: (h) => unawaited(_openHost(h)),
                      )
                    : PaneTreeView(node: tree, leafBuilder: (leaf, _) => _pane(leaf)),
          ),
          // The command window, docked under the terminals of the tab in
          // front as in the main window.
          if (_started && _commandOpen && tree != null)
            _CommandPanel(
              text: _commandText,
              focus: _commandFocus,
              to: _commandTo,
              sending: _commandSending,
              onTo: (to) => setState(() => _commandTo = to),
              onSend: () => unawaited(_sendCommand()),
              onClose: _closeCommand,
            ),
        ],
      ),
      ),
    );
  }

  Widget _pane(PaneLeaf leaf) {
    final sid = leaf.sessionIdOrNull;
    if (sid == null) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context)!;
    final session = _state.sessions[sid];
    final m = _mirrors[sid];
    final theme = decodeTerminalTheme(session?.theme) ?? TerminalThemes.defaultTheme;
    if (m == null) {
      return ColoredBox(
        color: theme.background,
        child: Center(
          child: session?.status == TermWindowStatus.disconnected
              ? _Dropped(onReconnect: () => _tell(kTermWindowReconnect, {'s': sid}))
              : Column(mainAxisSize: MainAxisSize.min, children: [
                  const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(height: 12),
                  Text(l10n.terminalConnecting, style: TextStyle(color: AppColors.v3TextSecondary)),
                  const SizedBox(height: 6),
                  Text(l10n.termWindowQuestionsInMain,
                      style: TextStyle(color: AppColors.v3TextTertiary, fontSize: 12), textAlign: TextAlign.center),
                ]),
        ),
      );
    }
    final look = _look;
    final dropped = session?.status == TermWindowStatus.disconnected;
    final view = DesktopDropTarget(
      // Files dropped on the terminal go to the session's server and their
      // paths there are typed (a local terminal gets their paths here), as
      // in a tab: the main window's to do. Dropped text is typed, its
      // control characters taken out.
      onFilesDropped: (paths) => unawaited(_pressed(sid, kTermWindowSendFiles, {'s': sid, 'paths': paths})),
      onTextDropped: (text) {
        final clean = CommandText.withoutControlCharacters(text);
        if (clean.isNotEmpty) m.terminal.textInput(clean);
      },
      child: Listener(
      onPointerDown: (e) {
        m.copyOnRelease.down(e);
        m.focus.requestFocus();
        if (_current != sid) setState(() => _current = sid);
      },
      onPointerUp: (e) {
        if (m.copyOnRelease.up(e) && look.copyOnSelect) copySelectionAndClear(m.terminal, m.controller);
      },
      // The highlights a tab's terminal has: the rules of its host's
      // highlight set and the alerts', and what Find pinned, marked live.
      child: TriggerHighlightBinder(
        terminal: m.terminal,
        controller: m.controller,
        connectionId: null,
        rules: _highlights[sid]?.rules ?? const [],
        child: PinnedHighlightBinder(
        sessionId: sid,
        terminal: m.terminal,
        controller: m.controller,
        viewKey: m.view,
        pins: _highlights[sid]?.pins ?? const [],
        child: TerminalView(
        m.terminal,
        key: m.view,
        controller: m.controller,
        focusNode: m.focus,
        theme: theme,
        textStyle: look.style,
        padding: EdgeInsets.all(look.margin),
        autofocus: sid == _currentHere,
        cursorType: look.cursorType,
        cursorBlink: look.cursorBlink,
        alwaysShowCursor: false,
        hideCursor: look.cursorHidden,
        hideCursorWhileOutput: look.cursorHiddenWhileOutput,
        hardwareKeyboardOnly: true,
        altIsMeta: look.altIsMeta,
        enableUrlDetection: true,
        onUrlTap: (url) => unawaited(openTerminalLink(context, url)),
        // A link a program named for its text (OSC 8): its address beside the
        // pointer that rests on it, and a link only where the app opens it.
        linkTooltip: terminalLinkShown,
        acceptsLink: terminalLinkOpens,
        shortcuts: terminalKeys(
          paste: () => unawaited(_paste(m)),
          bindings: _bindings,
          selected: () => m.controller.selection != null,
        )
          ..addAll({for (final MapEntry(:key, :value) in _windowKeys.entries) key: VoidCallbackIntent(value)})
          // Keys that send: only with the keyboard in a session's terminal.
          ..addAll({
            for (final k in look.sendKeys)
              if (ShortcutKey.fromJson(k) case final key? when key.keyId != 0)
                SingleActivator(
                  LogicalKeyboardKey.findKeyByKeyId(key.keyId) ?? LogicalKeyboardKey(key.keyId),
                  control: key.ctrl,
                  shift: key.shift,
                  alt: key.alt,
                  meta: key.meta,
                ): VoidCallbackIntent(() => unawaited(_pressed(sid, kTermWindowSendKey, {'s': sid, 'key': k}))),
          }),
        onKeyboardPaste: (text) => unawaited(_pasteText(m, text)),
        onSecondaryTapUp: (details, _) {
          if (look.rightClickPaste) {
            unawaited(_paste(m));
          } else {
            unawaited(_contextMenu(m, details.globalPosition));
          }
        },
        onTertiaryTapUp: (_, _) {
          if (look.middleClickPaste) unawaited(_paste(m));
        },
      ),
      ),
      ),
      ),
    );
    final pins = session?.pins ?? const <TermWindowPin>[];
    return Column(
      children: [
        if (_findFor == sid)
          TerminalSearchBar(
            terminal: m.terminal,
            controller: m.controller,
            theme: theme,
            focusNode: _findFocus,
            onShowLine: (line) => m.view.currentState?.scrollToLine(line),
            onClose: _closeFind,
            // Pin as highlight: the pins are the main window's, which says
            // why not where it does not pin.
            onPin: (text, {required caseSensitive, required wholeWord}) => unawaited(
                _pressed(sid, kTermWindowPin, {'s': sid, 'text': text, 'cs': caseSensitive, 'ww': wholeWord})),
          ),
        if (pins.isNotEmpty)
          _PinChips(
            label: l10n.pinnedHighlightsTitle,
            pins: pins,
            unpinTooltip: (p) => l10n.pinnedHighlightUnpin(p.label),
            onUnpin: (p) => _tell(kTermWindowUnpin, {'s': sid, 'id': p.id}),
          ),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              view,
              if (dropped)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: ColoredBox(
                    color: AppColors.v3Surface,
                    child: _Dropped(onReconnect: () => _tell(kTermWindowReconnect, {'s': sid}), inline: true),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The command window of a terminal window: a box of a few lines where a
/// command, or several, is written before it is sent, where it goes picked
/// above it (the session its person is in, or every terminal of the tab),
/// and Send. The main window sends it; what it kept of what was sent
/// before, its wait between lines and typing each key at once are the main
/// window's command window's.
class _CommandPanel extends StatelessWidget {
  const _CommandPanel({
    required this.text,
    required this.focus,
    required this.to,
    required this.sending,
    required this.onTo,
    required this.onSend,
    required this.onClose,
  });

  final TextEditingController text;
  final FocusNode focus;
  final String to;
  final bool sending;
  final ValueChanged<String> onTo;
  final VoidCallback onSend;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Container(
      key: const ValueKey('term-window-command'),
      decoration: BoxDecoration(
        color: AppColors.v3ChromeBg,
        border: Border(top: BorderSide(color: AppColors.v3BorderDefault)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          WordsRow(
            children: [
              Icon(LucideIcons.textCursorInput, size: 14, color: AppColors.v3TextSecondary),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  l10n.commandWindowTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.v3TextPrimary),
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                flex: 2,
                child: PopupMenuButton<String>(
                  key: const ValueKey('term-window-command-to'),
                  tooltip: l10n.commandWindowSendTo,
                  onSelected: onTo,
                  itemBuilder: (context) => [
                    CheckedPopupMenuItem(
                        height: menuRowHeight(context),
                        value: 'session', checked: to == 'session', child: Text(l10n.commandWindowTargetSession)),
                    CheckedPopupMenuItem(height: menuRowHeight(context), value: 'tab', checked: to == 'tab', child: Text(l10n.commandWindowTargetTab)),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            to == 'tab' ? l10n.commandWindowTargetTab : l10n.commandWindowTargetSession,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: AppColors.v3TextSecondary),
                          ),
                        ),
                        Icon(LucideIcons.chevronDown, size: 14, color: AppColors.v3TextSecondary),
                      ],
                    ),
                  ),
                ),
              ),
              const Spacer(),
              IconButton(
                key: const ValueKey('term-window-command-close'),
                tooltip: l10n.commandWindowClose,
                icon: Icon(LucideIcons.x, size: 16, color: AppColors.v3TextSecondary),
                onPressed: onClose,
              ),
            ],
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Semantics(label: l10n.commandWindowHint, child: TextField(
                  key: const ValueKey('term-window-command-field'),
                  controller: text,
                  focusNode: focus,
                  minLines: 2,
                  maxLines: 6,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  autocorrect: false,
                  enableSuggestions: false,
                  smartDashesType: SmartDashesType.disabled,
                  smartQuotesType: SmartQuotesType.disabled,
                  style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, height: 1.4, color: AppColors.v3TextPrimary),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: l10n.commandWindowHint,
                    hintStyle: TextStyle(fontSize: 12.5, color: AppColors.v3TextTertiary),
                    filled: true,
                    fillColor: AppColors.v3Background,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                )),
              ),
              const SizedBox(width: 8),
              ListenableBuilder(
                listenable: text,
                builder: (context, _) => FilledButton.icon(
                  key: const ValueKey('term-window-command-send'),
                  onPressed: sending || text.text.trim().isEmpty ? null : onSend,
                  icon: const Icon(LucideIcons.send, size: 14),
                  label: Text(l10n.commandWindowSend),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(l10n.commandWindowLinesHint, style: TextStyle(fontSize: 11.5, color: AppColors.v3TextTertiary)),
        ],
      ),
    );
  }
}

/// The rule a window draws for [mark] (the [index]th of its session), with
/// the guard every rule of the app has: a pattern whose shape could hold up
/// the app on a line of output is not used ([triggerPatternRefused]), nor
/// one that is no regular expression. Null then.
CompiledTrigger? termWindowRuleOf(TermWindowMark mark, int index) {
  // (A pattern's shape is read as the engine reads it outside unicode mode,
  // the only way the app compiles one: in unicode mode it is not known.)
  if (mark.unicode) return null;
  if (triggerPatternRefused(mark.pattern, caseSensitive: mark.caseSensitive)) return null;
  final RegExp regex;
  try {
    regex = RegExp(
      mark.pattern,
      caseSensitive: mark.caseSensitive,
      multiLine: mark.multiLine,
      dotAll: mark.dotAll,
      unicode: mark.unicode,
    );
  } on FormatException {
    return null;
  }
  return CompiledTrigger(
    id: 'window-mark-$index',
    name: '',
    regex: regex,
    notify: false,
    highlight: true,
    highlightColor: null,
    playSound: false,
    connectionId: null,
    maxLine: mark.maxLine > 0 && mark.maxLine < kTriggerMaxLineChars ? mark.maxLine : kTriggerMaxLineChars,
    look: HighlightLook(
      foreground: mark.foreground,
      background: mark.background,
      bold: mark.bold,
      underline: mark.underline,
      reverse: mark.reverse,
    ),
  );
}

/// A session's pinned highlights as chips above its terminal, each in its
/// colour with an x to unpin it (the main window's PinnedHighlightChips; the
/// Highlights list, where a regular expression is pinned, is the main
/// window's).
class _PinChips extends StatelessWidget {
  const _PinChips({required this.label, required this.pins, required this.unpinTooltip, required this.onUnpin});

  final String label;
  final List<TermWindowPin> pins;
  final String Function(TermWindowPin pin) unpinTooltip;
  final ValueChanged<TermWindowPin> onUnpin;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: label,
      child: Container(
        key: const ValueKey('term-window-pin-chips'),
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        color: AppColors.v3ChromeBg,
        child: Row(
          children: [
            Icon(LucideIcons.highlighter, size: 16, color: AppColors.v3TextSecondary),
            const SizedBox(width: 6),
            Expanded(
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: pins.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (context, i) {
                  final pin = pins[i];
                  final color = kPinnedHighlightPalette[pin.color.abs() % kPinnedHighlightPalette.length];
                  final glyphs =
                      [if (pin.caseSensitive) 'Aa', if (pin.wholeWord) r'\b', if (pin.regex) '.*'].join(' ');
                  return Center(
                    child: Container(
                      key: ValueKey('term-window-pin-${pin.id}'),
                      padding: const EdgeInsets.only(left: 8),
                      decoration: BoxDecoration(
                        color: pinnedHighlightFill(color),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: color),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 180),
                            child: Text(
                              pin.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: AppColors.v3TextPrimary),
                            ),
                          ),
                          if (glyphs.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            ExcludeSemantics(
                              child: Text(glyphs,
                                  style: TextStyle(
                                      fontSize: 11, fontWeight: FontWeight.bold, color: AppColors.v3TextSecondary)),
                            ),
                          ],
                          SizedBox(
                            width: 26,
                            height: 26,
                            child: IconButton(
                              key: ValueKey('term-window-unpin-${pin.id}'),
                              icon: const Icon(LucideIcons.x, size: 14),
                              tooltip: unpinTooltip(pin),
                              padding: EdgeInsets.zero,
                              visualDensity: VisualDensity.compact,
                              onPressed: () => onUnpin(pin),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A session's button bar, as the main window shows it under a session's
/// header: each button's icon, label and colour. A press is the main
/// window's to run; a bar is edited there.
class _ButtonBar extends StatelessWidget {
  const _ButtonBar({required this.label, required this.buttons, required this.onPress});

  final String label;
  final List<TermWindowButton> buttons;
  final ValueChanged<TermWindowButton> onPress;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: label,
      child: Container(
        key: const ValueKey('term-window-button-bar'),
        height: 38,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: AppColors.v3ChromeBg,
          border: Border(bottom: BorderSide(color: AppColors.v3BorderDefault)),
        ),
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: buttons.length,
          separatorBuilder: (_, _) => const SizedBox(width: 6),
          itemBuilder: (context, i) {
            final b = buttons[i];
            final index = b.color;
            final color =
                index == null || index < 0 ? null : AppColors.labelPalette[index % AppColors.labelPalette.length];
            return Center(
              child: Material(
                color: AppColors.v3Surface,
                borderRadius: BorderRadius.circular(6),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: ValueKey('term-window-bar-button-${b.id}'),
                  onTap: () => onPress(b),
                  child: SizedBox(
                    height: 28,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Its colour, a stripe at its start.
                        Container(width: 3, color: color ?? Colors.transparent),
                        const SizedBox(width: 7),
                        if (b.icon != null) ...[
                          Icon(folderIconFor(b.icon), size: 15, color: color ?? AppColors.v3TextSecondary),
                          const SizedBox(width: 6),
                        ],
                        Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 180),
                            child: Text(
                              b.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, color: AppColors.v3TextPrimary, fontWeight: FontWeight.w500),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// A session whose connection went: said, with Reconnect.
class _Dropped extends StatelessWidget {
  const _Dropped({required this.onReconnect, this.inline = false});

  final VoidCallback onReconnect;
  final bool inline;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final children = [
      Icon(LucideIcons.unplug, size: 16, color: AppColors.v3TextSecondary),
      const SizedBox(width: 8, height: 8),
      Text(l10n.terminalDisconnected, style: TextStyle(color: AppColors.v3TextPrimary)),
      const SizedBox(width: 12, height: 12),
      FilledButton(onPressed: onReconnect, child: Text(l10n.terminalReconnect)),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: inline
          ? Row(children: children)
          : Column(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow(this.icon, this.label);

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: AppColors.v3TextSecondary),
          const SizedBox(width: 10),
          Flexible(
            child: Text(label,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary)),
          ),
        ],
      );
}

/// The window's tabs, a New tab button and the window's menu.
class _TabStrip extends StatelessWidget {
  const _TabStrip({
    required this.tabs,
    required this.sessions,
    required this.active,
    required this.onSelect,
    required this.onMenu,
    required this.onNewTab,
    required this.onWindowMenu,
    required this.newTabTooltip,
    required this.menuTooltip,
  });

  final List<TermWindowTab> tabs;
  final Map<String, TermWindowSession> sessions;
  final String? active;
  final ValueChanged<String> onSelect;
  final void Function(TermWindowTab tab, Offset at) onMenu;
  final VoidCallback onNewTab;
  final ValueChanged<Offset> onWindowMenu;
  final String newTabTooltip;
  final String menuTooltip;

  Color _dot(TermWindowTab tab) {
    final tree = PaneNode.fromJson(tab.tree);
    final statuses = [
      for (final l in tree?.allLeaves ?? const <PaneLeaf>[])
        for (final s in l.sessionIds) ?sessions[s]?.status,
    ];
    if (statuses.contains(TermWindowStatus.connecting)) return AppColors.v3Warning;
    if (statuses.contains(TermWindowStatus.disconnected)) return AppColors.v3Error;
    return AppColors.v3Success;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 40,
      color: AppColors.v3ChromeBg,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(
        children: [
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final tab in tabs)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 5),
                    child: GestureDetector(
                      onSecondaryTapUp: (d) => onMenu(tab, d.globalPosition),
                      child: Material(
                        color: tab.id == active ? AppColors.v3Surface : Colors.transparent,
                        borderRadius: BorderRadius.circular(6),
                        child: InkWell(
                          key: ValueKey('term-window-tab-${tab.id}'),
                          borderRadius: BorderRadius.circular(6),
                          onTap: () => onSelect(tab.id),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(shape: BoxShape.circle, color: _dot(tab)),
                                ),
                                const SizedBox(width: 8),
                                ConstrainedBox(
                                  constraints: const BoxConstraints(maxWidth: 220),
                                  child: Text(
                                    tab.label,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: tab.id == active ? AppColors.v3TextPrimary : AppColors.v3TextSecondary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: newTabTooltip,
            icon: Icon(LucideIcons.plus, size: 16, color: AppColors.v3TextSecondary),
            onPressed: onNewTab,
          ),
          if (tabs.isNotEmpty)
            Builder(
              builder: (context) => IconButton(
                tooltip: menuTooltip,
                icon: Icon(LucideIcons.moreVertical, size: 16, color: AppColors.v3TextSecondary),
                onPressed: () {
                  final box = context.findRenderObject() as RenderBox;
                  onWindowMenu(box.localToGlobal(box.size.bottomLeft(Offset.zero)));
                },
              ),
            ),
        ],
      ),
    );
  }
}

/// The hosts this window can open, with a search.
class _HostPicker extends StatefulWidget {
  const _HostPicker({required this.hosts, required this.onPick, this.title});

  /// Null while they are asked for.
  final List<TermWindowHost>? hosts;
  final ValueChanged<TermWindowHost> onPick;
  final String? title;

  @override
  State<_HostPicker> createState() => _HostPickerState();
}

class _HostPickerState extends State<_HostPicker> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final hosts = widget.hosts;
    final q = _query.trim().toLowerCase();
    final shown = [
      for (final h in hosts ?? const <TermWindowHost>[])
        if (q.isEmpty || h.label.toLowerCase().contains(q) || h.detail.toLowerCase().contains(q)) h,
    ];
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.title != null) ...[
                Text(widget.title!,
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AppColors.v3TextPrimary)),
                const SizedBox(height: 12),
              ],
              Semantics(label: l10n.homeSearchHint, child: TextField(
                autofocus: true,
                decoration: InputDecoration(
                  hintText: l10n.homeSearchHint,
                  prefixIcon: const Icon(LucideIcons.search, size: 16),
                  isDense: true,
                ),
                onChanged: (v) => setState(() => _query = v),
                onSubmitted: (_) {
                  if (shown.length == 1) widget.onPick(shown.first);
                },
              )),
              const SizedBox(height: 8),
              Expanded(
                child: hosts == null
                    ? const Center(child: CircularProgressIndicator())
                    : shown.isEmpty
                        ? Center(
                            child: Text(
                              hosts.isEmpty ? l10n.autoWizNoConnections : l10n.connectionPickerNoMatches,
                              style: TextStyle(color: AppColors.v3TextTertiary),
                            ),
                          )
                        : ListView.builder(
                            itemCount: shown.length,
                            itemBuilder: (context, i) {
                              final h = shown[i];
                              return ListTile(
                                dense: true,
                                title: Text(h.label, style: TextStyle(color: AppColors.v3TextPrimary)),
                                subtitle: h.detail.isEmpty
                                    ? null
                                    : Text(h.detail,
                                        style: TextStyle(
                                            fontFamily: 'JetBrainsMono', fontSize: 11, color: AppColors.v3TextTertiary)),
                                onTap: () => widget.onPick(h),
                              );
                            },
                          ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
