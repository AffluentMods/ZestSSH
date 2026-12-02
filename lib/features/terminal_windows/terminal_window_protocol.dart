// Terminals in windows of their own: what passes between the main window,
// which owns every session (its connection, its terminal, its database, its
// sync), and a window that shows some of them. That window may be another
// engine of the process with its own memory (macOS, Linux), so all it knows
// is handed to it as text: what it starts with (the payload), the screen of
// each terminal as escape sequences that rebuild it ([terminalWindowSnapshot])
// and what each terminal is given after that, in order. What its person types
// goes back as what they did ([encodeTyped]): the main window types the same
// into the session's own terminal, which sends it the way its program asked.
//
// Never handed over: a password, a key, the clipboard. Names of hosts are
// handed as recording mode shows them in the main window.
import 'dart:ui' show Color;

import 'package:xterm/xterm.dart';
import 'package:zestssh/features/sharing/terminal_snapshot.dart';

/// The payload's `type`, as the editor's windows have "editor" and a remote
/// screen's "screen".
const kTerminalWindowType = 'terminal';

/// The prefix of every call between a terminal window and the main window.
const kTermWindowPrefix = 'termWindow';

// ── A window to the main window ─────────────────────────────────────────

/// What the window shows as it opens: its tabs, their sessions, and the
/// screen of each terminal ([TermWindowState] and [TermWindowAttach]s).
const kTermWindowInit = 'termWindowInit';

/// Something typed into a session's terminal here ([encodeTyped]).
const kTermWindowTyped = 'termWindowTyped';

/// A report of the mouse from a session's terminal here, as bytes for its
/// program.
const kTermWindowMouse = 'termWindowMouse';

/// A terminal here has a new size: the session's terminal and its program
/// follow.
const kTermWindowResize = 'termWindowResize';

/// A tab goes back to the main window.
const kTermWindowBack = 'termWindowBack';

/// A tab goes to another window: one listed by [kTermWindowTargets], or a
/// new one.
const kTermWindowMove = 'termWindowMove';

/// The windows a tab here can go to.
const kTermWindowTargets = 'termWindowTargets';

/// A tab here is closed: its sessions end, as a tab closed in the main window.
const kTermWindowCloseTab = 'termWindowCloseTab';

/// A session here whose connection dropped is connected again.
const kTermWindowReconnect = 'termWindowReconnect';

/// The hosts a new tab here can open, as the main window names them.
const kTermWindowHosts = 'termWindowHosts';

/// A host is opened in a new tab of this window.
const kTermWindowConnect = 'termWindowConnect';

/// Another new window.
const kTermWindowNew = 'termWindowNew';

/// The window's size now, kept for the next window of its kind.
const kTermWindowSize = 'termWindowSize';

/// The dangerous-command question's "Don't ask again" was ticked here.
const kTermWindowDangerOff = 'termWindowDangerOff';

/// A button of a session's button bar was pressed here (`s`, `id`): the main
/// window runs it, and answers what the window does or says of it
/// ([TermWindowDone]).
const kTermWindowButton = 'termWindowButton';

/// A key that sends was pressed in a session's terminal here (`s`, `key`):
/// the main window runs what it holds, as [kTermWindowButton].
const kTermWindowSendKey = 'termWindowSendKey';

/// Speech to text for a session here (`s`), by its key or the tab's menu:
/// the main window listens (one terminal of the app at a time) and types
/// what it hears into the session; started where it does not listen,
/// stopped where it does. The window is told with the session's strips
/// (a strip of the kind "dictation").
const kTermWindowDictate = 'termWindowDictate';

/// Files for the server of a session here (`s`): dropped on its terminal
/// (`paths`, as they are on this computer), the image on the clipboard
/// (`image`, a paste here with no text; the clipboard is read by the main
/// window, never here), or files the person picks now (neither). The main
/// window sends them as its own terminal does and answers what to say.
const kTermWindowSendFiles = 'termWindowSendFiles';

/// The most files one drop on a window's terminal sends.
const kTermWindowSendFilesMax = 100;

/// The command window here sends its text (`tab`, `s` the session its
/// person is in, `to` "session" or "tab", `text`): the main window sends
/// it, each line with its Enter, as its own command window does, and
/// answers whether anything went (`sent`) and what to say of it (`say`).
const kTermWindowCommand = 'termWindowCommand';

