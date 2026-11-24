// Remote screens (4.2): the mouse's buttons and its wheel for fingers, in
// Mouse pointer mode on a phone or a tablet. Left, Middle and Right under the
// picture: a tap clicks at the pointer, and a button held while another
// finger moves the pointer drags with it (touch had no middle click at all,
// and no drag with the right or the middle button). A strip on the edge
// turns the wheel as a finger slides along it. From a user's suggestion, as
// other VNC apps have it.
//
// Shown where its switch is on (the session panel, Mouse pointer mode
// only): this device's choice, kept on it, not synced, and put back by
// Reset all settings. Both move (a user's ask, 22 November 2026: a phone held
// in the left hand): a grip at the end of each, dragged, puts the buttons
// anywhere over the picture and the strip on either side at any height; a
// tap on a grip sends the buttons to the next corner and the strip to the
// other side. Where they are left is this device's too.
import 'dart:async';

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/features/screens/view/screen_pointer.dart' show ScreenButtons;
import 'package:zestssh/features/screens/view/screen_touch.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart' show sharedPreferencesProvider;

/// The key in SharedPreferences.
const kScreenMouseBarKey = 'screen_mouse_bar';

final screenMouseBarProvider = NotifierProvider<ScreenMouseBarNotifier, bool>(ScreenMouseBarNotifier.new);

class ScreenMouseBarNotifier extends Notifier<bool> {
  @override
  bool build() => ref.watch(sharedPreferencesProvider).getBool(kScreenMouseBarKey) ?? false;

  void set({required bool shown}) {
    state = shown;
    unawaited(ref.read(sharedPreferencesProvider).setBool(kScreenMouseBarKey, shown));
  }
}

/// Where this device keeps the buttons and the strip: each a place in the room
/// it can move in, in thousandths across and down ("x,y", 0 to 1000).
const kScreenMouseBarAtKey = 'screen_mouse_bar_at';
const kScreenScrollStripAtKey = 'screen_scroll_strip_at';

/// The buttons' place at first: under the middle of the picture.
const kScreenMouseBarAtFirst = Offset(0.5, 1);

/// The strip's at first: the right side, half way down.
const kScreenScrollStripAtFirst = Offset(1, 0.5);

/// The buttons' and the strip's places on this device.
typedef ScreenMousePlaces = ({Offset bar, Offset strip});

final screenMousePlacesProvider =
    NotifierProvider<ScreenMousePlacesNotifier, ScreenMousePlaces>(ScreenMousePlacesNotifier.new);

class ScreenMousePlacesNotifier extends Notifier<ScreenMousePlaces> {
  @override
  ScreenMousePlaces build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    return (
      bar: _read(prefs.getString(kScreenMouseBarAtKey)) ?? kScreenMouseBarAtFirst,
      strip: _read(prefs.getString(kScreenScrollStripAtKey)) ?? kScreenScrollStripAtFirst,
    );
  }

  static Offset? _read(String? text) {
    final parts = text?.split(',');
    if (parts == null || parts.length != 2) return null;
    final x = int.tryParse(parts[0].trim());
    final y = int.tryParse(parts[1].trim());
    if (x == null || y == null) return null;
    return Offset(x.clamp(0, 1000) / 1000, y.clamp(0, 1000) / 1000);
  }

  static String _write(Offset at) => '${(at.dx * 1000).round()},${(at.dy * 1000).round()}';

  void setBar(Offset at) {
    state = (bar: Offset(at.dx.clamp(0, 1), at.dy.clamp(0, 1)), strip: state.strip);
    unawaited(ref.read(sharedPreferencesProvider).setString(kScreenMouseBarAtKey, _write(state.bar)));
  }

  /// The strip goes to the nearer side, at the height it was left.
  void setStrip(Offset at) {
    state = (bar: state.bar, strip: Offset(at.dx < 0.5 ? 0 : 1, at.dy.clamp(0, 1)));
    unawaited(ref.read(sharedPreferencesProvider).setString(kScreenScrollStripAtKey, _write(state.strip)));
  }

  /// A tap on the buttons' grip: along the bottom, the middle goes to the
  /// bottom right, the right to the bottom left, the left to the middle; from
  /// anywhere off the bottom, the bottom left.
  void nextBarCorner() {
    final now = state.bar;
    final atBottom = now.dy > 0.98;
    final next = !atBottom || now.dx > 0.98
        ? const Offset(0, 1)
        : now.dx < 0.02
            ? kScreenMouseBarAtFirst
            : const Offset(1, 1);
    setBar(next);
  }

  /// A tap on the strip's grip: the other side, at the same height.
  void otherStripSide() => setStrip(Offset(state.strip.dx < 0.5 ? 1 : 0, state.strip.dy));
}

