// Remote screens: what the views of one session share, kept with the session
// and not with any one of them.
//
// A session can have several views in its life, and two at once: its tab's
// pane, the pane that replaces it when the tab is split or joined (the new
// one is there before the old one goes), and a window of its own that goes on
// showing it while the main window shows Hosts or Settings and no pane at
// all. What must hold whichever of them is there is kept here:
//
// - who sees it: the server is paused only while no view shows the picture;
// - view only, as its person last set it, in whichever view;
// - the clipboard between this device and the remote: one link for the
//   session, shared while any view of it is there and taking the remote's
//   text only while one of them is seen.
import 'package:flutter/foundation.dart';
import 'package:zest_native/screen.dart';
import 'package:zestssh/features/screens/session/screen_clipboard.dart';

class ScreenSessionViews {
  ScreenSessionViews._(this.session);

  static final _all = Expando<ScreenSessionViews>('screen session views');

  /// What the views of [session] share (one for each session; a reconnect's
  /// new session starts anew).
  static ScreenSessionViews of(ScreenSession session) => _all[session] ??= ScreenSessionViews._(session);

  final ScreenSession session;

  // Who sees it.

  final _seenBy = <Object>{};

  /// Whether [who] is among those that see the picture now.
  bool isSeenBy(Object who) => _seenBy.contains(who);

  /// [who] shows the picture now. A session paused because nobody saw it
  /// sends again, the whole picture first. [fresh]: [who] holds no picture
  /// yet (a new view); where another view already sees the session, so that
  /// nothing is resumed, the whole picture is asked for.
  void seenBy(Object who, {bool fresh = false}) {
    final others = _seenBy.isNotEmpty;
    if (!_seenBy.add(who)) return;
    if (session.isClosed) return;
    if (session.isPaused) {
      session.resume();
    } else if (fresh && others) {
      session.fullRefresh();
    }
  }

  /// [who] no longer shows the picture. The server stops sending only when
  /// nobody else does.
  void unseenBy(Object who) {
    if (!_seenBy.remove(who)) return;
    if (_seenBy.isEmpty && !session.isClosed) session.pause();
  }

  /// [who] is gone, without a word on whether the server sends: whoever
  /// takes it away says so first ([unseenBy]).
  void forget(Object who) => _seenBy.remove(who);

  /// How many views see the picture now, and how many are with the
  /// clipboard (tests: a view that went leaves nothing behind).
  @visibleForTesting
  ({int seeing, int clipboard}) get viewCounts => (seeing: _seenBy.length, clipboard: _clipViews.length);

  // View only.

  /// View only as its person last set it for this session, in whichever
  /// view; null until a view has said what the session starts with (the
  /// host's saved option).
  final viewOnly = ValueNotifier<bool?>(null);

  // The clipboard.

  ScreenClipboardLink? _clip;
  final _clipViews = <Object, ({bool Function() shown, VoidCallback? onRemoteTooLarge})>{};
  bool Function()? _covered;

  /// The session's clipboard link, or null while no view shares it.
  ScreenClipboardLink? get clipboard => _clip;

  /// This device's clipboard goes to the remote only when its person pastes
  /// into the picture (the host's option), not as the picture takes the
  /// keyboard. Said by the view that shares the clipboard.
  bool clipboardOnPaste = false;

  /// [view] shares the session's clipboard: the one link of the session, made
  /// for the first view that asks ([on]: whether it starts shared) and kept
  /// until the last has left ([leaveClipboard]). The remote's text is taken
  /// only while some view's [shown] says its picture is seen.
  ///
  /// [recording] (recording mode is on) and [covered] (recording mode covers
  /// this session's picture) are asked for as long as the link lives, also
  /// after [view] has gone: they must not depend on it.
  ScreenClipboardLink shareClipboard(
    Object view, {
    required bool Function() on,
    required bool Function() recording,
    required bool Function() covered,
    required bool Function() shown,
    VoidCallback? onRemoteTooLarge,
    ScreenClipboardIo io = const SystemScreenClipboardIo(),
  }) {
    _clipViews[view] = (shown: shown, onRemoteTooLarge: onRemoteTooLarge);
    _covered = covered;
    return _clip ??= ScreenClipboardLink(
      session,
      on: on(),
      recording: recording,
      shown: () => _clipViews.values.any((v) => v.shown()),
      onRemoteTooLarge: () {
        for (final v in _clipViews.values.toList()) {
          v.onRemoteTooLarge?.call();
        }
      },
      io: io,
    );
  }

  /// A view that shows the session without a link of its own to make (a
  /// window of its own, whose engine holds no clipboard): the link stays
  /// while it is there, and takes the remote's text while its [shown] says so.
  void joinClipboard(Object view, {required bool Function() shown}) =>
      _clipViews[view] = (shown: shown, onRemoteTooLarge: null);

  /// [view] is gone. With the last one the link goes: nothing is shared (the
  /// engine wipes this device's text) until a view opens again.
  void leaveClipboard(Object view) {
    if (_clipViews.remove(view) == null) return;
    // (A view that only joined never made a link: it keeps none alive alone
    // once the views that share it are gone and it goes too.)
    if (_clipViews.isNotEmpty) return;
    _clip?.dispose();
    _clip = null;
    _covered = null;
  }

  bool get _sendsNothing => (viewOnly.value ?? false) || (_covered?.call() ?? false);

  /// The picture took the keyboard in a view that is not the one sharing the
  /// clipboard (a window of its own): this device's clipboard goes to the
  /// remote if it changed since it last went. Not in view only, not under
  /// recording mode's cover, not for a host whose clipboard goes on a paste.
  Future<void> pictureTookKeyboard() async {
    if (clipboardOnPaste || _sendsNothing) return;
    await _clip?.sendLocal();
  }

  /// Its person pastes into the picture of such a view: this device's
  /// clipboard goes to the remote first (not in view only, not under a cover).
  Future<void> pasteIntoPicture() async {
    if (_sendsNothing) return;
    await _clip?.sendLocal();
  }
}