/// The longest text a window's command window sends at once.
const kTermWindowCommandMax = 65536;

/// What Find looks for here is pinned as a highlight of its session (`s`,
/// `text`, `cs` matches case, `ww` a whole word): the pins are the main
/// window's, which answers why not where it is not pinned ([TermWindowDone]).
const kTermWindowPin = 'termWindowPin';

/// A pin of a session here is unpinned (`s`, `id`).
const kTermWindowUnpin = 'termWindowUnpin';

/// A button of a strip a session shows here was pressed (`s`, `kind`, `id`:
/// [TermWindowStrip]): the main window does it, and answers what the window
/// says of it ([TermWindowDone]).
const kTermWindowStrip = 'termWindowStrip';

/// The terminals' font a step larger (`d` 1), a step smaller (-1) or as it
/// is by default (0): the app's, as the main window's zoom changes it. Every
/// window then shows it ([kTermWindowLook]).
const kTermWindowZoom = 'termWindowZoom';

// ── The main window to a window ─────────────────────────────────────────

/// What a terminal was given ([TermWindowOutput]).
const kTermWindowOutput = 'termWindowOutput';

/// A terminal's screen, for a session that connected (again) since the
/// window opened ([TermWindowAttach]).
const kTermWindowAttach = 'termWindowAttach';

/// The window's tabs and their sessions as they are now ([TermWindowState]).
const kTermWindowState = 'termWindowState';

/// How the window looks now, after a change in the main window's Settings:
/// the terminal settings ([TermWindowLook], `look`), the app's theme
/// (`theme`, `accent`) and its language (`locale`), as a new window's
/// payload carries them.
const kTermWindowLook = 'termWindowLook';

/// The kinds of window, each remembering its own size and place.
enum TermWindowKind {
  /// A tab moved out of the main window.
  moved,

  /// A window opened empty, to open hosts in.
  opened,
}

/// How far a session is, as a window shows it.
enum TermWindowStatus { connecting, connected, disconnected }

/// One button of a session's button bar, as a window draws it: what it does
/// stays with the main window, which runs it by its [id].
class TermWindowButton {
  const TermWindowButton({required this.id, required this.label, this.icon, this.color});

  final String id;

  /// Its label, masked as recording mode masks it in the main window.
  final String label;

  /// Its icon's code point and its colour's index, as the bar keeps them.
  final int? icon;
  final int? color;

  Map<String, Object?> toJson() => {'id': id, 'label': label, 'icon': ?icon, 'color': ?color};

  static TermWindowButton? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'], label = json['label'];
    if (id is! String || label is! String) return null;
    return TermWindowButton(
      id: id,
      label: label,
      icon: json['icon'] is int ? json['icon'] as int : null,
      color: json['color'] is int ? json['color'] as int : null,
    );
  }
}

/// A pinned highlight of a session (what Find pinned there), for a window to
/// mark in the terminal it shows of it and to list above it.
class TermWindowPin {
  const TermWindowPin({
    required this.id,
    required this.text,
    required this.label,
    this.regex = false,
    this.caseSensitive = false,
    this.wholeWord = false,
    this.color = 0,
  });

  final int id;

  /// What it matches: the words, or the regular expression.
  final String text;

  /// [text] as its chip shows it (masked as recording mode masks it in the
  /// main window).
  final String label;
  final bool regex;
  final bool caseSensitive;
  final bool wholeWord;

  /// Its colour's index among the pins' colours.
  final int color;

  Map<String, Object?> toJson() => {
        'id': id,
        'text': text,
        'label': label,
        if (regex) 'regex': true,
        if (caseSensitive) 'cs': true,
        if (wholeWord) 'ww': true,
        'color': color,
      };

  static TermWindowPin? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'], text = json['text'];
    if (id is! int || text is! String) return null;
    return TermWindowPin(
      id: id,
      text: text,
      label: json['label'] is String ? json['label'] as String : text,
      regex: json['regex'] == true,
      caseSensitive: json['cs'] == true,
      wholeWord: json['ww'] == true,
      color: json['color'] is int ? json['color'] as int : 0,
    );
  }
}

