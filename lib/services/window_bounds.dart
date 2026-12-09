import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

/// Local-only SharedPreferences key storing the desktop main window's last
/// normal (unmaximised) bounds and maximised state on this machine.
const String kDesktopWindowBoundsKey = 'desktop_window_bounds';

/// Persisted geometry for the desktop main window.
///
/// Coordinates are stored in a single consistent space per platform:
/// - Windows (`physical == true`): Win32 physical virtual-desktop pixels, so
///   mixed-DPI monitor layouts stay contiguous without gaps or overlaps.
/// - macOS and Linux (`physical == false`): logical screen points/pixels as
///   reported directly by AppKit / GTK.
class WindowBounds {
  const WindowBounds({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.maximized = false,
    this.physical = false,
  });

  final double x;
  final double y;
  final double width;
  final double height;
  final bool maximized;
  final bool physical;

  Rect get rect => Rect.fromLTWH(x, y, width, height);

  WindowBounds copyWith({
    double? x,
    double? y,
    double? width,
    double? height,
    bool? maximized,
    bool? physical,
  }) {
    return WindowBounds(
      x: x ?? this.x,
      y: y ?? this.y,
      width: width ?? this.width,
      height: height ?? this.height,
      maximized: maximized ?? this.maximized,
      physical: physical ?? this.physical,
    );
  }

  Map<String, Object?> toJson() => {
        'x': x,
        'y': y,
        'width': width,
        'height': height,
        'maximized': maximized,
        'physical': physical,
      };

  String encode() => jsonEncode(toJson());