/// The buttons and the strip over a remote screen, each where this device
/// keeps it, inside [inset] (the system's bars and a margin).
class ScreenMouseControls extends ConsumerStatefulWidget {
  const ScreenMouseControls({super.key, required this.touch, this.inset = EdgeInsets.zero});

  final ScreenTouch touch;
  final EdgeInsets inset;

  @override
  ConsumerState<ScreenMouseControls> createState() => _ScreenMouseControlsState();
}

class _ScreenMouseControlsState extends ConsumerState<ScreenMouseControls> {
  final _barKey = GlobalKey();
  final _stripKey = GlobalKey();

  /// A place while its grip is dragged, kept once the finger lifts.
  Offset? _barDragged;
  Offset? _stripDragged;

  /// [at] moved by [delta] pixels, for a child [key]'s size in [room].
  static Offset _moved(Offset at, Offset delta, GlobalKey key, Size room) {
    final size = key.currentContext?.size ?? Size.zero;
    final freeX = room.width - size.width;
    final freeY = room.height - size.height;
    return Offset(
      freeX > 0 ? (at.dx + delta.dx / freeX).clamp(0, 1) : at.dx,
      freeY > 0 ? (at.dy + delta.dy / freeY).clamp(0, 1) : at.dy,
    );
  }

  static Alignment _align(Offset at) => Alignment(at.dx * 2 - 1, at.dy * 2 - 1);

  @override
  Widget build(BuildContext context) {
    final places = ref.watch(screenMousePlacesProvider);
    final places$ = ref.read(screenMousePlacesProvider.notifier);
    final bar = _barDragged ?? places.bar;
    final strip = _stripDragged ?? places.strip;
    return Padding(
      padding: widget.inset,
      child: LayoutBuilder(builder: (context, box) {
        final room = box.biggest;
        return Stack(
          children: [
            Align(
              alignment: _align(strip),
              child: KeyedSubtree(
                key: _stripKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _Grip(
                      key: const ValueKey('screen-scroll-strip-grip'),
                      name: AppLocalizations.of(context)!.screenMouseMoveStrip,
                      icon: LucideIcons.gripHorizontal,
                      onTap: places$.otherStripSide,
                      onDrag: (delta) => setState(() =>
                          _stripDragged = _moved(_stripDragged ?? places.strip, delta, _stripKey, room)),
                      onDragEnd: () {
                        final at = _stripDragged;
                        setState(() => _stripDragged = null);
                        if (at != null) places$.setStrip(at);
                      },
                    ),
                    const SizedBox(height: 4),
                    SizedBox(height: 168, child: ScreenScrollStrip(touch: widget.touch)),
                  ],
                ),
              ),
            ),
            Align(
              alignment: _align(bar),
              child: KeyedSubtree(
                key: _barKey,
                child: ScreenMouseBar(
                  touch: widget.touch,
                  grip: _Grip(
                    key: const ValueKey('screen-mouse-bar-grip'),
                    name: AppLocalizations.of(context)!.screenMouseMoveBar,
                    icon: LucideIcons.gripVertical,
                    onTap: places$.nextBarCorner,
                    onDrag: (delta) => setState(() =>
                        _barDragged = _moved(_barDragged ?? places.bar, delta, _barKey, room)),
                    onDragEnd: () {
                      final at = _barDragged;
                      setState(() => _barDragged = null);
                      if (at != null) places$.setBar(at);
                    },
                  ),
                ),
              ),
            ),
          ],
        );
      }),
    );
  }
}

/// A grip that moves what it is on: dragged, it follows the finger; tapped,
/// [onTap] (a screen reader's activation too).
class _Grip extends StatelessWidget {
  const _Grip({
    super.key,
    required this.name,
    required this.icon,
    required this.onTap,
    required this.onDrag,
    required this.onDragEnd,
  });

  final String name;
  final IconData icon;
  final VoidCallback onTap;
  final ValueChanged<Offset> onDrag;
  final VoidCallback onDragEnd;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: name,
      onTap: onTap,
      excludeSemantics: true,
      child: Tooltip(
        message: name,
        // Shown on a mouse's hover only: a finger held on the grip before it
        // moves is a drag, never the tooltip's long press (which would win
        // the gesture and leave the controls where they were).
        triggerMode: TooltipTriggerMode.manual,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          // From where the finger went down: the grip stays under it.
          dragStartBehavior: DragStartBehavior.down,
          onTap: onTap,
          onPanUpdate: (d) => onDrag(d.delta),
          onPanEnd: (_) => onDragEnd(),
          onPanCancel: onDragEnd,
          child: Container(
            // A finger's size.
            width: 48,
            height: 48,
            decoration: BoxDecoration(color: _ground, borderRadius: BorderRadius.circular(10)),
            alignment: Alignment.center,
            child: Icon(icon, size: 18, color: _ink),
          ),
        ),
      ),
    );
  }
}

