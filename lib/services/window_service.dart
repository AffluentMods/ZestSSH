import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';
import 'package:zestssh/services/app_quit.dart';
import 'package:zestssh/services/tray_service.dart';
import 'package:zestssh/services/window_bounds.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/platform_utils.dart';

/// Compile-time escape hatch: build with `--dart-define=ZEST_NATIVE_FRAME=true`
/// to use the standard Windows title bar instead of the frameless custom one.
/// The frameless window's custom WM_NCCALCSIZE resize path can trigger an
/// ANGLE/D3D11 swapchain loss (black screen on move / resize / monitor change)
/// on some GPUs; a native frame lets the OS own the resize and sidesteps it.
/// Defaults false, so normal builds are completely unchanged.
const bool kNativeWindowFrame = bool.fromEnvironment('ZEST_NATIVE_FRAME');

/// Abstraction over `window_manager` and `screen_retriever` so [WindowService]
/// bounds restore and persistence can be verified in unit tests without a live
/// OS window.
abstract class WindowBoundsAdapter {
  /// True on Windows where `window_manager` and `screen_retriever` scale
  /// physical virtual-desktop pixels per monitor; false on macOS and Linux
  /// where both plugins operate in unified logical coordinates.
  bool get usePhysicalPixels;

  double getDevicePixelRatio();
  Future<void> ensureInitialized();
  Future<void> waitUntilReadyToShow(WindowOptions options);
  Future<Rect> getBounds();
  Future<void> setBounds(Rect bounds);
  Future<void> setSize(Size size);
  Future<void> center();
  Future<void> show();
  Future<void> focus();
  Future<bool> isMaximized();
  Future<bool> isMinimized();
  Future<bool> isFullScreen();
  Future<bool> isVisible();
  Future<void> maximize();
  Future<void> unmaximize();
  Future<void> setFullScreen(bool value);
  Future<List<MonitorWorkArea>> getMonitors();
  void addListener(WindowListener listener);
  void removeListener(WindowListener listener);
}

class _PluginWindowBoundsAdapter implements WindowBoundsAdapter {
  const _PluginWindowBoundsAdapter();

  @override
  bool get usePhysicalPixels => Platform.isWindows;

  @override
  double getDevicePixelRatio() => windowManager.getDevicePixelRatio();

  @override
  Future<void> ensureInitialized() => windowManager.ensureInitialized();

  @override
  Future<void> waitUntilReadyToShow(WindowOptions options) =>
      windowManager.waitUntilReadyToShow(options);

  @override
  Future<Rect> getBounds() => windowManager.getBounds();

  @override
  Future<void> setBounds(Rect bounds) => windowManager.setBounds(bounds);

  @override
  Future<void> setSize(Size size) => windowManager.setSize(size);

  @override
  Future<void> center() => windowManager.center();

  @override
  Future<void> show() => windowManager.show();

  @override
  Future<void> focus() => windowManager.focus();

  @override
  Future<bool> isMaximized() => windowManager.isMaximized();

  @override
  Future<bool> isMinimized() => windowManager.isMinimized();

  @override
  Future<bool> isFullScreen() => windowManager.isFullScreen();

  @override
  Future<bool> isVisible() => windowManager.isVisible();

  @override
  Future<void> maximize() => windowManager.maximize();

  @override
  Future<void> unmaximize() => windowManager.unmaximize();

  @override
  Future<void> setFullScreen(bool value) => windowManager.setFullScreen(value);

  @override
  Future<List<MonitorWorkArea>> getMonitors() async {
    final displays = await screenRetriever.getAllDisplays();
    return [
      for (final d in displays)
        monitorWorkAreaFromDisplay(
          visiblePosition: d.visiblePosition,
          visibleSize: d.visibleSize,
          size: d.size,
          scaleFactor: d.scaleFactor,
          usePhysicalPixels: usePhysicalPixels,
        ),
    ];
  }

  @override
  void addListener(WindowListener listener) =>
      windowManager.addListener(listener);

  @override
  void removeListener(WindowListener listener) =>
      windowManager.removeListener(listener);
}

