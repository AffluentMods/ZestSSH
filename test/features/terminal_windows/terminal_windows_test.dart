// Terminals in windows of their own, the main window's side, with the app's
// windows played: a tab moved out keeps its sessions (nothing reconnects),
// the window is handed each terminal's screen and then what the terminal is
// given, in order, what its person types goes into the session's own
// terminal, and the tab comes back when asked, when the window is closed,
// and never twice. A window speaks only for the sessions it shows.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Axis;
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/terminal_windows/move_to_window.dart' show restoreTabsToWindows;
import 'package:zestssh/features/terminal_windows/terminal_window_protocol.dart';
import 'package:zestssh/features/terminal_windows/terminal_windows.dart';
import 'package:zestssh/models/pane_tree.dart';
import 'package:zestssh/models/work_tab.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_service.dart';

import '../screens/window/fake_window_backend.dart';

class _Shell extends ShellService {
  @override
  Future<void> connect() async {}
  @override
  Future<void> disconnect() async {}
  @override
  Stream<Uint8List> get stdout => const Stream.empty();
  @override
  Stream<Uint8List> get stderr => const Stream.empty();
  @override
  void write(Uint8List data) {}
  @override
  void resize(int width, int height) {}
  @override
  bool get isConnected => true;
  @override
  Stream<bool> get connectionState => const Stream.empty();
  @override
  bool get exitedCleanly => false;
  @override
  bool get isEncryptedSsh => true;
}

/// The main window's sessions and tabs, played.
class _Host implements TerminalWindowsHost {
  final Map<String, SessionState> _sessions = {};
  final List<WorkTab> tabs = [];
  final Set<String> away = {};
  final typed = <(String, TerminalTyped)>[];
  final sent = <(String, String)>[];
  final ended = <String>[];
  final reconnected = <String>[];
  final returned = <WorkTab>[];
  bool isLocked = false;
  String? frames;
  final _listeners = <VoidCallback>[];
  ({String? sessionId, String? refusal}) Function(String id)? opens;

  Terminal open(String id, {String label = 'web-01', SessionStatus status = SessionStatus.connected}) {
    final terminal = Terminal(maxLines: 1000)..resize(40, 6);
    _sessions[id] = SessionState(
      status: status,
      connectionId: 'c-$id',
      connectionLabel: label,
      session: TerminalSession(id: id, connectionId: 'c-$id', terminal: terminal, shell: _Shell(), startedAt: DateTime(2026)),
    );
    _changed();
    return terminal;
  }

  void drop(String id) {
    final s = _sessions[id]!;
    _sessions[id] = SessionState(status: SessionStatus.disconnected, connectionId: s.connectionId, connectionLabel: s.connectionLabel);
    _changed();
  }

  void remove(String id) {
    _sessions.remove(id);
    _changed();
  }

  void _changed() {
    for (final l in List.of(_listeners)) {
      l();
    }
  }

  WorkTab tab(String id, List<String> sessions) {
    final PaneNode tree = sessions.length == 1
        ? PaneLeaf.single(sessionId: sessions.single)
        : PaneSplit(first: PaneLeaf.single(sessionId: sessions[0]), second: PaneLeaf.single(sessionId: sessions[1]), axis: Axis.horizontal);
    final t = WorkTab(id: id, paneTree: tree);
    tabs.add(t);
    return t;
  }

  @override
  Map<String, SessionState> get sessions => Map.unmodifiable(_sessions);

  @override
  VoidCallback listenSessions(VoidCallback onChange) {
    _listeners.add(onChange);
    return () => _listeners.remove(onChange);
  }

  @override
  bool get locked => isLocked;

  @override
  bool movable(String tabId) => tabs.any((t) => t.id == tabId);

  @override
  WorkTab? takeTab(String tabId) {
    final i = tabs.indexWhere((t) => t.id == tabId);
    return i < 0 ? null : tabs.removeAt(i);
  }

  @override
  void returnTab(WorkTab tab) {
    returned.add(tab);
    tabs.add(tab);
  }

  @override
  void setAway(Iterable<String> ids, bool isAway) => isAway ? away.addAll(ids) : away.removeAll(ids);

  @override
  bool type(String sessionId, TerminalTyped t) {
    typed.add((sessionId, t));
    return true;
  }

  @override
  bool send(String sessionId, Uint8List bytes) {
    sent.add((sessionId, utf8.decode(bytes)));
    return true;
  }

  @override
  void resize(String sessionId, int columns, int rows) => _sessions[sessionId]?.session?.terminal.resize(columns, rows);

  @override
  Future<void> endSessions(List<String> ids) async {
    ended.addAll(ids);
    for (final id in ids) {
      _sessions.remove(id);
    }
    _changed();
  }

  @override
  void reconnect(String sessionId) => reconnected.add(sessionId);

  /// The hosts a window is offered (the terminals' protocols alone).
  List<TermWindowHost> offered = const [TermWindowHost(id: 'h1', label: 'web-01', detail: '10.0.0.5')];

  @override
  List<TermWindowHost> hosts() => offered;

  @override
  Future<({String? sessionId, String? refusal})> openHost(String connectionId) async =>
      opens?.call(connectionId) ?? (sessionId: null, refusal: 'no');

  TermWindowLook theLook = const TermWindowLook(fontSize: 15, copyOnSelect: false);
  Map<String, Object?> theApp = {'locale': 'en'};
  final themes = <String, List<int>>{};
  final lookListeners = <VoidCallback>[];

  /// Something of Settings changed in the main window.
  void settingsChanged({TermWindowLook? look, Map<String, Object?>? app}) {
    theLook = look ?? theLook;
    theApp = app ?? theApp;
    for (final l in List.of(lookListeners)) {
      l();
    }
  }

  @override
  TermWindowLook look() => theLook;

  @override
  Map<String, Object?> appLook() => theApp;

  @override
  VoidCallback listenLook(VoidCallback onChange) {
    lookListeners.add(onChange);
    return () => lookListeners.remove(onChange);
  }

  @override
  List<int>? themeOf(String? connectionId) => themes[connectionId];

  @override
  String labelOf(SessionState s) => s.connectionLabel;

  @override
  String nameOf(String text) => text;

  @override
  void dangerGuardOff() {}

  final bars = <String, List<TermWindowButton>>{};
  final shownListeners = <VoidCallback>[];
  final pressed = <(String, Object)>[];
  TermWindowDone answer = TermWindowDone.none;

  /// A bar changed in the main window.
  void shownChanged() {
    for (final l in List.of(shownListeners)) {
      l();
    }
  }

  @override
  List<TermWindowButton>? barOf(String sessionId) => bars[sessionId];

  @override
  VoidCallback listenShown(VoidCallback onChange) {
    shownListeners.add(onChange);
    return () => shownListeners.remove(onChange);
  }

