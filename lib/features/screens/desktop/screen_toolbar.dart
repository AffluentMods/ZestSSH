// Remote screens (4.0) on computers: the slim bar above a screen's picture.
// The scaling (and the whole screen again while the picture is zoomed in),
// view only, a tablet's on-screen keyboard, Ctrl+Alt+Del and the
// other keys the computer's own system would take, a refresh, the clipboard's switch for this host on this
// device (none on a team host whose editor locked it off), full screen; on the
// right how the screen is protected, the Menu button (the session panel, as
// F8 and the pull tab on the picture's edge) and Disconnect.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/core/theme/zest_colors.dart';
import 'package:zestssh/features/screens/displays/screen_display_bars.dart';
import 'package:zestssh/features/screens/screen_settings.dart';
import 'package:zestssh/features/screens/view/screen_viewport.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/ui_density.dart' show touchSizedAt;
import 'package:zestssh/ui/widgets/hit_area.dart';
import 'package:zestssh/ui/widgets/zest_pressable.dart' show minTapTarget;
import 'package:zestssh/ui/widgets/zest_scroll_fade.dart';

import 'screen_menu.dart';

/// The bar's height.
const kScreenToolbarHeight = 34.0;

/// The toolbar's height where [context] is: [kScreenToolbarHeight] with a
/// mouse, 48 where the app is touch sized (a large tablet has the
/// computer's shell), so that its buttons are a finger's 48.
double screenToolbarHeightAt(BuildContext context) => touchSizedAt(context) ? 48 : kScreenToolbarHeight;

/// From this width on the bar's menu button has its word beside the dots.
const kScreenToolbarLabelledMenuWidth = 560.0;

class ScreenToolbar extends StatelessWidget {
  const ScreenToolbar({
    super.key,
    required this.fit,
    required this.viewOnly,
    required this.fullScreen,
    required this.security,
    required this.onAction,
    required this.onMenu,
    this.clipboardOn = false,
    this.onToggleClipboard,
    this.canResizeRemote = false,
    this.resizingRemote = false,
    this.menuKey = ScreenMenuKey.f8,
    this.menu,
    this.displays,
    this.onDisplay,
    this.softKeyboardShown = false,
    this.onToggleSoftKeyboard,
    this.zoomed = false,
    this.onWholeScreen,
  });

  /// The picture is zoomed in (a pinch, a trackpad's pinch): with
  /// [onWholeScreen] the bar has a button beside the scaling that shows the
  /// whole screen again, as a phone's bar does.
  final bool zoomed;
  final VoidCallback? onWholeScreen;

  /// Whether the on-screen keyboard and its row of keys are up.
  final bool softKeyboardShown;

  /// Brings the on-screen keyboard and its row of keys up or puts them away
  /// (a tablet's large screen with no hardware keyboard typed on); null
  /// where there is none to bring up (a computer): no button then.
  final VoidCallback? onToggleSoftKeyboard;

  final ScreenFit fit;
  final bool viewOnly;
  final bool fullScreen;

  /// How the screen is protected, said by the lock's tooltip; null before
  /// it is connected.
  final String? security;
  final ValueChanged<ScreenAction> onAction;

  /// Opens the screen menu under [anchor] (the button's box).
  final ValueChanged<Rect> onMenu;

  /// Whether the clipboard is shared with this screen now.
  final bool clipboardOn;

  /// Turns the clipboard on or off for this host on this device; null where
  /// it cannot be (a team host locked off by its editor): no switch then.
  final VoidCallback? onToggleClipboard;

  /// An RDP screen: "Resize the remote" is among the scalings, and whether
  /// it is the one in use.
  final bool canResizeRemote;
  final bool resizingRemote;

  /// The key that opens the screen menu as well (Settings, Remote screens).
  final ScreenMenuKey menuKey;

  /// The remote's displays and what picks one (null: all of them): with
  /// both, and more than one display, the bar has the display segment.
  final ValueListenable<ScreenDisplays>? displays;
  final ValueChanged<int?>? onDisplay;