/// One highlight rule a session's terminal draws (its host's highlight set,
/// an alert rule's highlight), for a window to draw in the terminal it shows
/// of it: the pattern as the main window compiled it, and its look.
class TermWindowMark {
  const TermWindowMark({
    required this.pattern,
    this.caseSensitive = true,
    this.multiLine = false,
    this.dotAll = false,
    this.unicode = false,
    this.maxLine = 0,
    this.foreground,
    this.background,
    this.bold = false,
    this.underline = false,
    this.reverse = false,
  });

  final String pattern;
  final bool caseSensitive;
  final bool multiLine;
  final bool dotAll;
  final bool unicode;

  /// How much of a line it is matched against; 0 for the most a rule reads.
  final int maxLine;

  /// Its look: a text colour and a colour behind the text (ARGB), bold,
  /// underline, reverse.
  final int? foreground;
  final int? background;
  final bool bold;
  final bool underline;
  final bool reverse;

  Map<String, Object?> toJson() => {
        'p': pattern,
        if (!caseSensitive) 'ci': true,
        if (multiLine) 'ml': true,
        if (dotAll) 'da': true,
        if (unicode) 'u': true,
        if (maxLine > 0) 'max': maxLine,
        'fg': ?foreground,
        'bg': ?background,
        if (bold) 'bold': true,
        if (underline) 'underline': true,
        if (reverse) 'reverse': true,
      };

  static TermWindowMark? fromJson(Object? json) {
    if (json is! Map) return null;
    final p = json['p'];
    if (p is! String || p.isEmpty) return null;
    return TermWindowMark(
      pattern: p,
      caseSensitive: json['ci'] != true,
      multiLine: json['ml'] == true,
      dotAll: json['da'] == true,
      unicode: json['u'] == true,
      maxLine: json['max'] is int ? json['max'] as int : 0,
      foreground: json['fg'] is int ? json['fg'] as int : null,
      background: json['bg'] is int ? json['bg'] as int : null,
      bold: json['bold'] == true,
      underline: json['underline'] == true,
      reverse: json['reverse'] == true,
    );
  }
}

/// A line the main window shows above a session's terminal, as a window
/// draws it: the logon actions as they run and why they stopped. Its words
/// are the main window's (in its language, masked as recording mode masks
/// them there); a press on one of its [actions] is the main window's to do.
class TermWindowStrip {
  const TermWindowStrip({
    required this.kind,
    required this.text,
    this.icon = '',
    this.warning = false,
    this.actions = const [],
    this.progress,
  });

  /// What it is about ("logon"): with an action's id, what a press names.
  final String kind;
  final String text;

  /// Its icon, by name ([termWindowStripIcons] in the window); none where
  /// the window knows no such name.
  final String icon;

  /// Whether it says something went wrong.
  final bool warning;
  final List<TermWindowStripAction> actions;

  /// How far what it tells of is (a file going by ZMODEM), 0 to 1; below 0
  /// where it goes but how far is not known; null for no bar under it.
  final double? progress;

  Map<String, Object?> toJson() => {
        'kind': kind,
        'text': text,
        if (icon.isNotEmpty) 'icon': icon,
        if (warning) 'warning': true,
        if (actions.isNotEmpty) 'actions': [for (final a in actions) a.toJson()],
        'progress': ?progress,
      };

  static TermWindowStrip? fromJson(Object? json) {
    if (json is! Map) return null;
    final kind = json['kind'], text = json['text'];
    if (kind is! String || text is! String) return null;
    return TermWindowStrip(
      kind: kind,
      text: text,
      icon: json['icon'] is String ? json['icon'] as String : '',
      warning: json['warning'] == true,
      actions: [
        if (json['actions'] is List)
          for (final a in json['actions'] as List) ?TermWindowStripAction.fromJson(a),
      ],
      progress: json['progress'] is num ? (json['progress'] as num).toDouble() : null,
    );
  }
}

/// One button of a [TermWindowStrip].
class TermWindowStripAction {
  const TermWindowStripAction(this.id, this.label, {this.quiet = false, this.primary = false, this.danger = false});

  final String id;
  final String label;

  /// A button that is drawn without a frame (Dismiss, Copy details).
  final bool quiet;

  /// The button the strip's question is answered by (Save in Downloads).
  final bool primary;