/// Closes the app's window for good, once whatever closing does is done:
/// the window bounds are saved, the tray icon goes first (since on Windows
/// the process ends with the window in windows/runner/main.cpp and the tray
/// plugin is never told), then every database is closed (AppQuit), before the
/// window goes: with the window the engine shuts the Dart VM down, and a
/// database still closing then crashed the app. (The function parameters are
/// for tests.)
Future<void> destroyAppWindow({
  Future<void> Function()? saveBounds,
  Future<void> Function()? removeTrayIcon,
  Future<void> Function()? closeDatabases,
  Future<void> Function()? destroy,
}) async {
  try {
    await (saveBounds ?? _saveWindowBounds)();
  } catch (e) {
    AppLogger.warning('Quit: window bounds were not saved ($e)');
  }
  try {
    await (removeTrayIcon ?? _removeTrayIcon)();
  } catch (e) {
    AppLogger.warning('Quit: the tray icon was not removed ($e)');
  }
  await (closeDatabases ?? AppQuit.closeDatabases)();
  await (destroy ?? windowManager.destroy)();
}

Future<void> _saveWindowBounds() async {
  await WindowService.instance?.saveBoundsNow();
}

Future<void> _removeTrayIcon() async {
  await TrayService.instance?.removeIcon();
}

/// Manages the desktop window: bounds persistence, fullscreen, always-on-top.
class WindowService with WindowListener {
  static WindowService? _instance;
  static WindowService? get instance => _instance;

  final SharedPreferences? _prefs;
  final WindowBoundsAdapter _adapter;
  final Duration _saveDebounce;

  bool _isFullscreen = false;
  bool _isAlwaysOnTop = false;
  bool _isMaximized = false;
  bool _fullscreenTransition = false;
  Rect? _lastNormalBounds;
  Timer? _saveTimer;

  /// Counts the window's state changes (maximised, unmaximised, full screen
  /// in or out). A read of the live bounds that spans a change is dropped:
  /// the rect may already be the maximised one, and the state it read is no
  /// longer the window's.
  int _stateGeneration = 0;

  /// A read of the live normal bounds is running ([_trackNormalBounds]), and
  /// the window moved again meanwhile.
  bool _trackingNormalBounds = false;
  bool _trackAgain = false;
  VoidCallback? _onCloseRequested;

  /// What closes the window while nothing that set [setOnCloseRequested] is
  /// there: the app locked (the shell goes with it), or started locked.
  VoidCallback? _onCloseWithoutShell;

  /// Live fullscreen state for widgets that lay out around the OS chrome
  /// (the pill bar's macOS traffic-light inset). Follows the real window,
  /// whichever way it entered fullscreen (our toggle, the green button, the
  /// system shortcut).
  static final ValueNotifier<bool> fullscreen = ValueNotifier<bool>(false);

  /// Fired when the window loses the foreground (minimized or blurred) and
  /// regains it (restored or focused). Used by the agentless Server Monitor
  /// poller so it only polls while the app is actually in the foreground.
  VoidCallback? _onForegroundLost;
  VoidCallback? _onForegroundGained;

  static const _minSize = Size(800, 500);
  static const _defaultSize = Size(1200, 800);
  static const _defaultSaveDebounce = Duration(milliseconds: 400);

  WindowService._({
    required SharedPreferences? prefs,
    required WindowBoundsAdapter adapter,
    Duration saveDebounce = _defaultSaveDebounce,
  })  : _prefs = prefs,
        _adapter = adapter,
        _saveDebounce = saveDebounce;

  /// For a test of what a close reaches.
  @visibleForTesting
  WindowService.forTesting({
    SharedPreferences? prefs,
    WindowBoundsAdapter? adapter,
    Duration saveDebounce = _defaultSaveDebounce,
  })  : _prefs = prefs,
        _adapter = adapter ?? const _PluginWindowBoundsAdapter(),
        _saveDebounce = saveDebounce;

  /// Resets the singleton state between tests.
  @visibleForTesting
  static void resetForTesting() {
    _instance?._saveTimer?.cancel();
    _instance = null;
    fullscreen.value = false;
  }