  /// What the session offers now, for a bar drawn from the action list
  /// (4.0); null where its pane gave none.
  final ScreenMenuState? menu;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final fitAction = resizingRemote ? ScreenAction.remoteResize : ScreenAction.ofFit(fit);
    return Container(
      key: const ValueKey('screen-toolbar'),
      height: screenToolbarHeightAt(context),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      color: ZestColors.surfacePanel,
      // Drawn over the bar, not inside it: the bar's whole height is left
      // for the buttons' targets, which the sliding part below keeps to.
      foregroundDecoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: ZestColors.borderDefault)),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= kScreenToolbarLabelledMenuWidth;
          return Row(
        children: [
          // The buttons on the left slide sideways where the pane is too
          // narrow for them all (a tablet's split, at a finger's size); the
          // lock, the menu and Disconnect stay at the right end. As high as
          // the bar, so that a button's target taken above and below it is
          // not cut off where the part ends.
          Expanded(
            child: SizedBox(
              height: double.infinity,
              // Faded at the edge where more of the bar waits beyond it (the
              // end, the left in a language read from right to left), so a
              // button is never cut hard at the frame.
              child: ZestScrollFade(
                key: const ValueKey('screen-toolbar-fade'),
                axis: Axis.horizontal,
                child: SingleChildScrollView(
              key: const ValueKey('screen-toolbar-scroll'),
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
          // The scaling: its icon and words, a list of the three.
          _MenuButton(
            key: const ValueKey('screen-toolbar-scaling'),
            tooltip: l10n.connectionEditScreenScaling,
            icon: fitAction.icon,
            label: fitAction.labelIn(l10n),
            items: [
              for (final a in ScreenAction.fits) screenMenuItem(l10n, a, checked: a == fitAction),
              if (canResizeRemote)
                screenMenuItem(l10n, ScreenAction.remoteResize, checked: fitAction == ScreenAction.remoteResize),
            ],
            onSelected: onAction,
          ),
          // Zoomed in: the whole screen again, in one tap (a pick of the
          // scaling does it too, two taps away).
          if (zoomed && onWholeScreen != null) ...[
            const SizedBox(width: 2),
            _ToolButton(
              key: const ValueKey('screen-toolbar-whole'),
              icon: LucideIcons.minimize2,
              tooltip: l10n.screenViewWholeScreen,
              onTap: onWholeScreen,
            ),
          ],
          const SizedBox(width: 2),
          _ToolButton(
            key: const ValueKey('screen-toolbar-viewOnly'),
            icon: viewOnly ? LucideIcons.eye : LucideIcons.mousePointer2,
            tooltip: l10n.connectionEditScreenViewOnly,
            on: viewOnly,
            onTap: () => onAction(ScreenAction.viewOnly),
          ),
          // Which of the remote's displays is shown (nothing for one display).
          if (displays != null && onDisplay != null)
            ValueListenableBuilder<ScreenDisplays>(
              valueListenable: displays!,
              builder: (context, d, _) => d.several
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [_divider(), ScreenDisplaySegment(displays: displays!, onDisplay: onDisplay!)],
                    )
                  : const SizedBox.shrink(),
            ),
          _divider(),
          // A tablet's: the soft keyboard a phone's screen has, with its row
          // of Ctrl, Alt, Esc, Tab and the arrows.
          if (onToggleSoftKeyboard != null)
            _ToolButton(
              key: const ValueKey('screen-toolbar-softKeyboard'),
              icon: LucideIcons.keyboard,
              tooltip: l10n.screenOnScreenKeyboard,
              on: softKeyboardShown,
              onTap: viewOnly ? null : onToggleSoftKeyboard,
            ),
          _ToolButton(
            key: const ValueKey('screen-toolbar-sendCtrlAltDel'),
            icon: ScreenAction.sendCtrlAltDel.icon,
            tooltip: l10n.screenSendCtrlAltDel,
            onTap: viewOnly ? null : () => onAction(ScreenAction.sendCtrlAltDel),
          ),
          _MenuButton(
            key: const ValueKey('screen-toolbar-keys'),
            tooltip: l10n.screenSendKeys,
            icon: LucideIcons.keyboard,
            enabled: !viewOnly,
            items: [
              for (final a in ScreenAction.sends) screenMenuItem(l10n, a, keyPrefix: 'screen-keys', menuKey: menuKey),
            ],
            onSelected: onAction,
          ),
          _divider(),
          _ToolButton(
            key: const ValueKey('screen-toolbar-refresh'),
            icon: LucideIcons.refreshCw,
            tooltip: l10n.screenRefresh,
            onTap: () => onAction(ScreenAction.refresh),
          ),
          if (onToggleClipboard != null)
            _ToolButton(
              key: const ValueKey('screen-toolbar-clipboard'),
              icon: clipboardOn ? LucideIcons.clipboardCheck : LucideIcons.clipboardX,
              tooltip: clipboardOn ? l10n.screenClipboardTurnOff : l10n.screenClipboardTurnOn,
              on: clipboardOn,
              onTap: onToggleClipboard,
            ),
          _ToolButton(
            key: const ValueKey('screen-toolbar-fullScreen'),
            icon: fullScreen ? LucideIcons.minimize : LucideIcons.expand,
            tooltip: l10n.screenFullScreen,
            on: fullScreen,
            onTap: () => onAction(ScreenAction.fullScreen),
          ),
                ],
              ),
              ),
              ),
            ),
          ),
          if (security != null)
            Tooltip(
              message: security!,
              child: Padding(
                key: const ValueKey('screen-toolbar-security'),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Icon(LucideIcons.lock, size: 14, color: ZestColors.statusSuccess),
              ),
            ),
          const SizedBox(width: 2),
          Builder(
            builder: (context) => _PanelButton(
              key: const ValueKey('screen-toolbar-menu'),
              tooltip: l10n.screenMenuTooltipKey(menuKey.label),
              // Its word where the bar is wide; the dots alone where narrow.
              label: wide ? l10n.screenMenuButton : null,
              onTap: () {
                final box = context.findRenderObject() as RenderBox?;
                if (box == null) return;
                onMenu(box.localToGlobal(Offset.zero) & box.size);
              },
            ),
          ),
          const SizedBox(width: 2),
          _ToolButton(
            key: const ValueKey('screen-toolbar-disconnect'),
            icon: LucideIcons.powerOff,
            tooltip: l10n.sessionInfoDisconnect,
            color: ZestColors.statusError,
            onTap: () => onAction(ScreenAction.disconnect),
          ),
        ],
          );
        },
      ),
    );
  }

  Widget _divider() => Container(
        width: 1,
        height: 16,
        margin: const EdgeInsets.symmetric(horizontal: 6),
        color: ZestColors.borderDefault,
      );
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.on = false,
    this.color,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool on;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final ink = !enabled
        ? ZestColors.textTertiary.withValues(alpha: 0.5)
        : on
            ? AppColors.v3AccentInk
            : color ?? ZestColors.textSecondary;
    // A pointer's target of 32 square, a finger's of 48 (the 4.0
    // accessibility pass): the box is as wide as that, and as high as the
    // toolbar leaves it, with the rest of the height taken above and below
    // it, where the toolbar has nothing of its own.
    final target = minTapTarget(context);
    final high = target > 32 ? 40.0 : 26.0;
    // The margin's HitArea is outside the Tooltip: the Tooltip's own pointer
    // listener only passes presses on inside its own box, which would leave
    // the margin above and below the button unpressable.
    return HitArea(
      grow: EdgeInsets.symmetric(vertical: (target - high) / 2),
      child: Tooltip(
        message: tooltip,
        child: Semantics(
          button: true,
          enabled: enabled,
          toggled: on ? true : null,
          label: tooltip,
          // What is under it is left out of what is read, and its press went
          // with it: a screen reader read the button and could not press it.
          onTap: onTap,
          excludeSemantics: true,
          child: InkWell(
            onTap: onTap,
            // Never the keyboard's: a click here leaves it where it was.
            canRequestFocus: false,
            borderRadius: BorderRadius.circular(6),
            child: Container(
              width: target,
              height: high,
              decoration: BoxDecoration(
                color: on ? ZestColors.accentPrimary.withValues(alpha: 0.14) : null,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Icon(icon, size: 15, color: ink),
            ),
          ),
        ),
      ),
    );
  }
}

