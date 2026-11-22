import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';

/// What kinds of pointer this run of the app was handed, for the Setup part
/// of "Include diagnostics" and Copy setup details (support, 4.2).
///
/// Asked for by a ticket: an iPad with a mouse where copy, right-click paste
/// and the wheel all did nothing, and nobody could tell whether iPadOS gave
/// the app a mouse or a finger. This says which arrived.
///
/// What it keeps: which kinds of pointer pressed and which moved without
/// pressing, which kinds scrolled, and whether a secondary or a middle button
/// was ever pressed and a trackpad ever panned or zoomed. Booleans and sets
/// of kinds, in memory, for this run only. Never a position, never a time,
/// never what was under the pointer; nothing is written anywhere, and nothing
/// leaves the device unless its person copies the text or ticks the box.
///
/// Fed from one place: a global route of the gesture binding's pointer
/// router ([install]), which sees every event the app is handed.
class PointerSeen {
  PointerSeen._();

  /// The one in this app.
  static final PointerSeen instance = PointerSeen._();

  final Set<PointerDeviceKind> _pressed = {};
  final Set<PointerDeviceKind> _hovered = {};
  final Set<PointerDeviceKind> _scrolled = {};
  bool _secondary = false;
  bool _middle = false;
  bool _panZoom = false;
  PointerRouter? _router;

  /// Starts listening on [binding]'s pointer router (the app's, by default).
  /// Once: a second call does nothing.
  void install([GestureBinding? binding]) {
    if (_router != null) return;
    _router = (binding ?? GestureBinding.instance).pointerRouter..addGlobalRoute(record);
  }

  /// Stops listening (a test's).
  @visibleForTesting
  void uninstall() {
    _router?.removeGlobalRoute(record);
    _router = null;
  }

  /// Forgets what was seen (a test's).
  @visibleForTesting
  void reset() {
    _pressed.clear();
    _hovered.clear();
    _scrolled.clear();
    _secondary = false;
    _middle = false;
    _panZoom = false;
  }

  /// Notes what kind of pointer [event] came from and what it did; nothing
  /// of where.
  void record(PointerEvent event) {
    if (event is PointerDownEvent) {
      _pressed.add(event.kind);
      if (event.buttons & kSecondaryButton != 0) _secondary = true;
      if (event.buttons & kMiddleMouseButton != 0) _middle = true;
    } else if (event is PointerHoverEvent) {
      _hovered.add(event.kind);
    } else if (event is PointerScrollEvent) {
      _scrolled.add(event.kind);
    } else if (event is PointerPanZoomStartEvent) {
      _panZoom = true;
    }
  }

  /// What was seen so far.
  PointerFacts get facts => PointerFacts(
        pressed: Set.unmodifiable(_pressed),
        hovered: Set.unmodifiable(_hovered),
        scrolled: Set.unmodifiable(_scrolled),
        secondary: _secondary,
        middle: _middle,
        panZoom: _panZoom,
      );
}

/// What [PointerSeen] had seen at one moment.
@immutable
class PointerFacts {
  const PointerFacts({
    this.pressed = const {},
    this.hovered = const {},
    this.scrolled = const {},
    this.secondary = false,
    this.middle = false,
    this.panZoom = false,
  });

  /// The kinds of pointer that pressed (a finger down, a button clicked).
  final Set<PointerDeviceKind> pressed;

  /// The kinds that moved without pressing (a mouse, a pen held over the
  /// screen).
  final Set<PointerDeviceKind> hovered;

  /// The kinds that sent a scroll signal (a mouse wheel, some trackpads).
  final Set<PointerDeviceKind> scrolled;

  /// A secondary button was pressed (a mouse's right button, a pen's barrel
  /// button).
  final bool secondary;

  /// A mouse's middle button was pressed.
  final bool middle;

  /// A trackpad panned or zoomed (two fingers on it).
  final bool panZoom;

  /// The setup lines these facts make, in English (support reads them).
  List<String> lines() {
    final kinds = <String>[
      for (final kind in _kindOrder)
        if (pressed.contains(kind) || hovered.contains(kind) || scrolled.contains(kind))
          '${_kindName(kind)} (${[
            if (pressed.contains(kind)) 'pressed',
            if (hovered.contains(kind)) 'moved without pressing',
            if (scrolled.contains(kind)) 'scrolled',
          ].join(', ')})',
    ];
    String seen(bool b) => b ? 'seen' : 'not seen';
    return [
      'Pointers in this run: ${kinds.isEmpty ? 'none yet' : kinds.join('; ')}',
      'Secondary button press (right click): ${seen(secondary)}',
      'Middle button press: ${seen(middle)}',
      'Scroll signal (a wheel): ${seen(scrolled.isNotEmpty)}',
      'Trackpad pan or zoom: ${seen(panZoom)}',
    ];
  }

  static const _kindOrder = [
    PointerDeviceKind.mouse,
    PointerDeviceKind.touch,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
    PointerDeviceKind.unknown,
  ];

  static String _kindName(PointerDeviceKind kind) => switch (kind) {
        PointerDeviceKind.mouse => 'mouse',
        PointerDeviceKind.touch => 'touch',
        PointerDeviceKind.trackpad => 'trackpad',
        PointerDeviceKind.stylus => 'stylus',
        PointerDeviceKind.invertedStylus => 'stylus eraser',
        PointerDeviceKind.unknown => 'unknown',
      };

  @override
  bool operator ==(Object other) =>
      other is PointerFacts &&
      setEquals(other.pressed, pressed) &&
      setEquals(other.hovered, hovered) &&
      setEquals(other.scrolled, scrolled) &&
      other.secondary == secondary &&
      other.middle == middle &&
      other.panZoom == panZoom;

  @override
  int get hashCode => Object.hash(
        Object.hashAllUnordered(pressed),
        Object.hashAllUnordered(hovered),
        Object.hashAllUnordered(scrolled),
        secondary,
        middle,
        panZoom,
      );
}
