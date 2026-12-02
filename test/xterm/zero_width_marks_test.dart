import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

/// Characters of no width (accents, variation selectors, U+200D) go with the
/// character before them and take no cell, as in tmux and every terminal a
/// program counts columns for. Each took a cell of its own here: the rest of
/// the line sat one cell right of where the program, or tmux, had it, and
/// what tmux then wrote in place landed on other characters. Under tmux,
/// text on screen, and copied from it, was garbled (reported with Claude
/// Code's output in tmux).
///
/// The byte sequences below are what tmux 3.4 and 3.6 (Ubuntu 24.04's and
/// 26.04's) sent to their terminal for such lines, recorded from a real tmux
/// in a pseudo terminal of 100 columns.
void main() {
  const acute = '\u{0301}';
  const diaeresis = '\u{0308}';
  const tilde = '\u{0303}';
  const zwj = '\u{200D}';
  const emoji = '\u{FE0F}';
  const record = '\u{23FA}';
  const check = '\u{2714}';
  const heart = '\u{2764}';
  const man = '\u{1F468}';
  const woman = '\u{1F469}';
  const girl = '\u{1F467}';
  const laptop = '\u{1F4BB}';

  Terminal terminalOf([int width = 100]) {
    final terminal = Terminal(maxLines: 1000);
    terminal.resize(width, 10);
    return terminal;
  }

  String rowOf(Terminal t, int y) => t.buffer.lines[y].getText();

  /// The column [text] starts at on row [y]: where the program and tmux
  /// have it.
  int columnOf(Terminal t, int y, String text) {
    final line = t.buffer.lines[y];
    final first = text.runes.first;
    for (var x = 0; x < line.length; x++) {
      if (line.getCodePoint(x) != first) continue;
      if (line.getText(x).startsWith(text)) return x;
    }
    return -1;
  }

  test('an accent written after its letter takes no cell: the rest of the line stays where tmux has it', () {
    final t = terminalOf();
    // A file name as a Mac writes it (decomposed), as tmux sends it: the
    // letter, back over it, the letter with its accent.
    t.write('  combining: e\x08e$acute a\x08a$diaeresis n\x08n$tilde end');
    expect(rowOf(t, 0), '  combining: e$acute a$diaeresis n$tilde end');
    // "end" at column 19, as tmux counts it: each accented letter one cell.
    expect(columnOf(t, 0, 'end'), 19);
    expect(t.buffer.cursorX, 22);
  });

  test("a family emoji is one character of two cells, through tmux's rewrite of it", () {
    final t = terminalOf();
    // tmux 3.4 and 3.6: each part written, then back two cells, then the
    // whole sequence so far written again.
    t.write('  family: $man\x08\x08$man$zwj\x08\x08$man$zwj$woman\x08\x08'
        '$man$zwj$woman$zwj\x08\x08$man$zwj$woman$zwj$girl flag: x');
    expect(rowOf(t, 0), '  family: $man$zwj$woman$zwj$girl flag: x');
    expect(columnOf(t, 0, 'flag'), 13);
    expect(t.buffer.lines[0].getWidth(10), 2);
    expect(t.buffer.lines[0].getMarks(10), '$zwj$woman$zwj$girl');
  });

  test('an emoji with U+FE0F is two cells, as tmux 3.3 and later count it, and tmux places the next text after both', () {
    final t = terminalOf();
    // tmux 3.4 for "Done (check mark, U+FE0F) the build": the check, back, the check with its
    // selector, then the cursor placed at column 10 (1-based) for the rest.
    t.write('$record Done $check\x08$check$emoji\x1b[1;10H the build passes');
    expect(rowOf(t, 0), '$record Done $check$emoji the build passes');
    final line = t.buffer.lines[0];
    expect(line.getCodePoint(7), check.runes.single);
    expect(line.getWidth(7), 2);
    expect(line.getMarks(7), emoji);
    // Written straight on (no tmux), the text after it lands where it
    // always did: two cells on.
    final plain = terminalOf();
    plain.write('$check$emoji ok');
    expect(plain.buffer.lines[0].getText(), '$check$emoji ok');
    expect(columnOf(plain, 0, 'ok'), 3);
  });

  test('emoji newer than Unicode 11 are two cells, as tmux and the C library count them', () {
    for (final newer in ['\u{1FAE0}', '\u{1FA77}', '\u{1F6DC}', '\u{1FAF6}', '\u{1F972}']) {
      final t = terminalOf();
      t.write('$newer|');
      final name = newer.runes.first.toRadixString(16);
      expect(t.buffer.lines[0].getWidth(0), 2, reason: name);
      expect(columnOf(t, 0, '|'), 2, reason: name);
    }
  });

  test('Claude Code style frames redrawn by tmux keep every line where tmux has it', () {
    final t = terminalOf();
    // One frame as tmux 3.6 drew it, its lines placed by tmux.
    t.write('\x1b[1;1H$record Updated Re\x08e${acute}sume\x08e$acute.md and caf\u{E9}.txt (step 5)'
        '\x1b[2;1H  \u{23BF}  Team: $man\x08\x08$man$zwj\x08\x08$man$zwj$laptop reviewed '
        '$heart\x08$heart$emoji\x1b[2;26H \u{1FA77} \u{1FAE0} 5 items'
        '\x1b[4;1H\u{2736} Working\u{2026} (5s \u{B7} esc to interrupt)');
    // tmux then writes the timers in place, at the columns it has for them.
    t.write('\x1b[4;13H6');
    t.write('\x1b[2;33H6');
    expect(rowOf(t, 0), '$record Updated Re${acute}sume$acute.md and caf\u{E9}.txt (step 5)');
    expect(rowOf(t, 1), '  \u{23BF}  Team: $man$zwj$laptop reviewed $heart$emoji \u{1FA77} \u{1FAE0} 6 items');
    expect(rowOf(t, 3), '\u{2736} Working\u{2026} (6s \u{B7} esc to interrupt)');
  });

  test('a selection copies the accents and the joined emoji with their characters', () {
    final t = terminalOf(40);
    t.write('cafe$acute $man$zwj$laptop ok\r\nnext');
    final range = BufferRangeLine(const CellOffset(0, 0), const CellOffset(4, 1));
    expect(t.buffer.getText(range), 'cafe$acute $man$zwj$laptop ok\nnext');
  });

  test('a character written over a cell takes its marks away', () {
    final t = terminalOf(40);
    t.write('e${acute}x');
    t.write('\x1b[1;1Ha');
    expect(rowOf(t, 0), 'ax');
    expect(t.buffer.lines[0].getMarks(0), isNull);
    t.write('\x1b[1;1He$acute\x1b[1;1H\x1b[K');
    expect(rowOf(t, 0), '');
    expect(t.buffer.lines[0].getMarks(0), isNull);
  });

  test('inserted and deleted cells carry the marks of the cells they move', () {
    final t = terminalOf(40);
    t.write('ae${acute}b');
    // Two cells inserted at the start: é moves to column 3.
    t.write('\x1b[1;1H\x1b[2@');
    expect(t.buffer.lines[0].getMarks(3), acute);
    expect(rowOf(t, 0), '  ae${acute}b');
    // Three deleted at the start: é is at column 0, its mark with it.
    t.write('\x1b[1;1H\x1b[3P');
    expect(t.buffer.lines[0].getMarks(0), acute);
    expect(rowOf(t, 0), 'e${acute}b');
  });

  test('a line made narrower and wider again keeps its accents (reflow)', () {
    final t = terminalOf(20);
    t.write('0123456789012345678e$acute tail');
    t.resize(10, 10);
    t.resize(20, 10);
    expect(t.buffer.getText(), contains('e$acute tail'));
  });

  test('a host that sends accents without end to one cell cannot grow it without end', () {
    final t = terminalOf(40);
    t.write('a${acute * 10000}b');
    expect(t.buffer.lines[0].getMarks(0)!.length, BufferLine.maxMarkLength);
    expect(rowOf(t, 0), endsWith('b'));
    expect(t.buffer.cursorX, 2);
  });

  test('a mark with nothing before it is dropped', () {
    final t = terminalOf(40);
    t.write('${acute}ab');
    expect(rowOf(t, 0), 'ab');
    expect(t.buffer.cursorX, 2);
  });

  test('the cell data a painter reads carries the marks', () {
    final t = terminalOf(40);
    t.write('$heart$emoji');
    final cell = CellData.empty();
    t.buffer.lines[0].getCellData(0, cell);
    expect(cell.marks, emoji);
    expect(cell.content >> CellContent.widthShift, 2);
    t.buffer.lines[0].getCellData(2, cell);
    expect(cell.marks, isNull);
  });
}