/// The bar's menu button, which opens the session panel: drawn as a button
/// (a raised fill and a border) with larger dots than the other icons, and
/// its word beside them where the bar is wide ([label]). A pointer's target
/// at least 32 wide and the bar's height, a finger's 48; never the
/// keyboard's, as the other buttons of the bar.
class _PanelButton extends StatefulWidget {
  const _PanelButton({super.key, required this.tooltip, required this.onTap, this.label});

  final String tooltip;
  final String? label;
  final VoidCallback onTap;

  @override
  State<_PanelButton> createState() => _PanelButtonState();
}

class _PanelButtonState extends State<_PanelButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final target = minTapTarget(context);
    final high = target > 32 ? 40.0 : 26.0;
    final label = widget.label;
    final ink = _hovered ? AppColors.accentInk : ZestColors.textPrimary;
    // The margin's HitArea is outside the Tooltip, as in _ToolButton.
    return HitArea(
      grow: EdgeInsets.symmetric(vertical: (target - high) / 2),
      child: Tooltip(
        message: widget.tooltip,
        child: Semantics(
          button: true,
          label: widget.tooltip,
          onTap: widget.onTap,
          excludeSemantics: true,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: widget.onTap,
              onHover: (on) => setState(() => _hovered = on),
              // Never the keyboard's: a click here leaves it where it was.
              canRequestFocus: false,
              mouseCursor: SystemMouseCursors.click,
              borderRadius: BorderRadius.circular(7),
              child: Container(
                key: const ValueKey('screen-toolbar-menu-face'),
                height: high,
                constraints: BoxConstraints(minWidth: target),
                padding: EdgeInsets.symmetric(horizontal: label == null ? 4 : 8),
                decoration: BoxDecoration(
                  color: _hovered ? ZestColors.surfaceChipStrong : ZestColors.surfaceChip,
                  borderRadius: BorderRadius.circular(7),
                  border: Border.all(color: _hovered ? ZestColors.accentPrimary : ZestColors.borderStrong),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(LucideIcons.moreHorizontal, size: 20, color: ink),
                    if (label != null) ...[
                      const SizedBox(width: 5),
                      Text(
                        label,
                        maxLines: 1,
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: ink),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MenuButton extends StatelessWidget {
  const _MenuButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.items,
    required this.onSelected,
    this.label,
    this.enabled = true,
  });

  final String tooltip;
  final IconData icon;
  final String? label;
  final List<PopupMenuEntry<ScreenAction>> items;
  final ValueChanged<ScreenAction> onSelected;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final ink = enabled ? ZestColors.textSecondary : ZestColors.textTertiary.withValues(alpha: 0.5);
    // As a tool button: 32 square for a pointer, 48 for a finger.
    final target = minTapTarget(context);
    final high = target > 32 ? 40.0 : 26.0;
    return HitArea(
      grow: EdgeInsets.symmetric(vertical: (target - high) / 2),
      child: PopupMenuButton<ScreenAction>(
        tooltip: tooltip,
        enabled: enabled,
        onSelected: onSelected,
        color: ZestColors.chromeElevated,
        position: PopupMenuPosition.under,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: ZestColors.borderDefault),
        ),
        constraints: const BoxConstraints(minWidth: 200, maxWidth: 320),
        itemBuilder: (_) => items,
        child: Container(
          height: high,
          constraints: BoxConstraints(minWidth: target),
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 15, color: ink),
              if (label != null) ...[
                const SizedBox(width: 6),
                Text(label!, style: TextStyle(fontSize: 12, color: ink)),
              ],
              const SizedBox(width: 2),
              Icon(LucideIcons.chevronDown, size: 12, color: ink),
            ],
          ),
        ),
      ),
    );
  }
}
