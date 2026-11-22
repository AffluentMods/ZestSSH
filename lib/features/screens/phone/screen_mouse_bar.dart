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
// Reset all settings.
import 'dart:async';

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

const _ink = Color(0xFFEDEBE6);
const _ground = Color(0xCC151412);
const _held = Color(0xFFFF7A1A);

/// The three buttons, in a row.
class ScreenMouseBar extends StatelessWidget {
  const ScreenMouseBar({super.key, required this.touch});

  final ScreenTouch touch;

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