  /// A button that stops something under way (Cancel).
  final bool danger;

  Map<String, Object?> toJson() => {
        'id': id,
        'label': label,
        if (quiet) 'quiet': true,
        if (primary) 'primary': true,
        if (danger) 'danger': true,
      };

  static TermWindowStripAction? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'], label = json['label'];
    if (id is! String || label is! String) return null;
    return TermWindowStripAction(id, label,
        quiet: json['quiet'] == true, primary: json['primary'] == true, danger: json['danger'] == true);
  }
}

/// What the main window answers a button or a key that sends pressed in a
/// window: one of the window's own actions to do there ([act], a
/// ShortcutAction's name: Find, copy, paste, close its tab, the next tab),
/// or what to say ([say]: why nothing ran, or that a question about it is
/// open in the main window). Neither where it ran and nothing is left to do.
class TermWindowDone {
  const TermWindowDone({this.act, this.say});

  static const none = TermWindowDone();

  final String? act;
  final String? say;

  Map<String, Object?> toJson() => {'act': ?act, 'say': ?say};

  static TermWindowDone fromJson(Object? json) => json is! Map
      ? none
      : TermWindowDone(
          act: json['act'] is String ? json['act'] as String : null,
          say: json['say'] is String ? json['say'] as String : null,
        );
}

/// One session of a window's tabs, as the window shows it.
class TermWindowSession {
  const TermWindowSession({
    required this.id,
    required this.label,
    required this.status,
    this.theme,
    this.bar,
    this.strips = const [],
    this.pins = const [],
    this.marks = const [],
  });

  final String id;

  /// Its name, masked as recording mode masks it in the main window.
  final String label;
  final TermWindowStatus status;

  /// Its terminal's colours ([encodeTerminalTheme]); null for the app's.
  final List<int>? theme;

  /// Its button bar, where one shows (its host's, its group's or the
  /// default bar, as in the main window); null where none does.
  final List<TermWindowButton>? bar;

  /// The lines above its terminal, as the main window would show them.
  final List<TermWindowStrip> strips;

  /// Its pinned highlights, and the highlight rules its terminal draws.
  final List<TermWindowPin> pins;
  final List<TermWindowMark> marks;

  Map<String, Object?> toJson() => {
        'id': id,
        'label': label,
        'status': status.name,
        if (theme != null) 'theme': theme,
        if (bar != null) 'bar': [for (final b in bar!) b.toJson()],
        if (strips.isNotEmpty) 'strips': [for (final s in strips) s.toJson()],
        if (pins.isNotEmpty) 'pins': [for (final p in pins) p.toJson()],
        if (marks.isNotEmpty) 'marks': [for (final m in marks) m.toJson()],
      };

  static TermWindowSession? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    if (id is! String) return null;
    final theme = json['theme'];
    return TermWindowSession(
      id: id,
      label: json['label'] is String ? json['label'] as String : '',
      status: TermWindowStatus.values.asNameMap()[json['status']] ?? TermWindowStatus.disconnected,
      theme: theme is List ? [for (final c in theme) if (c is int) c] : null,
      bar: json['bar'] is List ? [for (final b in json['bar'] as List) ?TermWindowButton.fromJson(b)] : null,
      strips: [
        if (json['strips'] is List)
          for (final s in json['strips'] as List) ?TermWindowStrip.fromJson(s),
      ],
      pins: [
        if (json['pins'] is List)
          for (final p in json['pins'] as List) ?TermWindowPin.fromJson(p),
      ],
      marks: [
        if (json['marks'] is List)
          for (final m in json['marks'] as List) ?TermWindowMark.fromJson(m),
      ],
    );
  }
}

/// One tab of a window: its panes ([PaneNode] json) and its name.
class TermWindowTab {
  const TermWindowTab({required this.id, required this.label, required this.tree});

  final String id;
  final String label;
  final Map<String, dynamic> tree;

  Map<String, Object?> toJson() => {'id': id, 'label': label, 'tree': tree};

  static TermWindowTab? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final tree = json['tree'];
    if (id is! String || tree is! Map<String, dynamic>) return null;
    return TermWindowTab(id: id, label: json['label'] is String ? json['label'] as String : '', tree: tree);
  }
}

