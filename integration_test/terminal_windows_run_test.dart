// Terminals in windows of their own, run for real on a computer: the app's
// runner opens the window (on Windows a view of the main engine, as the app
// does), a local shell's terminal is moved there, what is typed in the window
// reaches the shell and its answer shows in both, the tab comes back, and a
// new window lists hosts. Nothing of the app's data is read or written: the
// main window's side is the app's own TerminalWindows with a stand-in for its
// providers, over a real local shell.
//
//   flutter test integration_test/terminal_windows_run_test.dart -d windows \
//     [--dart-define=ZS_SHOT_DIR=<folder for the windows' pictures>]
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/screens/window/view_windows.dart';
import 'package:zestssh/features/terminal_windows/terminal_window_app.dart';
import 'package:zestssh/features/terminal_windows/terminal_window_protocol.dart';
import 'package:zestssh/features/terminal_windows/terminal_windows.dart';
import 'package:zestssh/models/pane_tree.dart';
import 'package:zestssh/models/work_tab.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/local_shell_service.dart';
import 'package:zestssh/utils/utf8_chunks.dart';

const _shots = String.fromEnvironment('ZS_SHOT_DIR');

/// The main window's sessions and tabs, for one local shell.
class _Host implements TerminalWindowsHost {
  _Host(this.state);

  SessionState state;
  final List<WorkTab> tabs = [];
  final returned = <WorkTab>[];
  final away = <String>{};
  final _listeners = <VoidCallback>[];

  Terminal get terminal => state.session!.terminal;

  @override
  Map<String, SessionState> get sessions => {'s1': state};
  @override
  VoidCallback listenSessions(VoidCallback onChange) {
    _listeners.add(onChange);
    return () => _listeners.remove(onChange);
  }

  @override
  bool get locked => false;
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
  bool type(String sessionId, TerminalTyped typed) => typed.typeInto(terminal);
  @override
  bool send(String sessionId, Uint8List bytes) {
    state.session!.shell.write(bytes);
    return true;
  }

  @override
  void resize(String sessionId, int columns, int rows) => terminal.resize(columns, rows);
  @override
  Future<void> endSessions(List<String> ids) async {}
  @override
  void reconnect(String sessionId) {}
  @override
  List<TermWindowHost> hosts() => const [
        TermWindowHost(id: 'h1', label: 'web-01', detail: '10.0.0.5'),
        TermWindowHost(id: 'h2', label: 'db-01', detail: '10.0.0.6'),
      ];
  @override
  Future<({String? sessionId, String? refusal})> openHost(String connectionId) async =>
      (sessionId: null, refusal: 'not in this run');
  @override
  TermWindowLook look() => const TermWindowLook(fontSize: 14, margin: 6);

  @override
  Map<String, Object?> appLook() => const {};

  @override
  VoidCallback listenLook(VoidCallback onChange) => () {};

  @override
  void zoom(int step) {}

  @override
  Future<TermWindowDone> dictate(String sessionId) async => TermWindowDone.none;

  @override
  Future<TermWindowDone> sendFiles(String sessionId, {List<String>? paths, bool image = false}) async =>
      TermWindowDone.none;

  @override
  Future<({bool sent, String? say})> sendCommand(List<String> sessionIds, String text) async => (sent: false, say: null);

  @override
  List<TermWindowPin> pinsOf(String sessionId) => const [];

  @override
  List<TermWindowMark> marksOf(String sessionId) => const [];

  @override
  TermWindowDone pin(String sessionId, String text, {required bool caseSensitive, required bool wholeWord}) =>
      TermWindowDone.none;

  @override
  void unpin(String sessionId, int pinId) {}

  @override
  List<TermWindowStrip> stripsOf(String sessionId) => const [];

  @override
  Future<TermWindowDone> stripAction(String sessionId, String kind, String id,
          {Future<void> Function()? toMain}) async =>
      TermWindowDone.none;

  @override
  List<TermWindowButton>? barOf(String sessionId) => null;

  @override
  VoidCallback listenShown(VoidCallback onChange) => () {};

  @override
  Future<TermWindowDone> pressButton(String sessionId, String buttonId) async => TermWindowDone.none;

  @override
  Future<TermWindowDone> pressSendKey(String sessionId, Map<String, dynamic> key) async => TermWindowDone.none;
  @override
  List<int>? themeOf(String? connectionId) => encodeTerminalTheme(TerminalThemes.defaultTheme);
  @override
  String labelOf(SessionState s) => s.connectionLabel;
  @override
  String nameOf(String text) => text;
  @override
  void dangerGuardOff() {}
  String? frames;
  @override
  String? readFrames() => frames;
  @override
  void writeFrames(String json) => frames = json;
}

