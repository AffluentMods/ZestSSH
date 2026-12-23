import 'package:flutter/material.dart';
import 'package:zestssh/theme/app_colors.dart';

/// A resizable split pane layout for desktop terminal.
///
/// Splits the view either horizontally or vertically with a draggable
/// divider. Each pane can contain a terminal session.
class SplitPane extends StatefulWidget {
  final Widget first;
  final Widget second;
  final Axis axis;
  final double initialRatio;

  /// The share of the first pane once its divider is let go, or null after a
  /// double click on it (both the same size again).
  final ValueChanged<double?>? onRatio;

  const SplitPane({
    super.key,
    required this.first,
    required this.second,
    this.axis = Axis.horizontal,
    this.initialRatio = 0.5,
    this.onRatio,
  });

  @override
  State<SplitPane> createState() => _SplitPaneState();
}

class _SplitPaneState extends State<SplitPane> {
  static const _min = 0.15, _max = 0.85;
  late double _ratio;

  @override
  void initState() {
    super.initState();
    _ratio = widget.initialRatio.clamp(_min, _max);
  }

  @override
  void didUpdateWidget(SplitPane old) {
    super.didUpdateWidget(old);
    // Turned the other way: that way's own share.
    if (old.axis != widget.axis) _ratio = widget.initialRatio.clamp(_min, _max);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isHorizontal = widget.axis == Axis.horizontal;
        final totalSize =
            isHorizontal ? constraints.maxWidth : constraints.maxHeight;
        final firstSize = totalSize * _ratio;
        final dividerSize = 6.0;
        final secondSize = (totalSize - firstSize - dividerSize).clamp(0.0, double.infinity);

        final children = <Widget>[
          // First pane
          SizedBox(
            width: isHorizontal ? firstSize : null,
            height: isHorizontal ? null : firstSize,
            child: widget.first,
          ),

          // Draggable divider
          MouseRegion(
            cursor: isHorizontal
                ? SystemMouseCursors.resizeColumn
                : SystemMouseCursors.resizeRow,
            child: GestureDetector(
              onPanUpdate: (details) {
                setState(() {
                  final delta = isHorizontal ? details.delta.dx : details.delta.dy;
                  _ratio = ((_ratio * totalSize + delta) / totalSize)
                      .clamp(_min, _max);
                });
              },
              onPanEnd: (_) => widget.onRatio?.call(_ratio),
              onDoubleTap: () {
                setState(() => _ratio = 0.5);
                widget.onRatio?.call(null);
              },
              child: Container(
                width: isHorizontal ? dividerSize : null,
                height: isHorizontal ? null : dividerSize,
                color: AppColors.divider,
                child: Center(
                  child: Container(
                    width: isHorizontal ? 2 : 24,
                    height: isHorizontal ? 24 : 2,
                    decoration: BoxDecoration(
                      color: AppColors.textSecondary.withValues(alpha: 0.3),
                      borderRadius: BorderRadius.circular(1),
                    ),
                  ),
                ),
              ),
            ),
          ),

          // Second pane
          SizedBox(
            width: isHorizontal ? secondSize : null,
            height: isHorizontal ? null : secondSize,
            child: widget.second,
          ),
        ];

        if (isHorizontal) {
          return Row(children: children);
        } else {
          return Column(children: children);
        }
      },
    );
  }
}