  /// Reveals the desktop window if startup failed before [init] showed it
  /// (for example when macOS hides the XIB window at launch until bounds are
  /// restored). Safe to call on any platform; never throws.
  static Future<void> ensureVisibleForStartupError() async {
    if (!isDesktopPlatform || _instance != null) return;
    try {
      await windowManager.ensureInitialized();
      await windowManager.show();
    } catch (_) {
      // Best-effort only while reporting a startup failure.
    }
  }

  /// Initialise the window manager. Call once from main().
  static Future<void> init(
    SharedPreferences prefs, {
    @visibleForTesting WindowBoundsAdapter? adapter,
    @visibleForTesting Duration saveDebounce = _defaultSaveDebounce,
  }) async {
    if (adapter == null && !isDesktopPlatform) return;

    final effectiveAdapter = adapter ?? const _PluginWindowBoundsAdapter();
    await effectiveAdapter.ensureInitialized();

    _instance?._saveTimer?.cancel();
    _instance = WindowService._(
      prefs: prefs,
      adapter: effectiveAdapter,
      saveDebounce: saveDebounce,
    );

    // Use minimal options - we do positioning ourselves before show,
    // because the waitUntilReadyToShow callback is VoidCallback
    // (fire-and-forget), so awaits inside it silently drop.
    // Frameless: hide the OS caption bar so the app's own 48px pill bar IS
    // the title bar (drag region + in-theme window controls live there -
    // see PillBar). This removes the mismatched light-grey Windows chrome
    // that made the app read as a mobile port bolted onto a desktop frame.
    // Resizable borders are retained by window_manager; only the caption
    // bar is hidden. If the window ever becomes undraggable, reverting to
    // TitleBarStyle.normal restores the OS chrome.
    final options = const WindowOptions(
      minimumSize: _minSize,
      title: 'ZestSSH',
      titleBarStyle:
          kNativeWindowFrame ? TitleBarStyle.normal : TitleBarStyle.hidden,
      // macOS: keep the native traffic-light buttons (close / minimize / zoom)
      // visible over the hidden title bar - the app uses them there instead of
      // drawing its own controls (see PillBar). No-op on Windows/Linux.
      windowButtonVisibility: true,
      backgroundColor: Color(0xFF0A0A0A),
      skipTaskbar: false,
    );

    await effectiveAdapter.waitUntilReadyToShow(options);

    // Whatever goes wrong while the saved bounds are put back, the window is
    // shown: at its usual size in the middle, as before bounds were kept. An
    // app that runs with no window is the one fault this must never have.
    var seedDefault = true;
    try {
      final saved = WindowBounds.tryDecode(
        prefs.getString(kDesktopWindowBoundsKey),
      );
      final monitors = await _safeGetMonitors(effectiveAdapter);
      final plan = resolveRestoredWindowBounds(
        saved: saved,
        monitors: monitors,
        minSize: _minSize,
        usePhysicalPixels: effectiveAdapter.usePhysicalPixels,
      );

      // Apply restored (or default centered) bounds before show() so the window
      // opens directly in its final position without a visible jump.
      if (plan.useDefault) {
        await effectiveAdapter.setSize(_defaultSize);
        await effectiveAdapter.center();
      } else {
        final target = plan.bounds!;
        final initialDpr = effectiveAdapter.getDevicePixelRatio();
        await effectiveAdapter.setBounds(
          storageRectToWindow(
            target,
            devicePixelRatio: initialDpr,
            usePhysicalPixels: effectiveAdapter.usePhysicalPixels,
          ),
        );
        if (effectiveAdapter.usePhysicalPixels &&
            (plan.targetScaleFactor! - initialDpr).abs() > 0.01) {
          // Crossing onto a monitor with a different DPI triggers WM_DPICHANGED,
          // which rescales the window to Windows' suggested size. Re-apply the
          // target rect now that the window sits on the destination monitor.
          final updatedDpr = effectiveAdapter.getDevicePixelRatio();
          await effectiveAdapter.setBounds(
            storageRectToWindow(
              target,
              devicePixelRatio: updatedDpr,
              usePhysicalPixels: true,
            ),
          );
        }
        _instance!._lastNormalBounds = target;
        _instance!._isMaximized = plan.maximized;
        if (plan.maximized) {
          await effectiveAdapter.maximize();
        }
      }
      seedDefault = plan.useDefault;
    } catch (e) {
      AppLogger.warning('Window bounds were not put back ($e): opening at the usual size');
      try {
        await effectiveAdapter.setSize(_defaultSize);
        await effectiveAdapter.center();
      } catch (_) {
        // Shown where it is.
      }
    }

    try {
      await effectiveAdapter.show();
      await effectiveAdapter.focus();
    } catch (e) {
      AppLogger.warning('The window was not shown by the first call ($e): shown again');
      await effectiveAdapter.show();
    }

    if (seedDefault) {
      await _instance!._seedInitialNormalBounds();
    }

    effectiveAdapter.addListener(_instance!);
    AppLogger.info('Window manager initialised');
  }

