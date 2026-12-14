import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';
import 'package:zestssh/services/window_bounds.dart';
import 'package:zestssh/services/window_service.dart';

/// Fake desktop window + display backend that models the real coordinate
/// conversions of `window_manager` and `screen_retriever` (including Windows
/// per-monitor DPI scaling and `WM_DPICHANGED` resizing when crossing DPI).
class _FakeWindowAdapter implements WindowBoundsAdapter {
  _FakeWindowAdapter({
    required this.monitors,
    this.usePhysicalPixels = false,
    double initialDpr = 1.0,
    Rect? initialPhysicalRect,
    this.throwOnGetMonitors = false,
    this.throwOnSetBounds = false,
    this.throwOnCenter = false,
  })  : currentDpr = initialDpr,
        osRect = initialPhysicalRect ?? const Rect.fromLTWH(360, 140, 1200, 800);

  List<MonitorWorkArea> monitors;
  @override
  final bool usePhysicalPixels;
  bool throwOnGetMonitors;

  /// Placing the window fails (as a display plugin that throws would make it).
  bool throwOnSetBounds;
  bool throwOnCenter;

  /// Ordered log of window calls, used to verify bounds and maximize are
  /// applied before `show()`.
  final List<String> calls = [];

  /// Every rect passed to `setBounds` (in plugin logical coordinates) and the
  /// resulting physical/OS rect after simulating `window_manager.cpp`.
  final List<Rect> appliedOsRects = [];

  double currentDpr;
  Rect osRect;
  bool maximizedState = false;
  bool minimizedState = false;
  bool fullScreenState = false;
  bool visibleState = false;
  WindowListener? listener;

  /// Simulates `WM_DPICHANGED` rescaling the window on Windows when `setBounds`
  /// moves it from a monitor with one DPI onto a monitor with another DPI.
  bool simulateWin32DpiChangedResize = false;

  @override
  double getDevicePixelRatio() => currentDpr;

  @override
  Future<void> ensureInitialized() async {
    calls.add('ensureInitialized');
  }

  @override
  Future<void> waitUntilReadyToShow(WindowOptions options) async {
    calls.add('waitUntilReadyToShow');
  }

  /// Runs once, inside the next `getBounds` call, before the rect is read:
  /// models the window changing state while the plugin call is in flight.
  void Function()? duringNextGetBounds;

  @override
  Future<Rect> getBounds() async {
    final during = duringNextGetBounds;
    duringNextGetBounds = null;
    during?.call();
    if (!usePhysicalPixels) return osRect;
    return Rect.fromLTWH(
      osRect.left / currentDpr,
      osRect.top / currentDpr,
      osRect.width / currentDpr,
      osRect.height / currentDpr,
    );
  }

  @override
  Future<void> setBounds(Rect bounds) async {
    calls.add('setBounds');
    if (throwOnSetBounds) throw StateError('setBounds failed');
    final targetOs = usePhysicalPixels
        ? Rect.fromLTWH(
            bounds.left * currentDpr,
            bounds.top * currentDpr,
            bounds.width * currentDpr,
            bounds.height * currentDpr,
          )
        : bounds;

    osRect = targetOs;

    if (usePhysicalPixels && simulateWin32DpiChangedResize) {
      final dest = _monitorContainingCenter(targetOs);
      if (dest != null && (dest.scaleFactor - currentDpr).abs() > 0.01) {
        final ratio = dest.scaleFactor / currentDpr;
        currentDpr = dest.scaleFactor;
        // Simulate Win32Window WM_DPICHANGED resizing the window to Windows'
        // suggested rect when crossing monitors with different DPI.
        osRect = Rect.fromLTWH(
          targetOs.left,
          targetOs.top,
          targetOs.width * ratio,
          targetOs.height * ratio,
        );
      }
    }

    appliedOsRects.add(osRect);
  }

  MonitorWorkArea? _monitorContainingCenter(Rect rect) {
    final center = rect.center;
    for (final m in monitors) {
      if (m.workArea.contains(center)) return m;
    }
    return null;
  }