  @override
  Future<TermWindowDone> pressButton(String sessionId, String buttonId) async {
    pressed.add((sessionId, buttonId));
    return answer;
  }

  @override
  Future<TermWindowDone> pressSendKey(String sessionId, Map<String, dynamic> key) async {
    pressed.add((sessionId, key));
    return answer;
  }

  final strips = <String, List<TermWindowStrip>>{};
  final stripPressed = <(String, String, String)>[];

  @override
  List<TermWindowStrip> stripsOf(String sessionId) => strips[sessionId] ?? const [];

  @override
  Future<TermWindowDone> stripAction(String sessionId, String kind, String id,
      {Future<void> Function()? toMain}) async {
    stripPressed.add((sessionId, kind, id));
    // (As the app's host does for a yes to tmux: the tab back first.)
    if (kind == 'tmux' && id == 'yes') await toMain?.call();
    return answer;
  }

  final pins = <String, List<TermWindowPin>>{};
  final marks = <String, List<TermWindowMark>>{};
  final pinned = <(String, String, bool, bool)>[];
  final unpinned = <(String, int)>[];

  @override
  List<TermWindowPin> pinsOf(String sessionId) => pins[sessionId] ?? const [];

  @override
  List<TermWindowMark> marksOf(String sessionId) => marks[sessionId] ?? const [];

  @override
  TermWindowDone pin(String sessionId, String text, {required bool caseSensitive, required bool wholeWord}) {
    pinned.add((sessionId, text, caseSensitive, wholeWord));
    return answer;
  }

  @override
  void unpin(String sessionId, int pinId) => unpinned.add((sessionId, pinId));

  final commands = <(List<String>, String)>[];
  ({bool sent, String? say}) commandAnswer = (sent: true, say: null);

  @override
  Future<({bool sent, String? say})> sendCommand(List<String> sessionIds, String text) async {
    commands.add((sessionIds, text));
    return commandAnswer;
  }

  final dictated = <String>[];

  @override
  Future<TermWindowDone> dictate(String sessionId) async {
    dictated.add(sessionId);
    return answer;
  }

  final filesSent = <(String, List<String>?, bool)>[];

  @override
  Future<TermWindowDone> sendFiles(String sessionId, {List<String>? paths, bool image = false}) async {
    filesSent.add((sessionId, paths, image));
    return answer;
  }

  final zoomed = <int>[];

  @override
  void zoom(int step) => zoomed.add(step);

  @override
  String? readFrames() => frames;

  @override
  void writeFrames(String json) => frames = json;
}

/// A backend whose next answer to which windows are open can be held: the system's answer as it was when
/// asked, given later.
class _HeldBackend extends FakeWindowBackend {
  bool holdNext = false;
  Completer<void>? held;

  @override
  Future<List<int>> windowIds() async {
    if (!holdNext) return super.windowIds();
    holdNext = false;
    final asked = await super.windowIds();
    final c = held = Completer<void>();
    await c.future;
    return asked;
  }
}

class _Rig {
  final host = _Host();
  final backend = FakeWindowBackend();
  late final windows = TerminalWindows(backend: backend, watchEvery: const Duration(milliseconds: 30))..host = host;

  /// What window [id] was sent by [method], decoded, in order.
  List<Map<String, dynamic>> sentTo(int id, String method) => [
        for (final (to, m, args) in backend.calls)
          if (to == id && m == method) jsonDecode(args as String) as Map<String, dynamic>,
      ];