/// A window's tabs and their sessions.
class TermWindowState {
  const TermWindowState({this.tabs = const [], this.sessions = const {}, this.locked = false});

  final List<TermWindowTab> tabs;
  final Map<String, TermWindowSession> sessions;

  /// Whether the app is locked (the window covers itself).
  final bool locked;

  Map<String, Object?> toJson() => {
        'tabs': [for (final t in tabs) t.toJson()],
        'sessions': [for (final s in sessions.values) s.toJson()],
        'locked': locked,
      };

  static TermWindowState fromJson(Object? json) {
    if (json is! Map) return const TermWindowState();
    final tabs = json['tabs'];
    final sessions = json['sessions'];
    return TermWindowState(
      tabs: [
        if (tabs is List)
          for (final t in tabs) ?TermWindowTab.fromJson(t),
      ],
      sessions: {
        if (sessions is List)
          for (final s in sessions.map(TermWindowSession.fromJson).nonNulls) s.id: s,
      },
      locked: json['locked'] == true,
    );
  }
}

/// A terminal's screen ([terminalWindowSnapshot]) at its size, and the count
/// of what it had been given then ([seq]): what comes after is sent as
/// [TermWindowOutput]s numbered on from it.
class TermWindowAttach {
  const TermWindowAttach({
    required this.sessionId,
    required this.screen,
    required this.columns,
    required this.rows,
    required this.seq,
  });

  final String sessionId;
  final String screen;
  final int columns;
  final int rows;
  final int seq;

  Map<String, Object?> toJson() => {'s': sessionId, 'screen': screen, 'c': columns, 'r': rows, 'n': seq};

  static TermWindowAttach? fromJson(Object? json) {
    if (json is! Map) return null;
    final s = json['s'], screen = json['screen'], c = json['c'], r = json['r'], n = json['n'];
    if (s is! String || screen is! String || c is! int || r is! int || n is! int) return null;
    return TermWindowAttach(sessionId: s, screen: screen, columns: c, rows: r, seq: n);
  }
}

/// What a session's terminal was given, the [seq]th piece since it opened.
class TermWindowOutput {
  const TermWindowOutput(this.sessionId, this.text, this.seq);

  final String sessionId;
  final String text;
  final int seq;

  Map<String, Object?> toJson() => {'s': sessionId, 'd': text, 'n': seq};

  static TermWindowOutput? fromJson(Object? json) {
    if (json is! Map) return null;
    final s = json['s'], d = json['d'], n = json['n'];
    if (s is! String || d is! String || n is! int) return null;
    return TermWindowOutput(s, d, n);
  }
}

/// A host a window can open, as the main window lists it.
class TermWindowHost {
  const TermWindowHost({required this.id, required this.label, this.detail = '', this.unencrypted = false});

  final String id;
  final String label;
  final String detail;

  /// A Telnet host: what is typed crosses the network as it is, which the
  /// window asks about first, as the main window does.
  final bool unencrypted;

  Map<String, Object?> toJson() =>
      {'id': id, 'label': label, if (detail.isNotEmpty) 'detail': detail, if (unencrypted) 'telnet': true};

  static TermWindowHost? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    if (id is! String) return null;
    return TermWindowHost(
      id: id,
      label: json['label'] is String ? json['label'] as String : '',
      detail: json['detail'] is String ? json['detail'] as String : '',
      unencrypted: json['telnet'] == true,
    );
  }
}

/// [terminal]'s screen for a terminal shown in a window: the screen and the
/// main screen's scrollback under a full-screen program, the modes that
/// change what its keys send, and how its program reads the mouse. Written
/// into an empty terminal of the same size it shows what [terminal] shows.
String terminalWindowSnapshot(Terminal terminal, {int scrollback = kTermWindowScrollback}) {
  final out = StringBuffer(terminalSnapshot(terminal, scrollback: scrollback, mainUnderAlt: true));
  final mouse = switch (terminal.mouseMode) {
    MouseMode.none => null,
    MouseMode.clickOnly => 9,
    MouseMode.upDownScroll => 1000,
    MouseMode.upDownScrollDrag => 1002,
    MouseMode.upDownScrollMove => 1003,
  };
  if (mouse != null) out.write('\x1b[?${mouse}h');
  final report = switch (terminal.mouseReportMode) {
    MouseReportMode.normal => null,
    MouseReportMode.utf => 1005,
    MouseReportMode.sgr => 1006,
    MouseReportMode.urxvt => 1015,
  };
  if (report != null) out.write('\x1b[?${report}h');
  if (terminal.reportFocusMode) out.write('\x1b[?1004h');
  if (terminal.altBufferMouseScrollMode) out.write('\x1b[?1007h');
  return out.toString();
}

