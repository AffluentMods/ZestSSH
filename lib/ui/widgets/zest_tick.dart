import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/core/theme/zest_colors.dart';
import 'package:zestssh/theme/zest_tokens.dart';

/// The box of the app's checkboxes, drawn alone: for a row or a menu item that
/// is pressed as a whole and says itself that it is ticked. Filled with a tick
/// in it when [on], as the theme's [Checkbox] is. (Five places drew a line icon
/// of a box in its place, which looked like another control.)
class ZestTick extends StatelessWidget {
  const ZestTick({super.key, required this.on, this.size = 16, this.fill});

  final bool on;
  final double size;

  /// The fill when on; the accent by default.
  final Color? fill;

  @override
  Widget build(BuildContext context) {
    final ground = fill ?? ZestTokens.brand;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: on ? ground : Colors.transparent,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: on ? ground : ZestTokens.borderStrong, width: 1.4),
      ),
      child: on
          ? Center(child: Icon(LucideIcons.check, size: size * 0.7, color: ZestColors.onFill(ground)))
          : null,
    );
  }
}
