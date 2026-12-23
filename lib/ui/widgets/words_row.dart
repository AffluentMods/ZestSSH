import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// A [Row] whose [Flexible] children take the width they need, and give way
/// only where there is not enough for all of them: the widest first.
///
/// A plain [Row] shares its room out by the count of its flexible children,
/// whatever each one needs: a long name was cut at half the row beside a
/// two-letter address, and what the address did not use stood empty at the
/// end of the row.
///
/// [Expanded] and [Spacer] children take what the others leave, and at least
/// [restAtLeast] between them. Flex factors are not read. A [Flexible] child
/// has to be able to say how wide it is: words, buttons and chips can, a
/// `LayoutBuilder` and a text field cannot.
class WordsRow extends Flex {
  const WordsRow({
    super.key,
    super.mainAxisAlignment,
    super.mainAxisSize,
    super.crossAxisAlignment,
    super.textBaseline,
    this.restAtLeast = 0,
    super.children,
  }) : super(direction: Axis.horizontal);

  /// The least the [Expanded] children keep between them.
  final double restAtLeast;

  @override
  RenderFlex createRenderObject(BuildContext context) => _RenderWordsRow(
        restAtLeast: restAtLeast,
        mainAxisAlignment: mainAxisAlignment,
        mainAxisSize: mainAxisSize,
        crossAxisAlignment: crossAxisAlignment,
        textDirection: getEffectiveTextDirection(context),
        verticalDirection: verticalDirection,
        textBaseline: textBaseline,
        clipBehavior: clipBehavior,
      );

  @override
  void updateRenderObject(BuildContext context, covariant RenderFlex renderObject) {
    super.updateRenderObject(context, renderObject);
    (renderObject as _RenderWordsRow).restAtLeast = restAtLeast;
  }
}

class _RenderWordsRow extends RenderFlex {
  _RenderWordsRow({
    required double restAtLeast,
    super.mainAxisAlignment,
    super.mainAxisSize,
    super.crossAxisAlignment,
    super.textDirection,
    super.verticalDirection,
    super.textBaseline,
    super.clipBehavior,
  })  : _restAtLeast = restAtLeast,
        super(direction: Axis.horizontal);

  double _restAtLeast;
  set restAtLeast(double value) {
    if (_restAtLeast == value) return;
    _restAtLeast = value;
    markNeedsLayout();
  }

  /// Flex factors are whole numbers: this many of them to a pixel.
  static const _perPixel = 64;

  /// Gives each flexible child the factor that comes to its share of
  /// [width], so what [RenderFlex] lays out or measures next lands on it.
  void _shareOut(double width, double Function(RenderBox child) widthOfFixed) {
    if (!width.isFinite) return;
    var free = width;
    final loose = <RenderBox>[];
    final tight = <RenderBox>[];
    for (var child = firstChild; child != null; child = childAfter(child)) {
      final data = child.parentData! as FlexParentData;
      if ((data.flex ?? 0) > 0) {
        (data.fit == FlexFit.loose ? loose : tight).add(child);
      } else {
        free -= widthOfFixed(child);
      }
    }
    if (loose.isEmpty || free <= 0) return;

    final room = tight.isEmpty ? free : math.max(0.0, free - _restAtLeast);
    // A little over, so rounding cuts no word. One that cannot say takes an
    // even share.
    final needs = [
      for (final child in loose)
        switch (child.getMaxIntrinsicWidth(double.infinity)) {
          final w when w > 0 => w + 0.1,
          _ => room / loose.length,
        },
    ];
    // Where they do not all fit, none is wider than [level]: the narrow ones
    // stay whole and the wide ones share what is left.
    var level = double.infinity;
    var left = room;
    final sorted = [...needs]..sort();
    for (final (i, need) in sorted.indexed) {
      if (need * (sorted.length - i) > left) {
        level = left / (sorted.length - i);
        break;
      }
      left -= need;
    }

    var rest = free;
    void give(RenderBox child, double share) =>
        (child.parentData! as FlexParentData).flex = math.max(1, (share * _perPixel).floor());
    for (final (i, child) in loose.indexed) {
      final share = math.min(needs[i], level);
      give(child, share);
      rest -= share;
    }
    for (final child in tight) {
      give(child, math.max(0.0, rest) / tight.length);
    }
  }

  void _shareOutDry(double width) =>
      _shareOut(width, (child) => child.getMaxIntrinsicWidth(double.infinity));

  @override
  void performLayout() {
    // A fixed child is laid out here as RenderFlex does it, which then finds
    // it done.
    final fixed = crossAxisAlignment == CrossAxisAlignment.stretch
        ? BoxConstraints.tightFor(height: constraints.maxHeight)
        : BoxConstraints(maxHeight: constraints.maxHeight);
    _shareOut(constraints.maxWidth, (child) => (child..layout(fixed, parentUsesSize: true)).size.width);
    super.performLayout();
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    _shareOutDry(constraints.maxWidth);
    return super.computeDryLayout(constraints);
  }

  @override
  double? computeDryBaseline(BoxConstraints constraints, TextBaseline baseline) {
    _shareOutDry(constraints.maxWidth);
    return super.computeDryBaseline(constraints, baseline);
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    _shareOutDry(width);
    return super.computeMinIntrinsicHeight(width);
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    _shareOutDry(width);
    return super.computeMaxIntrinsicHeight(width);
  }

  double _sum(double Function(RenderBox child) width) {
    var sum = spacing * math.max(0, childCount - 1);
    for (var child = firstChild; child != null; child = childAfter(child)) {
      sum += width(child);
    }
    return sum;
  }

  @override
  double computeMinIntrinsicWidth(double height) => _sum((child) => child.getMinIntrinsicWidth(height));

  @override
  double computeMaxIntrinsicWidth(double height) => _sum((child) => child.getMaxIntrinsicWidth(height));
}