  Future<Map<String, dynamic>> init(int id) async =>
      jsonDecode(await windows.handle(kTermWindowInit, null, id) as String) as Map<String, dynamic>;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a tab moved to a new window: out of the main window, its sessions kept, the window named by no host', () async {
    final r = _Rig();
    r.host.open('s1', label: 'prod-db-01');
    r.host.tab('t1', ['s1']);
    final id = await r.windows.moveTab('t1');
    expect(id, isNotNull);
    expect(r.host.tabs, isEmpty, reason: 'out of the main window');
    expect(r.host.away, {'s1'});
    expect(r.host.sessions['s1']!.status, SessionStatus.connected, reason: 'the session goes on');
    final payload = r.backend.payloads[id]!;
    expect(payload['type'], kTerminalWindowType);
    expect(payload['kind'], 'moved');
    expect(TermWindowLook.fromJson(payload['look']).fontSize, 15);
    expect(jsonEncode(payload).contains('prod-db-01'), isFalse, reason: 'nothing names the host');
    final (frame, title) = r.backend.placed[id]!;
    expect(title, 'ZestSSH - Window 2');
    expect(frame.size, TerminalWindows.openSize);
    expect(r.windows.windowOf('s1'), id);
    expect(r.windows.shown.value, {'s1'});
    await r.windows.closeAll();
  });

  // A window was told how it looks as it opened and never again: a change
  // of font, theme, key or language showed only in the next window opened.
  test('a change in Settings reaches an open window: how it looks now, once for a moment\'s changes, only where it differs',
      () async {
    final r = _Rig();
    r.host.open('s1');
    r.host.tab('t1', ['s1']);
    final id = (await r.windows.moveTab('t1'))!;
    // Nothing goes to a window before it asks for what it shows; what it is
    // answered then is how it looks now, not what its payload held.
    r.host.settingsChanged(look: const TermWindowLook(fontSize: 18));
    await pumpEventQueue();
    expect(r.sentTo(id, kTermWindowLook), isEmpty);
    final init = await r.init(id);
    expect(TermWindowLook.fromJson((init['look'] as Map)['look']).fontSize, 18);
    r.host.settingsChanged();
    await pumpEventQueue();
    expect(r.sentTo(id, kTermWindowLook), isEmpty, reason: 'it has that look already');

    r.host.settingsChanged(look: const TermWindowLook(fontSize: 20));
    r.host.settingsChanged(look: const TermWindowLook(fontSize: 21), app: {'locale': 'de', 'accent': 7});
    await pumpEventQueue();
    final looks = r.sentTo(id, kTermWindowLook);
    expect(looks, hasLength(1), reason: 'once for the changes of a moment');
    expect(TermWindowLook.fromJson(looks.single['look']).fontSize, 21);
    expect(looks.single['locale'], 'de');
    expect(looks.single['accent'], 7);
    r.host.settingsChanged();
    await pumpEventQueue();
    expect(r.sentTo(id, kTermWindowLook), hasLength(1), reason: 'nothing it shows changed');

    // A host's own terminal colours are in what the window shows of it.
    r.host.themes['c-s1'] = [1, 2, 3];
    r.host.settingsChanged();
    await pumpEventQueue();
    expect(TermWindowState.fromJson(r.sentTo(id, kTermWindowState).last).sessions['s1']!.theme, [1, 2, 3]);

    // A second window is told too; with no window open nobody listens.
    final other = (await r.windows.openWindow())!;
    await r.init(other);
    r.host.settingsChanged(look: const TermWindowLook(fontSize: 9));
    await pumpEventQueue();
    expect(TermWindowLook.fromJson(r.sentTo(other, kTermWindowLook).single['look']).fontSize, 9);
    expect(r.sentTo(id, kTermWindowLook), hasLength(2));
    await r.windows.closeAll();
    expect(r.host.lookListeners, isEmpty);
  });

  test('a session\'s button bar goes with what the window shows of it; a press and a key that sends are the main '
      'window\'s to run, only for a session that window shows and never while locked', () async {
    final r = _Rig();
    r.host.open('s1');
    r.host.open('s2');
    r.host.tab('t1', ['s1']);
    r.host.tab('t2', ['s2']);
    r.host.bars['s1'] = const [TermWindowButton(id: 'b1', label: 'Deploy', icon: 0xe800, color: 2)];
    final id = (await r.windows.moveTab('t1'))!;
    final other = (await r.windows.moveTab('t2'))!;
    final init = await r.init(id);
    await r.init(other);
    final bar = TermWindowState.fromJson(init['state']).sessions['s1']!.bar!;
    expect((bar.single.id, bar.single.label, bar.single.icon, bar.single.color), ('b1', 'Deploy', 0xe800, 2));
    expect(TermWindowState.fromJson(r.sentTo(other, kTermWindowState).lastOrNull ?? const {}).sessions['s2']?.bar, isNull);

    // The bar changed in the main window: the window is told.
    r.host.bars['s1'] = const [TermWindowButton(id: 'b1', label: 'Deploy'), TermWindowButton(id: 'b2', label: 'Logs')];
    r.host.shownChanged();
    expect(TermWindowState.fromJson(r.sentTo(id, kTermWindowState).last).sessions['s1']!.bar!.map((b) => b.id), ['b1', 'b2']);

    // A press: run by the main window, and what it answers goes back.
    r.host.answer = const TermWindowDone(act: 'findInTerminal');
    var answer = await r.windows.handle(kTermWindowButton, jsonEncode({'s': 's1', 'id': 'b2'}), id);
    expect(r.host.pressed, [('s1', 'b2')]);
    expect(TermWindowDone.fromJson(jsonDecode(answer as String)).act, 'findInTerminal');
    r.host.answer = const TermWindowDone(say: 'A question about this is open in the main window.');
    final key = {'keyId': 0x10000080a, 'ctrl': true};
    answer = await r.windows.handle(kTermWindowSendKey, jsonEncode({'s': 's1', 'key': key}), id);
    expect(r.host.pressed.last.$1, 's1');
    expect(r.host.pressed.last.$2, key);
    expect(TermWindowDone.fromJson(jsonDecode(answer as String)).say, contains('main window'));

    // Another window does not press for a session it does not show; what is
    // no button or no key presses nothing; nor anything while locked.
    final before = r.host.pressed.length;
    expect(await r.windows.handle(kTermWindowButton, jsonEncode({'s': 's1', 'id': 'b1'}), other), '');
    expect(await r.windows.handle(kTermWindowSendKey, jsonEncode({'s': 's1', 'key': key}), other), '');
    expect(await r.windows.handle(kTermWindowButton, jsonEncode({'s': 's1', 'id': 7}), id), '');
    expect(await r.windows.handle(kTermWindowSendKey, jsonEncode({'s': 's1', 'key': 'F9'}), id), '');
    r.host.isLocked = true;
    expect(await r.windows.handle(kTermWindowButton, jsonEncode({'s': 's1', 'id': 'b1'}), id), '');
    expect(await r.windows.handle(kTermWindowSendKey, jsonEncode({'s': 's1', 'key': key}), id), '');
    expect(r.host.pressed, hasLength(before));
    await r.windows.closeAll();
    expect(r.host.shownListeners, isEmpty);
  });

  test('the lines above a session\'s terminal (its logon actions as they run) go with what the window shows of it; '
      'a press on one is the main window\'s to do, only for a session that window shows and never while locked',
      () async {
    final r = _Rig();
    r.host.open('s1');
    r.host.open('s2');
    r.host.tab('t1', ['s1']);
    r.host.tab('t2', ['s2']);
    final id = (await r.windows.moveTab('t1'))!;
    final other = (await r.windows.moveTab('t2'))!;
    expect(TermWindowState.fromJson((await r.init(id))['state']).sessions['s1']!.strips, isEmpty);
    await r.init(other);

    r.host.strips['s1'] = const [
      TermWindowStrip(
        kind: 'logon',
        text: "Waiting for 'Password:' (12 s)",
        icon: 'hourglass',
        actions: [TermWindowStripAction('stop', 'Stop')],
      ),
    ];
    r.host.shownChanged();
    var strip = TermWindowState.fromJson(r.sentTo(id, kTermWindowState).last).sessions['s1']!.strips.single;
    expect((strip.kind, strip.text, strip.icon, strip.warning), ('logon', "Waiting for 'Password:' (12 s)", 'hourglass', false));
    expect((strip.actions.single.id, strip.actions.single.label, strip.actions.single.quiet), ('stop', 'Stop', false));
    r.host.strips['s1'] = const [
      TermWindowStrip(
        kind: 'logon',
        text: 'Stopped',
        icon: 'warning',
        warning: true,
        actions: [TermWindowStripAction('details', 'Copy details', quiet: true), TermWindowStripAction('again', 'Run again')],
      ),
    ];
    r.host.shownChanged();
    strip = TermWindowState.fromJson(r.sentTo(id, kTermWindowState).last).sessions['s1']!.strips.single;
    expect((strip.warning, strip.actions.first.quiet, strip.actions.last.id), (true, true, 'again'));

    r.host.answer = const TermWindowDone(say: 'Copied');
    final answer = await r.windows.handle(kTermWindowStrip, jsonEncode({'s': 's1', 'kind': 'logon', 'id': 'details'}), id);
    expect(r.host.stripPressed, [('s1', 'logon', 'details')]);
    expect(TermWindowDone.fromJson(jsonDecode(answer as String)).say, 'Copied');

    expect(await r.windows.handle(kTermWindowStrip, jsonEncode({'s': 's1', 'kind': 'logon', 'id': 'again'}), other), '');
    expect(await r.windows.handle(kTermWindowStrip, jsonEncode({'s': 's1', 'kind': 'logon'}), id), '');
    expect(await r.windows.handle(kTermWindowStrip, jsonEncode({'s': 's1', 'kind': 7, 'id': 'again'}), id), '');
    r.host.isLocked = true;
    expect(await r.windows.handle(kTermWindowStrip, jsonEncode({'s': 's1', 'kind': 'logon', 'id': 'again'}), id), '');
    expect(r.host.stripPressed, hasLength(1));
    await r.windows.closeAll();
  });

  test('a session\'s highlights go with what the window shows of it: its pins and the rules its terminal draws; '
      'pinning and unpinning from a window are the main window\'s, for a session that window shows, never locked',
      () async {
    final r = _Rig();
    r.host.open('s1');
    r.host.open('s2');
    r.host.tab('t1', ['s1']);
    r.host.tab('t2', ['s2']);
    r.host.pins['s1'] = const [
      TermWindowPin(id: 4, text: 'error', label: 'error', caseSensitive: true, color: 2),
      TermWindowPin(id: 5, text: r'\d+ ms', label: '***', regex: true, wholeWord: true, color: 0),
    ];
    r.host.marks['s1'] = const [
      TermWindowMark(pattern: 'WARN', caseSensitive: false, maxLine: 512, background: 0xFFFFCC00, bold: true),
      TermWindowMark(pattern: '^fatal', multiLine: true, dotAll: true, foreground: 0xFFFF0000, underline: true, reverse: true),
    ];
    final id = (await r.windows.moveTab('t1'))!;
    final other = (await r.windows.moveTab('t2'))!;
    final s1 = TermWindowState.fromJson((await r.init(id))['state']).sessions['s1']!;
    await r.init(other);
    expect(s1.pins.map((p) => (p.id, p.text, p.label, p.regex, p.caseSensitive, p.wholeWord, p.color)), [
      (4, 'error', 'error', false, true, false, 2),
      (5, r'\d+ ms', '***', true, false, true, 0),
    ]);
    expect(
        s1.marks.map((m) => (m.pattern, m.caseSensitive, m.multiLine, m.dotAll, m.maxLine, m.foreground, m.background)), [
      ('WARN', false, false, false, 512, null, 0xFFFFCC00),
      ('^fatal', true, true, true, 0, 0xFFFF0000, null),
    ]);
    expect(s1.marks.map((m) => (m.bold, m.underline, m.reverse)), [(true, false, false), (false, true, true)]);

    // A pin taken away in the main window: the window is told.
    r.host.pins['s1'] = const [TermWindowPin(id: 5, text: r'\d+ ms', label: '***', regex: true)];
    r.host.shownChanged();
    expect(TermWindowState.fromJson(r.sentTo(id, kTermWindowState).last).sessions['s1']!.pins.map((p) => p.id), [5]);

    // Find's Pin as highlight in the window, and a chip's x.
    r.host.answer = const TermWindowDone(say: 'That is pinned already.');
    final answer = await r.windows
        .handle(kTermWindowPin, jsonEncode({'s': 's1', 'text': 'needle', 'cs': true, 'ww': false}), id);
    expect(r.host.pinned, [('s1', 'needle', true, false)]);
    expect(TermWindowDone.fromJson(jsonDecode(answer as String)).say, 'That is pinned already.');
    await r.windows.handle(kTermWindowUnpin, jsonEncode({'s': 's1', 'id': 5}), id);
    expect(r.host.unpinned, [('s1', 5)]);

    expect(await r.windows.handle(kTermWindowPin, jsonEncode({'s': 's1', 'text': 'x'}), other), '');
    await r.windows.handle(kTermWindowUnpin, jsonEncode({'s': 's1', 'id': 5}), other);
    expect(await r.windows.handle(kTermWindowPin, jsonEncode({'s': 's1', 'text': 7}), id), '');
    await r.windows.handle(kTermWindowUnpin, jsonEncode({'s': 's1', 'id': '5'}), id);
    r.host.isLocked = true;
    expect(await r.windows.handle(kTermWindowPin, jsonEncode({'s': 's1', 'text': 'x'}), id), '');
    await r.windows.handle(kTermWindowUnpin, jsonEncode({'s': 's1', 'id': 5}), id);
    expect((r.host.pinned.length, r.host.unpinned.length), (1, 1));
    await r.windows.closeAll();
  });

  test('the command window of a window: its text is the main window\'s to send, to the session its person is in or '
      'to every terminal of its tab, only into a tab that window shows and never while locked', () async {
    final r = _Rig();
    r.host.open('s1');
    r.host.open('s2');
    r.host.open('s3');
    r.host.tab('t1', ['s1', 's2']);
    r.host.tab('t3', ['s3']);
    final id = (await r.windows.moveTab('t1'))!;
    final other = (await r.windows.moveTab('t3'))!;
    await r.init(id);
    await r.init(other);
    Future<Object?> send(Map<String, Object?> args, {int? from}) =>
        r.windows.handle(kTermWindowCommand, jsonEncode(args), from ?? id);

    var answer = await send({'tab': 't1', 's': 's2', 'to': 'session', 'text': 'uptime\nwhoami'});
    expect(r.host.commands.single.$1, ['s2']);
    expect(r.host.commands.single.$2, 'uptime\nwhoami');
    expect(jsonDecode(answer as String), {'sent': true});
    r.host.commandAnswer = (sent: false, say: 'Not sent to web-01: not connected');
    answer = await send({'tab': 't1', 's': 's1', 'to': 'tab', 'text': 'date'});
    expect(r.host.commands.last.$1, ['s1', 's2'], reason: 'every terminal of the tab');
    expect(jsonDecode(answer as String), {'sent': false, 'say': 'Not sent to web-01: not connected'});
    await send({'tab': 't1', 's': 's1', 'text': 'date'});
    expect(r.host.commands.last.$1, ['s1'], reason: 'the session alone where it does not say');

    final before = r.host.commands.length;
    // Another window's tab, a session of another tab, no text, too much text, locked.
    expect(await send({'tab': 't1', 's': 's3', 'to': 'tab', 'text': 'x'}, from: other), '');
    expect(await send({'tab': 't3', 's': 's1', 'to': 'tab', 'text': 'x'}), '');
    expect(await send({'tab': 't3', 's': 's3', 'to': 'tab', 'text': 'x'}), '');
    // (A second tab of the same window: not for a session of its other tab.)
    r.host.open('s4');
    r.host.tab('t4', ['s4']);
    await r.windows.moveTab('t4', to: id);
    expect(await send({'tab': 't4', 's': 's1', 'to': 'tab', 'text': 'x'}), '');
    expect(await send({'tab': 't1', 's': 's1', 'to': 'tab', 'text': '  \n '}), '');
    expect(await send({'tab': 't1', 's': 's1', 'to': 'tab', 'text': 7}), '');
    expect(await send({'tab': 't1', 's': 's1', 'to': 'tab', 'text': 'x' * (kTermWindowCommandMax + 1)}), '');
    r.host.isLocked = true;
    expect(await send({'tab': 't1', 's': 's1', 'to': 'session', 'text': 'x'}), '');
    expect(r.host.commands, hasLength(before));
    await r.windows.closeAll();
  });

  test('files for a session\'s server from a window (dropped, an image pasted, picked) are the main window\'s to '
      'send, for a session that window shows and never while locked; ZMODEM\'s line goes as a strip with its bar',
      () async {
    final r = _Rig();
    r.host.open('s1');
    r.host.open('s2');
    r.host.tab('t1', ['s1']);
    r.host.tab('t2', ['s2']);
    final id = (await r.windows.moveTab('t1'))!;
    final other = (await r.windows.moveTab('t2'))!;
    await r.init(id);
    await r.init(other);
    Future<Object?> send(Map<String, Object?> args, {int? from}) =>
        r.windows.handle(kTermWindowSendFiles, jsonEncode(args), from ?? id);

    r.host.answer = const TermWindowDone(say: 'notes.txt was not sent to the server.');
    final answer = await send({'s': 's1', 'paths': [r'C:\Users\me\notes.txt', '/tmp/b c.png']});
    expect(r.host.filesSent.single.$1, 's1');
    expect(r.host.filesSent.single.$2, [r'C:\Users\me\notes.txt', '/tmp/b c.png']);
    expect(r.host.filesSent.single.$3, isFalse);
    expect(TermWindowDone.fromJson(jsonDecode(answer as String)).say, 'notes.txt was not sent to the server.');
    await send({'s': 's1', 'image': true});
    expect((r.host.filesSent.last.$2, r.host.filesSent.last.$3), (null, true));
    await send({'s': 's1'});
    expect((r.host.filesSent.last.$2, r.host.filesSent.last.$3), (null, false), reason: 'picked in the main window');
    // (Dropped paths are no pasted image, whatever else is said.)
    await send({'s': 's1', 'paths': ['/a'], 'image': true});
    expect(r.host.filesSent.last.$3, isFalse);

    final before = r.host.filesSent.length;
    expect(await send({'s': 's1', 'paths': ['/a']}, from: other), '');
    expect(await send({'s': 's1', 'paths': []}), '');
    expect(await send({'s': 's1', 'paths': '/a'}), '');
    expect(await send({'s': 's1', 'paths': ['/a', 7]}), '');
    expect(await send({'s': 's1', 'paths': ['/a', '']}), '');
    expect(await send({'s': 's1', 'paths': ['/a\x00b']}), '');
    expect(await send({'s': 's1', 'paths': [for (var i = 0; i <= kTermWindowSendFilesMax; i++) '/f$i']}), '');
    r.host.isLocked = true;
    expect(await send({'s': 's1', 'paths': ['/a']}), '');
    expect(r.host.filesSent, hasLength(before));
    r.host.isLocked = false;

    // Speech to text for a session of the window: the main window's to start and stop.
    r.host.answer = const TermWindowDone(say: 'Speech to text is not available here.');
    final heard = await r.windows.handle(kTermWindowDictate, jsonEncode({'s': 's1'}), id);
    expect(r.host.dictated, ['s1']);
    expect(TermWindowDone.fromJson(jsonDecode(heard as String)).say, 'Speech to text is not available here.');
    expect(await r.windows.handle(kTermWindowDictate, jsonEncode({'s': 's1'}), other), '');
    r.host.isLocked = true;
    expect(await r.windows.handle(kTermWindowDictate, jsonEncode({'s': 's1'}), id), '');
    r.host.isLocked = false;
    expect(r.host.dictated, hasLength(1));

    // ZMODEM's line: how far the file is, and which button answers, which stops.
    r.host.strips['s1'] = const [
      TermWindowStrip(kind: 'zmodem', text: 'Receiving a.bin', icon: 'download', progress: 0.25, actions: [
        TermWindowStripAction('cancel', 'Cancel', danger: true),
        TermWindowStripAction('save', 'Save in Downloads', primary: true),
      ]),
    ];
    r.host.shownChanged();
    final strip = TermWindowState.fromJson(r.sentTo(id, kTermWindowState).last).sessions['s1']!.strips.single;
    expect((strip.kind, strip.progress, strip.icon), ('zmodem', 0.25, 'download'));
    expect(strip.actions.map((a) => (a.id, a.danger, a.primary, a.quiet)), [
      ('cancel', true, false, false),
      ('save', false, true, false),
    ]);
    await r.windows.closeAll();
  });

  test('the tabs in windows are named with their window\'s number, for what is kept at the close; at the next start '
      'they go back to windows of their own, those that shared one together', () async {
    final r = _Rig();
    for (final s in ['s1', 's2', 's3', 's4']) {
      r.host.open(s);
    }
    r.host.tab('t1', ['s1']);
    r.host.tab('t2', ['s2']);
    r.host.tab('t3', ['s3']);
    final a = (await r.windows.moveTab('t1'))!;
    await r.windows.moveTab('t2');
    await r.windows.moveTab('t3', to: a);
    expect(r.windows.tabsInWindows.map((t) => (t.number, t.tab.id)), [(2, 't1'), (2, 't3'), (3, 't2')]);
    await r.windows.closeAll();
    expect(r.windows.tabsInWindows, isEmpty);

    // The next start: the tabs are the main window's again, and are put back.
    final again = _Rig();
    for (final s in ['s1', 's2', 's3', 's4']) {
      again.host.open(s);
    }
    for (final t in ['t1', 't2', 't3', 't4']) {
      again.host.tab(t, ['s${t.substring(1)}']);
    }
    await restoreTabsToWindows(again.windows, [
      (tabId: 't1', window: 2),
      (tabId: 't3', window: 2),
      (tabId: 'gone', window: 2),
      (tabId: 't2', window: 5),
    ]);
    expect(again.backend.open, hasLength(2), reason: 'a window for each number');
    expect(again.windows.windowOf('s1'), again.windows.windowOf('s3'), reason: 'those that shared one share one');
    expect(again.windows.windowOf('s2'), isNot(again.windows.windowOf('s1')));
    expect(again.host.tabs.map((t) => t.id), ['t4'], reason: 'the main window keeps its own');
    await again.windows.closeAll();

    // No window can be opened: every tab stays a tab of the main window.
    final none = _Rig();
    none.host.open('s1');
    none.host.tab('t1', ['s1']);
    none.backend.failCreate = StateError('no window');
    await restoreTabsToWindows(none.windows, [(tabId: 't1', window: 2)]);
    expect(none.host.tabs.map((t) => t.id), ['t1']);
    expect(none.host.away, isEmpty);
  });

  test('what only the main window shows takes the session\'s tab back to it (a yes to tmux mode); a tab that shows '
      'tmux\'s workspace cannot go to a window', () async {
    final r = _Rig();
    r.host.open('s1');
    r.host.open('s2');
    r.host.tab('t1', ['s1', 's2']);
    final id = (await r.windows.moveTab('t1'))!;
    await r.init(id);
    await r.windows.handle(kTermWindowStrip, jsonEncode({'s': 's2', 'kind': 'tmux', 'id': 'no'}), id);
    expect(r.host.tabs, isEmpty, reason: 'a no leaves the tab where it is');
    await r.windows.handle(kTermWindowStrip, jsonEncode({'s': 's2', 'kind': 'tmux', 'id': 'yes'}), id);
    expect(r.host.tabs.map((t) => t.id), ['t1'], reason: 'the whole tab, its split with it');
    expect(r.host.away, isEmpty);
    expect(r.backend.closed, [id], reason: 'the window it was alone in closes');

    final sessions = r.host.sessions;
    final tab = r.host.tabs.single;
    expect(tabMovableToWindow(tab, sessions), isTrue);
    expect(tabMovableToWindow(tab, sessions, tmux: const {'s2'}), isFalse);
    expect(tabMovableToWindow(tab, sessions, tmux: const {'s9'}), isTrue);
    await r.windows.closeAll();
  });

  test('font zoom asked for in a window is the main window\'s to do: a step either way or the default, never while locked',
      () async {
    final r = _Rig();
    r.host.open('s1');
    r.host.tab('t1', ['s1']);
    final id = (await r.windows.moveTab('t1'))!;
    await r.init(id);
    await r.windows.handle(kTermWindowZoom, jsonEncode({'d': 1}), id);
    await r.windows.handle(kTermWindowZoom, jsonEncode({'d': -1}), id);
    await r.windows.handle(kTermWindowZoom, jsonEncode({'d': 0}), id);
    expect(r.host.zoomed, [1, -1, 0]);
    // Not a step: nothing. Not a window of these: nothing. Locked: nothing.
    await r.windows.handle(kTermWindowZoom, jsonEncode({'d': 40}), id);
    await r.windows.handle(kTermWindowZoom, jsonEncode({'d': '1'}), id);
    await r.windows.handle(kTermWindowZoom, jsonEncode({'d': 1}), id + 50);
    r.host.isLocked = true;
    await r.windows.handle(kTermWindowZoom, jsonEncode({'d': 1}), id);
    expect(r.host.zoomed, [1, -1, 0]);
    await r.windows.closeAll();
  });

  test('the window is handed the screen as it stands, then what the terminal is given, in order', () async {
    final r = _Rig();
    final terminal = r.host.open('s1');
    terminal.write('first line\r\n');
    r.host.tab('t1', ['s1']);
    final id = (await r.windows.moveTab('t1'))!;
    // Nothing goes to a window before it asks for what it shows.
    terminal.write('before\r\n');
    r.windows.received('s1', 'before\r\n');
    expect(r.sentTo(id, kTermWindowOutput), isEmpty);
    final init = await r.init(id);
    final state = TermWindowState.fromJson(init['state']);
    expect(state.tabs.single.id, 't1');
    expect(state.tabs.single.label, 'web-01');
    expect(state.sessions['s1']!.status, TermWindowStatus.connected);
    final attach = TermWindowAttach.fromJson((init['attach'] as List).single)!;
    expect(attach.columns, 40);
    expect(attach.rows, 6);
    // Written into an empty terminal of its size, it shows what the session's shows.
    final mirror = Terminal(maxLines: 1000)..resize(attach.columns, attach.rows);
    mirror.write(attach.screen);
    expect(mirror.buffer.getText().trim(), terminal.buffer.getText().trim());
    terminal.write('after\r\n');
    r.windows.received('s1', 'after\r\n');
    r.windows.received('s9', 'not shown\r\n');
    final outs = r.sentTo(id, kTermWindowOutput).map(TermWindowOutput.fromJson).toList();
    expect(outs.map((o) => o!.text), ['after\r\n']);
    expect(outs.single!.seq, greaterThan(attach.seq));
    await r.windows.closeAll();
  });

  test('what is typed in the window is typed into the session, never from another window or while locked', () async {
    final r = _Rig();
    r.host.open('s1');
    r.host.open('s2');
    r.host.tab('t1', ['s1']);
    r.host.tab('t2', ['s2']);
    final a = (await r.windows.moveTab('t1'))!;
    final b = (await r.windows.moveTab('t2'))!;
    await r.windows.handle(kTermWindowTyped, jsonEncode({'s': 's1', 't': encodeTyped(const TypedText('ls\r'))}), a);
    await r.windows.handle(
        kTermWindowTyped, jsonEncode({'s': 's1', 't': encodeTyped(const TypedKey(TerminalKey.arrowUp))}), a);
    // Window b shows s2 only: what it sends for s1 is not heard.
    await r.windows.handle(kTermWindowTyped, jsonEncode({'s': 's1', 't': encodeTyped(const TypedText('rm'))}), b);
    // Nor what a window that is none of these sends.
    await r.windows.handle(kTermWindowTyped, jsonEncode({'s': 's1', 't': encodeTyped(const TypedText('x'))}), 99);
    r.host.isLocked = true;
    await r.windows.handle(kTermWindowTyped, jsonEncode({'s': 's1', 't': encodeTyped(const TypedText('y'))}), a);
    await r.windows.handle(kTermWindowMouse, jsonEncode({'s': 's1', 'd': '\x1b[M !!'}), a);
    r.host.isLocked = false;
    await r.windows.handle(kTermWindowMouse, jsonEncode({'s': 's1', 'd': '\x1b[M !!'}), a);
    expect(r.host.typed.map((e) => e.$1), ['s1', 's1']);
    expect((r.host.typed[0].$2 as TypedText).text, 'ls\r');
    expect((r.host.typed[1].$2 as TypedKey).key, TerminalKey.arrowUp);
    expect(r.host.sent, [('s1', '\x1b[M !!')]);
    await r.windows.closeAll();
  });

  test('the window\'s size is the session\'s: its terminal and its program follow', () async {
    final r = _Rig();
    final terminal = r.host.open('s1');
    r.host.tab('t1', ['s1']);
    final id = (await r.windows.moveTab('t1'))!;
    await r.windows.handle(kTermWindowResize, jsonEncode({'s': 's1', 'c': 120, 'r': 40}), id);
    expect((terminal.viewWidth, terminal.viewHeight), (120, 40));
    // Nothing absurd.
    await r.windows.handle(kTermWindowResize, jsonEncode({'s': 's1', 'c': 0, 'r': 40}), id);
    expect((terminal.viewWidth, terminal.viewHeight), (120, 40));
    await r.windows.closeAll();
  });

  test('Move back: the tab is in the main window again and the window it was alone in closes', () async {
    final r = _Rig();
    r.host.open('s1');
    r.host.tab('t1', ['s1']);
    final id = (await r.windows.moveTab('t1'))!;
    await r.init(id);
    await r.windows.handle(kTermWindowBack, jsonEncode({'tab': 't1'}), id);
    expect(r.host.tabs.single.id, 't1');
    expect(r.host.away, isEmpty);
    expect(r.backend.closed, [id]);
    expect(r.windows.windowOf('s1'), isNull);
    expect(r.host.sessions.containsKey('s1'), isTrue, reason: 'no session ends');
    await r.windows.closeAll();
  });

  test('a window closed by its own button brings its tabs back, a split whole, and ends nothing', () async {
    final r = _Rig();
    r.host.open('s1');
    r.host.open('s2');
    r.host.tab('t1', ['s1', 's2']);
    final id = (await r.windows.moveTab('t1'))!;
    expect(r.host.away, {'s1', 's2'});
    r.backend.open.remove(id);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(r.host.returned.single.sessionIds, ['s1', 's2']);
    expect(r.host.away, isEmpty);
    expect(r.host.ended, isEmpty);
    expect(r.windows.windows.value, isEmpty);
    await r.windows.closeAll();
  });

  test('several windows at once; a tab moves from one to another, and the menu lists the others', () async {
    final r = _Rig();
    r.host.open('s1');
    r.host.open('s2');
    r.host.tab('t1', ['s1']);
    r.host.tab('t2', ['s2']);
    final a = (await r.windows.moveTab('t1'))!;
    final b = (await r.windows.moveTab('t2'))!;
    expect(r.backend.placed[b]!.$2, 'ZestSSH - Window 3');
    expect(jsonDecode(await r.windows.handle(kTermWindowTargets, null, a) as String), [
      [b, 3],
    ]);
    await r.init(b);
    await r.windows.handle(kTermWindowMove, jsonEncode({'tab': 't1', 'to': b}), a);
    expect(r.windows.windowOf('s1'), b);
    expect(r.backend.closed, [a], reason: 'the window it left was empty');
    expect(r.host.away, {'s1', 's2'});
    // Window b has the screen of the session it was given.
    expect(r.sentTo(b, kTermWindowAttach).map((j) => j['s']), ['s1']);
    // From the main window's tab menu, to window b.
    r.host.open('s3');
    r.host.tab('t3', ['s3']);
    expect(await r.windows.moveTab('t3', to: b), b);
    expect(r.windows.windowOf('s3'), b);
    await r.windows.closeAll();
  });

  test('a session that connects again is handed to the window anew; one that drops says so; one that ends goes', () async {
    final r = _Rig();
    r.host.open('s1');
    r.host.open('s2');
    r.host.tab('t1', ['s1', 's2']);
    final id = (await r.windows.moveTab('t1'))!;
    await r.init(id);
    r.host.drop('s1');
    var state = TermWindowState.fromJson(jsonDecode(r.backend.calls.lastWhere((c) => c.$2 == kTermWindowState).$3 as String));
    expect(state.sessions['s1']!.status, TermWindowStatus.disconnected);
    await r.windows.handle(kTermWindowReconnect, jsonEncode({'s': 's1'}), id);
    expect(r.host.reconnected, ['s1']);
    final fresh = r.host.open('s1');
    // Its new terminal's screen, then what that terminal is given.
    final attaches = r.sentTo(id, kTermWindowAttach);
    expect(attaches.single['s'], 's1');
    fresh.write('again\r\n');
    r.windows.received('s1', 'again\r\n');
    final out = TermWindowOutput.fromJson(r.sentTo(id, kTermWindowOutput).last)!;
    expect(out.text, 'again\r\n');
    expect(out.seq, greaterThan(attaches.single['n'] as int));
    r.host.remove('s2');
    state = TermWindowState.fromJson(jsonDecode(r.backend.calls.lastWhere((c) => c.$2 == kTermWindowState).$3 as String));
    expect(state.sessions.keys, ['s1']);
    expect(PaneNode.fromJson(state.tabs.single.tree)!.allLeaves.single.sessionId, 's1');
    expect(r.host.away, {'s1'});
    r.host.remove('s1');
    expect(r.backend.closed, [id], reason: 'nothing is left to show');
    await r.windows.closeAll();
  });

  test('a new window opens hosts in tabs of its own; a refusal is said; closing a tab ends its sessions', () async {
    final r = _Rig();
    final id = (await r.windows.openWindow())!;
    expect(r.backend.payloads[id]!['kind'], 'opened');
    await r.init(id);
    expect(jsonDecode(await r.windows.handle(kTermWindowHosts, null, id) as String), [
      {'id': 'h1', 'label': 'web-01', 'detail': '10.0.0.5'},
    ]);
    r.host.opens = (_) => (sessionId: null, refusal: 'The free plan opens 5 sessions at once.');
    expect(jsonDecode(await r.windows.handle(kTermWindowConnect, jsonEncode({'id': 'h1'}), id) as String),
        {'refusal': 'The free plan opens 5 sessions at once.'});
    r.host.opens = (_) {
      r.host.open('s7');
      return (sessionId: 's7', refusal: null);
    };
    final answer = jsonDecode(await r.windows.handle(kTermWindowConnect, jsonEncode({'id': 'h1'}), id) as String);
    final tabId = answer['tab'] as String;
    expect(r.windows.windowOf('s7'), id);
    expect(r.host.away, {'s7'});
    await r.windows.handle(kTermWindowCloseTab, jsonEncode({'tab': tabId}), id);
    expect(r.host.ended, ['s7']);
    expect(r.backend.closed, isEmpty, reason: 'a window opened empty stays, to open hosts in');
    // Hosts are not listed, nor opened, while the app is locked.
    r.host.isLocked = true;
    expect(await r.windows.handle(kTermWindowHosts, null, id), '[]');
    await r.windows.closeAll();
  });

  test('while the app is locked a window moves no tab, opens no window and lists none; closing a tab and the '
      'size still count', () async {
    final r = _Rig();
    final terminal = r.host.open('s1');
    r.host.open('s2');
    r.host.tab('t1', ['s1']);
    r.host.tab('t2', ['s2']);
    final a = (await r.windows.moveTab('t1'))!;
    final b = (await r.windows.moveTab('t2'))!;
    await r.init(a);
    r.host.isLocked = true;
    await r.windows.handle(kTermWindowBack, jsonEncode({'tab': 't1'}), a);
    await r.windows.handle(kTermWindowMove, jsonEncode({'tab': 't1', 'to': b}), a);
    await r.windows.handle(kTermWindowMove, jsonEncode({'tab': 't1', 'to': -1}), a);
    await r.windows.handle(kTermWindowNew, '{}', a);
    expect(r.windows.windowOf('s1'), a, reason: 'the tab stays where it is');
    expect(r.host.returned, isEmpty);
    expect(r.backend.payloads.keys, [a, b], reason: 'no window opened');
    expect(await r.windows.handle(kTermWindowTargets, null, a), '[]');
    // The window's frame can still be resized under its cover; closing a tab only ends its sessions.
    await r.windows.handle(kTermWindowResize, jsonEncode({'s': 's1', 'c': 100, 'r': 30}), a);
    expect((terminal.viewWidth, terminal.viewHeight), (100, 30));
    await r.windows.handle(kTermWindowCloseTab, jsonEncode({'tab': 't2'}), b);
    expect(r.host.ended, ['s2']);
    r.host.isLocked = false;
    await r.windows.handle(kTermWindowBack, jsonEncode({'tab': 't1'}), a);
    expect(r.host.returned.single.id, 't1');
    await r.windows.closeAll();
  });

  test('a host opened from a window is one the window is offered, and a Telnet host only once its person agreed '
      'there, as the main window asks', () async {
    final r = _Rig();
    final id = (await r.windows.openWindow())!;
    await r.init(id);
    final asked = <String>[];
    r.host.opens = (host) {
      asked.add(host);
      r.host.open('s-$host');
      return (sessionId: 's-$host', refusal: null);
    };
    r.host.offered = const [
      TermWindowHost(id: 'h1', label: 'web-01', detail: '192.168.10.5'),
      TermWindowHost(id: 'h2', label: 'switch-01', detail: '192.168.10.9', unencrypted: true),
    ];
    Future<Object?> connect(Map<String, Object?> args) async =>
        jsonDecode(await r.windows.handle(kTermWindowConnect, jsonEncode(args), id) as String);
    // A host not offered to windows (a remote screen's, a file transfer's) is not opened.
    expect(await connect({'id': 'rdp-01'}), {'refusal': ''});
    // Telnet: not without its person's yes in the window.
    expect(await connect({'id': 'h2'}), {'refusal': ''});
    expect(asked, isEmpty);
    expect(await connect({'id': 'h2', 'unencryptedConfirmed': true}), contains('tab'));
    expect(await connect({'id': 'h1'}), contains('tab'));
    expect(asked, ['h2', 'h1']);
    await r.windows.closeAll();
  });

  test('a window opened while the system is asked which are open is not taken for closed', () async {
    final host = _Host();
    final backend = _HeldBackend();
    final windows = TerminalWindows(backend: backend, watchEvery: const Duration(milliseconds: 20))..host = host;
    host.open('s1');
    host.open('s2');
    host.tab('t1', ['s1']);
    host.tab('t2', ['s2']);
    final a = (await windows.moveTab('t1'))!;
    backend.holdNext = true;
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(backend.held, isNotNull, reason: 'the system is being asked');
    final b = (await windows.moveTab('t2'))!;
    backend.held!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(windows.windowOf('s2'), b, reason: 'its tab is still in it');
    expect(host.returned, isEmpty);
    expect(windows.windows.value.map((w) => w.id), containsAll([a, b]));
    await windows.closeAll();
  });

  test('every window closed while one is looked at brings no tab back, one closed by its button included', () async {
    final r = _Rig();
    r.host.open('s1');
    r.host.open('s2');
    r.host.tab('t1', ['s1']);
    r.host.tab('t2', ['s2']);
    final a = (await r.windows.moveTab('t1'))!;
    final b = (await r.windows.moveTab('t2'))!;
    final looked = Completer<Rect?>();
    var asked = false;
    r.windows.frameOf = (id) {
      if (id != a) return Future.value(null);
      asked = true;
      return looked.future;
    };
    r.backend.open.remove(b);
    while (!asked) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await r.windows.closeAll();
    looked.complete(null);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(r.host.returned, isEmpty, reason: 'closeAll brings no tab back');
  });

  test('closeAll (a change of profile, quitting) closes every window and brings no tab back', () async {
    final r = _Rig();
    r.host.open('s1');
    r.host.tab('t1', ['s1']);
    final id = (await r.windows.moveTab('t1'))!;
    await r.windows.openWindow();
    await r.windows.closeAll();
    expect(r.backend.closed, containsAll([id]));
    expect(r.backend.closed, hasLength(2));
    expect(r.host.returned, isEmpty);
    expect(r.host.away, isEmpty);
    expect(r.windows.windowOf('s1'), isNull);
    // What a closed window says afterwards is not heard.
    await r.windows.handle(kTermWindowTyped, jsonEncode({'s': 's1', 't': encodeTyped(const TypedText('x'))}), id);
    expect(r.host.typed, isEmpty);
  });

  test('a window that cannot be opened leaves the tab where it was', () async {
    final r = _Rig();
    r.host.open('s1');
    r.host.tab('t1', ['s1']);
    r.backend.failCreate = StateError('no window');
    expect(await r.windows.moveTab('t1'), isNull);
    expect(r.host.tabs.single.id, 't1');
    expect(r.host.away, isEmpty);
    // Why, with a code, for the error's Copy details (it said only that the window could not be opened).
    expect(r.windows.lastFailure, startsWith('TW-CREATE'));
    expect(await r.windows.moveTab('t9'), isNull);
    expect(r.windows.lastFailure, startsWith('TW-NOT-MOVABLE'));
  });

  test('each kind of window opens where the last one was, at its size', () async {
    final r = _Rig();
    r.windows.frameOf = (id) async => const Rect.fromLTWH(300, 200, 1200, 800);
    r.host.open('s1');
    r.host.tab('t1', ['s1']);
    final id = (await r.windows.moveTab('t1'))!;
    await Future<void>.delayed(const Duration(milliseconds: 80));
    await r.windows.handle(kTermWindowBack, jsonEncode({'tab': 't1'}), id);
    final again = (await r.windows.moveTab('t1'))!;
    expect(r.backend.placed[again]!.$1, const Rect.fromLTWH(300, 200, 1200, 800));
    // A window opened empty is of another kind: its own place.
    final other = (await r.windows.openWindow())!;
    expect(r.backend.placed[other]!.$1.size, TerminalWindows.openSize);
    // Where the backend cannot say where a window is, its size is kept from what it said.
    r.windows.frameOf = null;
    await r.windows.handle(kTermWindowSize, jsonEncode({'w': 900, 'h': 500}), other);
    await r.windows.closeAll();
    final next = (await r.windows.openWindow())!;
    expect(r.backend.placed[next]!.$1.size, const Size(900, 500));
    await r.windows.closeAll();
  });
}