Future<void> _until(WidgetTester tester, bool Function() done, String what, {int seconds = 20}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('Timed out waiting for $what');
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The picture of the view [viewId], to the folder given, if one is.
Future<void> _shoot(WidgetTester tester, int viewId, String name) async {
  if (_shots.isEmpty) return;
  final view = tester.binding.renderViews.where((r) => r.flutterView.viewId == viewId).firstOrNull;
  final layer = view?.debugLayer;
  if (view == null || layer is! OffsetLayer) return;
  // The view's layer is in physical pixels (it scales the logical ones).
  final image = await layer.toImage(Offset.zero & (view.size * view.flutterView.devicePixelRatio));
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  if (png == null) return;
  File('$_shots${Platform.pathSeparator}$name.png').writeAsBytesSync(png.buffer.asUint8List());
  debugPrint('ZSSHOT $name');
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('a local shell moved to a window of its own, typed into there, brought back; a new window lists hosts',
      (tester) async {
    if (!ViewWindows.supported) {
      debugPrint('No view windows here: nothing to run');
      return;
    }
    SharedPreferences.setMockInitialValues({});
    final shell = LocalShellService();
    await shell.connect();
    final terminal = Terminal(maxLines: 5000)..resize(100, 30);
    final host = _Host(SessionState(
      status: SessionStatus.connected,
      connectionId: 'local',
      connectionLabel: 'This PC',
      session: TerminalSession(id: 's1', connectionId: 'local', terminal: terminal, shell: shell, startedAt: DateTime.now()),
    ));
    final windows = TerminalWindows(backend: ViewWindowsBackend(), watchEvery: const Duration(milliseconds: 300))
      ..host = host
      ..frameOf = ViewWindows.instance.frame;
    ViewWindows.instance.mainCall = (method, arguments, from) => windows.handle(method, arguments, from);
    // As the app wires a session's terminal: its output drawn, then handed on.
    final utf = Utf8Chunks();
    final sub = shell.stdout.listen((bytes) {
      final text = utf.decode(bytes);
      terminal.write(text);
      windows.received('s1', text);
    });
    terminal.onOutput = (data) => shell.write(Uint8List.fromList(utf8.encode(data)));
    terminal.onResize = (w, h, _, _) => shell.resize(w, h);
    host.tabs.add(WorkTab(id: 't1', paneTree: PaneLeaf.single(sessionId: 's1')));

    await tester.pumpWidget(ViewWindowsHost(
      child: MaterialApp(home: Scaffold(body: Center(child: Text('main window')))),
    ));
    await _until(tester, () => terminal.buffer.getText().contains('>'), 'the shell\'s prompt');

    // Detach.
    final id = await windows.moveTab('t1');
    expect(id, isNotNull, reason: 'the window opened');
    expect(host.tabs, isEmpty);
    expect(host.away, {'s1'});
    await _until(tester, () => find.byType(TerminalWindowHome).evaluate().isNotEmpty, 'the window');
    final home = tester.state<TerminalWindowHomeState>(find.byType(TerminalWindowHome));
    await _until(tester, () => home.terminalOf('s1') != null, 'the terminal\'s screen in the window');
    final mirror = home.terminalOf('s1')!;
    expect(mirror.buffer.getText(), contains('>'), reason: 'the screen as it stood');

    // Typed in the window: it reaches the shell, and the answer shows in both.
    mirror.textInput('echo zest-window-ok\r');
    await _until(tester, () => RegExp(r'^zest-window-ok', multiLine: true).hasMatch(mirror.buffer.getText()),
        'the answer in the window');
    expect(RegExp(r'^zest-window-ok', multiLine: true).hasMatch(terminal.buffer.getText()), isTrue,
        reason: 'and in the session\'s own terminal');
    // The window's size is the session's.
    await _until(tester, () => terminal.viewWidth == mirror.viewWidth && terminal.viewHeight == mirror.viewHeight,
        'the session to follow the window\'s size');
    debugPrint('ZSRUN window terminal ${mirror.viewWidth}x${mirror.viewHeight}, session ${terminal.viewWidth}x${terminal.viewHeight}');
    final frame = await ViewWindows.instance.frame(id!);
    debugPrint('ZSRUN window frame $frame');
    expect(frame, isNotNull);
    await tester.pump(const Duration(milliseconds: 300));
    await _shoot(tester, ViewWindows.instance.windows.value[id]!.view.viewId, 'detached_window');

    // Back to the main window: the window closes, the session goes on.
    await windows.moveBack(id, 't1');
    await tester.pump(const Duration(milliseconds: 300));
    expect(host.returned.single.id, 't1');
    expect(host.away, isEmpty);
    expect(ViewWindows.instance.ids, isNot(contains(id)));
    terminal.textInput('echo still-here\r');
    await _until(tester, () => RegExp(r'^still-here', multiLine: true).hasMatch(terminal.buffer.getText()),
        'the session after the window closed');

    // A new window: its hosts to open.
    final other = await windows.openWindow();
    expect(other, isNotNull);
    await _until(tester, () => find.text('db-01').evaluate().isNotEmpty, 'the hosts in the new window');
    await tester.pump(const Duration(milliseconds: 300));
    await _shoot(tester, ViewWindows.instance.windows.value[other]!.view.viewId, 'new_window');

    await windows.closeAll();
    await tester.pump(const Duration(milliseconds: 300));
    await sub.cancel();
    await shell.disconnect();
    unawaited(Future<void>.value());
  });
}
