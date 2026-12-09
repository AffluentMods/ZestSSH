import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:window_manager/window_manager.dart';
import 'package:zestssh/services/window_service.dart';

/// Runner channel on macOS that starts a native window drag using the window's
/// stored `leftMouseDown` NSEvent instead of `window_manager`'s async
/// `window.currentEvent` (which can already be a later moved event after
/// Flutter's drag slop and channel round trip).
const MethodChannel kMacWindowDragChannel = MethodChannel('zestssh/window_drag');

/// Starts a native window drag for the main window.
///
/// On macOS, delegates to [kMacWindowDragChannel] and falls back to
/// `windowManager.startDragging()` if the runner declines or is unavailable.
/// On Windows and Linux, calls `windowManager.startDragging()` directly.
/// Does nothing while the window is in full screen.
Future<void> startWindowDrag() async {
  if (WindowService.fullscreen.value) return;
  if (defaultTargetPlatform == TargetPlatform.macOS) {
    try {
      final started = await kMacWindowDragChannel.invokeMethod<bool>('startDragging');
      if (started == true) return;
    } on MissingPluginException {
      // Runner channel unavailable; fall back to window_manager below.
    } on PlatformException {
      // Runner failed; fall back to window_manager below.
    }
  }
  await windowManager.startDragging();
}

/// A frameless-window move region that cannot strand the pointer.
///
/// Native window drags hand off to a modal move loop that consumes the matching
/// pointer-up. Left as-is, Flutter keeps the initiating pointer flagged "down"
/// forever, which freezes the cursor (often on a stuck resize glyph) and kills
/// all mouse input after the drag, the "dead mouse after a drag" bug.
///
/// This region starts the native drag on pan-start (so plain taps on child
/// controls still register, unlike an immediate pointer-down handoff) and then
/// immediately cancels the initiating pointer so nothing is left stuck. Pairs
/// with [PointerRecovery], which also unsticks the non-drag focus-loss case.
class WindowDragArea extends StatefulWidget {
  const WindowDragArea({super.key, required this.child});

  final Widget child;

  @override
  State<WindowDragArea> createState() => _WindowDragAreaState();
}

class _WindowDragAreaState extends State<WindowDragArea> {
  int? _pointer;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      // Record the initiating pointer WITHOUT consuming the event, so taps on
      // child controls still work and only a real pan starts a window move.
      onPointerDown: (e) => _pointer = e.pointer,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onPanStart: (_) {
          if (WindowService.fullscreen.value) return;
          unawaited(startWindowDrag());
          final pointer = _pointer;
          if (pointer != null) {
            // The native modal move loop ate the pointer-up; cancel the Flutter
            // pointer so it is not left stranded "down".
            GestureBinding.instance.cancelPointer(pointer);
          }
        },
        child: widget.child,
      ),
    );
  }
}
