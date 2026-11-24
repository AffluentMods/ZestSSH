enum TerminalMouseButton {
  left(id: 0),

  middle(id: 1),

  right(id: 2),

  wheelUp(id: 64, isWheel: true),

  wheelDown(id: 64 + 1, isWheel: true),

  wheelLeft(id: 64 + 2, isWheel: true),

  wheelRight(id: 64 + 3, isWheel: true),
  ;

  /// The id that is used to report a button press or release to the terminal.
  ///
  /// The wheel is buttons 4 to 7 (up, down, left, right), reported as xterm
  /// does: 64 stands for the 4, and the button's low two bits follow, so 64,
  /// 65, 66 and 67 (in the classic encoding, 32 more). ZestSSH: they were
  /// 68 to 71, the 4 counted twice, which is a wheel with Shift held (bit
  /// 2): a program that reads Shift and the wheel apart (Claude Code's chat)
  /// did not scroll, by the mouse's wheel or a finger's swipe.
  final int id;

  /// Whether this button is a mouse wheel button.
  final bool isWheel;

  const TerminalMouseButton({required this.id, this.isWheel = false});
}