  static Future<List<MonitorWorkArea>> _safeGetMonitors(
    WindowBoundsAdapter adapter,
  ) async {
    try {
      // A display query that never answers must not hold the window back.
      return await adapter.getMonitors().timeout(const Duration(seconds: 2));
    } catch (e) {
      AppLogger.warning('Failed to query connected monitors: $e');
      return const [];
    }
  }

  Future<void> _seedInitialNormalBounds() async {
    try {
      if (await _adapter.isFullScreen() ||
          await _adapter.isMaximized() ||
          await _adapter.isMinimized()) {
        return;
      }
      final raw = await _adapter.getBounds();
      final stored = windowRectToStorage(
        raw,
        devicePixelRatio: _adapter.getDevicePixelRatio(),
        usePhysicalPixels: _adapter.usePhysicalPixels,
      );
      if (isPlausibleNormalWindowRect(stored)) {
        _lastNormalBounds = stored;
      }
    } catch (_) {
      // Non-fatal: move/resize events will populate normal bounds later.
    }
  }

  /// Set a callback for when the user attempts to close the window.
  void setOnCloseRequested(VoidCallback callback) {
    _onCloseRequested = callback;
    windowManager.setPreventClose(true);
  }

  /// [callback], set with [setOnCloseRequested], is no longer there to answer:
  /// its screen has gone, and a close sent to it answered nothing, which left
  /// a window nothing but the system could close.
  void clearOnCloseRequested(VoidCallback callback) {
    if (_onCloseRequested == callback) _onCloseRequested = null;
  }

  /// What closes the window while the shell is not there.
  void setOnCloseWithoutShell(VoidCallback callback) {
    _onCloseWithoutShell = callback;
    windowManager.setPreventClose(true);
  }

  /// Register foreground-transition callbacks. [onLost] fires on minimize /
  /// blur, [onGained] on restore / focus. Safe to call before or after the
  /// window listener is attached.
  void setForegroundCallbacks({
    VoidCallback? onLost,
    VoidCallback? onGained,
  }) {
    _onForegroundLost = onLost;
    _onForegroundGained = onGained;
  }

  // ── Public API ──────────────────────────────────────────────────

  bool get isFullscreen => _isFullscreen;
  bool get isAlwaysOnTop => _isAlwaysOnTop;

  Future<void> toggleFullscreen() => setFullscreen(!_isFullscreen);

  Future<void> setFullscreen(bool value) async {
    _stateGeneration++;
    _isFullscreen = value;
    fullscreen.value = value;
    if (value) {
      _saveTimer?.cancel();
      _saveTimer = null;
    }
    await _setWindowFullScreen(value);
  }

  /// Whether the window was maximised as it went into full screen, on
  /// Windows: it is maximised again as it leaves.
  bool _maximisedBeforeFullScreen = false;

  /// The system's full screen. On Windows, window_manager makes a maximised
  /// window full screen by restyling it in place, and Windows keeps it
  /// maximised, so the taskbar and the window's frame could stay (a remote
  /// screen in full screen did not cover the monitor): the window is
  /// restored first, made full screen from there, and maximised again on
  /// the way out.
  Future<void> _setWindowFullScreen(bool on) async {
    if (!_adapter.usePhysicalPixels) return _adapter.setFullScreen(on);
    _fullscreenTransition = true;
    try {
      if (on) {
        _maximisedBeforeFullScreen = await _adapter.isMaximized();
        if (_maximisedBeforeFullScreen) await _adapter.unmaximize();
        await _adapter.setFullScreen(true);
        return;
      }
      await _adapter.setFullScreen(false);
      if (_maximisedBeforeFullScreen) {
        _maximisedBeforeFullScreen = false;
        await _adapter.maximize();
      }
    } finally {
      _fullscreenTransition = false;
    }
  }

