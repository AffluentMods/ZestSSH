import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

/// Three small things a terminal owes the programs in it.
///
/// A control character that means nothing here is not text: it took a cell,
/// so the rest of the line stood a column right of where the program counted
/// it, and text copied from the screen carried the raw character.
///
/// ESC H sets a tab stop: it only asked whether there was one.
///
/// A mouse report in the old encoding says a position as one byte. What is
/// reported goes out as UTF-8, so past column or row 95 the program got two
/// bytes: a wrong position and a byte typed into it.
void main() {
  Terminal terminalOf({int columns = 80, int rows = 10}) {
    final terminal = Terminal(maxLines: 1000);
    terminal.resize(columns, rows);
    return terminal;
  }

  String rowOf(Terminal t, int y) => t.buffer.lines[y].getText().trimRight();

  group('control characters with no meaning', () {
    test('0x10 to 0x1F, DEL and the C1 range take no cell and are not in the text', () {
      final t = terminalOf();
      t.write('ab\x15\x17\x7fcd\u{0085}e');
      expect(rowOf(t, 0).codeUnits, 'abcde'.codeUnits);
      expect(t.buffer.cursorX, 5);
    });

    test('every one of them, between two letters', () {
      for (final code in [
        for (var c = 0x10; c < 0x20; c++)
          if (c != 0x1b) c,
        0x7f,
        for (var c = 0x80; c < 0xa0; c++) c,
      ]) {
        final t = terminalOf();
        t.write('a${String.fromCharCode(code)}b');
        expect(rowOf(t, 0), 'ab', reason: 'U+${code.toRadixString(16)}');
        expect(t.buffer.cursorX, 2, reason: 'U+${code.toRadixString(16)}');
      }
    });

    test('the ones that mean something still do, and text beside them stays', () {
      final t = terminalOf();
      t.write('one\ttwo\r\nthree\x08X');
      expect(rowOf(t, 0), 'one     two');
      expect(rowOf(t, 1), 'threX');
      // U+00A0 and above is text.
      t.write('\r\n\u{00a0}caf\u{00e9}');
      expect(rowOf(t, 2), '\u{00a0}caf\u{00e9}');
    });

    test('copied text carries none of them', () {
      final t = terminalOf();
      t.write('rm -rf build\x15\x17\x7f\x11\x13');
      final line = t.buffer.lines[0];
      final text = t.buffer.getText(BufferRangeLine(const CellOffset(0, 0), CellOffset(line.length, 0)));
      expect(text.trimRight(), 'rm -rf build');
    });
  });

  group('ESC H', () {
    test('sets a tab stop where the cursor is', () {
      final t = terminalOf();
      // Clear every stop, set one at column 3, go back, tab.
      t.write('\x1b[3g\x1b[4G\x1bH\r\tX');
      expect(rowOf(t, 0), '   X');
    });

    test('with the usual stops: one more between them', () {
      final t = terminalOf();
      t.write('\x1b[5G\x1bH\r\tA\tB');
      expect(rowOf(t, 0), '    A   B');
    });

    test('cleared again, it is gone', () {
      final t = terminalOf();
      t.write('\x1b[5G\x1bH\x1b[0g\r\tA');
      expect(rowOf(t, 0), '        A');
    });
  });

  group('a mouse report in the old encoding', () {
    (Terminal, List<String>) withMouse(String modes) {
      final sent = <String>[];
      final t = Terminal(maxLines: 1000, onOutput: sent.add);
      t.resize(250, 120);
      t.write(modes);
      return (t, sent);
    }

    test('up to column and row 95 it is three bytes after ESC [ M', () {
      final (t, sent) = withMouse('\x1b[?1000h');
      expect(t.mouseInput(TerminalMouseButton.left, TerminalMouseButtonState.down, const CellOffset(94, 94)), isTrue);
      expect(sent.single, '\x1b[M \x7f\x7f');
      expect(utf8.encode(sent.single), hasLength(6));
    });

    test('past column 95 nothing is sent, and the press is still the program\'s', () {
      final (t, sent) = withMouse('\x1b[?1000h');
      for (final position in [const CellOffset(95, 3), const CellOffset(200, 3), const CellOffset(3, 95), const CellOffset(240, 110)]) {
        expect(t.mouseInput(TerminalMouseButton.left, TerminalMouseButtonState.down, position), isTrue,
            reason: '$position');
        expect(t.mouseInput(TerminalMouseButton.left, TerminalMouseButtonState.up, position), isTrue,
            reason: '$position');
      }
      expect(sent, isEmpty);
    });

    test('a drag past column 95 sends nothing either', () {
      final (t, sent) = withMouse('\x1b[?1002h');
      expect(t.mouseMotion(const CellOffset(10, 3), button: TerminalMouseButton.left), isTrue);
      expect(utf8.encode(sent.single), hasLength(6));
      sent.clear();
      expect(t.mouseMotion(const CellOffset(120, 3), button: TerminalMouseButton.left), isTrue);
      expect(sent, isEmpty);
    });

    test('whatever is sent in it is one byte a character', () {
      final (t, sent) = withMouse('\x1b[?1003h');
      for (var x = 0; x < 250; x += 7) {
        for (var y = 0; y < 120; y += 5) {
          t.mouseInput(TerminalMouseButton.left, TerminalMouseButtonState.down, CellOffset(x, y));
          t.mouseInput(TerminalMouseButton.wheelUp, TerminalMouseButtonState.down, CellOffset(x, y));
          t.mouseMotion(CellOffset(x, y));
        }
      }
      expect(sent, isNotEmpty);
      for (final report in sent) {
        expect(utf8.encode(report), hasLength(report.length), reason: report.codeUnits.toString());
      }
    });

    test('the SGR encoding says every position, as before', () {
      final (t, sent) = withMouse('\x1b[?1000h\x1b[?1006h');
      t.mouseInput(TerminalMouseButton.left, TerminalMouseButtonState.down, const CellOffset(200, 100));
      expect(sent.single, '\x1b[<0;201;101M');
    });

    test('the UTF-8 encoding (1005) says positions past 95 as one character each, as before', () {
      final (t, sent) = withMouse('\x1b[?1000h\x1b[?1005h');
      t.mouseInput(TerminalMouseButton.left, TerminalMouseButtonState.down, const CellOffset(200, 100));
      expect(sent.single.codeUnits, [0x1b, 0x5b, 0x4d, 32, 32 + 201, 32 + 101]);
    });
  });
}