  @override
  Future<void> setSize(Size size) async {
    calls.add('setSize(${size.width.toInt()}x${size.height.toInt()})');
    final mult = usePhysicalPixels ? currentDpr : 1.0;
    osRect = Rect.fromLTWH(
      osRect.left,
      osRect.top,
      size.width * mult,
      size.height * mult,
    );
  }

  @override
  Future<void> center() async {
    calls.add('center');
    if (throwOnCenter) throw StateError('center failed');
    if (monitors.isNotEmpty) {
      final area = monitors.first.workArea;
      osRect = Rect.fromLTWH(
        area.left + (area.width - osRect.width) / 2,
        area.top + (area.height - osRect.height) / 2,
        osRect.width,
        osRect.height,
      );
    }
  }

  @override
  Future<void> show() async {
    calls.add('show');
    visibleState = true;
  }

  @override
  Future<void> focus() async {
    calls.add('focus');
  }

  @override
  Future<bool> isMaximized() async => maximizedState;

  @override
  Future<bool> isMinimized() async => minimizedState;

  @override
  Future<bool> isFullScreen() async => fullScreenState;

  @override
  Future<bool> isVisible() async => visibleState;

  @override
  Future<void> maximize() async {
    calls.add('maximize');
    maximizedState = true;
    if (monitors.isNotEmpty) {
      final target = _monitorContainingCenter(osRect) ?? monitors.first;
      osRect = target.workArea;
    }
  }

  @override
  Future<void> unmaximize() async {
    calls.add('unmaximize');
    maximizedState = false;
  }

  @override
  Future<void> setFullScreen(bool value) async {
    calls.add('setFullScreen($value)');
    fullScreenState = value;
  }

  @override
  Future<List<MonitorWorkArea>> getMonitors() async {
    if (throwOnGetMonitors) throw StateError('display query failed');
    return monitors;
  }

  @override
  void addListener(WindowListener l) {
    calls.add('addListener');
    listener = l;
  }

