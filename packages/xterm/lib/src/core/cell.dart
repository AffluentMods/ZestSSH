import 'package:xterm/src/utils/hash_values.dart';

class CellData {
  CellData({
    required this.foreground,
    required this.background,
    required this.flags,
    required this.content,
  });

  factory CellData.empty() {
    return CellData(
      foreground: 0,
      background: 0,
      flags: 0,
      content: 0,
    );
  }

  int foreground;

  int background;

  int flags;

  int content;

  /// The characters of no width that follow the cell's own and are drawn
  /// with it (an accent, a variation selector, the rest of an emoji joined
  /// to it), or null when there are none. See [BufferLine.getMarks].
  String? marks;

  int getHash() {
    final marks = this.marks;
    return marks == null
        ? hashValues(foreground, background, flags, content)
        : hashValues(foreground, background, flags, content, marks);
  }

  @override
  String toString() {
    return 'CellData{foreground: $foreground, background: $background, flags: $flags, content: $content'
        '${marks == null ? '' : ', marks: ${marks!.runes.map((r) => r.toRadixString(16)).join(' ')}'}}';
  }
}

/// The link a cell is part of (OSC 8), in the words of a cell's attributes
/// above its styles: a number of the terminal's own for the link's address
/// ([TerminalLinks]), 0 for none. Kept with the cell wherever it goes (the
/// scrollback, a new width), as its colours are.
abstract class CellLink {
  static const shift = 8;
  static const mask = 0xFFFFFF00;

  /// The most a link's number can be.
  static const maxId = 0xFFFFFF;

  /// The link's number in [attributes], 0 for none.
  static int idOf(int attributes) => (attributes & mask) >> shift;
}

abstract class CellAttr {
  static const bold = 1 << 0;
  static const faint = 1 << 1;
  static const italic = 1 << 2;
  static const underline = 1 << 3;
  static const blink = 1 << 4;
  static const inverse = 1 << 5;
  static const invisible = 1 << 6;
  static const strikethrough = 1 << 7;
}

abstract class CellColor {
  static const valueMask = 0xFFFFFF;

  static const typeShift = 25;
  static const typeMask = 3 << typeShift;

  static const normal = 0 << typeShift;
  static const named = 1 << typeShift;
  static const palette = 2 << typeShift;
  static const rgb = 3 << typeShift;
}

abstract class CellContent {
  static const codepointMask = 0x1fffff;

  static const widthShift = 22;
  // static const widthMask = 3 << widthShift;
}
