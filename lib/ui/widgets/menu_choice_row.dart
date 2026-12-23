import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/theme/app_colors.dart';

/// A row of a menu that is one of several choices (the ways to sort): the one
/// in use has a tick and heavier words, the others nothing in the tick's
/// place. (Each had the same sort arrows, which said nothing.)
class MenuChoiceRow extends StatelessWidget {
  const MenuChoiceRow({super.key, required this.label, required this.chosen});

  final String label;
  final bool chosen;

  @override
  Widget build(BuildContext context) => Semantics(
        selected: chosen,
        child: Row(
          children: [
            SizedBox(
              width: 14,
              child: chosen ? Icon(LucideIcons.check, size: 14, color: AppColors.v3AccentInk) : null,
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppColors.v3TextPrimary,
                  fontSize: 13,
                  fontWeight: chosen ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
          ],
        ),
      );
}