  /// Decodes a persisted JSON string. Returns null on missing, malformed,
  /// non-finite, or non-positive-size data so callers fall back safely.
  static WindowBounds? tryDecode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final x = _finiteDouble(decoded['x']);
      final y = _finiteDouble(decoded['y']);
      final width = _finiteDouble(decoded['width']);
      final height = _finiteDouble(decoded['height']);
      if (x == null || y == null || width == null || height == null) {
        return null;
      }
      if (width <= 0 || height <= 0) return null;
      return WindowBounds(
        x: x,
        y: y,
        width: width,
        height: height,
        maximized: decoded['maximized'] == true,
        physical: decoded['physical'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  static double? _finiteDouble(Object? value) {
    if (value is num && value.isFinite) return value.toDouble();
    return null;
  }

  @override
  bool operator ==(Object other) {
    return other is WindowBounds &&
        other.x == x &&
        other.y == y &&
        other.width == width &&
        other.height == height &&
        other.maximized == maximized &&
        other.physical == physical;
  }

  @override
  int get hashCode => Object.hash(x, y, width, height, maximized, physical);

  @override
  String toString() =>
      'WindowBounds(x: $x, y: $y, width: $width, height: $height, '
      'maximized: $maximized, physical: $physical)';
}

/// Usable work area of a connected display (excluding taskbar, dock, or menu
/// bar) in the active platform coordinate space, plus its scale factor.
class MonitorWorkArea {
  const MonitorWorkArea({
    required this.workArea,
    this.scaleFactor = 1.0,
  });

  final Rect workArea;
  final double scaleFactor;
}

/// Outcome of validating saved window bounds against the connected monitors.
class RestoredWindowPlan {
  const RestoredWindowPlan.defaultCentered()
      : bounds = null,
        maximized = false,
        targetScaleFactor = null;

  const RestoredWindowPlan.placed({
    required Rect this.bounds,
    required this.maximized,
    required double this.targetScaleFactor,
  });

  /// Target normal (unmaximised) bounds in the active platform coordinate
  /// space, or null to fall back to the default centered window.
  final Rect? bounds;

  /// Whether the window should be maximised after applying [bounds].
  final bool maximized;

  /// Scale factor of the primary intersecting monitor for [bounds].
  final double? targetScaleFactor;

  bool get useDefault => bounds == null;
}

/// Converts a `screen_retriever` display entry into a [MonitorWorkArea].
///
/// On Windows (`usePhysicalPixels: true`), `screen_retriever` divides Win32's
/// physical `rcWork` coordinates by that monitor's own `scaleFactor`. In
/// mixed-DPI setups that creates artificial gaps or overlaps between monitors.
/// Multiplying back by `scaleFactor` recovers the exact contiguous Win32
/// virtual-desktop work area. On macOS and Linux, both plugins already report
/// unified logical coordinates.
MonitorWorkArea monitorWorkAreaFromDisplay({
  required Offset? visiblePosition,
  required Size? visibleSize,
  required Size size,
  required num? scaleFactor,
  required bool usePhysicalPixels,
}) {
  final scale = (scaleFactor != null && scaleFactor.isFinite && scaleFactor > 0)
      ? scaleFactor.toDouble()
      : 1.0;
  final pos = visiblePosition ?? Offset.zero;
  final sz = visibleSize ?? size;
  final mult = usePhysicalPixels ? scale : 1.0;
  return MonitorWorkArea(
    workArea: Rect.fromLTWH(
      pos.dx * mult,
      pos.dy * mult,
      sz.width * mult,
      sz.height * mult,
    ),
    scaleFactor: scale,
  );
}

/// Converts bounds returned by `windowManager.getBounds()` into the stored
/// coordinate space.
///
/// On Windows, `window_manager` divides `GetWindowRect` physical pixels by the
/// window's current `devicePixelRatio`; multiplying back recovers physical
/// virtual-desktop pixels.
Rect windowRectToStorage(
  Rect pluginRect, {
  required double devicePixelRatio,
  required bool usePhysicalPixels,
}) {
  if (!usePhysicalPixels) return pluginRect;
  final dpr = _safeScale(devicePixelRatio);
  return Rect.fromLTWH(
    pluginRect.left * dpr,
    pluginRect.top * dpr,
    pluginRect.width * dpr,
    pluginRect.height * dpr,
  );
}

/// Converts a stored target rect into the logical coordinates expected by
/// `windowManager.setBounds()`.
///
/// On Windows, `window_manager` multiplies its arguments by the current
/// `devicePixelRatio` before calling `SetWindowPos`; dividing by the same
/// ratio yields the exact physical rectangle.
Rect storageRectToWindow(
  Rect storageRect, {
  required double devicePixelRatio,
  required bool usePhysicalPixels,
}) {
  if (!usePhysicalPixels) return storageRect;
  final dpr = _safeScale(devicePixelRatio);
  return Rect.fromLTWH(
    storageRect.left / dpr,
    storageRect.top / dpr,
    storageRect.width / dpr,
    storageRect.height / dpr,
  );
}

/// Decides whether [saved] bounds can be restored onto [monitors], or whether
/// the window should fall back to the default centered size.
///
/// Rules:
/// - Missing saved bounds, empty monitor list, or mismatched coordinate space
///   fall back to default centered.
/// - Minimum size ([minSize], in logical pixels) is enforced on the target
///   monitor (scaled to physical pixels when [usePhysicalPixels] is true).
/// - At least [minVisibleFraction] (default 50%) of the window's area must
///   fall within connected monitor work areas, and its top drag strip must
///   intersect a connected monitor so the window remains reachable.
RestoredWindowPlan resolveRestoredWindowBounds({
  required WindowBounds? saved,
  required List<MonitorWorkArea> monitors,
  required Size minSize,
  required bool usePhysicalPixels,
  double minVisibleFraction = 0.5,
}) {
  if (saved == null || monitors.isEmpty) {
    return const RestoredWindowPlan.defaultCentered();
  }
  if (saved.physical != usePhysicalPixels) {
    return const RestoredWindowPlan.defaultCentered();
  }

  final validMonitors = monitors
      .where((m) =>
          m.workArea.width > 0 &&
          m.workArea.height > 0 &&
          m.workArea.left.isFinite &&
          m.workArea.top.isFinite &&
          m.workArea.right.isFinite &&
          m.workArea.bottom.isFinite)
      .toList();
  if (validMonitors.isEmpty) {
    return const RestoredWindowPlan.defaultCentered();
  }

  final rawRect = saved.rect;
  final initialMonitor = _bestIntersectingMonitor(rawRect, validMonitors);
  if (initialMonitor == null) {
    return const RestoredWindowPlan.defaultCentered();
  }

  final scale = _safeScale(initialMonitor.scaleFactor);
  final minMultiplier = usePhysicalPixels ? scale : 1.0;
  final minWidth = minSize.width * minMultiplier;
  final minHeight = minSize.height * minMultiplier;

  final candidate = Rect.fromLTWH(
    rawRect.left,
    rawRect.top,
    math.max(rawRect.width, minWidth),
    math.max(rawRect.height, minHeight),
  );

  final candidateArea = candidate.width * candidate.height;
  if (candidateArea <= 0 || !candidateArea.isFinite) {
    return const RestoredWindowPlan.defaultCentered();
  }

  final workAreas = [for (final m in validMonitors) m.workArea];
  final visibleArea = _unionIntersectionArea(candidate, workAreas);
  if (visibleArea / candidateArea < minVisibleFraction) {
    return const RestoredWindowPlan.defaultCentered();
  }

  final targetMonitor = _bestIntersectingMonitor(candidate, validMonitors);
  if (targetMonitor == null) {
    return const RestoredWindowPlan.defaultCentered();
  }

  // Ensure the window's top drag strip is actually reachable on a connected
  // monitor (so a window whose title bar sits off the top of the screen falls
  // back rather than trapping the user).
  final dragStripHeight = math.min(48.0 * minMultiplier, candidate.height);
  final dragStrip = Rect.fromLTWH(
    candidate.left,
    candidate.top,
    candidate.width,
    dragStripHeight,
  );
  final minReachableWidth = math.min(80.0 * minMultiplier, candidate.width * 0.25);
  final dragStripReachable = workAreas.any((area) {
    final hit = dragStrip.intersect(area);
    return hit.width >= minReachableWidth && hit.height >= 8.0 * minMultiplier;
  });
  if (!dragStripReachable) {
    return const RestoredWindowPlan.defaultCentered();
  }

  // On macOS and Linux, keep the top edge at or below the target monitor's
  // workArea top so the title bar / traffic lights are never tucked behind the
  // menu bar or top panel if bar height grew (e.g. notch display). Leave
  // Windows coordinates untouched because DWM's invisible resize border can
  // legitimately sit a few pixels outside rcWork.
  final placed = (!usePhysicalPixels && candidate.top < targetMonitor.workArea.top)
      ? Rect.fromLTWH(
          candidate.left,
          targetMonitor.workArea.top,
          candidate.width,
          candidate.height,
        )
      : candidate;

  return RestoredWindowPlan.placed(
    bounds: placed,
    maximized: saved.maximized,
    targetScaleFactor: _safeScale(targetMonitor.scaleFactor),
  );
}

/// Returns true when [rect] looks like a valid normal window frame rather than
/// an uninitialised, degenerate, or minimised Win32 stub (-32000, -32000,
/// 160x28).
bool isPlausibleNormalWindowRect(Rect rect) {
  return rect.left.isFinite &&
      rect.top.isFinite &&
      rect.width.isFinite &&
      rect.height.isFinite &&
      rect.width >= 200 &&
      rect.height >= 100;
}

double _safeScale(double scale) =>
    (scale.isFinite && scale > 0) ? scale : 1.0;

MonitorWorkArea? _bestIntersectingMonitor(
  Rect rect,
  List<MonitorWorkArea> monitors,
) {
  MonitorWorkArea? best;
  var bestArea = 0.0;
  for (final monitor in monitors) {
    final area = _intersectionArea(rect, monitor.workArea);
    if (area > bestArea) {
      bestArea = area;
      best = monitor;
    }
  }
  return best;
}

double _intersectionArea(Rect a, Rect b) {
  final hit = a.intersect(b);
  if (hit.width <= 0 || hit.height <= 0) return 0.0;
  return hit.width * hit.height;
}

/// Computes the exact area of `rect` covered by the union of [areas] without
/// double-counting any overlapping regions.
double _unionIntersectionArea(Rect rect, List<Rect> areas) {
  final clipped = <Rect>[];
  for (final area in areas) {
    final hit = rect.intersect(area);
    if (hit.width > 0 && hit.height > 0) {
      clipped.add(hit);
    }
  }
  if (clipped.isEmpty) return 0.0;
  if (clipped.length == 1) return clipped.first.width * clipped.first.height;

  final xs = <double>[
    for (final r in clipped) ...[r.left, r.right],
  ]..sort();

  var total = 0.0;
  for (var i = 0; i < xs.length - 1; i++) {
    final x0 = xs[i];
    final x1 = xs[i + 1];
    final dx = x1 - x0;
    if (dx <= 0) continue;

    final intervals = <(double, double)>[];
    for (final r in clipped) {
      if (r.left <= x0 && r.right >= x1) {
        intervals.add((r.top, r.bottom));
      }
    }
    if (intervals.isEmpty) continue;
    intervals.sort((a, b) => a.$1.compareTo(b.$1));

    var coveredY = 0.0;
    var curStart = intervals.first.$1;
    var curEnd = intervals.first.$2;
    for (var j = 1; j < intervals.length; j++) {
      final (start, end) = intervals[j];
      if (start <= curEnd) {
        if (end > curEnd) curEnd = end;
      } else {
        coveredY += curEnd - curStart;
        curStart = start;
        curEnd = end;
      }
    }
    coveredY += curEnd - curStart;
    total += dx * coveredY;
  }
  return total;
}
