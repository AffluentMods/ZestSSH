import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:xterm/xterm.dart' show TerminalResizeHold;

/// The one handle between two resizable parts of the computer's window
/// (5.5.4, taken out of the panes' divider): the panes of a tab, the hosts
/// drawer's edge, the docked host editor's edge, a list beside its editor and
/// the SFTP dock's edge. Its line turns the accent and thickens while the
/// pointer is on it or it is dragged; a double click puts the size back
/// ([onReset]: the default size, or the panes evened out). Before, four of the
/// five had no highlight or no double click.
///
/// [axis] is the way the two parts are laid out: [Axis.horizontal] for side by
/// side (a vertical line, dragged left and right), [Axis.vertical] for one
/// above the other. The caller does the sizing with the drag's details.
class ZestSplitHandle extends StatefulWidget {
  const ZestSplitHandle({
    super.key,
    required this.axis,
    required this.onDragUpdate,
    this.thickness = 6,
    this.onDragStart,
    this.onDragEnd,
    this.onReset,
    this.holdTerminals = false,
    this.restLine,
    this.lineAlignment = Alignment.center,
  });

  final Axis axis;

  /// The hit area across the line.
  final double thickness;
  final void Function(DragStartDetails details)? onDragStart;
  final void Function(DragUpdateDetails details) onDragUpdate;

  /// The drag ended, or the system took it away.
  final VoidCallback? onDragEnd;

  /// A double click: the size it starts at.
  final VoidCallback? onReset;

  /// Whether the terminals keep their rows and columns while it is dragged
  /// and lay their text out for the new size once it is let go.
  final bool holdTerminals;

  /// The line drawn at rest; null draws none (a line under the handle shows
  /// through).
  final Color? restLine;

  /// Where the line sits in the hit area: in the middle, or at the side of
  /// the panel whose edge it is (a drawer's edge lights up where it is
  /// drawn, not a few pixels beside it).
  final AlignmentGeometry lineAlignment;

  @override
  State<ZestSplitHandle> createState() => _ZestSplitHandleState();
}

class _ZestSplitHandleState extends State<ZestSplitHandle> {
  bool _hover = false;
  bool _dragging = false;

  void _start(DragStartDetails d) {
    if (!_dragging && widget.holdTerminals) TerminalResizeHold.hold();
    setState(() => _dragging = true);
    widget.onDragStart?.call(d);
  }

  void _end() {
    if (!_dragging) return;
    if (widget.holdTerminals) TerminalResizeHold.release();
    if (mounted) setState(() => _dragging = false);
    widget.onDragEnd?.call();
  }

  @override
  void dispose() {
    if (_dragging && widget.holdTerminals) TerminalResizeHold.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final across = widget.axis == Axis.horizontal;
    final lit = _hover || _dragging;
    final line = lit ? 2.0 : 1.0;
    final color = lit ? ZestTokens.brand : (widget.restLine ?? Colors.transparent);
    return MouseRegion(
      cursor: across ? SystemMouseCursors.resizeColumn : SystemMouseCursors.resizeRow,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // From where it was pressed: the edge stays under the pointer.
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragStart: across ? _start : null,
        onHorizontalDragUpdate: across ? widget.onDragUpdate : null,
        onHorizontalDragEnd: across ? (_) => _end() : null,
        onHorizontalDragCancel: across ? _end : null,
        onVerticalDragStart: across ? null : _start,
        onVerticalDragUpdate: across ? null : widget.onDragUpdate,
        onVerticalDragEnd: across ? null : (_) => _end(),
        onVerticalDragCancel: across ? null : _end,
        onDoubleTap: widget.onReset,
        child: SizedBox(
          width: across ? widget.thickness : double.infinity,
          height: across ? double.infinity : widget.thickness,
          child: Align(
            alignment: widget.lineAlignment,
            child: AnimatedContainer(
              duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 100),
              width: across ? line : double.infinity,
              height: across ? double.infinity : line,
              color: color,
            ),
          ),
        ),
      ),
    );
  }
}
