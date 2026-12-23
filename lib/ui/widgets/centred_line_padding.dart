import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The padding that stands one line of text in the middle of a text field held
/// to [height] by a box around it.
///
/// A field in a box of its own height does not centre its text: it starts it
/// under the padding, and what does not fit is cut at its foot. So the padding
/// is worked out from the line: [fontSize] as the reader's text size draws it,
/// at the line height a field's text has where its style names none (1.5).
///
/// Goes with `visualDensity: VisualDensity.standard` in the same decoration: a
/// computer's compact density takes 4 off the top and the bottom of it.
EdgeInsets centredLinePadding(
  BuildContext context, {
  required double height,
  required double fontSize,
  double horizontal = 0,
}) {
  final line = (MediaQuery.textScalerOf(context).scale(fontSize) * 1.5).ceilToDouble();
  return EdgeInsets.symmetric(horizontal: horizontal, vertical: math.max(0, (height - line) / 2));
}