  @override
  void removeListener(WindowListener l) {
    if (listener == l) listener = null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const minSize = Size(800, 500);
  const single1080p = [
    MonitorWorkArea(workArea: Rect.fromLTWH(0, 0, 1920, 1040)),
  ];
  const dual4k = [
    MonitorWorkArea(workArea: Rect.fromLTWH(0, 0, 3840, 2100)),
    MonitorWorkArea(workArea: Rect.fromLTWH(3840, 0, 3840, 2100)),
  ];

  setUp(() {
    WindowService.resetForTesting();
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    WindowService.resetForTesting();
  });

  group('WindowBounds serialization', () {
    test('round-trips JSON cleanly', () {
      const bounds = WindowBounds(
        x: -1400.5,
        y: 120.0,
        width: 2200.0,
        height: 1400.0,
        maximized: true,
        physical: true,
      );
      expect(WindowBounds.tryDecode(bounds.encode()), bounds);
    });

    test('returns null for missing, corrupt, non-finite, or non-positive data', () {
      expect(WindowBounds.tryDecode(null), isNull);
      expect(WindowBounds.tryDecode(''), isNull);
      expect(WindowBounds.tryDecode('not json'), isNull);
      expect(WindowBounds.tryDecode('[1, 2, 3]'), isNull);
      expect(WindowBounds.tryDecode('{"x": 10, "y": 10}'), isNull);
      expect(
        WindowBounds.tryDecode('{"x": 10, "y": 10, "width": 0, "height": 500}'),
        isNull,
      );
      expect(
        WindowBounds.tryDecode('{"x": 10, "y": 10, "width": 800, "height": -1}'),
        isNull,
      );
    });
  });

  group('resolveRestoredWindowBounds', () {
    test('no saved value falls back to default centered', () {
      final plan = resolveRestoredWindowBounds(
        saved: null,
        monitors: single1080p,
        minSize: minSize,
        usePhysicalPixels: false,
      );
      expect(plan.useDefault, isTrue);
      expect(plan.bounds, isNull);
      expect(plan.maximized, isFalse);
    });

    test('restores saved rect on primary and secondary monitors (including negative X)', () {
      const onSecond4k = WindowBounds(
        x: 4100,
        y: 150,
        width: 2400,
        height: 1600,
      );
      final planSecond = resolveRestoredWindowBounds(
        saved: onSecond4k,
        monitors: dual4k,
        minSize: minSize,
        usePhysicalPixels: false,
      );
      expect(planSecond.useDefault, isFalse);
      expect(planSecond.bounds, const Rect.fromLTWH(4100, 150, 2400, 1600));
      expect(planSecond.maximized, isFalse);

      // Monitor placed to the left of primary (negative coordinates):
      // previously rejected by hardcoded centerX > -100 check.
      const leftAndPrimary = [
        MonitorWorkArea(workArea: Rect.fromLTWH(-1920, 0, 1920, 1040)),
        MonitorWorkArea(workArea: Rect.fromLTWH(0, 0, 1920, 1040)),
      ];
      const onLeft = WindowBounds(x: -1700, y: 80, width: 1400, height: 900);
      final planLeft = resolveRestoredWindowBounds(
        saved: onLeft,
        monitors: leftAndPrimary,
        minSize: minSize,
        usePhysicalPixels: false,
      );
      expect(planLeft.useDefault, isFalse);
      expect(planLeft.bounds, const Rect.fromLTWH(-1700, 80, 1400, 900));
    });

    test('off-screen fallback when saved monitor is unplugged', () {
      const savedOnUnplugged = WindowBounds(
        x: 4100,
        y: 150,
        width: 2400,
        height: 1600,
      );
      final plan = resolveRestoredWindowBounds(
        saved: savedOnUnplugged,
        monitors: single1080p,
        minSize: minSize,
        usePhysicalPixels: false,
      );
      expect(plan.useDefault, isTrue);
    });

    test('partly off-screen: restores when mostly on-screen, falls back when mostly off-screen', () {
      // 920 / 1200 = 76.7% visible -> restores.
      const mostlyOn = WindowBounds(x: 1000, y: 100, width: 1200, height: 800);
      final planOn = resolveRestoredWindowBounds(
        saved: mostlyOn,
        monitors: single1080p,
        minSize: minSize,
        usePhysicalPixels: false,
      );
      expect(planOn.useDefault, isFalse);
      expect(planOn.bounds, const Rect.fromLTWH(1000, 100, 1200, 800));

      // 320 / 1200 = 26.7% visible -> falls back to default centered.
      const mostlyOff = WindowBounds(x: 1600, y: 100, width: 1200, height: 800);
      final planOff = resolveRestoredWindowBounds(
        saved: mostlyOff,
        monitors: single1080p,
        minSize: minSize,
        usePhysicalPixels: false,
      );
      expect(planOff.useDefault, isTrue);

      // Top drag strip buried above monitor (y = -80) -> falls back even if
      // >50% of the body is on screen.
      const titleBarOffTop = WindowBounds(x: 200, y: -80, width: 1200, height: 800);
      final planTopOff = resolveRestoredWindowBounds(
        saved: titleBarOffTop,
        monitors: single1080p,
        minSize: minSize,
        usePhysicalPixels: false,
      );
      expect(planTopOff.useDefault, isTrue);
    });

    test('below minimum size clamps up to 800x500', () {
      const tooSmall = WindowBounds(x: 100, y: 100, width: 400, height: 300);
      final plan = resolveRestoredWindowBounds(
        saved: tooSmall,
        monitors: single1080p,
        minSize: minSize,
        usePhysicalPixels: false,
      );
      expect(plan.useDefault, isFalse);
      expect(plan.bounds, const Rect.fromLTWH(100, 100, 800, 500));
    });

    test('mismatched coordinate space (physical vs logical) falls back safely', () {
      const physicalSaved = WindowBounds(
        x: 200,
        y: 100,
        width: 1400,
        height: 900,
        physical: true,
      );
      final plan = resolveRestoredWindowBounds(
        saved: physicalSaved,
        monitors: single1080p,
        minSize: minSize,
        usePhysicalPixels: false,
      );
      expect(plan.useDefault, isTrue);
    });

    test('macOS visibleFrame respects menu bar and Dock and falls back when external display is gone', () {
      // Primary display 2560x1440 logical with 25pt menu bar at top and 70pt
      // Dock at bottom -> visibleFrame (0, 25, 2560, 1345).
      final macPrimary = monitorWorkAreaFromDisplay(
        visiblePosition: const Offset(0, 25),
        visibleSize: const Size(2560, 1345),
        size: const Size(2560, 1440),
        scaleFactor: null,
        usePhysicalPixels: false,
      );
      final macExternal4k = monitorWorkAreaFromDisplay(
        visiblePosition: const Offset(2560, 25),
        visibleSize: const Size(2560, 1415),
        size: const Size(2560, 1440),
        scaleFactor: null,
        usePhysicalPixels: false,
      );

      // Saved on external 4K display: restores cleanly when connected.
      const onExternal = WindowBounds(x: 2700, y: 60, width: 2000, height: 1200);
      final restored = resolveRestoredWindowBounds(
        saved: onExternal,
        monitors: [macPrimary, macExternal4k],
        minSize: minSize,
        usePhysicalPixels: false,
      );
      expect(restored.useDefault, isFalse);
      expect(restored.bounds, const Rect.fromLTWH(2700, 60, 2000, 1200));

      // External display unplugged: falls back to centered 1200x800.
      final unplugged = resolveRestoredWindowBounds(
        saved: onExternal,
        monitors: [macPrimary],
        minSize: minSize,
        usePhysicalPixels: false,
      );
      expect(unplugged.useDefault, isTrue);

      // Saved slightly behind menu bar (e.g. menu bar grew from 25 to 37 on a
      // notch display): nudged down to visibleFrame.top so traffic lights stay clear.
      final notchPrimary = monitorWorkAreaFromDisplay(
        visiblePosition: const Offset(0, 37),
        visibleSize: const Size(2560, 1333),
        size: const Size(2560, 1440),
        scaleFactor: null,
        usePhysicalPixels: false,
      );
      const behindMenuBar = WindowBounds(x: 120, y: 20, width: 1600, height: 1000);
      final belowBar = resolveRestoredWindowBounds(
        saved: behindMenuBar,
        monitors: [notchPrimary],
        minSize: minSize,
        usePhysicalPixels: false,
      );
      expect(belowBar.useDefault, isFalse);
      expect(belowBar.bounds, const Rect.fromLTWH(120, 37, 1600, 1000));
    });
  });

  group('WindowService lifecycle (init, debounce, maximize, fullscreen, close)', () {
    test('first start with no saved value uses default 1200x800 centered before show', () async {
      final prefs = await SharedPreferences.getInstance();
      final adapter = _FakeWindowAdapter(monitors: single1080p);

      await WindowService.init(prefs, adapter: adapter);

      expect(
        adapter.calls,
        [
          'ensureInitialized',
          'waitUntilReadyToShow',
          'setSize(1200x800)',
          'center',
          'show',
          'focus',
          'addListener',
        ],
      );
      expect(prefs.getString(kDesktopWindowBoundsKey), isNull);
    });

    test('restores saved bounds BEFORE show with no visible jump', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        kDesktopWindowBoundsKey,
        const WindowBounds(x: 4100, y: 120, width: 2200, height: 1500).encode(),
      );
      final adapter = _FakeWindowAdapter(monitors: dual4k);

      await WindowService.init(prefs, adapter: adapter);

      expect(adapter.calls.indexOf('setBounds'), lessThan(adapter.calls.indexOf('show')));
      expect(adapter.calls, isNot(contains('center')));
      expect(adapter.osRect, const Rect.fromLTWH(4100, 120, 2200, 1500));
      expect(adapter.maximizedState, isFalse);
    });

    test('maximised round trip: restores normal bounds first, then maximises before show', () async {
      final prefs = await SharedPreferences.getInstance();
      final firstAdapter = _FakeWindowAdapter(
        monitors: dual4k,
        initialPhysicalRect: const Rect.fromLTWH(300, 150, 1800, 1100),
      );
      await WindowService.init(
        prefs,
        adapter: firstAdapter,
        saveDebounce: const Duration(milliseconds: 10),
      );

      // Move and resize to custom normal bounds.
      firstAdapter.osRect = const Rect.fromLTWH(4200, 200, 2000, 1200);
      WindowService.instance!.onWindowMoved();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Maximize: window rect expands to full monitor work area, but saved
      // normal bounds MUST stay (4200, 200, 2000, 1200).
      await firstAdapter.maximize();
      WindowService.instance!.onWindowMaximize();
      WindowService.instance!.onWindowResize();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Close while maximised.
      await destroyAppWindow(
        removeTrayIcon: () async {},
        closeDatabases: () async {},
        destroy: () async {},
      );

      final saved = WindowBounds.tryDecode(prefs.getString(kDesktopWindowBoundsKey));
      expect(
        saved,
        const WindowBounds(
          x: 4200,
          y: 200,
          width: 2000,
          height: 1200,
          maximized: true,
        ),
      );

      // Restart: normal bounds MUST be applied before maximize, and both before show.
      WindowService.resetForTesting();
      final secondAdapter = _FakeWindowAdapter(monitors: dual4k);
      await WindowService.init(prefs, adapter: secondAdapter);

      final setBoundsIdx = secondAdapter.calls.indexOf('setBounds');
      final maximizeIdx = secondAdapter.calls.indexOf('maximize');
      final showIdx = secondAdapter.calls.indexOf('show');
      expect(setBoundsIdx, greaterThanOrEqualTo(0));
      expect(setBoundsIdx, lessThan(maximizeIdx));
      expect(maximizeIdx, lessThan(showIdx));
      expect(secondAdapter.appliedOsRects.first, const Rect.fromLTWH(4200, 200, 2000, 1200));
      expect(secondAdapter.maximizedState, isTrue);
    });

    test('full screen is not restored as full screen and preserves pre-fullscreen bounds', () async {
      final prefs = await SharedPreferences.getInstance();
      final adapter = _FakeWindowAdapter(
        monitors: dual4k,
        usePhysicalPixels: true,
        initialDpr: 1.0,
      );
      await WindowService.init(
        prefs,
        adapter: adapter,
        saveDebounce: const Duration(milliseconds: 10),
      );

      // Place at normal bounds.
      adapter.osRect = const Rect.fromLTWH(250, 100, 1600, 1000);
      WindowService.instance!.onWindowMoved();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Enter full screen and simulate OS resize to full monitor size.
      await WindowService.instance!.setFullscreen(true);
      WindowService.instance!.onWindowEnterFullScreen();
      adapter.osRect = const Rect.fromLTWH(0, 0, 3840, 2160);
      WindowService.instance!.onWindowResize();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Close while in full screen.
      await WindowService.instance!.saveBoundsNow();

      final saved = WindowBounds.tryDecode(prefs.getString(kDesktopWindowBoundsKey));
      expect(
        saved,
        const WindowBounds(
          x: 250,
          y: 100,
          width: 1600,
          height: 1000,
          maximized: false,
          physical: true,
        ),
      );

      // Restart: restores normal bounds, NOT full screen.
      WindowService.resetForTesting();
      final restartAdapter = _FakeWindowAdapter(
        monitors: dual4k,
        usePhysicalPixels: true,
        initialDpr: 1.0,
      );
      await WindowService.init(prefs, adapter: restartAdapter);

      expect(restartAdapter.fullScreenState, isFalse);
      expect(restartAdapter.calls, isNot(contains('setFullScreen(true)')));
      expect(restartAdapter.osRect, const Rect.fromLTWH(250, 100, 1600, 1000));
    });

    test('maximised window entering full screen on Windows preserves maximised state on close', () async {
      final prefs = await SharedPreferences.getInstance();
      final adapter = _FakeWindowAdapter(
        monitors: dual4k,
        usePhysicalPixels: true,
        initialDpr: 1.0,
      );
      await WindowService.init(
        prefs,
        adapter: adapter,
        saveDebounce: const Duration(milliseconds: 10),
      );

      adapter.osRect = const Rect.fromLTWH(300, 120, 1700, 1050);
      WindowService.instance!.onWindowMoved();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Maximize first.
      await adapter.maximize();
      WindowService.instance!.onWindowMaximize();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Enter full screen on Windows (internally calls unmaximize() before
      // setFullScreen(true), which fires onWindowUnmaximize).
      final fsFuture = WindowService.instance!.setFullscreen(true);
      WindowService.instance!.onWindowUnmaximize();
      await fsFuture;
      WindowService.instance!.onWindowEnterFullScreen();

      // Close while in full screen: should still remember maximised + normal bounds.
      await WindowService.instance!.saveBoundsNow();

      final saved = WindowBounds.tryDecode(prefs.getString(kDesktopWindowBoundsKey));
      expect(
        saved,
        const WindowBounds(
          x: 300,
          y: 120,
          width: 1700,
          height: 1050,
          maximized: true,
          physical: true,
        ),
      );
    });

    test('minimised or hidden window on close does not overwrite saved normal bounds', () async {
      final prefs = await SharedPreferences.getInstance();
      final adapter = _FakeWindowAdapter(
        monitors: single1080p,
        usePhysicalPixels: true,
      );
      await WindowService.init(
        prefs,
        adapter: adapter,
        saveDebounce: const Duration(milliseconds: 10),
      );

      adapter.osRect = const Rect.fromLTWH(120, 80, 1400, 900);
      WindowService.instance!.onWindowMoved();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Simulate Win32 iconic position (-32000, -32000, 160x28) when minimised.
      adapter.minimizedState = true;
      adapter.osRect = const Rect.fromLTWH(-32000, -32000, 160, 28);
      await WindowService.instance!.saveBoundsNow();

      final saved = WindowBounds.tryDecode(prefs.getString(kDesktopWindowBoundsKey));
      expect(
        saved,
        const WindowBounds(
          x: 120,
          y: 80,
          width: 1400,
          height: 900,
          physical: true,
        ),
      );
    });

    test('mixed DPI on Windows: saved on a 150% monitor and restored with that monitor at 100%', () async {
      final prefs = await SharedPreferences.getInstance();

      // Monitor is 3840x2160 physical (work area 3840x2100) currently at 150%
      // scale. screen_retriever reports logical workArea (0, 0, 2560, 1400)
      // with scaleFactor 1.5; monitorWorkAreaFromDisplay converts back to
      // physical (0, 0, 3840, 2100).
      final monitorAt150 = monitorWorkAreaFromDisplay(
        visiblePosition: Offset.zero,
        visibleSize: const Size(2560, 1400),
        size: const Size(2560, 1440),
        scaleFactor: 1.5,
        usePhysicalPixels: true,
      );
      expect(monitorAt150.workArea, const Rect.fromLTWH(0, 0, 3840, 2100));

      final saveAdapter = _FakeWindowAdapter(
        monitors: [monitorAt150],
        usePhysicalPixels: true,
        initialDpr: 1.5,
      );
      await WindowService.init(
        prefs,
        adapter: saveAdapter,
        saveDebounce: const Duration(milliseconds: 10),
      );

      // User places window at physical (300, 150, 2100, 1350) -> logical
      // (200, 100, 1400, 900) at 150%.
      saveAdapter.osRect = const Rect.fromLTWH(300, 150, 2100, 1350);
      WindowService.instance!.onWindowMoved();
      await WindowService.instance!.saveBoundsNow();

      final saved = WindowBounds.tryDecode(prefs.getString(kDesktopWindowBoundsKey));
      expect(
        saved,
        const WindowBounds(
          x: 300,
          y: 150,
          width: 2100,
          height: 1350,
          maximized: false,
          physical: true,
        ),
      );

      // Later, the same monitor is switched to 100% scaling (3840x2120 work area).
      WindowService.resetForTesting();
      final monitorAt100 = monitorWorkAreaFromDisplay(
        visiblePosition: Offset.zero,
        visibleSize: const Size(3840, 2120),
        size: const Size(3840, 2160),
        scaleFactor: 1.0,
        usePhysicalPixels: true,
      );
      final restoreAdapter = _FakeWindowAdapter(
        monitors: [monitorAt100],
        usePhysicalPixels: true,
        initialDpr: 1.0,
      );
      await WindowService.init(prefs, adapter: restoreAdapter);

      expect(restoreAdapter.calls, isNot(contains('center')));
      expect(restoreAdapter.osRect, const Rect.fromLTWH(300, 150, 2100, 1350));
    });

    test('mixed DPI across two Windows monitors: re-applies bounds after cross-DPI WM_DPICHANGED', () async {
      final prefs = await SharedPreferences.getInstance();

      // Primary 1080p at 100% (0..1920), Secondary 4K at 150% (1920..5760).
      // screen_retriever reports secondary visiblePosition.dx = 1920 / 1.5 = 1280.
      final primary100 = monitorWorkAreaFromDisplay(
        visiblePosition: Offset.zero,
        visibleSize: const Size(1920, 1040),
        size: const Size(1920, 1080),
        scaleFactor: 1.0,
        usePhysicalPixels: true,
      );
      final secondary150 = monitorWorkAreaFromDisplay(
        visiblePosition: const Offset(1280, 0),
        visibleSize: const Size(2560, 1400),
        size: const Size(2560, 1440),
        scaleFactor: 1.5,
        usePhysicalPixels: true,
      );
      expect(secondary150.workArea, const Rect.fromLTWH(1920, 0, 3840, 2100));

      // Saved on secondary 150% monitor in physical pixels.
      await prefs.setString(
        kDesktopWindowBoundsKey,
        const WindowBounds(
          x: 2200,
          y: 150,
          width: 2400,
          height: 1500,
          physical: true,
        ).encode(),
      );

      // Hidden window starts on primary (100% DPR) and crossing to secondary
      // (150% DPR) triggers WM_DPICHANGED rescaling on the first setBounds.
      final adapter = _FakeWindowAdapter(
        monitors: [primary100, secondary150],
        usePhysicalPixels: true,
        initialDpr: 1.0,
      )..simulateWin32DpiChangedResize = true;

      await WindowService.init(prefs, adapter: adapter);

      // First setBounds was rescaled by WM_DPICHANGED to 3600x2250; second
      // setBounds corrected it back to the exact saved 2400x1500 before show().
      expect(adapter.appliedOsRects.length, 2);
      expect(adapter.osRect, const Rect.fromLTWH(2200, 150, 2400, 1500));
      expect(adapter.calls.lastIndexOf('setBounds'), lessThan(adapter.calls.indexOf('show')));
    });

    test('debounced move/resize coalesces rapid updates and flushes immediately on close', () async {
      final prefs = await SharedPreferences.getInstance();
      final adapter = _FakeWindowAdapter(monitors: single1080p);
      await WindowService.init(
        prefs,
        adapter: adapter,
        saveDebounce: const Duration(seconds: 10),
      );

      // Rapid drag events do not write immediately.
      adapter.osRect = const Rect.fromLTWH(150, 90, 1300, 850);
      WindowService.instance!.onWindowMove();
      adapter.osRect = const Rect.fromLTWH(220, 110, 1350, 880);
      WindowService.instance!.onWindowResize();
      expect(prefs.getString(kDesktopWindowBoundsKey), isNull);

      // Closing flushes immediately without waiting for the 10s debounce.
      await WindowService.instance!.saveBoundsNow();
      expect(
        WindowBounds.tryDecode(prefs.getString(kDesktopWindowBoundsKey)),
        const WindowBounds(x: 220, y: 110, width: 1350, height: 880),
      );
    });

    // Review 5.5.3 item 8: a drag onto the second monitor followed by a
    // maximise inside the save debounce cancelled the pending save, and the
    // normal bounds kept were the ones from the first monitor, so the next
    // start (and the next unmaximise) put the window back on the wrong one.
    test('maximising inside the save debounce keeps the normal bounds of the monitor it was dragged to', () async {
      final prefs = await SharedPreferences.getInstance();
      final adapter = _FakeWindowAdapter(monitors: dual4k);
      await WindowService.init(
        prefs,
        adapter: adapter,
        saveDebounce: const Duration(seconds: 10),
      );
      // Seeded on the first monitor (default size, centred).
      expect(adapter.osRect.left, lessThan(3840));

      // Dragged onto the second monitor, then maximised before the debounce.
      adapter.osRect = const Rect.fromLTWH(4200, 200, 2000, 1200);
      WindowService.instance!.onWindowMove();
      WindowService.instance!.onWindowMoved();
      await Future<void>.delayed(Duration.zero);
      await adapter.maximize();
      WindowService.instance!.onWindowMaximize();
      WindowService.instance!.onWindowResize();

      await WindowService.instance!.saveBoundsNow();

      expect(
        WindowBounds.tryDecode(prefs.getString(kDesktopWindowBoundsKey)),
        const WindowBounds(x: 4200, y: 200, width: 2000, height: 1200, maximized: true),
      );
    });

    // Review 5.5.3 item 8: a maximise landing between the isMaximized() read
    // and the getBounds() read stored the maximised rect as the normal
    // bounds, and the stale "not maximised" over the maximise just saved.
    test('a maximise while the live bounds are read keeps the normal bounds and the maximised state', () async {
      final prefs = await SharedPreferences.getInstance();
      final adapter = _FakeWindowAdapter(monitors: dual4k);
      await WindowService.init(
        prefs,
        adapter: adapter,
        saveDebounce: const Duration(seconds: 10),
      );
      adapter.osRect = const Rect.fromLTWH(300, 150, 1800, 1100);
      await WindowService.instance!.saveBoundsNow();

      adapter.duringNextGetBounds = () {
        adapter.maximizedState = true;
        adapter.osRect = dual4k.first.workArea;
        WindowService.instance!.onWindowMaximize();
      };
      await WindowService.instance!.saveBoundsNow();
      await Future<void>.delayed(Duration.zero);

      expect(
        WindowBounds.tryDecode(prefs.getString(kDesktopWindowBoundsKey)),
        const WindowBounds(x: 300, y: 150, width: 1800, height: 1100, maximized: true),
      );
    });

    test('falls back to default centered if display query throws', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        kDesktopWindowBoundsKey,
        const WindowBounds(x: 200, y: 100, width: 1400, height: 900).encode(),
      );
      final adapter = _FakeWindowAdapter(
        monitors: single1080p,
        throwOnGetMonitors: true,
      );

      await WindowService.init(prefs, adapter: adapter);

      expect(adapter.calls, containsAllInOrder(['setSize(1200x800)', 'center', 'show']));
    });

    // 5.4.1: 5.4.0 on a Mac ended with no window at all when placing it failed
    // before it was shown. Whatever placing it does, the window is shown.
    test('the window is shown though putting its saved bounds back fails', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        kDesktopWindowBoundsKey,
        const WindowBounds(x: 200, y: 100, width: 1400, height: 900).encode(),
      );
      final adapter = _FakeWindowAdapter(monitors: single1080p, throwOnSetBounds: true);

      await WindowService.init(prefs, adapter: adapter);

      expect(adapter.calls, contains('show'));
      expect(adapter.calls.indexOf('show'), greaterThan(adapter.calls.indexOf('setBounds')));
      expect(adapter.calls, containsAllInOrder(['setBounds', 'setSize(1200x800)', 'center', 'show']));
    });

    test('the window is shown though centring it fails, on a first start', () async {
      final prefs = await SharedPreferences.getInstance();
      final adapter = _FakeWindowAdapter(monitors: single1080p, throwOnCenter: true);

      await WindowService.init(prefs, adapter: adapter);

      expect(adapter.calls, contains('show'));
    });
  });
}
