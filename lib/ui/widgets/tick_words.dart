import 'package:flutter/material.dart';

/// The words beside a checkbox: pressing them ticks it, as anywhere else.
/// [onTap] null: the box is turned off, and so are they. To a screen reader
/// the box alone is the control.
class TickWords extends StatelessWidget {
  const TickWords({super.key, required this.onTap, required this.child});

  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: onTap,
          child: Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: child),
        ),
      );
}
