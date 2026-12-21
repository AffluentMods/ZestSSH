import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

/// SGR 22 is normal intensity: neither bold nor faint (ECMA-48). It turned
/// faint off only, so text a program ended bold with 22 stayed bold, and
/// everything after it too, until a full reset. Programs that style with
/// chalk (many Node command-line tools) end bold with 22: a customer saw
/// all of such a tool's text bold while other terminals looked right.
void main() {
  Terminal terminalOf() => Terminal(maxLines: 100)..resize(40, 5);

  bool boldAt(Terminal t, int x) => t.buffer.lines[0].getAttributes(x) & CellFlags.bold != 0;
  bool faintAt(Terminal t, int x) => t.buffer.lines[0].getAttributes(x) & CellFlags.faint != 0;

  test('22 after bold: the text after it is not bold', () {
    final t = terminalOf()..write('\x1b[1mB\x1b[22mn');
    expect(boldAt(t, 0), isTrue);
    expect(boldAt(t, 1), isFalse);
  });

  test('22 after faint: the text after it is not faint', () {
    final t = terminalOf()..write('\x1b[2mF\x1b[22mn');
    expect(faintAt(t, 0), isTrue);
    expect(faintAt(t, 1), isFalse);
  });

  test('22 leaves the other styles as they were', () {
    final t = terminalOf()..write('\x1b[1;3;4mB\x1b[22mn');
    final after = t.buffer.lines[0].getAttributes(1);
    expect(after & CellFlags.bold, 0);
    expect(after & CellFlags.italic, isNonZero);
    expect(after & CellFlags.underline, isNonZero);
  });

  test('as chalk writes it: bold words in a line, the rest plain', () {
    final t = terminalOf()..write('a \x1b[1mbold\x1b[22m and \x1b[1mmore\x1b[22m end');
    final line = t.buffer.lines[0].getText().trimRight();
    expect(line, 'a bold and more end');
    for (var x = 0; x < line.length; x++) {
      final bold = (x >= 2 && x < 6) || (x >= 11 && x < 15);
      expect(boldAt(t, x), bold, reason: 'column $x (${line[x]})');
    }
  });
}
