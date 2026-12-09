// Remote screens (4.0) on computers: a screen's tab (or its pane of a split).
// Its picture (ScreenView) under a slim toolbar; the host's saved scaling and
// view only applied as it opens. While the picture has the focus every key
// goes to the remote, the app's shortcuts too; F8 opens the screen menu and
// lets go of the keyboard. The pull tab on the picture's end edge and the
// toolbar's Menu button open the same panel, and leave the keyboard with the
// picture once it closes. A tab not in front, a window hidden or minimized,
// the pane gone (another section shown), and recording mode's cover pause
// the screen: the server sends nothing until it is seen again, then the whole
// picture. Connecting, dropped and ended are the terminal's own views (the
// terminal area shows them before this pane).
//
// The clipboard (screen_clipboard.dart): the remote's comes to this computer
// while it is shared and recording mode is off; this computer's goes to the
// remote as the picture takes the keyboard, if it changed since it last went.
// The toolbar's switch keeps this computer's choice for the host. The link,
// view only and whether the server sends are the session's
// (screen_session_views.dart), not this pane's: they hold while another view
// of the session is there (the pane that replaces this one in a split or a
// join, a window of its own while the main window shows no pane).
//
// On a tablet's large screen (the computer's shell at touch size) the toolbar
// has the phone's on-screen keyboard as well (ScreenSoftKeyboard, with its row
// of Ctrl, Alt, Esc, Tab and the arrows under the picture), until a hardware
// keyboard is typed on (HardwareKeyboardUse, as a terminal's row of keys).
import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zest_native/screen.dart' show ScreenDisplaySpec, ScreenProtocol, ScreenSession;
import 'package:zestssh/providers/shortcut_overrides_provider.dart';
import 'package:zestssh/features/shortcuts/shortcut_key.dart';
import 'package:zestssh/features/screens/displays/screen_display_keys.dart';
import 'package:zestssh/core/theme/zest_colors.dart';
import 'package:zestssh/features/screens/model/screen_options.dart';
import 'package:zestssh/features/screens/view/screen_full_screen.dart';
import 'package:zestssh/features/screens/session/screen_clipboard.dart';
import 'package:zestssh/features/screens/session/screen_round_trip.dart';
import 'package:zestssh/features/screens/session/screen_session_views.dart';
import 'package:zestssh/features/screens/details/screen_session_details.dart';
import 'package:zestssh/features/screens/displays/screen_display_bars.dart';
import 'package:zestssh/features/screens/hints/screen_held_line.dart';
import 'package:zestssh/features/screens/hints/screen_hint.dart';
import 'package:zestssh/features/screens/menu/screen_text_size.dart';
import 'package:zestssh/features/screens/view/screen_touch.dart' show ScreenTouchMode;
import 'package:zestssh/features/screens/phone/phone_screen_view.dart' show screenTouchPrefKey;
import 'package:zestssh/features/screens/phone/screen_key_bar.dart';
import 'package:zestssh/features/screens/phone/screen_mouse_bar.dart';
import 'package:zestssh/features/screens/menu/screen_session_panel.dart';
import 'package:zestssh/features/screens/screen_settings.dart';
import 'package:zestssh/features/screens/view/screen_display_preview.dart';
import 'package:zestssh/features/screens/session/screen_shell_service.dart';
import 'package:zestssh/features/screens/session/screen_target.dart' show DirectTlsTarget;
import 'package:zestssh/features/screens/view/screen_controller.dart';
import 'package:zestssh/features/screens/view/screen_privacy_cover.dart';
import 'package:zestssh/features/screens/view/screen_pull_tab.dart';
import 'package:zestssh/features/screens/view/screen_soft_keyboard.dart';
import 'package:zestssh/features/screens/view/screen_sound_gate.dart';
import 'package:zestssh/features/screens/view/screen_view.dart';
import 'package:zestssh/features/screens/view/screen_viewport.dart';
import 'package:zestssh/features/screens/window/screen_window_protocol.dart';
import 'package:zestssh/features/screens/window/screen_windows.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/pane_tree_provider.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/window_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/screens/desktop/widgets/session_chrome.dart' show confirmDisconnectSession;
import 'package:zestssh/ui/screens/editor/editor_workspace.dart' show editorWorkspaceProvider;
import 'package:zestssh/ui/screens/terminal/hardware_keyboard_use.dart' show hardwareKeyboardUseProvider;
import 'package:zestssh/config/official_identity.dart' show kZestDocsOrigin;
import 'package:zestssh/ui/widgets/guide_help_button.dart' show openGuide;
import 'package:zestssh/ui/widgets/redacted_text.dart' show RedactableDisplay;
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/utils/platform_utils.dart' show isDesktopPlatform, isTouchLayout;

import 'screen_menu.dart';
import 'screen_span.dart';
import 'screen_toolbar.dart';

/// The scaling a host's saved option starts the tab in. "Resize the remote"
/// fits until VNC servers that resize are supported (a later step).
ScreenFit screenFitOf(ScreenScaling s) => switch (s) {
      ScreenScaling.fit || ScreenScaling.remoteResize => ScreenFit.fit,
      ScreenScaling.oneToOne => ScreenFit.oneToOne,
    };

class ScreenPane extends ConsumerStatefulWidget {
  const ScreenPane({
    super.key,
    required this.sessionId,
    required this.sessionState,
    this.leafId,
    this.front = false,
    this.visible = true,
  });

  final String sessionId;
  final SessionState sessionState;

  /// The pane of the split it is in, if it is in one.
  final String? leafId;

  /// The keyboard's: the tab in front, or its pane in focus in a split.
  final bool front;

  /// On screen: the tab in front (in a split, the one its pane shows, with
  /// or without the focus). Kept behind another, it is paused.
  final bool visible;

  /// Turns tiles into images in widget tests (which have no engine thread).
  @visibleForTesting
  static ScreenTileDecoder? debugDecodeTile;

  /// Puts the window into the system's full screen or takes it out, in
  /// place of the window itself: a test's window, which notes what was asked.
  @visibleForTesting
  static Future<void> Function(bool on)? debugSetWindowFullScreen;

  /// This computer's clipboard, for widget tests.
  @visibleForTesting
  static ScreenClipboardIo? debugClipboard;

  /// The monitors and the window's stretching over them (full screen on all
  /// monitors, 4.1), for widget tests.
  @visibleForTesting
  static MonitorSpanner? debugSpanner;

  @override
  ConsumerState<ScreenPane> createState() => _ScreenPaneState();
}

class _ScreenPaneState extends ConsumerState<ScreenPane> with WidgetsBindingObserver {
  final _focus = FocusNode(debugLabel: 'remote screen');
  late final AppLifecycleListener _life;
  bool _windowHidden = false;

  ScreenController? _c;
  ScreenSession? _session;

  /// What the views of [_session] share, and its clipboard link (the
  /// session's own: this pane is one of the views that share it).
  ScreenSessionViews? _views;
  ScreenClipboardLink? _clip;

  /// A tablet's on-screen keyboard for the remote (the phone's), and whether
  /// it is up with its row of keys.
  ScreenSoftKeyboard? _soft;
  bool _keysShown = false;

  /// The keyboard's height as last seen, to tell when it went away by itself.
  double _lastKeyboardInset = 0;

  /// The person's choices in this tab, kept across a reconnect; the host's
  /// saved ones until they change them.
  ScreenFit? _fit;

  /// An RDP screen whose remote takes the tab's size ("Resize the remote",
  /// the host's saved scaling, or picked here); null until its session is
  /// there.
  bool? _resizeRemote;
  bool? _viewOnly;

  /// The zoom and pan of the view, given to the view of the same screen once
  /// it is connected again.
  ScreenControllerKept? _kept;

  bool _covered = false;

