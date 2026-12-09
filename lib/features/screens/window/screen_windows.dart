// Remote screens (4.0): a screen in a window of its own, the main
// window's side. The session stays the main window's: it opens the window,
// hands it what it starts with, passes on what only the owner is told while
// the window is open (screen_window_protocol.dart), and takes the screen
// back into its tab when the window says so, closes, or the session ends.
//
// While a window shows a session it is one of the session's views
// (screen_session_views.dart) by its own right: it keeps the server sending
// and the clipboard shared whatever the main window shows, a section with no
// session tab at all included, and what its picture does (takes the keyboard,
// is pasted into, is set to view only) is done for the session here, with no
// tab's help.
//
// One window a session. The window's title names no host.
import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:zest_native/screen.dart';
import 'package:zestssh/features/screens/session/screen_session_views.dart';
import 'package:zestssh/features/screens/window/screen_window_protocol.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/ui/screens/editor/editor_windows.dart' show EditorWindowBackend, PluginEditorWindowBackend;
import 'package:zestssh/ui/windows/secondary_window_app.dart' show windowThemePayload;
import 'package:zestssh/utils/logger.dart';

class _Shown {
  _Shown(this.windowId, this.events, this.session);
  final int windowId;
  final StreamSubscription<ScreenEvent> events;
  final ScreenSession session;

  /// What the window is among the session's views.
  final Object view = Object();

  // What the window last said of itself; not in front until it says so.
  bool front = false;
}

/// The screens shown in windows of their own.
class ScreenWindows {
  ScreenWindows({EditorWindowBackend? backend, this.watchEvery = const Duration(seconds: 1)})
      : backend = backend ?? const PluginEditorWindowBackend();

  /// The app's own, for its whole life. A change of profile brings every
  /// screen back to its tab ([closeAll]) before the sessions end.
  static final ScreenWindows instance = ScreenWindows();

  /// How the app's windows are opened and reached (the editor's windows use
  /// the same): the plugin, or a test's stand-in.
  EditorWindowBackend backend;

  /// How often it is checked that each window is still open (its person may
  /// close it with the window's own button, which tells nobody).
  Duration watchEvery;

  /// The window's title: no host's name, as every window of its own.
  static const title = 'ZestSSH';

  /// The size a screen's window opens at.
  static const openSize = Size(1100, 720);

  final _shown = <String, _Shown>{};
  Timer? _watch;

  /// The screens on their way back to their tab: their window is closing,
  /// and the tab takes the picture again once it has (its view gone from the
  /// engine), not while both are drawn.
  final _returning = <String, Future<void>>{};

  /// Whether the window showing [sessionId] is in front, by its own word
  /// ([kScreenWindowFrontMethod]): false for a screen in no window, and for
  /// a window that has not said.
  bool isFront(String sessionId) => _shown[sessionId]?.front ?? false;

  /// The sessions shown in a window of their own now, by the tab's session
  /// id: a tab listens and shows "in its own window" in the picture's place.
  final ValueNotifier<Set<String>> shown = ValueNotifier(const {});

  /// Whether [sessionId] is shown in a window of its own, or its window is
  /// still closing.
  bool isShown(String sessionId) => _shown.containsKey(sessionId) || _returning.containsKey(sessionId);

  /// Opens a window of its own for [session] ([payload] names it), or brings
  /// the one it has to the front. False where there is no session to show or
  /// the window could not be opened; the screen then stays in its tab.
  Future<bool> open(ScreenSession session, ScreenWindowPayload payload, {Offset at = const Offset(120, 100)}) async {
    final sessionId = payload.sessionId;
    // A window of it still closing: opened again once it has gone.
    final returning = _returning[sessionId];
    if (returning != null) await returning;
    final have = _shown[sessionId];
    if (have != null) {
      try {
        await backend.focus(have.windowId);
      } catch (_) {
        // Gone a moment ago: the watch takes it back.
      }
      return true;
    }
    if (session.isClosed || session.isReader || session.handle != payload.handle) return false;
    final frame = at & openSize;
    int? made;
    try {
      final id = made = await backend.createWindow(jsonEncode(<String, Object?>{
        ...payload.toJson(),
        // The new window has no settings of its own: it is handed them.
        'locale': gl10n.localeName,
        ...windowThemePayload(),
        // Made where it is placed, at its size: placed, it sizes nothing again.
        kOpenFrameKey: openFrameToJson(frame),
      }));
      await backend.place(id, frame, title);
    } catch (e, stack) {
      AppLogger.error('A screen window could not be opened', e, stack);
      // A window made and then not placed goes again, the way every window
      // goes: nothing of it is left open, drawn or listed.
      if (made != null) await _close(made);
      return false;
    }
    final id = made;
    // Ended while the window was being made: nothing to show in it.
    if (session.isClosed) {
      unawaited(_close(id));
      return false;
    }
    final events = session.events.listen(
      (e) {
        final text = encodeScreenWindowEvent(e);
        if (text != null) unawaited(backend.invoke(id, kScreenWindowEventMethod, text).catchError((Object _) => null));
        // The session ended: the tab says how, and its window goes.
        if (e is ScreenClosed) unawaited(bringBack(sessionId));
      },
      onDone: () => unawaited(bringBack(sessionId)),
    );
    final shown = _shown[sessionId] = _Shown(id, events, session);
    // The window sees the session from now on and is part of its clipboard
    // link (taking the remote's text while it says it is in front), also
    // once the tab's own view has gone.
    ScreenSessionViews.of(session)
      ..seenBy(shown.view)
      ..joinClipboard(shown.view, shown: () => isFront(sessionId));
    _changed();
    AppLogger.info('Opened screen window $id');
    return true;
  }