/// At most this many lines of scrollback go with a terminal to its window.
const kTermWindowScrollback = 5000;

// ── What was typed ──────────────────────────────────────────────────────

/// [typed] as text for the main window; null for what it cannot carry.
Map<String, Object?>? encodeTyped(TerminalTyped typed) => switch (typed) {
      TypedKey(:final key, :final shift, :final alt, :final ctrl, :final altIsMeta, :final character) => {
          'k': 'key',
          'key': key.name,
          if (shift) 'shift': true,
          if (alt) 'alt': true,
          if (ctrl) 'ctrl': true,
          'meta': ?altIsMeta,
          'ch': ?character,
        },
      TypedChar(:final charCode, :final alt, :final ctrl) => {
          'k': 'char',
          'c': charCode,
          if (alt) 'alt': true,
          if (ctrl) 'ctrl': true,
        },
      TypedText(:final text) => {'k': 'text', 't': text},
      TypedPaste(:final text) => {'k': 'paste', 't': text},
    };

/// What [encodeTyped] wrote; null where it is not one.
TerminalTyped? decodeTyped(Object? json) {
  if (json is! Map) return null;
  switch (json['k']) {
    case 'key':
      final key = TerminalKey.values.asNameMap()[json['key']];
      if (key == null) return null;
      return TypedKey(
        key,
        shift: json['shift'] == true,
        alt: json['alt'] == true,
        ctrl: json['ctrl'] == true,
        altIsMeta: json['meta'] is bool ? json['meta'] as bool : null,
        character: json['ch'] is String ? json['ch'] as String : null,
      );
    case 'char':
      final c = json['c'];
      if (c is! int) return null;
      return TypedChar(c, alt: json['alt'] == true, ctrl: json['ctrl'] == true);
    case 'text':
      final t = json['t'];
      return t is String ? TypedText(t) : null;
    case 'paste':
      final t = json['t'];
      return t is String ? TypedPaste(t) : null;
  }
  return null;
}

// ── How a terminal looks ────────────────────────────────────────────────

/// [theme]'s colours, in order, as numbers.
List<int> encodeTerminalTheme(TerminalTheme theme) => [
      for (final c in [
        theme.cursor, theme.selection, theme.foreground, theme.background, theme.black, theme.white, theme.red,
        theme.green, theme.yellow, theme.blue, theme.magenta, theme.cyan, theme.brightBlack, theme.brightRed,
        theme.brightGreen, theme.brightYellow, theme.brightBlue, theme.brightMagenta, theme.brightCyan,
        theme.brightWhite, theme.searchHitBackground, theme.searchHitBackgroundCurrent, theme.searchHitForeground,
      ])
        c.toARGB32(),
    ];

/// What [encodeTerminalTheme] wrote; null where it is not that.
TerminalTheme? decodeTerminalTheme(List<int>? colors) {
  if (colors == null || colors.length != 23) return null;
  final c = [for (final v in colors) Color(v)];
  return TerminalTheme(
    cursor: c[0],
    selection: c[1],
    foreground: c[2],
    background: c[3],
    black: c[4],
    white: c[5],
    red: c[6],
    green: c[7],
    yellow: c[8],
    blue: c[9],
    magenta: c[10],
    cyan: c[11],
    brightBlack: c[12],
    brightRed: c[13],
    brightGreen: c[14],
    brightYellow: c[15],
    brightBlue: c[16],
    brightMagenta: c[17],
    brightCyan: c[18],
    brightWhite: c[19],
    searchHitBackground: c[20],
    searchHitBackgroundCurrent: c[21],
    searchHitForeground: c[22],
  );
}

