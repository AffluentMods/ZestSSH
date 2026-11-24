import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind, kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/ui/widgets/terminal_paste.dart';
import 'package:zestssh/features/terminal/send_to_server.dart';

/// A finger's press on a terminal, told from raw pointer events, for a
/// terminal with no menu of its own for touch (4.2): a pane of the computer
/// layout on a phone's or a tablet's large screen, and a tmux pane on any
/// touch screen. The phone's own terminal has its sheet.
///
/// Held still for [holdTime], [onMenu] is told where, unless the hold
/// selected something (a long press selects a word, and the finger may grow
/// it): then [onMenu] is told as the finger lifts, where it lifted. A finger
/// that moves without selecting (a scroll), a tap, a second finger and a
/// mouse tell nothing.
class TerminalTouchHold {
  TerminalTouchHold({required this.selection, required this.onMenu});

  /// What is selected now, or null.
  final Object? Function() selection;

  /// Where the menu is wanted (a global position).
  final void Function(Offset at) onMenu;

  static const holdTime = Duration(milliseconds: 800);

  ({int pointer, Offset at, Object? selection})? _touch;
  Timer? _hold;

  void down(PointerDownEvent e) {
    if (e.kind == PointerDeviceKind.mouse || e.kind == PointerDeviceKind.trackpad) return;
    _hold?.cancel();
    // A second finger: a pinch or a scroll of two, no menu.
    if (_touch != null) {
      _touch = null;
      return;
    }
    _touch = (pointer: e.pointer, at: e.position, selection: selection());
    _hold = Timer(holdTime, () {
      final touch = _touch;
      if (touch == null) return;
      // A press that selected a word is the finger's to grow: its menu comes
      // as it lifts.
      final now = selection();
      if (now != null && now != touch.selection) return;
      _touch = null;
      onMenu(touch.at);
    });
  }

  void move(PointerMoveEvent e) {
    final touch = _touch;
    // A finger that moves is no press held (a scroll, or a selection it
    // grows, which has its menu as it lifts).
    if (touch != null && e.pointer == touch.pointer && (e.position - touch.at).distance > kTouchSlop) {
      _hold?.cancel();
    }
  }

  void up(PointerUpEvent e) {
    final touch = _touch;
    if (touch == null || e.pointer != touch.pointer) return;
    _hold?.cancel();
    _touch = null;
    final now = selection();
    if (now != null && now != touch.selection) onMenu(e.position);
  }

  void cancel(PointerCancelEvent e) {
    if (e.pointer != _touch?.pointer) return;
    _hold?.cancel();
    _touch = null;
  }

  void dispose() => _hold?.cancel();
}

/// A finger's menu at [at]: Copy while something is selected, and Paste (the
/// one paste of every terminal, with its questions and its notice for an
/// empty clipboard).
Future<void> showTerminalTouchMenu(
  BuildContext context,
  WidgetRef ref,
  Offset at,
  Terminal terminal,
  TerminalController controller, {
  String? sendTo,
}) async {
  final l10n = AppLocalizations.of(context)!;
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final picked = await showMenu<String>(
    context: context,
    position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size),
    items: [
      if (controller.selection != null)
        PopupMenuItem(key: const ValueKey('pane-touch-copy'), value: 'copy', child: Text(l10n.copy)),
      PopupMenuItem(key: const ValueKey('pane-touch-paste'), value: 'paste', child: Text(l10n.terminalPaste)),
      // A file or a photo to the server, its path typed (4.3).
      if (sendTo != null)
        PopupMenuItem(key: const ValueKey('pane-touch-send-file'), value: 'send', child: Text(l10n.terminalSendFile)),
    ],
  );
  if (!context.mounted) return;
  switch (picked) {
    case 'copy':
      copySelectionAndClear(terminal, controller);
    case 'paste':
      controller.clearSelection();
      await pasteClipboardIntoTerminal(context, ref, terminal, sendTo: sendTo);
    case 'send':
      controller.clearSelection();
      await pickAndSendToTerminal(context, ref, sessionId: sendTo!, terminal: terminal);
  }
}