  // The remote's sound for this tab: its person's switch, kept across a
  // reconnect (the new session is told).
  bool _soundWanted = true;
  bool _menuOpen = false;

  /// The session's details are shown over the picture (4.0).
  bool _details = false;

  /// Whether this computer can hold the pointer for relative mouse (asked
  /// once of its own part; false until it has answered).
  bool _pointerHoldHere = false;

  /// The frame rate limit of this tab: the host's until one is picked here.
  int? _frameLimit;

  /// This computer is a Mac: its Command key can go to the remote as Ctrl.
  static bool get _mac => defaultTargetPlatform == TargetPlatform.macOS;

  // What the session offers, for the panel while it is open (it is drawn
  // from this as it changes); whether the picture had the keyboard when the
  // panel opened; and the last thing picked in it.
  final _menuNotifier = ValueNotifier<ScreenMenuState>(const ScreenMenuState(offered: {}));
  bool _heldAtOpen = false;
  ScreenAction? _pickedInPanel;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final now = WidgetsBinding.instance.lifecycleState;
    _windowHidden = now == AppLifecycleState.hidden || now == AppLifecycleState.paused;
    _life = AppLifecycleListener(
      onHide: () => _setWindowHidden(true),
      onShow: () => _setWindowHidden(false),
    );
    WindowService.fullscreen.addListener(_onFullscreen);
    // A monitor plugged in or out: counted again, and on all monitors the
    // span is left (what it covered may be on no monitor now; its bar could
    // be on the one taken away).
    _displays = _spanner.displaysChanged.listen((_) {
      unawaited(_countMonitors());
      if (_spanned) unawaited(_setFullScreen(false));
    });
    _focus.addListener(_onFocus);
    unawaited(_countMonitors());
    ScreenWindows.instance.shown.addListener(_onOwnWindows);
  }

  /// This screen is shown in a window of its own now (4.0): the
  /// tab says so in the picture's place and takes no frames.
  bool get _inOwnWindow => ScreenWindows.instance.isShown(widget.sessionId);

  /// The screen is being moved to a window of its own: the tab draws no
  /// picture and takes no frames from before the window is made until it is
  /// shown there (or could not be), so the session's picture is never drawn
  /// in the tab and in the new window at once.
  bool _handingOver = false;

  /// The picture is somewhere other than this tab, or on its way there.
  bool get _shownElsewhere => _inOwnWindow || _handingOver;

  void _onOwnWindows() {
    if (!mounted) return;
    final there = _shownElsewhere;
    final was = _c?.idle;
    if (was != there) _c?.idle = there;
    // (Drawn again also where idle did not change: a hand-over that ended.)
    setState(() {});
    // Back here: the picture takes the keyboard again.
    if (!there && was == true && widget.front) _takeKeyboardSoon();
  }

  /// Moves the screen to a window of its own, with the choices it has here.
  Future<void> _openOwnWindow() async {
    final shell = _shell;
    final session = _session;
    final c = _c;
    if (shell == null || session == null || c == null || _covered || _handingOver) return;
    final several = c.displays.value.list;
    final alreadyThere = _inOwnWindow;
    if (!alreadyThere) {
      // The tab lets the picture go first (no frame taken or marked, its
      // texture out of the tree), and a frame is drawn without it, before the
      // window and its view are made.
      setState(() => _handingOver = true);
      c.idle = true;
      await _frameDrawn();
      if (!mounted) return;
    }
    final bool opened;
    try {
      opened = await ScreenWindows.instance.open(
        session,
        ScreenWindowPayload(
          sessionId: widget.sessionId,
          handle: session.handle,
          protocol: shell.protocol,
          // What the picture is now, not what the server said when it
          // connected; nothing of the server's name.
          info: {
            'protocol': shell.protocol.name,
            'width': c.desktopWidth > 0 ? c.desktopWidth : c.width,
            'height': c.desktopHeight > 0 ? c.desktopHeight : c.height,
            if (several.length > 1)
              'displays': [
                for (final d in several) [d.x, d.y, d.width, d.height],
              ],
          },
          menuKey: ref.read(screenMenuKeyProvider).name,
          viewOnly: c.viewOnly,
          fit: c.fit.name,
          followViewSize: c.followViewSize,
          textScale: c.textScale,
          frameLimit: c.frameLimit,
          displayCount: c.displayCount,
          smoothScaling: c.smoothScaling,
          commandAsControl: c.keyboard.commandAsControl,
          engineTexture: screenTextureForWindow(ref),
          clipboardOnPaste: _sendsOnPaste,
          panelFolded: [for (final g in ref.read(screenPanelFoldedProvider)) g.name],
          displayKeys: _displayKeys(),
        ),
      );
    } finally {
      if (_handingOver) {
        _handingOver = false;
        // Shown there now, or the window could not be made: the picture back
        // here then, with frames and the keyboard.
        if (mounted) _onOwnWindows();
      }
    }
    if (!opened && mounted) showTopSnackBar(context, AppLocalizations.of(context)!.screenOwnWindowFailed);
  }

  /// A frame drawn from now (one is asked for); at most a second's wait,
  /// where none is drawn (the window hidden).
  Future<void> _frameDrawn() async {
    WidgetsBinding.instance.scheduleFrame();
    try {
      await WidgetsBinding.instance.endOfFrame.timeout(const Duration(seconds: 1));
    } on TimeoutException {
      // Nothing is drawn now: the picture is drawn nowhere either.
    }
  }

  /// The picture took the keyboard: this computer's clipboard goes to the
  /// remote if it changed since it last went (not in view only, not under
  /// recording mode's cover, which takes the keyboard away anyway).
  void _onFocus() {
    if (!_focus.hasFocus || _covered || (_viewOnly ?? false) || _sendsOnPaste) return;
    unawaited(_clip?.sendLocal());
  }

  /// This host's clipboard goes to the remote only when its person pastes
  /// into the screen (ScreenOptions.clipboardOnPaste), not as the picture
  /// takes the keyboard.
  bool get _sendsOnPaste => _shell?.options.clipboardOnPaste ?? false;

  /// A paste into the picture: this computer's clipboard goes to the remote
  /// first, where it is shared (not in view only, not under a cover).
  Future<void> _sendForPaste() async {
    if (_covered || (_viewOnly ?? false)) return;
    await _clip?.sendLocal();
  }

  // A tablet's on-screen keyboard: the phone's (screen_soft_keyboard.dart),
  // its text and deletions typed on the remote as keys, with the phone's row
  // of keys under the picture.

  /// Whether the toolbar offers it: on a touch screen, not in full screen,
  /// and not once a hardware keyboard was typed on ([hardwareRowHidden]: it
  /// is offered again after a tap on the picture once none was for a while,
  /// as a terminal's row of keys comes back), unless it is up now.
  bool _softKeyboardOffered({required bool hardwareRowHidden}) =>
      isTouchLayout && _soft != null && !_fullScreen && (_keysShown || !hardwareRowHidden);

  void _toggleKeys() {
    final soft = _soft;
    if (soft == null) return;
    if (_keysShown) {
      _hideKeys();
      return;
    }
    if ((_viewOnly ?? false) || _covered) return;
    // Asked for: as a terminal's Show keyboard key, it stays offered after a
    // hardware key until one is typed again.
    ref.read(hardwareKeyboardUseProvider.notifier).wantSoftKeyboard();
    setState(() => _keysShown = true);
    soft.show(appearance: Theme.of(context).brightness);
    // The picture keeps the keyboard's own keys (a hardware key still goes).
    _takeKeyboardSoon();
  }

  /// Puts the on-screen keyboard and its row away ([rebuild] false: in a
  /// build, or where one follows).
  void _hideKeys({bool rebuild = true}) {
    if (!_keysShown) return;
    _soft?.hide();
    if (rebuild && mounted) {
      setState(() => _keysShown = false);
    } else {
      _keysShown = false;
    }
  }

  /// The keyboard went away by itself (Android's Back, the iPad's own key):
  /// its row goes with it.
  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final inset = View.of(context).viewInsets.bottom;
    final went = _keysShown && _lastKeyboardInset > 0 && inset == 0;
    _lastKeyboardInset = inset;
    if (went) _hideKeys();
  }

  /// A key from a keyboard that reached the picture on a touch screen: a
  /// hardware keyboard's is noted, and the on-screen keyboard is no longer
  /// offered (Android's on-screen keyboard sends some characters as keys
  /// while it is up: those say nothing then).
  void _noteKey(KeyEvent e) {
    if (!isTouchLayout || !mounted) return;
    ref.read(hardwareKeyboardUseProvider.notifier).key(e,
        softKeyboardOpen: defaultTargetPlatform == TargetPlatform.android && _keysShown);
  }

  void _setWindowHidden(bool hidden) {
    _windowHidden = hidden;
    _sync();
  }

  void _onFullscreen() {
    if (!mounted) return;
    // The window left full screen another way (the system's own button or
    // key, the app's own shortcut): the screen is back in its tab.
    if (_fullScreen && !WindowService.fullscreen.value) {
      _enteredWindowFullScreen = false;
      _portal.hide();
      _fullScreen = false;
      _sayFullScreen(false);
    }
    setState(() {});
  }

  // Full screen (4.0): the picture alone on the whole monitor. The window
  // goes into the system's own full screen, and the picture, with whatever
  // covers it, is drawn over everything the window shows (the app's bars,
  // tabs and side bar are under it and take no pointer), through the
  // window's top overlay. The bar at the top edge, the menu key and
  // Ctrl+Alt+Break lead out (ScreenFullScreenFrame).
  final _portal = OverlayPortalController();
  final _bodyKey = GlobalKey(debugLabel: 'screen-pane-body');

  /// The picture's area (beside the displays' strip), for where the open
  /// panel's pull tab sits.
  final _pictureAreaKey = GlobalKey(debugLabel: 'screen-pane-picture-area');
  bool _fullScreen = false;

  /// Whether going full screen is what put the window into the system's
  /// full screen: only then does leaving take it out again (a window its
  /// person had made full screen before stays so).
  bool _enteredWindowFullScreen = false;

  // Full screen on all monitors (4.1, Windows, RDP): the window stretched
  // over every monitor and the remote asked for one display per monitor;
  // what the remote had before, put back on leaving; how many monitors this
  // PC has, as last asked (the menu offers it with two or more).
  bool _spanned = false;
  List<ScreenDisplaySpec>? _beforeSpan;
  StreamSubscription<void>? _displays;

  /// The displays asked for on all monitors, asked for again of the
  /// controller a reconnect brings (it knew nothing of them, and the remote
  /// went back to one picture across every monitor).
  List<ScreenDisplaySpec>? _spanDisplays;
  int _monitorCount = 0;
  MonitorSpanner get _spanner => ScreenPane.debugSpanner ?? const ChannelMonitorSpanner();

  /// How many monitors this PC has, asked again before the menu shows it.
  Future<void> _countMonitors() async {
    if (defaultTargetPlatform != TargetPlatform.windows && ScreenPane.debugSpanner == null) return;
    final n = (await _spanner.monitors()).length;
    if (mounted && n != _monitorCount) setState(() => _monitorCount = n);
  }

  /// Full screen on all monitors: the remote asked for one display per
  /// monitor, the window over them all, and the full-screen frame (its bar,
  /// the menu key, Ctrl+Alt+Break) to lead out.
  Future<void> _enterSpan() async {
    final c = _c;
    if (c == null || _shownElsewhere || _spanned) return;
    // From the system's own full screen first: the window is stretched from
    // a plain one, and its full screen's end is not taken for this one's.
    if (_fullScreen) await _setFullScreen(false);
    if (!mounted) return;
    final plan = SpanPlan.of(await _spanner.monitors());
    if (!mounted) return;
    if (plan == null) {
      // A monitor unplugged since the menu offered it: said, not nothing.
      unawaited(_countMonitors());
      showTopSnackBar(context, AppLocalizations.of(context)!.screenAllMonitorsFailed, isError: true);
      return;
    }
    if (!await _spanner.span(plan.area)) {
      if (mounted) showTopSnackBar(context, AppLocalizations.of(context)!.screenAllMonitorsFailed, isError: true);
      return;
    }
    if (!mounted) {
      unawaited(_spanner.unspan());
      return;
    }
    // What the remote has now, to ask for again on leaving: its displays, or
    // its one picture.
    final have = c.displays.value.list;
    _beforeSpan = have.length > 1
        ? [
            for (final d in have)
              ScreenDisplaySpec(x: d.x, y: d.y, width: d.width, height: d.height, scale: c.textScale, primary: d.primary),
          ]
        : [
            ScreenDisplaySpec(
              width: c.desktopWidth > 0 ? c.desktopWidth : c.width,
              height: c.desktopHeight > 0 ? c.desktopHeight : c.height,
              scale: c.textScale,
              primary: true,
            ),
          ];
    c.spanDisplays(plan.displays);
    _spanDisplays = plan.displays;
    _spanned = true;
    _enteredWindowFullScreen = false;
    setState(() => _fullScreen = true);
    _portal.show();
    _sayFullScreen(true);
    _takeKeyboardSoon();
  }

  /// Back from all monitors: the window as it was, the remote's displays as
  /// they were (or following the tab again).
  Future<void> _leaveSpan() async {
    if (!_spanned) return;
    _spanned = false;
    _c?.endSpan(before: _beforeSpan);
    _beforeSpan = null;
    _spanDisplays = null;
    await _spanner.unspan();
  }

  /// The keys that show displays 1 to 4 (Settings, Keyboard shortcuts).
  List<ShortcutKey?> _displayKeys({bool watch = false}) {
    final bindings = watch ? ref.watch(shortcutBindingsProvider) : ref.read(shortcutBindingsProvider);
    return [for (final a in screenDisplayActions) bindings.bindingFor(a)];
  }

  /// Tells the shell which screen is in full screen ([screenFullScreenSessionProvider]).
  void _sayFullScreen(bool on) {
    final said = ref.read(screenFullScreenSessionProvider.notifier);
    _said = said;
    if (on) {
      said.state = widget.sessionId;
    } else if (said.state == widget.sessionId) {
      said.state = null;
    }
  }

  /// Where [_sayFullScreen] said it, for [dispose], which may not read providers.
  StateController<String?>? _said;

  Future<void> _windowFullScreen(bool on) async {
    final set = ScreenPane.debugSetWindowFullScreen;
    if (set != null) {
      await set(on);
      WindowService.fullscreen.value = on;
      return;
    }
    await WindowService.instance?.setFullscreen(on);
  }

  /// Into full screen or out of it. Out of it the window is as it was
  /// before: its size, its place and whether it was maximised are the
  /// system's to put back, which it does for a window it made full screen.
  Future<void> _setFullScreen(bool on) async {
    if (on == _fullScreen || !mounted) return;
    if (on) {
      if (_shownElsewhere || _c == null) return;
      final was = WindowService.fullscreen.value;
      if (!was) {
        try {
          await _windowFullScreen(true);
        } catch (_) {
          // The window could not change: the screen stays in its tab.
          return;
        }
      }
      if (!mounted) return;
      _enteredWindowFullScreen = !was;
      // The on-screen keyboard's row stays in the tab, under the full screen.
      _hideKeys(rebuild: false);
      setState(() => _fullScreen = true);
      _portal.show();
      _sayFullScreen(true);
    } else {
      // On all monitors: the window and the remote's displays put back first.
      await _leaveSpan();
      if (!mounted) return;
      final leave = _enteredWindowFullScreen;
      _enteredWindowFullScreen = false;
      setState(() => _fullScreen = false);
      _portal.hide();
      _sayFullScreen(false);
      if (leave && WindowService.fullscreen.value) {
        try {
          await _windowFullScreen(false);
        } catch (_) {
          // Left as the system has it: its own key still leaves it.
        }
      }
    }
    if (mounted) _takeKeyboardSoon();
  }

  ScreenShellService? get _shell {
    final s = widget.sessionState.session?.shell;
    return s is ScreenShellService ? s : null;
  }

  /// A controller for the session the shell has now (a reconnect brings
  /// another one).
  void _attach() {
    final shell = _shell;
    final session = shell?.session;
    if (identical(session, _session)) return;
    _detach();
    _session = session;
    if (session == null || shell == null) return;
    // Whether this device draws a screen as one texture: its setting, as a view starts.
    screenDrawingAtStart(ref);
    final c = ScreenController(session, decodeTile: ScreenPane.debugDecodeTile)
      ..measureRoundTrip = screenRoundTripOf(shell)
      ..soundWanted = _soundWanted;
    final views = _views = ScreenSessionViews.of(session);
    // Recording mode is asked of the app's state, not of this pane: the link
    // outlives the pane while a window of its own shows the session. With no
    // state left to ask, nothing is taken and nothing is sent.
    final app = ProviderScope.containerOf(context, listen: false);
    final sessionId = widget.sessionId;
    bool asked(bool Function() read) {
      try {
        return read();
      } catch (_) {
        return true;
      }
    }

    views.clipboardOnPaste = shell.options.clipboardOnPaste;
    _clip = views.shareClipboard(
      this,
      on: () => screenClipboardOnFor(ref.read(sharedPreferencesProvider), shell.options,
          inTeam: shell.inTeam, connectionId: shell.connectionId),
      recording: () => asked(() => app.read(recordingModeProvider)),
      covered: () => asked(() => screenCoveredWhileRecording(
            recording: app.read(recordingModeProvider),
            behaviour: app.read(screenRecordingBehaviourProvider),
            shown: app.read(screenShownWhileRecordingProvider).contains(sessionId),
          )),
      // Seen here: this tab in front, the window shown and in front, nothing
      // over it. (Its picture in a window of its own is seen while that
      // window is in front by its own word, which the window's own part of
      // the link answers, whatever the main window shows.) A window behind
      // another program, or minimised, takes nothing from the remote's
      // clipboard.
      shown: () =>
          mounted &&
          !_covered &&
          !_shownElsewhere &&
          _seen &&
          !_windowHidden &&
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.inactive,
      onRemoteTooLarge: () {
        if (mounted) showTopSnackBar(context, AppLocalizations.of(context)!.screenClipboardRemoteTooLarge);
      },
      io: ScreenPane.debugClipboard ?? const SystemScreenClipboardIo(),
    );
    c.fit = _fit ??= screenFitOf(shell.options.scaling);
    // The details stay shown across a reconnect: the new session is sampled.
    c.detailsShown = _details;
    // Whether this computer can hold the pointer, for the panel's switch.
    unawaited(c.hold.capture.available().then((here) {
      if (mounted && here != _pointerHoldHere) setState(() => _pointerHoldHere = here);
    }));
    // RDP: how many displays the host asks for (4.0), so a view that
    // follows its size asks for that many at the new size.
    c.displayCount = shell.protocol == ScreenProtocol.rdp ? shell.options.displayCount : 1;
    c.textScale = shell.protocol == ScreenProtocol.rdp ? shell.options.textScale : 0;
    // The limit picked here before stays across a reconnect; else the host's.
    c.frameLimit = _frameLimit ??= shell.options.frameLimit;
    c.keyboard.commandAsControl = _mac && ref.read(screenCommandAsControlProvider);
    // Counted for the session's connection log (numbers only).
    c.keyboard.counts = shell.keyCounts;
    c.smoothScaling = ref.read(screenSmoothScalingProvider);
    // RDP: the remote's screen follows the tab's size where the host says so
    // (or it was picked here before), shown fitted until it has.
    c.followViewSize = _resizeRemote ??=
        shell.protocol == ScreenProtocol.rdp && shell.options.scaling == ScreenScaling.remoteResize;
    c.onResizeUnavailable = () {
      if (!mounted) return;
      setState(() => _resizeRemote = false);
      showTopSnackBar(context, AppLocalizations.of(context)!.screenResizeUnavailable);
    };
    // View only is the session's: as its person last set it in any view of
    // it (the pane before this one, its own window). A session nobody has
    // said it for starts with this tab's from before a reconnect, else the
    // host's saved option.
    final viewOnly = _viewOnly = views.viewOnly.value ?? _viewOnly ?? shell.options.viewOnly;
    views.viewOnly
      ..value = viewOnly
      ..addListener(_onSessionViewOnly);
    c.viewOnly = viewOnly;
    c.keyboard.onPaste = shell.options.clipboardOnPaste ? _sendForPaste : null;
    // Shown in a window of its own (the area was left and come back to
    // meanwhile): this view takes nothing, and does not stop the server.
    c.idle = _shownElsewhere;
    final kept = _kept;
    if (kept != null) {
      c.restore(kept);
      // (What this tab's view was left at; view only is the session's.)
      c.viewOnly = viewOnly;
    }
    // On a touch screen (a tablet in the computer layout): the finger's way
    // this host was last given on this device, else Settings' (4.2; the pane
    // took fingers as Touch whatever either said).
    if (isTouchLayout) {
      final id = shell.connectionId;
      final saved = id == null ? null : ref.read(sharedPreferencesProvider).getString(screenTouchPrefKey(id));
      c.touchMode = switch (saved) {
        'mouse' => ScreenTouchMode.mousePointer,
        'touch' => ScreenTouchMode.touch,
        _ => ref.read(screenTouchDefaultProvider),
      };
    }
    _c = c;
    c.addListener(_onController);
    _soft = isTouchLayout ? ScreenSoftKeyboard(c.keyboard) : null;
    // Reconnected while on all monitors: the new controller asks for one
    // display per monitor again.
    final spanned = _spanDisplays;
    if (_spanned && spanned != null) c.spanDisplays(spanned);
    // This view holds the sound from now on (what a window of its own held
    // for it while no tab showed it comes back here).
    ScreenSoundGate.of(session).release(ScreenSoundGate.ownWindow(widget.sessionId));
    // (A session paused by a view of it that went, the area left for another
    // section and come back to, sends again as its new controller is made:
    // the whole picture.)
    _sync();
    if (widget.front) _takeKeyboardSoon();
  }

  /// View only was set in another view of the session (its own window).
  void _onSessionViewOnly() {
    final now = _views?.viewOnly.value;
    if (now == null || now == _viewOnly) return;
    _viewOnly = now;
    _c?.viewOnly = now;
    if (!mounted) return;
    // Nothing is typed in view only: the on-screen keyboard goes.
    if (now) _hideKeys(rebuild: false);
    setState(() {});
  }

  void _detach() {
    // This pane's part of the session's clipboard: the link itself goes with
    // the last view of the session, not with this one.
    _views?.viewOnly.removeListener(_onSessionViewOnly);
    _views?.leaveClipboard(this);
    _views = null;
    _clip = null;
    _soft?.hide();
    _soft = null;
    _keysShown = false;
    final c = _c;
    if (c == null) return;
    c.removeListener(_onController);
    if (c.viewport.hasRemote) _kept = c.kept();
    // Shown in a window of its own: that window is seen, and plays its sound
    // on (until it closes, or the lock or recording mode silences it:
    // screen_sound_guard.dart). Otherwise the sound stops with this view.
    if (_inOwnWindow) c.handSoundToOwnWindow(widget.sessionId);
    // This view sees it no more: the server stops sending until a view comes
    // back, unless another view of the session shows it now.
    c.pause();
    c.dispose();
    _c = null;
  }

  /// Whether the picture was zoomed in as the pane last drew its bar (which
  /// offers the whole screen again while it is).
  bool _zoomedDrawn = false;

  /// The controller moved on (a pinch, a frame): the bar is drawn again where
  /// the zoom came or went.
  void _onController() {
    final zoomed = _c?.viewport.isZoomed ?? false;
    if (zoomed != _zoomedDrawn && mounted) setState(() {});
  }

  /// The whole screen again: the zoom goes, the scaling stays.
  void _wholeScreen() {
    _c?.resetZoom();
    setState(() {});
    _takeKeyboardSoon();
  }

  /// The in-app editor is in front of the terminals' area, which stays
  /// mounted behind it: nothing of this pane is seen then.
  bool _behindEditor = false;

  /// On screen: the tab in front (or its pane shown in a split), and not
  /// behind the editor.
  bool get _seen => widget.visible && !_behindEditor;

  /// Paused unless it is seen.
  void _sync() {
    final c = _c;
    if (c == null) return;
    if (_seen && !_windowHidden && !_covered) {
      c.resume();
    } else {
      c.pause();
    }
  }

  @override
  void didUpdateWidget(ScreenPane old) {
    super.didUpdateWidget(old);
    _attach();
    if (old.visible != widget.visible) _sync();
    if (widget.front && !old.front) _takeKeyboardSoon();
    // Another tab or pane has the keyboard now: the on-screen one goes.
    if (old.front && !widget.front) _hideKeys(rebuild: false);
  }

  /// The keyboard to the picture, once this frame is laid out: not under a
  /// dialog or the menu, not while it is covered. Under a dialog (a question
  /// asked in the main window while a screen reached through an SSH host
  /// connects) it is owed, and taken when the dialog has gone
  /// ([didChangeDependencies]): refused once and never asked again, keys
  /// typed after the question went nowhere until the picture was clicked.
  void _takeKeyboardSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // (Shown in a window of its own: that window's picture has it; back
      // here, it is asked for again.)
      if (!mounted || !widget.front || _covered || _c == null || _shownElsewhere) return;
      // Under the session panel too: owed, and given when it closes
      // ([_openMenu]) unless what was picked there let go of the keyboard.
      // Refused there once, it was never asked again.
      if (_menuOpen || !(ModalRoute.of(context)?.isCurrent ?? true)) {
        _keyboardOwed = true;
        return;
      }
      _keyboardOwed = false;
      _focus.requestFocus();
    });
  }

  /// The picture asked for the keyboard under a dialog ([_takeKeyboardSoon]).
  bool _keyboardOwed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // (Read here so a dialog going calls this again.)
    final current = ModalRoute.of(context)?.isCurrent ?? true;
    // (The panel closing settles its own: [_openMenu].)
    if (_keyboardOwed && current && !_menuOpen) {
      _keyboardOwed = false;
      _takeKeyboardSoon();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    WindowService.fullscreen.removeListener(_onFullscreen);
    unawaited(_displays?.cancel());
    // Closed while on all monitors: the window is put back.
    if (_spanned) {
      _spanned = false;
      unawaited(_spanner.unspan());
    }
    // Closed while in full screen (the session ended, its tab was closed):
    // the window is put back as this screen found it.
    if (_fullScreen && _enteredWindowFullScreen && WindowService.fullscreen.value) {
      unawaited(_windowFullScreen(false).catchError((Object _) {}));
    }
    final said = _said;
    if (_fullScreen && said != null) {
      final id = widget.sessionId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        try {
          if (said.state == id) said.state = null;
        } catch (_) {
          // The app's state went with it.
        }
      });
    }
    _focus.removeListener(_onFocus);
    ScreenWindows.instance.shown.removeListener(_onOwnWindows);
    _life.dispose();
    _detach();
    _focus.dispose();
    _menuNotifier.dispose();
    super.dispose();
  }

  // The menu and the actions.

  /// Opens the session panel (4.0): on the menu key, which never
  /// reaches the remote, and from the bar's last button ([fromBar]). While it
  /// is open the keyboard is the panel's. A switch or a choice keeps it open
  /// and it shows the new state; an action done once closes it first.
  Future<void> _openMenu({bool fromBar = false}) async {
    if (_menuOpen || !mounted) return;
    // The picture had the keyboard (the menu key is only heard while it has):
    // it gets it back when the panel closes.
    final held = _focus.hasFocus || !fromBar;
    _heldAtOpen = held;
    _pickedInPanel = null;
    // How many monitors there are now: one plugged in or out since the pane
    // opened changes whether All monitors is offered.
    unawaited(_countMonitors().then((_) {
      if (mounted && _menuOpen) _menuNotifier.value = _menuState(keyboardHeld: held);
    }));
    setState(() => _menuOpen = true);
    _menuNotifier.value = _menuState(keyboardHeld: held);
    final c = _c;
    // The panel's pull tab at the height of the picture's own (its middle),
    // in the tab, a split's pane or full screen alike.
    final area = _pictureAreaKey.currentContext?.findRenderObject();
    final tabCentreY = area is RenderBox && area.hasSize && area.attached
        ? area.localToGlobal(area.size.center(Offset.zero)).dy
        : null;
    await showScreenPanel(
      context,
      state: _menuNotifier,
      onAction: (a) {
        _pickedInPanel = a;
        unawaited(_act(a));
      },
      menuKey: ref.read(screenMenuKeyProvider),
      displays: c?.displays,
      onDisplay: c?.showDisplay,
      pullTab: true,
      pullTabCentreY: tabCentreY,
    );
    if (!mounted) return;
    setState(() => _menuOpen = false);
    // Closed: the keyboard back where it was, unless what was picked last let
    // go of it (Release the keyboard) or asks a question of its own
    // (Disconnect), which has the keyboard now.
    final last = _pickedInPanel;
    // Also where the picture asked for the keyboard while the panel was open
    // (it was not to be had then).
    final owed = _keyboardOwed;
    if (last == ScreenAction.releaseKeyboard || last == ScreenAction.disconnect) {
      _keyboardOwed = false;
    } else if (held || owed) {
      _takeKeyboardSoon();
    }
  }

  /// Whether this screen's clipboard can be turned on or off here: not
  /// before it is connected, nor on a team host whose editor locked it off.
  bool get _clipboardTogglable =>
      _clip != null && (_shell?.options.clipboardTogglable(inTeam: _shell?.inTeam ?? false) ?? false);

  /// What this session offers now, for whatever draws its menu.
  ScreenMenuState _menuState({bool? keyboardHeld}) => ScreenMenuState.of(
        phone: false,
        // A tablet in the computer layout (4.2): a finger's two ways, and
        // the mouse's buttons for it.
        touchPane: isTouchLayout,
        touchMode: isTouchLayout ? _c?.touchMode : null,
        mouseButtonsOn: ref.read(screenMouseBarProvider),
        fit: _fit ?? ScreenFit.fit,
        zoomed: _c?.viewport.isZoomed ?? false,
        viewOnly: _viewOnly ?? false,
        fullScreen: _fullScreen,
        allMonitorsOffered: (defaultTargetPlatform == TargetPlatform.windows || ScreenPane.debugSpanner != null) &&
            _shell?.protocol == ScreenProtocol.rdp &&
            _monitorCount > 1 &&
            !_covered,
        allMonitorsOn: _spanned,
        keyboardHeld: keyboardHeld ?? _focus.hasFocus,
        canResizeRemote: _shell?.protocol == ScreenProtocol.rdp,
        resizingRemote: _resizeRemote ?? false,
        clipboardTogglable: _clipboardTogglable,
        clipboardOn: _clip?.on.value ?? false,
        detailsShown: _details,
        filesOffered: _shell?.carrier != null,
        relativeAsked: _shell?.protocol == ScreenProtocol.rdp && (_shell?.options.relativeMouse ?? false),
        relativeTaken: _c?.relativeTaken ?? false,
        relativeHere: _pointerHoldHere,
        relativeOn: _c?.relativeMouse ?? false,
        textSizeOffered: _shell?.protocol == ScreenProtocol.rdp,
        commandKeyOffered: _mac,
        commandAsControl: _mac && ref.read(screenCommandAsControlProvider),
        smoothScaling: ref.read(screenSmoothScalingProvider),
        // Not while recording mode covers the picture: a window would show it.
        ownWindowOffered: isDesktopPlatform && !_covered,
        covered: _covered,
        // What the session asked of its server (a large tablet shows this pane
        // too, and asks for no sound unless its host's switch says so).
        soundAsked: _shell?.soundAsked ?? false,
        soundHere: _c?.soundUnavailable == null,
        soundOn: _soundWanted,
      );

  Future<void> _act(ScreenAction a) async {
    final c = _c;
    // Asked of the session as it is now, not as it was when the panel or
    // the bar drew the row: what is no longer offered does nothing.
    if (!mounted || !_menuState(keyboardHeld: true).enabled(a)) return;
    final l10n = AppLocalizations.of(context)!;
    if (a.sendsKeys) {
      c?.keyboard.sendChord(a.keysWith(ref.read(screenMenuKeyProvider)));
    } else if (a.fitMode != null) {
      // A scaling of the picture: the remote keeps the size it has.
      setState(() {
        _fit = a.fitMode;
        _resizeRemote = false;
      });
      c?.fit = a.fitMode!;
      c?.followViewSize = false;
    } else if (a.touchMode != null) {
      // Touch or Mouse pointer, this host's on this device (as a phone keeps
      // it, under the same key).
      final next = a.touchMode!;
      if (c == null || c.touchMode == next) return;
      setState(() => c.touchMode = next);
      final id = _shell?.connectionId;
      if (id != null) {
        unawaited(ref
            .read(sharedPreferencesProvider)
            .setString(screenTouchPrefKey(id), next == ScreenTouchMode.mousePointer ? 'mouse' : 'touch'));
      }
    } else if (a == ScreenAction.remoteResize) {
      setState(() {
        _fit = ScreenFit.fit;
        _resizeRemote = true;
      });
      c?.fit = ScreenFit.fit;
      c?.followViewSize = true;
    } else {
      switch (a) {
        case ScreenAction.viewOnly:
          setState(() => _viewOnly = !(_viewOnly ?? false));
          c?.viewOnly = _viewOnly!;
          // The session's, for every view of it.
          _views?.viewOnly.value = _viewOnly;
          // Nothing is typed in view only: the on-screen keyboard goes.
          if (_viewOnly!) _hideKeys();
        case ScreenAction.fullScreen:
          await _setFullScreen(!_fullScreen);
          return;
        case ScreenAction.allMonitors:
          if (_spanned) {
            await _setFullScreen(false);
          } else {
            await _enterSpan();
          }
          return;
        case ScreenAction.refresh:
          _session?.fullRefresh();
        case ScreenAction.clipboard:
          if (_clipboardTogglable) await _toggleClipboard();
        case ScreenAction.files:
          // The SSH host's files, over the screen's own connection, in the
          // tab's SFTP dock (the desktop shell opens it).
          ref.read(screenFilesRequestProvider.notifier).state = widget.sessionId;
          return;
        case ScreenAction.relativeMouse:
          // On: the next click in the picture holds the pointer. Off: it is let go.
          if (c != null && _menuState().enabled(a)) setState(() => c.relativeMouse = !c.relativeMouse);
        case ScreenAction.ownWindow:
          await _openOwnWindow();
          return;
        case ScreenAction.sound:
          // This session's: kept for a reconnect, not for the host.
          setState(() => _soundWanted = !_soundWanted);
          c?.soundWanted = _soundWanted;
        case ScreenAction.mouseButtons:
          // This device's choice, for every screen it shows (4.2).
          ref.read(screenMouseBarProvider.notifier).set(shown: !ref.read(screenMouseBarProvider));
          setState(() {});
        case ScreenAction.smoothScaling:
          // This computer's choice, for every screen it shows (the listener in build tells the picture).
          ref.read(screenSmoothScalingProvider.notifier).set(on: !ref.read(screenSmoothScalingProvider));
          setState(() {});
        case ScreenAction.commandAsControl:
          // This Mac's choice, for every screen it opens (the listener in build tells the keyboard).
          if (_mac) {
            ref.read(screenCommandAsControlProvider.notifier).set(on: !ref.read(screenCommandAsControlProvider));
            setState(() {});
          }
        case ScreenAction.frameLimit:
          if (c != null) {
            final picked = await showScreenFrameLimitQuestion(context, current: c.frameLimit);
            if (picked != null && mounted) {
              _frameLimit = picked;
              c.frameLimit = picked;
            }
          }
        case ScreenAction.textSize:
          // Asked in a question of its own; the remote is told at once.
          if (c != null) {
            final picked = await showScreenTextSizeQuestion(context, current: c.textScale);
            if (picked != null && mounted) c.setTextScale(picked);
          }
        case ScreenAction.sessionDetails:
          // Sampled only while shown.
          setState(() => _details = !_details);
          c?.detailsShown = _details;
        case ScreenAction.releaseKeyboard:
          _focus.unfocus();
          showTopSnackBar(context, l10n.screenKeyboardReleased);
          return;
        case ScreenAction.disconnect:
          await confirmDisconnectSession(context, ref, widget.sessionId, widget.sessionState);
          return;
        default:
      }
    }
    // The keyboard back to the picture after what it was taken from it for.
    if (mounted) _takeKeyboardSoon();
  }

  /// The toolbar's clipboard switch: this computer's choice for the host,
  /// said in the team's log where its vault logs sessions.
  Future<void> _toggleClipboard() async {
    final clip = _clip;
    if (clip == null) return;
    final on = !clip.on.value;
    clip.on.value = on;
    setState(() {});
    final l10n = AppLocalizations.of(context)!;
    showTopSnackBar(context, on ? l10n.screenClipboardOn : l10n.screenClipboardOff);
    await saveScreenClipboardChoice(ref.read(sharedPreferencesProvider),
        connectionId: _shell?.connectionId, sessionId: widget.sessionId, on: on);
    // Turned on with the picture holding the keyboard: what this computer
    // holds goes now.
    if (on && _focus.hasFocus && !(_viewOnly ?? false) && !_sendsOnPaste) unawaited(clip.sendLocal());
    if (mounted) _takeKeyboardSoon();
  }

  /// How the screen is protected, for the lock's tooltip.
  String? _security(AppLocalizations l10n) {
    final shell = _shell;
    final info = shell?.connectedInfo;
    if (shell == null || info == null) return null;
    if (shell.viaCarrier) {
      return l10n.screenSecurityViaSsh(Redactable.host(shell.carrierLabel ?? '').displayIn(ref));
    }
    if (info.tls == null) return null;
    // VeNCrypt is VNC's own TLS, for a VNC host reached directly; an RDP
    // host (RDP inside TLS) and a Proxmox console are TLS alone.
    return shell.protocol == ScreenProtocol.vnc && shell.target is DirectTlsTarget
        ? l10n.screenSecurityTls
        : l10n.screenSecurityTlsOnly;
  }

  void _focusPane() {
    // As a terminal's pane: the pane in focus, and the session the tab's
    // tools act on, one frame later (never mid-gesture).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final leaf = widget.leafId;
      if (leaf != null && ref.read(focusedPaneProvider) != leaf) {
        ref.read(focusedPaneProvider.notifier).state = leaf;
      }
      if (ref.read(v3ActiveSessionTabProvider) != widget.sessionId) {
        ref.read(v3ActiveSessionTabProvider.notifier).state = widget.sessionId;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final covered = screenCoveredWhileRecording(
      recording: ref.watch(recordingModeProvider),
      behaviour: ref.watch(screenRecordingBehaviourProvider),
      shown: ref.watch(screenShownWhileRecordingProvider).contains(widget.sessionId),
    );
    final menuKey = ref.watch(screenMenuKeyProvider);
    // Behind the editor (the area is kept, off stage): as a tab behind
    // another, paused, and nothing of the remote's clipboard is taken.
    final behindEditor = ref.watch(editorWorkspaceProvider.select((w) => w.hostedInShell && w.front));
    if (behindEditor != _behindEditor) {
      _behindEditor = behindEditor;
      // (Paused or resumed once this build is done: not mid-build.)
      scheduleMicrotask(() {
        if (mounted) _sync();
      });
    }
    // The open panel follows the session (it redraws after this frame).
    if (_menuOpen) _menuNotifier.value = _menuState(keyboardHeld: _heldAtOpen);
    if (covered != _covered) {
      _covered = covered;
      if (covered) {
        _focus.unfocus();
        _hideKeys(rebuild: false);
      }
      // (Paused or resumed once this build is done: not mid-build.)
      scheduleMicrotask(() {
        if (!mounted) return;
        // Recording mode covers the picture: not in a window that would show
        // it. (Out of the build too: on Windows the windows of their own are
        // drawn from the app's root, which closing one changes.)
        if (_covered && _inOwnWindow) unawaited(ScreenWindows.instance.bringBack(widget.sessionId));
        _sync();
        if (!covered && widget.front) _takeKeyboardSoon();
      });
    }
    // A tab picked (its pill, a key): the one in front takes the keyboard.
    ref.listen(screenSmoothScalingProvider, (_, on) => _c?.smoothScaling = on);
    ref.listen(screenCommandAsControlProvider, (_, on) {
      _c?.keyboard.commandAsControl = _mac && on;
    });
    ref.listen(terminalKeyboardAskProvider, (_, _) {
      if (widget.front) _takeKeyboardSoon();
    });
    _attach();
    final c = _c;
    // Sound plays only while the picture may be seen: no recording cover
    // over it and the app not locked. (A computer's tab behind another, or a
    // minimised window, still plays it, as another program's sound does.)
    c?.soundAllowed = !covered && !ref.watch(isAppLockedProvider);
    // Full screen is for the screen its person is at: a tab that is no
    // longer in front, a screen taken to a window of its own or a session
    // that ended leaves it.
    if (_fullScreen && (!widget.front || _shownElsewhere || c == null)) {
      scheduleMicrotask(() => unawaited(_setFullScreen(false)));
    }
    c?.keyboard.onLeaveFullScreen = _fullScreen ? () => unawaited(_setFullScreen(false)) : null;
    // In full screen the system keys (the Windows key, Alt+Tab...) are the
    // remote's, unless Settings says otherwise (4.1, Windows).
    c?.systemKeysWanted = _fullScreen && defaultTargetPlatform == TargetPlatform.windows && ref.watch(screenSystemKeysProvider);
    // Alt and a digit (unless changed): that display, caught before the remote has it.
    // A hardware keyboard's key on a touch screen is noted first.
    if (c != null) {
      c.keyboard.onAppKey = (e) {
        _noteKey(e);
        return showDisplayForKey(_displayKeys(), c, e);
      };
    }
    final hardwareRowHidden = isTouchLayout && ref.watch(hardwareKeyboardUseProvider).rowHidden;
    // Zoomed in (a pinch on a tablet, a trackpad's pinch): the bar and full
    // screen's bar offer the whole screen again, as a phone's bar does.
    final zoomed = _zoomedDrawn = c?.viewport.isZoomed ?? false;
    // Their labels for full screen's buttons, following a change in Settings.
    final displayKeyLabels = [for (final k in _displayKeys(watch: true)) k?.displayLabel];
    if (_inOwnWindow) {
      return _InOwnWindow(
        key: ValueKey('screen-pane-${widget.sessionId}'),
        onBack: () => unawaited(ScreenWindows.instance.bringBack(widget.sessionId)),
      );
    }
    // On its way to a window of its own: no picture here meanwhile.
    if (_handingOver) {
      return ColoredBox(
        key: ValueKey('screen-handing-over-${widget.sessionId}'),
        color: AppColors.screenLetterbox,
        child: const SizedBox.expand(),
      );
    }
    // The picture and what lies over it (a cover, the hints, the held
    // pointer's line): one subtree with one key, so it moves between its tab
    // and the full screen without being made anew.
    final Widget body = KeyedSubtree(
      key: _bodyKey,
      child: c == null
              ? const ColoredBox(color: AppColors.screenLetterbox, child: SizedBox.expand())
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // The strip of the remote's displays, left of the picture:
                    // nothing while there is one display. Open or closed is
                    // this computer's, kept until its person changes it.
                    // In full screen the frame has buttons for them instead,
                    // beside the picture.
                    if (!_fullScreen)
                    ScreenDisplayStrip(
                      displays: c.displays,
                      onDisplay: c.showDisplay,
                      // A small live picture of each, read through a view of
                      // the session's picture; a plain box while recording
                      // mode covers the remote.
                      preview: (index, size) => ScreenDisplayPreview(
                        key: ValueKey('screen-display-preview-$index'),
                        controller: c,
                        index: index,
                        size: size,
                        covered: covered,
                        decodeTile: ScreenPane.debugDecodeTile,
                      ),
                      open: ref.watch(screenDisplayStripOpenProvider),
                      onOpenChanged: (open) => ref.read(screenDisplayStripOpenProvider.notifier).set(open: open),
                    ),
                    Expanded(
                      child: Stack(
                  key: _pictureAreaKey,
                  fit: StackFit.expand,
                  children: [
                    Listener(
                      behavior: HitTestBehavior.translucent,
                      onPointerDown: (_) {
                        _focusPane();
                        // On a touch screen: the on-screen keyboard is offered
                        // again once no hardware key came for a while.
                        if (isTouchLayout) ref.read(hardwareKeyboardUseProvider.notifier).tapped();
                      },
                      child: ScreenView(
                        key: ValueKey('screen-view-${widget.sessionId}'),
                        controller: c,
                        focusNode: _focus,
                        autofocus: false,
                        insets: EdgeInsets.zero,
                        onMenuKey: () => unawaited(_openMenu()),
                        menuKey: menuKey.logical,
                        // A computer's keyboard; a tablet's has its own on-screen one.
                        catchText: !isTouchLayout,
                      ),
                    ),
                    // The mouse's buttons and wheel for fingers (4.2), as a
                    // phone's screen has them: in Mouse pointer mode, where
                    // its switch is on.
                    if (isTouchLayout &&
                        ref.watch(screenMouseBarProvider) &&
                        c.touchMode == ScreenTouchMode.mousePointer &&
                        !(_viewOnly ?? false) &&
                        !covered)
                      Positioned.fill(
                        child: ScreenMouseControls(touch: c.touch, inset: const EdgeInsets.fromLTRB(6, 6, 6, 10)),
                      ),
                    // The session's details, over the picture's top end corner.
                    // Not while recording mode covers the remote: its numbers
                    // are the session's own, but the card would sit on the cover.
                    if (_details && !covered)
                      PositionedDirectional(
                        top: 10,
                        end: 10,
                        child: ScreenSessionDetailsCard(
                          details: c.details,
                          onClose: () => unawaited(_act(ScreenAction.sessionDetails)),
                        ),
                      ),
                    if (covered)
                      _RecordingCover(
                        onShow: () {
                          final now = ref.read(screenShownWhileRecordingProvider);
                          ref.read(screenShownWhileRecordingProvider.notifier).state = {...now, widget.sessionId};
                        },
                      ),
                    // The first time on this computer: the key that gives the
                    // keyboard back and opens the panel (4.0).
                    // (In full screen its own line names the menu key, where this would sit.)
                    if (!covered && !_fullScreen)
                      Positioned.fill(
                        child: ScreenHintOverlay(
                          offer: [
                            // Windows Remote Desktop takes the computer from
                            // whoever is at it (not the ZestSSH Host's own screen).
                            if (_shell?.protocol == ScreenProtocol.rdp && !(_shell?.options.zestHost ?? false))
                              ScreenHintKind.rdpTakesOver,
                            ScreenHintKind.releaseKey,
                          ],
                          menuKey: menuKey.label,
                          onLearnMore: kZestDocsOrigin == '' ? null : () => openGuide(context, ref, 'remote-screens'),
                        ),
                      ),
                    // The pull tab on the edge the session panel slides in
                    // from: in the black bars beside a fitted picture, else
                    // faint over its edge (screen_pull_tab.dart). In full
                    // screen the frame draws its own, on the monitor's edge.
                    if (!_fullScreen)
                      Positioned.fill(
                        child: ScreenPullTabSlot(
                          picture: c,
                          tabKey: const ValueKey('screen-pull-tab'),
                          label: l10n.screenSessionMenu,
                          onTap: () => unawaited(_openMenu(fromBar: true)),
                        ),
                      ),
                    // The pointer is held for the remote: said for as long as it
                    // is, with the key that gets it back. Last, so nothing of the
                    // remote's, no cover and no hint is over it.
                    ListenableBuilder(
                      listenable: c.hold,
                      builder: (context, _) => c.hold.held
                          ? ScreenHeldLine(
                              key: const ValueKey('screen-pointer-held'),
                              text: l10n.screenPointerHeld(menuKey.label),
                              keyLabel: menuKey.label,
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
                    ),
                  ],
                ),
                    // A tablet's app switcher: the picture and the strip's small
                    // pictures of it covered as the app leaves.
                    const ScreenPrivacyCover(),
                  ],
                ),
    );
    return OverlayPortal(
      overlayLocation: OverlayChildLocation.rootOverlay,
      key: ValueKey('screen-pane-${widget.sessionId}'),
      controller: _portal,
      overlayChildBuilder: (context) => Positioned.fill(
        // What the window shows under it is not told to a screen reader either.
        child: Material(
          key: const ValueKey('screen-full-screen'),
          color: AppColors.screenLetterbox,
          child: ScreenFullScreenFrame(
            title: widget.sessionState.connectionLabel,
            picture: c,
            displayKeyLabels: displayKeyLabels,
            hint: l10n.screenFullScreenHint(menuKey.label, _mac ? l10n.screenFullScreenExitKeysMac : l10n.screenFullScreenExitKeys),
            actions: ScreenFullScreenBarActions(
              onExit: () => unawaited(_setFullScreen(false)),
              exitLabel: l10n.screenExitFullScreen,
              onMenu: () => unawaited(_openMenu(fromBar: true)),
              menuLabel: l10n.screenMenuTooltipKey(menuKey.label),
              onDisconnect: () => unawaited(_act(ScreenAction.disconnect)),
              disconnectLabel: l10n.terminalDisconnect,
              onWholeScreen: zoomed ? _wholeScreen : null,
              wholeScreenLabel: l10n.screenViewWholeScreen,
            ),
            // The picture moves between its tab and this layer, also while a
            // dialog's barrier is up (the session panel's Exit full screen):
            // what it tells a screen reader is left out here, where Flutter
            // cannot place a moved subtree under that barrier, and the layer
            // says what it is in its place. The bar's buttons are its own.
            child: Semantics(
              container: true,
              label: l10n.screenViewLabel,
              child: ExcludeSemantics(child: body),
            ),
          ),
        ),
      ),
      child: Column(
        children: [
          // Under the picture in full screen: neither read out nor reached by the keyboard.
          ExcludeSemantics(
            excluding: _fullScreen,
            child: ExcludeFocus(
              excluding: _fullScreen,
              child: ScreenToolbar(
          fit: _fit ?? ScreenFit.fit,
          viewOnly: _viewOnly ?? false,
          fullScreen: _fullScreen,
          canResizeRemote: _shell?.protocol == ScreenProtocol.rdp,
          resizingRemote: _resizeRemote ?? false,
          security: _security(l10n),
          onAction: (a) => unawaited(_act(a)),
          onMenu: (_) => unawaited(_openMenu(fromBar: true)),
          clipboardOn: _clip?.on.value ?? false,
          onToggleClipboard: _clipboardTogglable ? () => unawaited(_toggleClipboard()) : null,
          menuKey: menuKey,
          menu: _menuState(),
          // The remote's displays (4.0): the bar's segment.
          displays: c?.displays,
          onDisplay: c?.showDisplay,
          softKeyboardShown: _keysShown,
          onToggleSoftKeyboard: _softKeyboardOffered(hardwareRowHidden: hardwareRowHidden) ? _toggleKeys : null,
          zoomed: zoomed,
          onWholeScreen: _wholeScreen,
        ),
            ),
          ),
          Expanded(
            // In full screen the picture is over the whole window, not here.
            child: _fullScreen ? const ColoredBox(color: AppColors.screenLetterbox, child: SizedBox.expand()) : body,
          ),
          // The on-screen keyboard's row of keys, under the picture and over
          // the keyboard (the shell makes room for the keyboard).
          if (c != null && _keysShown && !_fullScreen && !covered)
            ScreenKeyBar(keyboard: c.keyboard, windowsKey: _shell?.protocol == ScreenProtocol.rdp),
        ],
      ),
    );
  }
}