/// The terminal settings a window is handed as it opens: it has none of its
/// own (they are in the profile's database).
class TermWindowLook {
  const TermWindowLook({
    this.fontSize = 14,
    this.fontFamily = 'JetBrainsMono',
    this.fontFallback = const [],
    this.ligatures = false,
    this.cursor = 'block',
    this.cursorBlink = false,
    this.cursorHidden = false,
    this.cursorHiddenWhileOutput = false,
    this.margin = 4,
    this.copyOnSelect = true,
    this.rightClickPaste = true,
    this.middleClickPaste = false,
    this.dangerGuard = true,
    this.altIsMeta = false,
    this.scrollback = 10000,
    this.shortcuts,
    this.sendKeys = const [],
    this.voice = false,
  });

  final double fontSize;
  final String fontFamily;
  final List<String> fontFallback;
  final bool ligatures;

  /// [TerminalCursorType]'s name.
  final String cursor;
  final bool cursorBlink;
  final bool cursorHidden;
  final bool cursorHiddenWhileOutput;
  final double margin;
  final bool copyOnSelect;
  final bool rightClickPaste;
  final bool middleClickPaste;

  /// Whether a paste that looks dangerous is asked about.
  final bool dangerGuard;
  final bool altIsMeta;
  final int scrollback;

  /// The keys Settings binds (shortcut_overrides as kept).
  final String? shortcuts;

  /// The keys that send (each a ShortcutKey as kept): the keys alone. What
  /// each types or runs stays with the main window (a text can hold
  /// anything), which is told the key ([kTermWindowSendKey]).
  final List<Map<String, dynamic>> sendKeys;

  /// Whether this computer has something to listen with: speech to text is
  /// offered only then (never on Linux).
  final bool voice;

  TerminalStyle get style => TerminalStyle(
        fontSize: fontSize,
        fontFamily: fontFamily,
        fontFamilyFallback: fontFallback,
        enableLigatures: ligatures,
      );

  TerminalCursorType get cursorType =>
      TerminalCursorType.values.asNameMap()[cursor] ?? TerminalCursorType.block;

  Map<String, Object?> toJson() => {
        'fontSize': fontSize,
        'fontFamily': fontFamily,
        'fontFallback': fontFallback,
        'ligatures': ligatures,
        'cursor': cursor,
        'cursorBlink': cursorBlink,
        'cursorHidden': cursorHidden,
        'cursorHiddenWhileOutput': cursorHiddenWhileOutput,
        'margin': margin,
        'copyOnSelect': copyOnSelect,
        'rightClickPaste': rightClickPaste,
        'middleClickPaste': middleClickPaste,
        'dangerGuard': dangerGuard,
        'altIsMeta': altIsMeta,
        'scrollback': scrollback,
        'shortcuts': ?shortcuts,
        if (sendKeys.isNotEmpty) 'sendKeys': sendKeys,
        if (voice) 'voice': true,
      };

  static TermWindowLook fromJson(Object? json) {
    if (json is! Map) return const TermWindowLook();
    T read<T>(String key, T orElse) => json[key] is T ? json[key] as T : orElse;
    final fallback = json['fontFallback'];
    return TermWindowLook(
      fontSize: (json['fontSize'] is num) ? (json['fontSize'] as num).toDouble() : 14,
      fontFamily: read('fontFamily', 'JetBrainsMono'),
      fontFallback: [if (fallback is List) for (final f in fallback) if (f is String) f],
      ligatures: read('ligatures', false),
      cursor: read('cursor', 'block'),
      cursorBlink: read('cursorBlink', false),
      cursorHidden: read('cursorHidden', false),
      cursorHiddenWhileOutput: read('cursorHiddenWhileOutput', false),
      margin: (json['margin'] is num) ? (json['margin'] as num).toDouble() : 4,
      copyOnSelect: read('copyOnSelect', true),
      rightClickPaste: read('rightClickPaste', true),
      middleClickPaste: read('middleClickPaste', false),
      dangerGuard: read('dangerGuard', true),
      altIsMeta: read('altIsMeta', false),
      scrollback: read('scrollback', 10000),
      shortcuts: json['shortcuts'] is String ? json['shortcuts'] as String : null,
      sendKeys: [
        if (json['sendKeys'] is List)
          for (final k in json['sendKeys'] as List)
            if (k is Map) k.cast<String, dynamic>(),
      ],
      voice: json['voice'] == true,
    );
  }
}
