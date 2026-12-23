import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

/// A button that looks again at something. It is a spinner while [onRefresh]
/// runs, for at least a moment: the answer is mostly the one already on
/// screen, and the press looked like it did nothing.
class ZestRefreshButton extends StatefulWidget {
  const ZestRefreshButton({
    super.key,
    required this.tooltip,
    required this.onRefresh,
    required this.color,
    this.size = 16,
    this.constraints,
    this.splashRadius,
  });

  final String tooltip;
  final Future<void> Function() onRefresh;
  final Color color;
  final double size;
  final BoxConstraints? constraints;
  final double? splashRadius;

  static const shownFor = Duration(milliseconds: 700);

  @override
  State<ZestRefreshButton> createState() => _ZestRefreshButtonState();
}

class _ZestRefreshButtonState extends State<ZestRefreshButton> {
  bool _looking = false;

  Future<void> _look() async {
    setState(() => _looking = true);
    final shown = Future<void>.delayed(ZestRefreshButton.shownFor);
    try {
      await widget.onRefresh();
    } finally {
      await shown;
      if (mounted) setState(() => _looking = false);
    }
  }

  @override
  Widget build(BuildContext context) => IconButton(
        icon: _looking
            ? SizedBox.square(
                dimension: widget.size,
                child: CircularProgressIndicator(strokeWidth: 1.6, color: widget.color),
              )
            : Icon(LucideIcons.refreshCw, size: widget.size),
        color: widget.color,
        splashRadius: widget.splashRadius,
        tooltip: widget.tooltip,
        constraints: widget.constraints,
        onPressed: _looking ? null : _look,
      );
}
