// Remote screens on computers and a tablet's large screen: the pull tab on
// the edge the session panel slides in from (the end edge, the right one in a
// left-to-right language). A small handle with an arrow, centred on that edge:
// in the room beside the picture where the picture leaves some (the black
// bars of a fitted picture), else over the picture's own edge, faint until
// the pointer is on it or it has the keyboard's focus, so it hides little of
// what is under it. A click opens the session panel; while the panel is open
// the same tab sits on the panel's edge with its arrow turned round, and a
// click on it closes the panel.
//
// A click on it never takes the keyboard from the picture: the picture keeps
// it while the panel opens and has it again once the panel closes. The
// keyboard reaches it with Tab where the picture does not hold the keyboard,
// and a screen reader is told it as a button with its name.
import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/core/theme/zest_colors.dart';
import 'package:zestssh/features/screens/view/screen_controller.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/ui_density.dart' show touchSizedAt;
import 'package:zestssh/ui/widgets/hit_area.dart';

/// Where a pull tab is, as drawn beside a picture whose end edge leaves
/// [room] logical pixels that are not picture.
@immutable
class ScreenPullTabPlace {
  const ScreenPullTabPlace({required this.width, required this.over, required this.grow});

  /// The width it is drawn at.
  final double width;

  /// Over the picture's edge (no room beside it): fainter until the pointer
  /// is on it.
  final bool over;

  /// How far its target reaches past what it draws, toward the picture.
  final double grow;
}

class ScreenPullTab extends StatefulWidget {
  const ScreenPullTab({
    super.key,
    required this.label,
    required this.onTap,
    this.open = false,
    this.over = false,
    this.grow = 0,
  });

  /// Its size with a pointer: [width] by [height], [overWidth] wide over the
  /// picture's edge. With a finger (a tablet's large screen): [touchWidth] by
  /// [touchHeight], its target [touchTarget] wide.
  static const width = 16.0;
  static const height = 56.0;
  static const overWidth = 12.0;
  static const touchWidth = 24.0;
  static const touchHeight = 72.0;
  static const pointerTarget = 32.0;
  static const touchTarget = 48.0;

  /// How faint it is, unless the pointer is on it or it has the focus:
  /// beside the picture, and over it.
  static const besideOpacity = 0.7;
  static const overOpacity = 0.4;

  static double widthAt({required bool touch}) => touch ? touchWidth : width;
  static double heightAt({required bool touch}) => touch ? touchHeight : height;

  /// Where the tab goes beside a picture that leaves [room] at the end edge.
  /// With a pointer its target reaches into that room only (never over the
  /// picture, whose clicks are the remote's); a finger's reaches 48 wide.
  static ScreenPullTabPlace placeBeside(double room, {required bool touch}) {
    final full = widthAt(touch: touch);
    final target = touch ? touchTarget : pointerTarget;
    if (room >= full) {
      final grow = touch ? target - full : (room - full).clamp(0.0, target - full);
      return ScreenPullTabPlace(width: full, over: false, grow: grow);
    }
    return ScreenPullTabPlace(
      width: touch ? full : overWidth,
      over: true,
      grow: touch ? target - full : 0,
    );
  }

  /// Said by its tooltip and to a screen reader.
  final String label;
  final VoidCallback onTap;

  /// On the open panel's edge: its arrow points back the way the panel goes.
  final bool open;

  /// Over the picture's edge: fainter until the pointer is on it.
  final bool over;

  /// How far its target reaches past what it draws, toward the start edge.
  final double grow;

  @override
  State<ScreenPullTab> createState() => _ScreenPullTabState();
}