  Future<void> toggleAlwaysOnTop() async {
    _isAlwaysOnTop = !_isAlwaysOnTop;
    await windowManager.setAlwaysOnTop(_isAlwaysOnTop);
  }

  Future<void> setAlwaysOnTop(bool value) async {
    _isAlwaysOnTop = value;
    await windowManager.setAlwaysOnTop(value);
  }

  Future<void> minimize() => windowManager.minimize();
  Future<void> maximize() => _adapter.maximize();
  Future<void> restore() => windowManager.restore();
  Future<void> close() => windowManager.close();
  Future<bool> isMaximized() => _adapter.isMaximized();

  Future<void> setTitle(String title) => windowManager.setTitle(title);

  /// Cancels any pending debounced write and persists the current window
  /// bounds immediately. Safe to call during shutdown; never throws.
  Future<void> saveBoundsNow() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    await _captureAndSaveBounds(captureLiveBounds: true);
  }

  // ── Window Listener ─────────────────────────────────────────────

  @override
  void onWindowResize() {
    if (_isFullscreen || _fullscreenTransition) return;
    _boundsChanged();
  }

  @override
  void onWindowResized() {
    if (_isFullscreen || _fullscreenTransition) return;
    _boundsChanged();
  }

  @override
  void onWindowMove() {
    if (_isFullscreen || _fullscreenTransition) return;
    _boundsChanged();
  }

  @override
  void onWindowMoved() {
    if (_isFullscreen || _fullscreenTransition) return;
    _boundsChanged();
  }

  @override
  void onWindowMaximize() {
    _stateGeneration++;
    if (_isFullscreen || _fullscreenTransition) return;
    _saveTimer?.cancel();
    _saveTimer = null;
    _isMaximized = true;
    // Keep _lastNormalBounds untouched so unmaximising next launch returns to
    // the pre-maximise normal bounds.
    unawaited(_persistSavedBounds());
  }

  @override
  void onWindowUnmaximize() {
    _stateGeneration++;
    if (_isFullscreen || _fullscreenTransition) return;
    _isMaximized = false;
    _scheduleBoundsSave();
  }

  @override
  void onWindowMinimize() => _onForegroundLost?.call();

  @override
  void onWindowRestore() => _onForegroundGained?.call();

  @override
  void onWindowBlur() => _onForegroundLost?.call();

  @override
  void onWindowFocus() => _onForegroundGained?.call();

  @override
  void onWindowEnterFullScreen() {
    _stateGeneration++;
    _isFullscreen = true;
    fullscreen.value = true;
    _saveTimer?.cancel();
    _saveTimer = null;
  }

  @override
  void onWindowLeaveFullScreen() {
    _stateGeneration++;
    _isFullscreen = false;
    fullscreen.value = false;
  }

  @override
  void onWindowClose() async {
    final close = _onCloseRequested ?? _onCloseWithoutShell;
    if (close != null) {
      close();
    } else {
      await destroyAppWindow();
    }
  }

  /// Clean up listener on app exit.
  void dispose() {
    _saveTimer?.cancel();
    _saveTimer = null;
    _adapter.removeListener(this);
  }

  // ── Bounds persistence ─────────────────────────────────────────

  /// Moved or resized: the new normal bounds are read at once (kept in
  /// memory), and written after the debounce. A maximise inside the debounce
  /// cancels the write, but keeps the bounds read here: the window comes back
  /// on the monitor it was dragged to, not the one it was last saved on.
  void _boundsChanged() {
    unawaited(_trackNormalBounds());
    _scheduleBoundsSave();
  }

  /// One read at a time; moves while it runs are read once it is done.
  Future<void> _trackNormalBounds() async {
    if (_prefs == null) return;
    if (_trackingNormalBounds) {
      _trackAgain = true;
      return;
    }
    _trackingNormalBounds = true;
    try {
      do {
        _trackAgain = false;
        final gen = _stateGeneration;
        if (_isFullscreen || _fullscreenTransition) return;
        if (await _adapter.isFullScreen() ||
            await _adapter.isMinimized() ||
            await _adapter.isMaximized()) {
          continue;
        }
        final raw = await _adapter.getBounds();
        if (gen != _stateGeneration || _isFullscreen || _fullscreenTransition) {
          continue;
        }
        final stored = windowRectToStorage(
          raw,
          devicePixelRatio: _adapter.getDevicePixelRatio(),
          usePhysicalPixels: _adapter.usePhysicalPixels,
        );
        if (isPlausibleNormalWindowRect(stored)) _lastNormalBounds = stored;
      } while (_trackAgain);
    } catch (e) {
      AppLogger.debug('Window bounds read skipped: $e');
    } finally {
      _trackingNormalBounds = false;
    }
  }

  void _scheduleBoundsSave() {
    if (_prefs == null) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(_saveDebounce, () {
      _saveTimer = null;
      unawaited(_captureAndSaveBounds(captureLiveBounds: true));
    });
  }

  Future<void> _captureAndSaveBounds({required bool captureLiveBounds}) async {
    if (_prefs == null) return;
    final gen = _stateGeneration;
    try {
      if (_isFullscreen ||
          _fullscreenTransition ||
          await _adapter.isFullScreen()) {
        // Never overwrite normal bounds or maximised state with full-screen
        // geometry. Persist the last known normal bounds as-is.
        await _persistSavedBounds();
        return;
      }

      final minimized = await _adapter.isMinimized();
      final visible = await _adapter.isVisible();
      if (minimized || !visible) {
        // Minimised (e.g. (-32000, -32000) on Windows) or hidden in the tray:
        // preserve the last known normal bounds and maximised state.
        await _persistSavedBounds();
        return;
      }

      final maximized = await _adapter.isMaximized();
      // The window changed state while it was asked: what the handler of
      // that change saved stands, not this older answer.
      if (gen != _stateGeneration) return;
      _isMaximized = maximized;

      if (!maximized && captureLiveBounds) {
        final raw = await _adapter.getBounds();
        // Maximised (or made full screen) while the rect was read: it may be
        // the maximised rect, never to be kept as the normal bounds.
        if (gen != _stateGeneration) return;
        final stored = windowRectToStorage(
          raw,
          devicePixelRatio: _adapter.getDevicePixelRatio(),
          usePhysicalPixels: _adapter.usePhysicalPixels,
        );
        if (isPlausibleNormalWindowRect(stored)) {
          _lastNormalBounds = stored;
        }
      }

      await _persistSavedBounds();
    } catch (e) {
      AppLogger.debug('Window bounds save skipped: $e');
    }
  }

  Future<void> _persistSavedBounds() async {
    final prefs = _prefs;
    final normal = _lastNormalBounds;
    if (prefs == null || normal == null) return;
    final bounds = WindowBounds(
      x: normal.left,
      y: normal.top,
      width: normal.width,
      height: normal.height,
      maximized: _isMaximized,
      physical: _adapter.usePhysicalPixels,
    );
    await prefs.setString(kDesktopWindowBoundsKey, bounds.encode());
  }

  // ── Secondary window helpers ───────────────────────────────────

  /// Get the current main window position and size for calculating
  /// where to place secondary (detached) windows.
  Future<Rect> getWindowFrame() async {
    final position = await windowManager.getPosition();
    final size = await windowManager.getSize();
    return Rect.fromLTWH(position.dx, position.dy, size.width, size.height);
  }

  /// Calculate a sensible position for a new secondary window,
  /// offset from the main window so it doesn't overlap completely.
  Future<Offset> getSecondaryWindowPosition({
    Offset? dragPosition,
    int windowIndex = 0,
  }) async {
    if (dragPosition != null) return dragPosition;

    final frame = await getWindowFrame();
    // Cascade offset: each new window shifts 30px right and 30px down
    final cascadeOffset = 30.0 * (windowIndex + 1);
    return Offset(
      frame.right + cascadeOffset,
      frame.top + cascadeOffset,
    );
  }
}
