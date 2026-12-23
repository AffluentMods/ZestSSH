import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// How wide the widest of [texts] draws on one line in [style], where
/// [context] is: for a column as wide as what it holds, not a guess that cuts
/// its words with the rest of the row empty.
double widestTextWidth(BuildContext context, Iterable<String> texts, TextStyle style) {
  final painter = TextPainter(
    maxLines: 1,
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
  );
  final merged = DefaultTextStyle.of(context).style.merge(style);
  var widest = 0.0;
  for (final text in {...texts}) {
    painter
      ..text = TextSpan(text: text, style: merged)
      ..layout();
    widest = math.max(widest, painter.width);
  }
  painter.dispose();
  return widest.ceilToDouble();
}