class _ScreenPullTabState extends State<ScreenPullTab> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final direction = Directionality.of(context);
    final rtl = direction == TextDirection.rtl;
    final touch = touchSizedAt(context);
    final lit = _hovered || _focused || widget.open;
    // Rounded on the side toward the picture (or away from the panel), square
    // on the edge it hangs from.
    final radius = const BorderRadiusDirectional.horizontal(start: Radius.circular(8)).resolve(direction);
    // The arrow points where the panel will go: in from the end edge while
    // closed, back out to it while open.
    final towardStart = !widget.open;
    final glyph = (towardStart != rtl) ? LucideIcons.chevronLeft : LucideIcons.chevronRight;
    final idle = widget.over ? ScreenPullTab.overOpacity : ScreenPullTab.besideOpacity;
    return HitArea(
      grow: rtl ? EdgeInsets.only(right: widget.grow) : EdgeInsets.only(left: widget.grow),
      child: Semantics(
        button: true,
        label: widget.label,
        onTap: widget.onTap,
        excludeSemantics: true,
        child: Tooltip(
          message: widget.label,
          excludeFromSemantics: true,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: widget.onTap,
              onHover: (on) => setState(() => _hovered = on),
              onFocusChange: (on) => setState(() => _focused = on),
              mouseCursor: SystemMouseCursors.click,
              borderRadius: radius,
              child: AnimatedOpacity(
                opacity: lit ? 1 : idle,
                duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 120),
                child: DecoratedBox(
                  // The panel's own surface, as if a piece of it showed at the edge.
                  decoration: BoxDecoration(
                    color: ZestColors.chromeElevated,
                    borderRadius: radius,
                    border: BorderDirectional(
                      top: BorderSide(color: _focused ? ZestColors.accentPrimary : ZestColors.borderStrong),
                      bottom: BorderSide(color: _focused ? ZestColors.accentPrimary : ZestColors.borderStrong),
                      start: BorderSide(color: _focused ? ZestColors.accentPrimary : ZestColors.borderStrong),
                    ),
                  ),
                  child: LayoutBuilder(
                    builder: (context, box) {
                      final size = box.maxWidth < ScreenPullTab.width ? 12.0 : (touch ? 18.0 : 14.0);
                      return Center(
                        child: Icon(
                          glyph,
                          size: size,
                          color: _hovered || _focused ? AppColors.accentInk : ZestColors.textPrimary,
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The pull tab on the end edge of a picture's view, centred on it, placed
/// from where the view puts the picture ([ScreenPullTab.placeBeside]). It
/// fills the view it lies over (the picture's, at the same size) and takes
/// nothing but the tab's own target.
class ScreenPullTabSlot extends StatelessWidget {
  const ScreenPullTabSlot({
    super.key,
    required this.picture,
    required this.label,
    required this.onTap,
    this.tabKey,
  });

  final ScreenController picture;
  final String label;
  final VoidCallback onTap;

  /// The tab's own key.
  final Key? tabKey;

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final touch = touchSizedAt(context);
    // Placed again whenever the picture's controller changes (its scaling,
    // zoom or pan), and as this is laid out after the picture's view, which
    // has given the viewport its size by then.
    return ListenableBuilder(
      listenable: picture,
      builder: (context, _) => LayoutBuilder(
        builder: (context, box) {
          final v = picture.viewport;
          final r = v.pictureRect;
          final viewWidth = v.viewSize.width > 0 ? v.viewSize.width : box.maxWidth;
          // What is not picture between the picture and the end edge: none
          // where the picture reaches the edge, or goes past it zoomed in.
          final room = !v.hasRemote ? viewWidth / 2 : (rtl ? r.left : viewWidth - r.right);
          final place = ScreenPullTab.placeBeside(room < 0 ? 0 : room, touch: touch);
          final height = ScreenPullTab.heightAt(touch: touch).clamp(0.0, box.maxHeight);
          return Stack(
            children: [
              PositionedDirectional(
                end: 0,
                top: ((box.maxHeight - height) / 2).floorToDouble(),
                width: place.width,
                height: height,
                child: ScreenPullTab(
                  key: tabKey,
                  label: label,
                  onTap: onTap,
                  over: place.over,
                  grow: place.grow,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