  /// The screen of [sessionId] back in its tab: its window closes. Nothing
  /// where it has none.
  Future<void> bringBack(String sessionId) async {
    final s = _shown.remove(sessionId);
    if (s == null) return _returning[sessionId];
    final back = _returning[sessionId] = _bringBack(sessionId, s);
    try {
      await back;
    } finally {
      _returning.remove(sessionId);
      // The tab is told now, once the window and its view are gone (the
      // runner answers its close once the engine has let the view go): it
      // takes the picture again with no other view of it still drawn.
      _changed();
      // The tab's view has taken over where there is one; with none, nobody
      // sees the session: it is paused and nothing is shared until a view
      // opens.
      ScreenSessionViews.of(s.session)
        ..leaveClipboard(s.view)
        ..unseenBy(s.view);
    }
  }

  Future<void> _bringBack(String sessionId, _Shown s) async {
    // Not waited for: nothing more is passed on from here either way, and the
    // window should not stay open for as long as a stream takes to let go.
    unawaited(s.events.cancel());
    await _close(s.windowId);
    // A window with an engine of its own (macOS, Linux) is shut down without its picture's
    // view being closed: closed from here, by the window's number, or a session's sixteen
    // places for views fill up with what closed windows left.
    s.session.closeViewsOf(s.windowId);
  }

  Future<void> _close(int id) async {
    try {
      await backend.close(id);
    } catch (_) {
      // Closed already.
    }
  }

  /// A call from a window of its own ([from]) whose name starts with
  /// "screenWindow".
  Future<Object?> handle(String method, Object? arguments, int from) async {
    // Only the window that shows a screen speaks for it, whatever it says.
    final sessionId = _shown.entries.where((e) => e.value.windowId == from).map((e) => e.key).firstOrNull;
    if (sessionId == null) return '';
    if (method == kScreenWindowBackMethod) {
      await bringBack(sessionId);
    } else if (method == kScreenWindowFrontMethod) {
      final shown = _shown[sessionId]!;
      final was = shown.front;
      // Only a plain yes counts; anything else is no.
      shown.front = arguments == true;
      // Coming to the front is a moment this computer's clipboard goes to
      // the remote, as when a tab's picture takes the keyboard.
      if (shown.front && !was) unawaited(ScreenSessionViews.of(shown.session).pictureTookKeyboard());
    } else if (method == kScreenWindowFocusMethod) {
      // The keyboard taken by a window that is not in front moves nothing.
      final shown = _shown[sessionId]!;
      if (shown.front) unawaited(ScreenSessionViews.of(shown.session).pictureTookKeyboard());
    } else if (method == kScreenWindowPasteMethod) {
      // As the keyboard taken: a window that is not in front moves nothing.
      // The window's key waits for the clipboard to have gone.
      final shown = _shown[sessionId]!;
      if (shown.front) await ScreenSessionViews.of(shown.session).pasteIntoPicture();
    } else if (method == kScreenWindowViewOnlyMethod) {
      // Only a plain yes or no is taken.
      if (arguments is bool) ScreenSessionViews.of(_shown[sessionId]!.session).viewOnly.value = arguments;
    }
    return '';
  }

  /// Every screen back in its tab (the app closing, the profile changing).
  Future<void> closeAll() async {
    for (final sessionId in _shown.keys.toList()) {
      await bringBack(sessionId);
    }
  }

  void _changed() {
    shown.value = Set.unmodifiable(_shown.keys.toSet());
    if (_shown.isEmpty) {
      _watch?.cancel();
      _watch = null;
    } else {
      _watch ??= Timer.periodic(watchEvery, (_) => unawaited(_look()));
    }
  }

  /// A window was closed with its own button, where the backend hears of it
  /// (a view of the main engine: view_windows.dart): its screen is back in
  /// its tab now, not at the next look.
  Future<void> windowClosed() => _look();

  /// A window its person closed with its own button: the screen is back in
  /// its tab.
  Future<void> _look() async {
    final List<int> open;
    try {
      open = await backend.windowIds();
    } catch (_) {
      return;
    }
    final gone = [
      for (final e in _shown.entries)
        if (!open.contains(e.value.windowId)) e.key,
    ];
    for (final sessionId in gone) {
      await bringBack(sessionId);
    }
  }
}
