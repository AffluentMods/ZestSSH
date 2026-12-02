// Remote screens: a phone's way back to the floating bar once it hid itself.
// A small round button on an edge of the screen, in reach of a thumb (a tab
// at the top centre was out of reach in one hand). A tap shows the bar; held,
// it opens the on-screen keyboard at once (two taps through the bar before).
// Dragged, it follows the finger anywhere and goes to the nearest edge as it
// is let go; where it was left is this device's (kept on it, not synced, put
// back by Reset all settings). It stays inside the safe area and the
// system's gesture edges, and above the keyboard and the keys over it.
// Tablets and computers keep the pull tab at the top.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart' show settingsServiceProvider;
import 'package:zestssh/ui/widgets/haptics.dart';

/// The edge of the screen the button lies on.
enum ScreenBarButtonEdge { left, right, top, bottom }

/// Where the button lies: an edge, and how far along it (0 the top or the
/// left end of the room it moves in, 1 the bottom or the right end).
typedef ScreenBarButtonAt = ({ScreenBarButtonEdge edge, double along});

/// Where it is at first: the right edge, low, where a right thumb rests.
const ScreenBarButtonAt kScreenBarButtonAtFirst = (edge: ScreenBarButtonEdge.right, along: 0.8);

/// The button's size: a finger's 48.
const kScreenBarButtonSize = 48.0;

/// [at] as it is kept: "edge,thousandths" (e.g. "right,800").
String screenBarButtonAtText(ScreenBarButtonAt at) => '${at.edge.name},${(at.along.clamp(0.0, 1.0) * 1000).round()}';

/// What [text] keeps, or null for nothing or something unreadable.
ScreenBarButtonAt? screenBarButtonAtOf(String? text) {
  final parts = text?.split(',');
  if (parts == null || parts.length != 2) return null;
  final edge = ScreenBarButtonEdge.values.where((e) => e.name == parts[0].trim()).firstOrNull;
  final along = int.tryParse(parts[1].trim());
  if (edge == null || along == null) return null;
  return (edge: edge, along: along.clamp(0, 1000) / 1000);
}

final screenBarButtonAtProvider =
    NotifierProvider<ScreenBarButtonAtNotifier, ScreenBarButtonAt>(ScreenBarButtonAtNotifier.new);

class ScreenBarButtonAtNotifier extends Notifier<ScreenBarButtonAt> {
  @override
  ScreenBarButtonAt build() =>
      screenBarButtonAtOf(ref.watch(settingsServiceProvider).screenBarButtonAt) ?? kScreenBarButtonAtFirst;

  void set(ScreenBarButtonAt at) {
    state = (edge: at.edge, along: at.along.clamp(0.0, 1.0));
    unawaited(ref.read(settingsServiceProvider).setScreenBarButtonAt(screenBarButtonAtText(state)));
  }
}

/// The rectangle the button's centre may be in, for a [room] its whole box
/// stays inside.
Rect _centres(Rect room) {
  const r = kScreenBarButtonSize / 2;
  final w = math.max(0.0, room.width - kScreenBarButtonSize);
  final h = math.max(0.0, room.height - kScreenBarButtonSize);
  return Rect.fromLTWH(room.left + r, room.top + r, w, h);
}

/// The button's centre for [at] in [room].
Offset screenBarButtonCentre(ScreenBarButtonAt at, Rect room) {
  final c = _centres(room);
  return switch (at.edge) {
    ScreenBarButtonEdge.left => Offset(c.left, c.top + c.height * at.along),
    ScreenBarButtonEdge.right => Offset(c.right, c.top + c.height * at.along),
    ScreenBarButtonEdge.top => Offset(c.left + c.width * at.along, c.top),
    ScreenBarButtonEdge.bottom => Offset(c.left + c.width * at.along, c.bottom),
  };
}

