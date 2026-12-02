import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

const _st = '\x1b\\';

String _link(String address, String text) => '\x1b]8;;$address$_st$text\x1b]8;;$_st';

String _row(Terminal t, int y) => t.buffer.lines[y].getText().trimRight();

/// The links [detector] finds on the first row of [t], as (start, end).
List<(int, int)> _named(UrlDetector detector, Terminal t) {
  detector.scan(t.buffer.lines, 0, 0, linkOf: t.links.addressOf);
  return [
    for (final u in detector.urls)
      if (u.explicit) (u.startCol, u.endCol),
  ];
}

void main() {
  group('a cell leaving a link', () {
    // The second half of a wide character holds no text, and can be in a
    // link: erasing it changes no text, so only the links' clock can tell a
    // detector its link went. eraseCell and resetCell cleared it without
    // moving that clock, and the detector, seeing no clock move, kept
    // underlining (and opening) a link that was gone.
    BufferLine linkedEmptyCell() {
      final line = BufferLine(10);
      final inLink = CursorStyle()..link = 5 << CellLink.shift;
      line.setCell(3, 0, 0, inLink);
      expect(line.getLinkId(3), 5);
      return line;
    }

    test('erased, reset or given other attributes, it moves the links\' clock', () {
      final writes = <String, void Function(BufferLine)>{
        'eraseCell': (l) => l.eraseCell(3, CursorStyle()),
        'resetCell': (l) => l.resetCell(3),
        'setAttributes': (l) => l.setAttributes(3, 0),
        'setCellData': (l) => l.setCellData(3, CellData.empty()),
        'createCellData': (l) => l.createCellData(3),
      };
      for (final MapEntry(key: name, value: write) in writes.entries) {
        final line = linkedEmptyCell();
        final before = BufferLine.linkClock;
        final text = BufferLine.textClock;
        write(line);
        expect(line.getLinkId(3), 0, reason: name);
        expect(BufferLine.textClock, text, reason: '$name changed no text');
        expect(BufferLine.linkClock, isNot(before), reason: '$name took the cell out of its link unseen');
      }
    });

    test('a link left as it was moves no clock', () {
      final line = linkedEmptyCell();
      final before = BufferLine.linkClock;
      line.eraseCell(5, CursorStyle());
      line.resetCell(6);
      expect(BufferLine.linkClock, before);
    });

    test('the detector stops underlining the half of a wide character taken out of its link', () {
      final t = Terminal(maxLines: 100)..resize(20, 4);
      t.write(_link('https://docs.example/', '漢'));
      final detector = UrlDetector();
      expect(_named(detector, t), [(0, 2)]);
      t.buffer.lines[0].eraseCell(1, CursorStyle());
      expect(_named(detector, t), [(0, 1)], reason: 'the link it no longer has is still underlined');
    });

    // An erase that ended on the first half of a wide character erased that
    // half and left the second, past the end of the range, as it was: no
    // text, but still in the link (a link of one empty cell, underlined) and
    // still in the colours it had.
    test('an erase ending on the first half of a wide character takes its second half too', () {
      final t = Terminal(maxLines: 100)..resize(20, 4);
      t.write(_link('https://docs.example/', 'ab漢'));
      expect(t.buffer.lines[0].getLinkId(3), isNot(0));
      // Erase from the start of the row to the cursor, on the wide character.
      t.write('\x1b[1;3H\x1b[1K');
      final line = t.buffer.lines[0];
      expect(_row(t, 0), '');
      for (var x = 0; x < 5; x++) {
        expect(line.getLinkId(x), 0, reason: 'column $x is still in the link');
      }
      expect(_named(UrlDetector(), t), isEmpty);
    });
  });

  group('a cursor waiting to wrap, through a resize', () {
    // A character written in the last column leaves the cursor one past it,
    // waiting to wrap. A resize held it to the last column, on that
    // character: the next one typed was written over it.
    Terminal full({bool alt = false}) {
      final t = Terminal(maxLines: 100)..resize(10, 5);
      if (alt) t.write('\x1b[?1049h');
      t.write('abcdefghij');
      return t;
    }

    test('wider: the next character goes after the last one', () {
      final t = full()..resize(20, 5);
      t.write('k');
      expect(_row(t, 0), 'abcdefghijk');
    });

    test('wider, on the other screen (not laid out again): the same', () {
      final t = full(alt: true)..resize(20, 5);
      t.write('k');
      expect(_row(t, 0), 'abcdefghijk');
    });

    test('only taller or shorter: it still wraps', () {
      final t = full()..resize(10, 8);
      t.write('k');
      expect((_row(t, 0), _row(t, 1)), ('abcdefghij', 'k'));
    });

    test('narrower: after the last character, wherever it went', () {
      final t = full()..resize(4, 5);
      t.write('k');
      expect([for (var y = 0; y < 3; y++) _row(t, y)], ['abcd', 'efgh', 'ijk']);
    });

    test('narrower, the last character ending a row again: it wraps', () {
      final t = full()..resize(5, 5);
      t.write('k');
      expect([for (var y = 0; y < 3; y++) _row(t, y)], ['abcde', 'fghij', 'k']);
    });

    test('a cursor after text that fills a row of the narrower screen exactly: the next character wraps', () {
      final t = Terminal(maxLines: 100)..resize(12, 5);
      t.write('abcdefgh');
      t.resize(4, 5);
      t.write('i');
      expect([for (var y = 0; y < 3; y++) _row(t, y)], ['abcd', 'efgh', 'i']);
    });

    test('a cursor past the text but not after a character is held to the last column', () {
      final t = Terminal(maxLines: 100)..resize(12, 5);
      t.write('ab\x1b[11G');
      t.resize(4, 5);
      t.write('z');
      expect((_row(t, 0), _row(t, 1)), ('ab z', ''));
    });

    test('a cursor saved while waiting to wrap is restored after the last character', () {
      final t = full();
      t.write('\x1b7');
      t.resize(20, 5);
      t.write('\x1b8k');
      expect(_row(t, 0), 'abcdefghijk');
    });
  });
}
