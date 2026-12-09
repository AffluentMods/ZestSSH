// A screen in a window of its own (4.0), the main window's side, with
// the app's windows played: the window is opened with what it needs and
// nothing that names the host, the session's events are passed on, and the
// screen comes back to its tab when asked, when the window is closed, and
// when the session ends.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zest_native/screen.dart';
import 'package:zest_native/screen_testing.dart';
import 'package:zestssh/features/screens/session/screen_session_views.dart';
import 'package:zestssh/features/screens/window/screen_window_protocol.dart';
import 'package:zestssh/features/screens/window/screen_windows.dart';

import '../screen_clipboard_test.dart' show FakeClipboardIo;
import 'fake_window_backend.dart';

class _Rig {
  _Rig() {
    session = ScreenSession.open(const ScreenConnectOptions.rdp(), native: native);
    engine = native.sessions.single;
    engine.connect(name: 'office-pc', width: 1280, height: 800);
  }

  final native = FakeScreenNative();
  final backend = FakeWindowBackend();
  late final windows = ScreenWindows(backend: backend, watchEvery: const Duration(milliseconds: 40));
  late final ScreenSession session;
  late final FakeScreenSession engine;

  ScreenWindowPayload payload([String sessionId = 's1']) => ScreenWindowPayload(
        sessionId: sessionId,
        handle: session.handle,
        protocol: ScreenProtocol.rdp,
        info: const {'protocol': 'rdp', 'width': 1280, 'height': 800},
      );

  /// This computer's clipboard, and the session's clipboard link as a tab's view shares it ([tab]).
  final io = FakeClipboardIo();
  final tab = Object();
  late final views = ScreenSessionViews.of(session);

  void shareClipboard() => views.shareClipboard(tab,
      on: () => true, recording: () => false, covered: () => false, shown: () => false, io: io);

  int _copies = 0;