/// The place on the nearest edge of [room] for a button let go with its
/// centre at [centre].
ScreenBarButtonAt screenBarButtonSnap(Offset centre, Rect room) {
  final c = _centres(room);
  final p = Offset(centre.dx.clamp(c.left, c.right), centre.dy.clamp(c.top, c.bottom));
  final distances = {
    ScreenBarButtonEdge.left: p.dx - c.left,
    ScreenBarButtonEdge.right: c.right - p.dx,
    ScreenBarButtonEdge.top: p.dy - c.top,
    ScreenBarButtonEdge.bottom: c.bottom - p.dy,
  };
  final edge = distances.entries.reduce((a, b) => b.value < a.value ? b : a).key;
  final along = switch (edge) {
    ScreenBarButtonEdge.left || ScreenBarButtonEdge.right => c.height > 0 ? (p.dy - c.top) / c.height : 0.5,
    ScreenBarButtonEdge.top || ScreenBarButtonEdge.bottom => c.width > 0 ? (p.dx - c.left) / c.width : 0.5,
  };
  return (edge: edge, along: along.clamp(0.0, 1.0));
}

/// The round button, where this device keeps it inside [room] (the screen's
/// part it may lie in: inside the system's insets and above the keyboard).
/// Lay it over the whole page: only the button itself takes a finger.
class ScreenBarButton extends ConsumerStatefulWidget {
  const ScreenBarButton({
    super.key,
    required this.room,
    required this.onTap,
    required this.onHold,
    this.keyboardShown = false,
  });

  final Rect room;

  /// Shows the bar.
  final VoidCallback onTap;

  /// Opens the on-screen keyboard (or puts it away while [keyboardShown]).
  final VoidCallback onHold;
  final bool keyboardShown;

  @override
  ConsumerState<ScreenBarButton> createState() => _ScreenBarButtonState();
}

class _ScreenBarButtonState extends ConsumerState<ScreenBarButton> {
  /// The centre while a finger drags it.
  Offset? _dragged;

  static const _ink = Color(0xFFEDEBE6);
  static const _ground = Color(0xD9151412);

  void _dragEnd() {
    final at = _dragged;
    if (at == null) return;
    setState(() => _dragged = null);
    ref.read(screenBarButtonAtProvider.notifier).set(screenBarButtonSnap(at, widget.room));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final room = widget.room;
    final centre = _dragged ?? screenBarButtonCentre(ref.watch(screenBarButtonAtProvider), room);
    final hold = widget.keyboardShown ? l10n.screenPhoneHideKeyboard : l10n.screenPhoneOpenKeyboard;
    const half = kScreenBarButtonSize / 2;
    return Stack(
      children: [
        AnimatedPositioned(
          // Follows the finger at once; goes to its edge (or along with the
          // keyboard) in a short slide.
          duration: _dragged != null || MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          left: centre.dx - half,
          top: centre.dy - half,
          width: kScreenBarButtonSize,
          height: kScreenBarButtonSize,
          child: Semantics(
            key: const ValueKey('screen-phone-bar-button'),
            button: true,
            label: l10n.screenPhoneShowToolbar,
            onTap: widget.onTap,
            onLongPress: widget.onHold,
            onLongPressHint: hold,
            customSemanticsActions: {CustomSemanticsAction(label: hold): widget.onHold},
            excludeSemantics: true,
            child: Tooltip(
              message: l10n.screenPhoneBarButton,
              // A mouse's hover only: a finger held on it opens the keyboard,
              // and one that moves drags it.
              triggerMode: TooltipTriggerMode.manual,
              child: GestureDetector(
                key: const ValueKey('screen-phone-show-toolbar'),
                behavior: HitTestBehavior.opaque,
                dragStartBehavior: DragStartBehavior.down,
                onTap: widget.onTap,
                onLongPress: () {
                  // (Settings' Haptic feedback decides.)
                  haptic(ref, Haptic.medium);
                  widget.onHold();
                },
                onPanStart: (_) => setState(() => _dragged = centre),
                onPanUpdate: (d) => setState(() {
                  final c = _centres(room);
                  final p = (_dragged ?? centre) + d.delta;
                  _dragged = Offset(p.dx.clamp(c.left, c.right), p.dy.clamp(c.top, c.bottom));
                }),
                onPanEnd: (_) => _dragEnd(),
                onPanCancel: _dragEnd,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: _ground,
                    shape: BoxShape.circle,
                    border: Border.all(color: const Color(0x33EDEBE6)),
                    boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 8, offset: Offset(0, 2))],
                  ),
                  child: const Center(child: Icon(LucideIcons.menu, size: 20, color: _ink)),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