const _ink = Color(0xFFEDEBE6);
const _ground = Color(0xCC151412);
const _held = Color(0xFFFF7A1A);

/// The three buttons, in a row.
class ScreenMouseBar extends StatelessWidget {
  const ScreenMouseBar({super.key, required this.touch, this.grip});

  final ScreenTouch touch;

  /// What moves the bar, at its start ([ScreenMouseControls]).
  final Widget? grip;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Container(
      key: const ValueKey('screen-mouse-bar'),
      height: 52,
      decoration: BoxDecoration(color: _ground, borderRadius: BorderRadius.circular(14)),
      padding: const EdgeInsets.all(4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (grip != null) ...[grip!, const SizedBox(width: 4)],
          _MouseButton(
              key: const ValueKey('screen-mouse-left'), touch: touch, button: ScreenButtons.left, name: l10n.screenMouseLeft, flex: 5),
          const SizedBox(width: 4),
          _MouseButton(
              key: const ValueKey('screen-mouse-middle'),
              touch: touch,
              button: ScreenButtons.middle,
              name: l10n.screenMouseMiddle,
              flex: 3),
          const SizedBox(width: 4),
          _MouseButton(
              key: const ValueKey('screen-mouse-right'), touch: touch, button: ScreenButtons.right, name: l10n.screenMouseRight, flex: 5),
        ],
      ),
    );
  }
}

/// One button: down as a finger goes down on it, up as it lifts (raw pointer
/// events, so that it is held while another finger works the picture).
class _MouseButton extends StatefulWidget {
  const _MouseButton({super.key, required this.touch, required this.button, required this.name, required this.flex});

  final ScreenTouch touch;
  final int button;
  final String name;
  final int flex;

  @override
  State<_MouseButton> createState() => _MouseButtonState();
}

class _MouseButtonState extends State<_MouseButton> {
  int? _pointer;

  void _down(PointerDownEvent e) {
    if (_pointer != null) return;
    setState(() => _pointer = e.pointer);
    widget.touch.barDown(widget.button);
  }

  void _up(PointerEvent e) {
    if (e.pointer != _pointer) return;
    setState(() => _pointer = null);
    widget.touch.barUp(widget.button);
  }

  @override
  void dispose() {
    // Gone with a finger on it: the button is let go.
    if (_pointer != null) widget.touch.barUp(widget.button);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final held = _pointer != null;
    return Semantics(
      button: true,
      label: widget.name,
      // A screen reader's activation: a click.
      onTap: () {
        widget.touch.barDown(widget.button);
        widget.touch.barUp(widget.button);
      },
      excludeSemantics: true,
      child: Tooltip(
        message: widget.name,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _down,
          onPointerUp: _up,
          onPointerCancel: _up,
          child: Container(
            // A finger's size: 44 high, and no narrower than 48.
            width: 16.0 * widget.flex,
            constraints: const BoxConstraints(minWidth: 48),
            height: 44,
            decoration: BoxDecoration(
              color: held ? _held.withValues(alpha: 0.9) : const Color(0x33EDEBE6),
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
      ),
    );
  }
}

/// The wheel: a strip a finger slides along.
class ScreenScrollStrip extends StatefulWidget {
  const ScreenScrollStrip({super.key, required this.touch});

  final ScreenTouch touch;

  @override
  State<ScreenScrollStrip> createState() => _ScreenScrollStripState();
}

class _ScreenScrollStripState extends State<ScreenScrollStrip> {
  int? _pointer;

  void _end(PointerEvent e) {
    if (e.pointer != _pointer) return;
    setState(() => _pointer = null);
    widget.touch.barScrollEnd();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Semantics(
      label: l10n.screenMouseScroll,
      // A screen reader's own gestures turn it a notch.
      onScrollUp: () => widget.touch.barScroll(-ScreenTouch.scrollStep),
      onScrollDown: () => widget.touch.barScroll(ScreenTouch.scrollStep),
      excludeSemantics: true,
      child: Tooltip(
        message: l10n.screenMouseScroll,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) {
            if (_pointer == null) setState(() => _pointer = e.pointer);
          },
          onPointerMove: (e) {
            if (e.pointer == _pointer) widget.touch.barScroll(e.delta.dy);
          },
          onPointerUp: _end,
          onPointerCancel: _end,
          child: Container(
            key: const ValueKey('screen-scroll-strip'),
            width: 48,
            decoration: BoxDecoration(
              color: _pointer != null ? const Color(0xE6151412) : _ground,
              borderRadius: BorderRadius.circular(14),
            ),
            alignment: Alignment.center,
            child: const Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(LucideIcons.chevronUp, size: 18, color: _ink),
                SizedBox(height: 10),
                Icon(LucideIcons.gripHorizontal, size: 18, color: _ink),
                SizedBox(height: 10),
                Icon(LucideIcons.chevronDown, size: 18, color: _ink),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
