import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

/// A link is underlined, and opens, on the cells it is drawn in. Its columns
/// were its place in the row's text: after a wide character (Chinese,
/// Japanese, an emoji), a character past U+FFFF or an accent on the row, the
/// underline and the cells a click opened it from were left of the link, and
/// a click on its last characters opened nothing (Claude Code's lines start
/// with symbols and often hold an emoji).
void main() {
  const link = 'https://example.com/run/5/log';

  List<TerminalUrl> scan(Terminal terminal) {
    final detector = UrlDetector();
    final lines = terminal.buffer.lines;
    detector.scan(lines, 0, lines.length - 1);
    return detector.urls;
  }

  Terminal terminalOf(int width) {
    final terminal = Terminal(maxLines: 100);
    terminal.resize(width, 12);
    return terminal;
  }

  int columnOf(Terminal t, int y, String text) {
    final line = t.buffer.lines[y];
    for (var x = 0; x < line.length; x++) {
      if (line.getText(x).startsWith(text)) return x;
    }
    return -1;
  }

  test('after wide characters and an emoji, the link is on the cells it is drawn in', () {
    final t = terminalOf(80);
    t.write('\u{23FA} \u{4F60}\u{597D} \u{1F517} see $link for details');
    final urls = scan(t);
    expect(urls, hasLength(1));
    final at = columnOf(t, 0, 'https');
    expect(at, 14);
    expect((urls.single.startCol, urls.single.endCol), (at, at + link.length));
    // A click on its last character opens it.
    final detector = UrlDetector()..scan(t.buffer.lines, 0, t.buffer.lines.length - 1);
    expect(detector.getUrlAt(CellOffset(at + link.length - 1, 0))?.url, link);
    expect(detector.getUrlAt(CellOffset(at - 1, 0)), isNull);
  });

  test('after accents (a decomposed file name), the link is on the cells it is drawn in', () {
    final t = terminalOf(80);
    t.write('Re\u{0301}sume\u{0301}.md: $link');
    final urls = scan(t);
    final at = columnOf(t, 0, 'https');
    expect(at, 11);
    expect((urls.single.startCol, urls.single.endCol), (at, at + link.length));
  });

  test('a link on a row of wide characters full to its end is read on into the next row', () {
    final t = terminalOf(20);
    // Laid out by the program itself, a new line where the row is full: 20
    // cells, 18 characters.
    t.write('\u{4F60}\u{597D} https://example\r\n.com/path done\r\n');
    final urls = scan(t);
    expect(urls.map((u) => u.url).toSet(), {'https://example.com/path'});
    expect(urls.map((u) => (u.row, u.startCol, u.endCol)), [(0, 5, 20), (1, 0, 9)]);
  });
}
