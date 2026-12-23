import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

Rect _rectOf(RenderBox b) => MatrixUtils.transformRect(b.getTransformTo(null), Offset.zero & b.size);

/// Where the words of [p] are drawn (not its whole box).
Rect _inkOf(RenderParagraph p) {
  final length = p.text.toPlainText(includeSemanticsLabels: false).length;
  final boxes = p.getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: length));
  if (boxes.isEmpty) return _rectOf(p);
  final ink = boxes.map((b) => b.toRect()).reduce((a, b) => a.expandToInclude(b));
  return MatrixUtils.transformRect(p.getTransformTo(null), ink.intersect(Offset.zero & p.size));
}

bool _drawn(RenderObject o) {
  for (RenderObject? a = o; a != null; a = a.parent) {
    if (a is RenderOffstage && a.offstage) return false;
    if (a is RenderOpacity && a.opacity == 0) return false;
    if (a is RenderAnimatedOpacity && a.opacity.value == 0) return false;
  }
  return true;
}

/// What on screen has room and does not use it, a line each:
///
/// - words cut short on a line with an empty stretch of [room] or more beside
///   them;
/// - a row with an `Expanded` or a `Spacer` that ends before its width does,
///   because a `Flexible` beside it takes less than its share (`WordsRow` is
///   for those).
List<String> wastedRoom(WidgetTester tester, {double room = 60}) {
  final view = Offset.zero & (tester.view.physicalSize / tester.view.devicePixelRatio);
  final words = <RenderParagraph>[];
  final out = <String>[];

  void walk(RenderObject o) {
    if (o is RenderParagraph && o.hasSize) words.add(o);
    if (o is RenderFlex && o.direction == Axis.horizontal && o.hasSize && _drawn(o) && view.overlaps(_rectOf(o))) {
      var fills = false, flexible = 0;
      var used = o.childCount == 0 ? 0.0 : o.spacing * (o.childCount - 1);
      o.visitChildren((child) {
        final data = child.parentData! as FlexParentData;
        if ((data.flex ?? 0) > 0) flexible++;
        if ((data.flex ?? 0) > 0 && data.fit != FlexFit.loose) fills = true;
        used += (child as RenderBox).size.width;
      });
      final short = o.size.width - used;
      if (fills && flexible > 1 && short > 6) {
        out.add('a row ends ${short.round()} short of its ${o.size.width.round()} at ${_rectOf(o).topLeft}');
      }
    }
    if (o is RenderOffstage && o.offstage) return;
    o.visitChildrenForSemantics(walk);
  }

  walk(tester.binding.renderViews.first);

  for (final p in words) {
    final text = p.text.toPlainText(includeSemanticsLabels: false);
    final need = p.getMaxIntrinsicWidth(double.infinity);
    final cut = p.didExceedMaxLines || ((p.maxLines == 1 || !p.softWrap) && need > p.size.width + 0.6);
    if (text.trim().length < 2 || !cut || !_drawn(p)) continue;
    final at = _rectOf(p);
    if (!view.overlaps(at) || at.width < 1) continue;
    // The row or the card it is in.
    RenderBox? row;
    for (RenderObject? a = p.parent; a is RenderObject; a = a.parent) {
      if (a is! RenderBox || !a.hasSize) continue;
      if (a.size.height > 170) break;
      if (a.size.width >= at.width + 60) row = a;
      if (row != null && row.size.width >= 240) break;
    }
    if (row == null) continue;
    final box = _rectOf(row);
    // What is drawn on the same line as the words.
    final spans = <(double, double)>[];
    void leaves(RenderObject o) {
      final drawn = switch (o) {
        RenderParagraph() when o.hasSize => _inkOf(o),
        RenderEditable() => _rectOf(o),
        RenderImage() when o.hasSize => _rectOf(o),
        RenderDecoratedBox() when o.hasSize && o.size.width < 220 && o.size.width < box.width * .6 => _rectOf(o),
        RenderCustomPaint() when o.hasSize && o.size.width < 220 => _rectOf(o),
        _ => null,
      };
      if (drawn != null && drawn.bottom > at.top + 2 && drawn.top < at.bottom - 2) spans.add((drawn.left, drawn.right));
      if (o is RenderOffstage && o.offstage) return;
      o.visitChildren(leaves);
    }

    leaves(row);
    spans.sort((a, b) => a.$1.compareTo(b.$1));
    var gap = 0.0, x = box.left + 16;
    for (final (left, right) in [...spans, (box.right - 16, box.right - 16)]) {
      if (left - x > gap) gap = left - x;
      if (right > x) x = right;
    }
    if (gap >= room) {
      out.add('"$text" has ${p.size.width.round()} of the ${need.round()} it needs, ${gap.round()} empty beside it');
    }
  }
  return out;
}