  /// Something new is copied on this computer, then how many texts have gone to the remote once
  /// [then] is done.
  Future<int> sentAfter(Future<Object?> Function() then) async {
    io.text = 'copied ${++_copies}';
    await then();
    await pumpEventQueue();
    return engine.clipboard.length;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('opened: a window with the payload and the language, titled without the host, and the tab is told',
      () async {
    final r = _Rig();
    final changes = <Set<String>>[];
    r.windows.shown.addListener(() => changes.add(r.windows.shown.value));
    expect(await r.windows.open(r.session, r.payload()), isTrue);
    final (id, payload) = (r.backend.payloads.keys.single, r.backend.payloads.values.single);
    expect(payload['type'], 'screen');
    expect(payload['sessionId'], 's1');
    expect(payload['handle'], '${r.session.handle}');
    expect(payload.containsKey('locale'), isTrue);
    expect(jsonEncode(payload).contains('office-pc'), isFalse, reason: 'nothing names the host');
    final (frame, title) = r.backend.placed[id]!;
    expect(title, 'ZestSSH');
    expect(frame.size, ScreenWindows.openSize);
    expect(r.windows.isShown('s1'), isTrue);
    expect(changes, [
      {'s1'},
    ]);
    await r.windows.closeAll();
    r.session.close();
  });

  test('a window that went without closing its view leaves none: the main window closes it by the window\'s number',
      () async {
    final r = _Rig();
    // One window after the other, more often than a session has places for views (sixteen).
    for (var n = 1; n <= 20; n++) {
      expect(await r.windows.open(r.session, r.payload()), isTrue);
      final id = r.backend.open.single;
      // What the window's own engine does: a reader of the session, its view the window's.
      final reader =
          ScreenSession.reader(r.session.handle, protocol: ScreenProtocol.rdp, native: r.native, viewOwner: id);
      expect(reader.isClosed, isFalse, reason: 'window $n got no view of the picture');
      expect(r.session.openViews, 1);
      // A view of the main window's own (a display's small picture) is not the window's.
      final own = n == 1 ? r.session.openView(x: 0, y: 0, width: 64, height: 64) : null;
      // The window closes, and its engine is shut down with it: nothing there closes the view.
      await r.windows.bringBack('s1');
      expect(r.session.openViews, own == null ? 0 : 1, reason: 'after window $n');
      own?.close();
      // Its reader's own close, should it still come (a window drawn by the main engine):
      // the view is gone already, and whichever view has its number now is not closed by it.
      final other = r.session.openView(x: 0, y: 0, width: 64, height: 64)!;
      reader.close();
      expect(other.alive, isTrue);
      other.close();
    }
    r.session.close();
  });

  test('opened again: the window it has comes to the front, no second one', () async {
    final r = _Rig();
    await r.windows.open(r.session, r.payload());
    expect(await r.windows.open(r.session, r.payload()), isTrue);
    expect(r.backend.payloads, hasLength(1));
    expect(r.backend.focused, [r.backend.payloads.keys.single]);
    await r.windows.closeAll();
    r.session.close();
  });

  test('what only the owner is told is passed on; new pixels and the clipboard are not', () async {
    final r = _Rig();
    await r.windows.open(r.session, r.payload());
    final id = r.backend.payloads.keys.single;
    r.engine
      ..emit(ScreenEventKind.frame, a: 4)
      ..emit(ScreenEventKind.clipboard, data: Uint8List.fromList(utf8.encode('secret text')))
      ..emit(ScreenEventKind.resize, a: (1600 << 32) | 900)
      ..displays([
        [0, 0, 800, 900],
        [800, 0, 800, 900],
      ])
      ..emit(ScreenEventKind.cursor, a: 1, data: Uint8List(0))
      ..emit(ScreenEventKind.bell);
    await pumpEventQueue();
    final said = [for (final c in r.backend.calls) if (c.$1 == id) c];
    expect(said.every((c) => c.$2 == kScreenWindowEventMethod), isTrue);
    final events = [for (final c in said) decodeScreenWindowEvent(c.$3)];
    expect(events.map((e) => e.runtimeType).toList(), [ScreenResized, ScreenDisplaysChanged, ScreenCursor, ScreenBell]);
    expect(said.any((c) => '${c.$3}'.contains('secret')), isFalse);
    await r.windows.closeAll();
    r.session.close();
  });

  test('brought back: the window closes, the tab is told, nothing more is passed on', () async {
    final r = _Rig();
    await r.windows.open(r.session, r.payload());
    final id = r.backend.payloads.keys.single;
    await r.windows.bringBack('s1');
    expect(r.backend.closed, [id]);
    expect(r.windows.isShown('s1'), isFalse);
    expect(r.windows.shown.value, isEmpty);
    r.backend.calls.clear();
    r.engine.emit(ScreenEventKind.bell);
    await pumpEventQueue();
    expect(r.backend.calls, isEmpty);
    expect(r.session.isClosed, isFalse, reason: 'the session goes on in its tab');
    // Twice is once.
    await r.windows.bringBack('s1');
    expect(r.backend.closed, [id]);
    r.session.close();
  });

  test('the window asks to be brought back: only the window that shows the screen is heard', () async {
    final r = _Rig();
    await r.windows.open(r.session, r.payload());
    final id = r.backend.payloads.keys.single;
    await r.windows.handle(kScreenWindowBackMethod, 's1', id + 5);
    expect(r.windows.isShown('s1'), isTrue, reason: 'another window (an editor) cannot take a screen back');
    await r.windows.handle('screenWindowSomethingElse', 's1', id);
    expect(r.windows.isShown('s1'), isTrue);
    await r.windows.handle(kScreenWindowBackMethod, 'whatever it says', id);
    expect(r.windows.isShown('s1'), isFalse);
    expect(r.backend.closed, [id]);
    r.session.close();
  });

  test('closed with the button of the window itself, which tells nobody: noticed, and the screen is back in its tab',
      () async {
    final r = _Rig();
    await r.windows.open(r.session, r.payload());
    final id = r.backend.payloads.keys.single;
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(r.windows.isShown('s1'), isTrue, reason: 'still open: still there');
    r.backend.open.remove(id);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(r.windows.isShown('s1'), isFalse);
    expect(r.session.isClosed, isFalse);
    // Nothing is watched once no screen has a window.
    final calls = r.backend.calls.length;
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(r.backend.calls, hasLength(calls));
    r.session.close();
  });

  test('the window says it is in front, and that its picture took the keyboard: this computer\'s clipboard goes to '
      'the remote only while the window is in front by its own word, and only for the window that shows the screen',
      () async {
    final r = _Rig()..shareClipboard();
    await r.windows.open(r.session, r.payload());
    final id = r.backend.payloads.keys.single;
    expect(r.windows.isFront('s1'), isFalse, reason: 'not in front until it says so');
    expect(await r.sentAfter(() => r.windows.handle(kScreenWindowFocusMethod, 's1', id)), 0,
        reason: 'the keyboard taken by a window that is not in front moves nothing');

    await r.windows.handle(kScreenWindowFrontMethod, true, id + 5);
    expect(r.windows.isFront('s1'), isFalse, reason: 'another window cannot speak for this screen');
    for (final notYes in <Object?>[null, 'true', 1, 's1']) {
      await r.windows.handle(kScreenWindowFrontMethod, notYes, id);
      expect(r.windows.isFront('s1'), isFalse, reason: 'only a plain yes counts: $notYes');
    }
    await pumpEventQueue();
    expect(r.engine.clipboard, isEmpty);

    expect(await r.sentAfter(() => r.windows.handle(kScreenWindowFrontMethod, true, id)), 1,
        reason: 'coming to the front is a moment to send the clipboard');
    expect(r.windows.isFront('s1'), isTrue);
    expect(await r.sentAfter(() => r.windows.handle(kScreenWindowFrontMethod, true, id)), 1,
        reason: 'said again: nothing new');
    expect(await r.sentAfter(() => r.windows.handle(kScreenWindowFocusMethod, 's1', id + 5)), 1,
        reason: 'another window cannot speak for this screen');
    expect(await r.sentAfter(() => r.windows.handle(kScreenWindowFocusMethod, 'another session it names', id)), 2,
        reason: 'the window is who it is, whatever it says');

    await r.windows.handle(kScreenWindowFrontMethod, false, id);
    expect(r.windows.isFront('s1'), isFalse);
    expect(await r.sentAfter(() => r.windows.handle(kScreenWindowFocusMethod, 's1', id)), 2);

    // A host whose clipboard goes on a paste only: nothing as the window comes to the front or its
    // picture takes the keyboard; a paste sends it, and the window's key waits for that.
    r.views.clipboardOnPaste = true;
    expect(await r.sentAfter(() => r.windows.handle(kScreenWindowFrontMethod, true, id)), 2);
    expect(await r.sentAfter(() => r.windows.handle(kScreenWindowFocusMethod, 's1', id)), 2);
    expect(await r.sentAfter(() => r.windows.handle(kScreenWindowPasteMethod, 's1', id)), 3);
    expect(await r.sentAfter(() => r.windows.handle(kScreenWindowPasteMethod, 's1', id + 5)), 3);
    await r.windows.handle(kScreenWindowFrontMethod, false, id);
    expect(await r.sentAfter(() => r.windows.handle(kScreenWindowPasteMethod, 's1', id)), 3,
        reason: 'a paste in a window that is not in front moves nothing');
    expect(r.windows.isShown('s1'), isTrue, reason: 'neither brings anything back');
    // Back in its tab: no window, so none in front; a new window starts not in front.
    await r.windows.bringBack('s1');
    expect(r.windows.isFront('s1'), isFalse);
    await r.windows.open(r.session, r.payload());
    expect(r.windows.isFront('s1'), isFalse);
    expect(r.windows.isFront('no such session'), isFalse);
    await r.windows.closeAll();
    r.session.close();
  });

  // The window is one of the session's views by its own right: with no tab's view at all (the main
  // window shows Hosts or Settings) the server goes on sending and the clipboard stays shared. (Both
  // were the tab's to keep, and went with it.)
  test('the window sees the session and keeps its clipboard shared with no view of the tab left; brought back '
      'with none, the session is paused and nothing is shared', () async {
    final r = _Rig()..shareClipboard();
    expect(r.engine.clipboardShares, [true]);
    r.views.seenBy(r.tab);
    await r.windows.open(r.session, r.payload());
    final id = r.backend.payloads.keys.single;
    await r.windows.handle(kScreenWindowFrontMethod, true, id);
    await pumpEventQueue();
    // The tab's view goes: its part of the link, and it no longer sees the session.
    r.views
      ..leaveClipboard(r.tab)
      ..unseenBy(r.tab);
    expect((r.session.isPaused, r.engine.pauses), (false, 0), reason: 'the window shows it');
    expect(r.engine.clipboardShares, [true], reason: 'still shared');
    expect(r.views.clipboard, isNotNull);
    // The remote's text comes here while the window is in front, and this computer's goes.
    r.engine.emit(ScreenEventKind.clipboard, data: Uint8List.fromList(utf8.encode('copied there')));
    await pumpEventQueue();
    expect(r.io.written, ['copied there']);
    expect(await r.sentAfter(() => r.windows.handle(kScreenWindowFocusMethod, 's1', id)), greaterThan(0));
    // Behind another program: nothing is taken.
    await r.windows.handle(kScreenWindowFrontMethod, false, id);
    r.engine.emit(ScreenEventKind.clipboard, data: Uint8List.fromList(utf8.encode('copied while away')));
    await pumpEventQueue();
    expect(r.io.written, ['copied there']);

    await r.windows.bringBack('s1');
    expect((r.session.isPaused, r.engine.pauses), (true, 1), reason: 'nobody sees it now');
    expect(r.engine.clipboardShares.last, isFalse, reason: 'no view of the screen: nothing is shared');
    expect(r.views.clipboard, isNull);
    r.session.close();
  });

  test('view only set in the window is the session\'s: only a plain yes or no from the window that shows it is '
      'taken, and nothing of the clipboard is sent for a screen that is only looked at', () async {
    final r = _Rig()..shareClipboard();
    r.views.viewOnly.value = false;
    await r.windows.open(r.session, r.payload());
    final id = r.backend.payloads.keys.single;
    await r.windows.handle(kScreenWindowViewOnlyMethod, true, id + 5);
    expect(r.views.viewOnly.value, isFalse, reason: 'another window cannot speak for this screen');
    for (final neither in <Object?>[null, 'true', 1, 's1']) {
      await r.windows.handle(kScreenWindowViewOnlyMethod, neither, id);
      expect(r.views.viewOnly.value, isFalse, reason: '$neither');
    }
    await r.windows.handle(kScreenWindowViewOnlyMethod, true, id);
    expect(r.views.viewOnly.value, isTrue);
    expect(await r.sentAfter(() => r.windows.handle(kScreenWindowFrontMethod, true, id)), 0,
        reason: 'view only sends nothing');
    expect(await r.sentAfter(() => r.windows.handle(kScreenWindowFocusMethod, 's1', id)), 0);
    expect(await r.sentAfter(() => r.windows.handle(kScreenWindowPasteMethod, 's1', id)), 0);
    for (final neither in <Object?>[null, 'false', 0]) {
      await r.windows.handle(kScreenWindowViewOnlyMethod, neither, id);
      expect(r.views.viewOnly.value, isTrue, reason: 'still view only: $neither');
    }
    await r.windows.handle(kScreenWindowViewOnlyMethod, false, id);
    expect(r.views.viewOnly.value, isFalse);
    expect(await r.sentAfter(() => r.windows.handle(kScreenWindowFocusMethod, 's1', id)), 1);
    await r.windows.closeAll();
    r.session.close();
  });

  test('the session ends: the window is told why, and goes', () async {
    final r = _Rig();
    await r.windows.open(r.session, r.payload());
    final id = r.backend.payloads.keys.single;
    r.engine.closeWith('server_closed', 'the server closed the connection');
    await pumpEventQueue();
    final closed = [for (final c in r.backend.calls) decodeScreenWindowEvent(c.$3)].whereType<ScreenClosed>().single;
    expect(closed.reason, ScreenCloseReason.serverClosed);
    expect(r.backend.closed, [id]);
    expect(r.windows.isShown('s1'), isFalse);
  });

  test('no window for a session that has ended, for a reader, or for the number of another session', () async {
    final r = _Rig();
    final reader = ScreenSession.reader(r.session.handle, protocol: ScreenProtocol.rdp, native: r.native);
    expect(await r.windows.open(reader, r.payload()), isFalse, reason: 'only the owner opens a window');
    reader.close();
    expect(
        await r.windows.open(r.session,
            ScreenWindowPayload(sessionId: 's1', handle: r.session.handle + 1, protocol: ScreenProtocol.rdp)),
        isFalse);
    r.session.close();
    expect(await r.windows.open(r.session, r.payload()), isFalse);
    expect(r.backend.payloads, isEmpty);
  });

  test('a window that cannot be opened: the screen stays in its tab', () async {
    final r = _Rig();
    r.backend.failCreate = StateError('no window');
    expect(await r.windows.open(r.session, r.payload()), isFalse);
    expect(r.windows.isShown('s1'), isFalse);
    expect(r.windows.shown.value, isEmpty);
    r.session.close();
  });

  test('a window made but not placed is closed again: nothing of it is left open, and the screen stays in its tab',
      () async {
    final r = _Rig();
    r.backend.failPlace = StateError('not placed');
    expect(await r.windows.open(r.session, r.payload()), isFalse);
    final id = r.backend.payloads.keys.single;
    expect(r.backend.closed, [id]);
    expect(r.backend.open, isEmpty);
    expect(r.windows.isShown('s1'), isFalse);
    r.session.close();
  });

  test('the window is made where it is placed: its payload names the frame it is placed at', () async {
    final r = _Rig();
    await r.windows.open(r.session, r.payload(), at: const Offset(300, 200));
    final id = r.backend.payloads.keys.single;
    final (frame, _) = r.backend.placed[id]!;
    expect(openFrameOf(r.backend.payloads[id]!), frame);
    expect(frame, const Offset(300, 200) & ScreenWindows.openSize);
    await r.windows.closeAll();
    r.session.close();
  });

  test('brought back: the tab is told only once the window has closed (its view gone), never while both are drawn',
      () async {
    final r = _Rig();
    await r.windows.open(r.session, r.payload());
    final changes = <Set<String>>[];
    r.windows.shown.addListener(() => changes.add(r.windows.shown.value));
    final hold = r.backend.holdClose = Completer<void>();
    final back = r.windows.bringBack('s1');
    await pumpEventQueue();
    expect(r.backend.closed, hasLength(1), reason: 'the window is closing');
    expect(changes, isEmpty, reason: 'the tab does not take the picture while the window still draws it');
    expect(r.windows.isShown('s1'), isTrue);
    // Opened again meanwhile: once the closing window has gone, a new one.
    final again = r.windows.open(r.session, r.payload());
    await pumpEventQueue();
    expect(r.backend.payloads, hasLength(1), reason: 'not while the first is closing');
    hold.complete();
    await back;
    expect(changes.first, isEmpty);
    expect(await again, isTrue);
    expect(r.backend.payloads, hasLength(2));
    r.backend.holdClose = null;
    await r.windows.closeAll();
    r.session.close();
  });

  test('every screen back in its tab at once', () async {
    final r = _Rig();
    final other = ScreenSession.open(const ScreenConnectOptions.vnc(), native: r.native);
    r.native.sessions.last.connect();
    await r.windows.open(r.session, r.payload());
    await r.windows.open(
        other, ScreenWindowPayload(sessionId: 's2', handle: other.handle, protocol: ScreenProtocol.vnc),
        at: const Offset(300, 200));
    expect(r.windows.shown.value, {'s1', 's2'});
    await r.windows.closeAll();
    expect(r.windows.shown.value, isEmpty);
    expect(r.backend.closed, hasLength(2));
    r.session.close();
    other.close();
  });
}
