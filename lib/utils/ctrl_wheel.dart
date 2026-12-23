import 'package:flutter/gestures.dart';

/// Ctrl and the mouse wheel sizes the text of what the pointer is over. A
/// wheel event reaches every listener it is over, the innermost first: one
/// that has used it says so here, and those around it leave it.
abstract final class CtrlWheel {
  static PointerEvent? _taken;

  // (Each listener gets a copy of the event in its own coordinates.)
  static PointerEvent _of(PointerSignalEvent event) => event.original ?? event;

  static void take(PointerSignalEvent event) => _taken = _of(event);

  static bool taken(PointerSignalEvent event) => identical(_taken, _of(event));
}
