import 'package:flutter/material.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/zest_a11y.dart';

/// A first load drawn as the rows it will become (5.5.4): the shapes of the
/// list's own rows (an icon, a name, a second line, the columns at the
/// right), in the theme's raised fill, breathing slowly while the rows are
/// on their way. A bare spinner in the middle of an empty list read as an
/// empty list about to say so; the rows' shapes say what is coming and
/// where, and the real rows take their places without the page jumping.
///
/// Said once to a screen reader by [label] (Loading, the folder being
/// listed); the shapes say nothing. Still where the person asked for less
/// motion.
class ZestSkeletonList extends StatelessWidget {
  const ZestSkeletonList({
    super.key,
    required this.label,
    this.rows = 6,
    this.rowHeight = 44,
    this.gap = 0,
    this.padding = EdgeInsets.zero,
    this.leadingSize = 20,
    this.leadingRadius = 5,
    this.leadingGap = 11,
    this.secondLine = true,
    this.trailing = const [],
    this.card = false,
    this.grouped = false,
    this.cardRadius = 12,
    this.columns = 1,
    this.columnGap = 10,
    this.inset = const EdgeInsets.symmetric(horizontal: 12),
    this.dividers = false,
    this.rowBuilder,
  });

  /// What a screen reader hears for the whole of it.
  final String label;

  /// How many rows are drawn (per column).
  final int rows;

  /// Each row's height: the real row's, so nothing moves when it comes.
  final double rowHeight;

  /// Between rows.
  final double gap;

  /// Around the list.
  final EdgeInsets padding;

  /// The row's icon (zero for none).
  final double leadingSize;
  final double leadingRadius;
  final double leadingGap;

  /// A shorter line under the name (an address, a size).
  final bool secondLine;

  /// The widths of the columns at the row's right (a file's size and date).
  final List<double> trailing;

  /// Each row a card of its own (the Hosts grid), else rows on the page.
  final bool card;

  /// The rows together in one card, a line between each (a phone's
  /// grouped list).
  final bool grouped;
  final double cardRadius;

  /// Cards side by side (the Hosts grid's columns).
  final int columns;
  final double columnGap;

  /// Inside each row, before the icon and after the last column.
  final EdgeInsets inset;

  /// A line between the rows on the page, as a table draws them (the
  /// computer's Monitor).
  final bool dividers;

  /// The shapes of one row where the list's rows are more than an icon, a
  /// name and columns (a Monitor card's gauges, a table's cells): drawn in
  /// place of them, inside the row's [inset], at its [rowHeight], in its
  /// card where [card] is set. [index] varies the lengths.
  final Widget Function(BuildContext context, int index)? rowBuilder;

  // Names of different lengths, so the rows read as a list, not a pattern.
  static const _nameFractions = [0.52, 0.38, 0.6, 0.44, 0.33, 0.56, 0.41, 0.48];

  @override
  Widget build(BuildContext context) {
    final fill = ZestTokens.surfaceRaised;
    final bar = ZestTokens.surfaceChipStrong;

    Widget row(int i) {
      final name = _nameFractions[i % _nameFractions.length];
      final body = Padding(
        padding: inset,
        child: rowBuilder != null ? Builder(builder: (context) => rowBuilder!(context, i)) : Row(
          children: [
            if (leadingSize > 0) ...[
              ZestSkeletonBox(width: leadingSize, height: leadingSize, radius: leadingRadius, color: bar),
              SizedBox(width: leadingGap),
            ],
            Expanded(
              child: LayoutBuilder(
                builder: (context, c) => Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ZestSkeletonBox(width: c.maxWidth * name, height: 10, color: bar),
                    if (secondLine) ...[
                      const SizedBox(height: 7),
                      ZestSkeletonBox(width: c.maxWidth * (name * 0.7), height: 8, color: bar.withValues(alpha: 0.7)),
                    ],
                  ],
                ),
              ),
            ),
            for (final w in trailing) ...[
              const SizedBox(width: 16),
              ZestSkeletonBox(width: w, height: 8, color: bar.withValues(alpha: 0.7)),
            ],
          ],
        ),
      );
      return SizedBox(
        height: rowHeight,
        child: card
            ? DecoratedBox(
                decoration: BoxDecoration(
                  color: fill,
                  borderRadius: BorderRadius.circular(cardRadius),
                  border: Border.all(color: ZestTokens.borderSubtle),
                ),
                child: body,
              )
            : body,
      );
    }

    Widget column(int c) {
      final list = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < rows; i++) ...[
            if (i > 0 && grouped)
              Divider(height: 0.6, thickness: 0.6, indent: inset.left + leadingSize + leadingGap, color: ZestTokens.borderSubtle)
            else if (i > 0 && dividers)
              Divider(height: 1, thickness: 1, color: ZestTokens.borderSubtle)
            else if (i > 0)
              SizedBox(height: gap),
            row(i + c * 3),
          ],
        ],
      );
      if (!grouped) return list;
      return DecoratedBox(
        decoration: BoxDecoration(
          color: ZestTokens.surfaceElevated,
          borderRadius: BorderRadius.circular(cardRadius),
          border: Border.all(color: ZestTokens.borderSubtle, width: 0.6),
        ),
        child: list,
      );
    }

    return Semantics(
      key: const ValueKey('zest-skeleton'),
      // A node of its own: the place around it (a panel, a page) does not
      // fold it into its own words.
      container: true,
      label: label,
      child: ExcludeSemantics(
        child: _Breathe(
          child: ClipRect(
            child: SingleChildScrollView(
              physics: const NeverScrollableScrollPhysics(),
              padding: padding,
              child: columns <= 1
                  ? column(0)
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (var c = 0; c < columns; c++) ...[
                          if (c > 0) SizedBox(width: columnGap),
                          Expanded(child: column(c)),
                        ],
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One shape of a [ZestSkeletonList]: a rounded block.
class ZestSkeletonBox extends StatelessWidget {
  const ZestSkeletonBox({super.key, required this.width, required this.height, this.radius = 4, this.color});

  final double width;
  final double height;
  final double radius;
  final Color? color;

  @override
  Widget build(BuildContext context) => Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: color ?? ZestTokens.surfaceChipStrong,
          borderRadius: BorderRadius.circular(radius),
        ),
      );
}

/// A slow fade between full and 55%, still under reduced motion.
class _Breathe extends StatefulWidget {
  const _Breathe({required this.child});
  final Widget child;

  @override
  State<_Breathe> createState() => _BreatheState();
}

class _BreatheState extends State<_Breathe> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (zestReduceMotion(context)) {
      _c.stop();
      _c.value = 0;
    } else if (!_c.isAnimating) {
      _c.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: Tween<double>(begin: 1, end: 0.55).animate(CurvedAnimation(parent: _c, curve: Curves.easeInOut)),
        child: widget.child,
      );
}