/// In a tab whose screen is shown in a window of its own: that it is, and
/// the way back.
class _InOwnWindow extends StatelessWidget {
  const _InOwnWindow({super.key, required this.onBack});

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ColoredBox(
      color: ZestColors.surfacePanel,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Two windows, the screen in the one that stood out.
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: AppColors.brandOrange.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(LucideIcons.appWindow, size: 26, color: AppColors.v3AccentInk),
                ),
                const SizedBox(height: 14),
                Text(
                  l10n.screenInOwnWindow,
                  key: const ValueKey('screen-in-own-window'),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: ZestColors.textPrimary),
                ),
                const SizedBox(height: 6),
                Text(
                  l10n.screenInOwnWindowHelp,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, height: 1.4, color: ZestColors.textMuted),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  key: const ValueKey('screen-own-window-back'),
                  // Not autofocus: the keyboard is the new window's. Focus taken
                  // here, in the main window's view, asks Windows for that view's
                  // focus and pulls the main window over the window just opened.
                  onPressed: onBack,
                  icon: const Icon(LucideIcons.arrowLeftToLine, size: 16),
                  label: Text(l10n.screenBringBack),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Over the picture while recording mode is on: the remote screen may show
/// anything, so it is hidden (and paused) until its person shows it for this
/// session.
class _RecordingCover extends StatelessWidget {
  const _RecordingCover({required this.onShow});

  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ColoredBox(
      key: const ValueKey('screen-recording-cover'),
      color: ZestColors.surfacePanel,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.eyeOff, size: 36, color: ZestColors.textTertiary),
              const SizedBox(height: 12),
              Text(
                l10n.screenRecordingCovered,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: ZestColors.textSecondary),
              ),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                key: const ValueKey('screen-recording-show'),
                onPressed: onShow,
                icon: const Icon(LucideIcons.eye, size: 15),
                label: Text(l10n.screenRecordingShow),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
