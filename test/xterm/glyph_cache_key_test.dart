import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/src/ui/painter.dart';
import 'package:xterm/xterm.dart';

/// The picture of a cell's character is kept under what it is made from, the
/// values themselves. It was kept under a hash of the cell (29 bits) and a
/// picture found there was drawn unchecked, so two different cells with one
/// hash were both drawn as the first: the screen showed one text while the
/// buffer, which is what is copied, searched and logged, held another. A
/// host can make such a pair (every part of a cell is its to choose), and
/// with thousands of colours on screen it happens by chance.
void main() {
  TerminalPainter painterOf() => TerminalPainter(
        theme: TerminalThemes.defaultTheme,
        textStyle: const TerminalStyle(),
        textScaler: TextScaler.noScaling,
      );

  CellData cell(String character, {int foreground = 0, int background = 0, int flags = 0, String? marks}) {
    return CellData(
      foreground: foreground,
      background: background,
      flags: flags,
      content: character.runes.single | (1 << CellContent.widthShift),
    )..marks = marks;
  }

  int rgb(int value) => CellColor.rgb | value;

  // A pair with one hash, found by trying light greys: an A in #dbceda and a
  // B in #bfcdd6.
  final decoy = cell('A', foreground: rgb(0xdbceda));
  final paired = cell('B', foreground: rgb(0xbfcdd6));

  /// The colour in the middle of each of the first [cells] cells of [line]
  /// as [painter] draws it, 0 where nothing is drawn.
  Future<List<int>> inkOf(WidgetTester tester, TerminalPainter painter, BufferLine line, int cells) async {
    final size = painter.cellSize;
    final width = (size.width * cells).ceil();
    final height = size.height.ceil();
    final recorder = ui.PictureRecorder();
    painter.paintLine(Canvas(recorder), Offset.zero, line);
    final picture = recorder.endRecording();
    late ByteData pixels;
    await tester.runAsync(() async {
      final image = await picture.toImage(width, height);
      pixels = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      image.dispose();
    });
    picture.dispose();
    return [
      for (var i = 0; i < cells; i++)
        () {
          final x = (size.width * (i + 0.5)).floor();
          final y = height ~/ 2;
          final at = (y * width + x) * 4;
          if (pixels.getUint8(at + 3) == 0) return 0;
          return (pixels.getUint8(at) << 16) | (pixels.getUint8(at + 1) << 8) | pixels.getUint8(at + 2);
        }(),
    ];
  }

  test('the pair has one hash, as the cells were kept before, and two keys now', () {
    expect(decoy.getHash(), paired.getHash());
    final painter = painterOf();
    expect(painter.glyphKey(decoy), isNot(painter.glyphKey(paired)));
  });

  testWidgets('two cells with one hash are each drawn as themselves', (tester) async {
    final painter = painterOf();
    final canvas = Canvas(ui.PictureRecorder());
    painter.paintCellForeground(canvas, Offset.zero, decoy);
    painter.paintCellForeground(canvas, Offset.zero, paired);
    expect(painter.cachedGlyphs, 2, reason: 'the second was drawn with the picture of the first');

    // And on a line, as a program writes them: each cell in its own colour.
    final terminal = Terminal(maxLines: 100)..resize(20, 2);
    terminal.write('\x1b[38;2;219;206;218mA\x1b[38;2;191;205;214mB');
    final ink = await inkOf(tester, painterOf(), terminal.buffer.lines[0], 2);
    expect(ink.map((c) => c.toRadixString(16)), ['dbceda', 'bfcdd6']);
  });

  test('every part of a cell that changes its picture changes its key', () {
    final painter = painterOf();
    final cells = <String, CellData>{
      'plain': cell('a'),
      'another letter': cell('b'),
      'a named colour': cell('a', foreground: CellColor.named | 1),
      'the same number in the palette': cell('a', foreground: CellColor.palette | 1),
      'the same number as a colour': cell('a', foreground: rgb(1)),
      'another colour': cell('a', foreground: rgb(0x010000)),
      'bold': cell('a', flags: CellFlags.bold),
      'faint': cell('a', flags: CellFlags.faint),
      'italic': cell('a', flags: CellFlags.italic),
      'underline': cell('a', flags: CellFlags.underline),
      'bold and italic': cell('a', flags: CellFlags.bold | CellFlags.italic),
      'inverse': cell('a', flags: CellFlags.inverse),
      'inverse on a background': cell('a', flags: CellFlags.inverse, background: rgb(0x112233)),
      'with an accent': cell('a', marks: '\u{0301}'),
      'with another accent': cell('a', marks: '\u{0308}'),
      'another letter with the accent': cell('b', marks: '\u{0301}'),
      'two cells wide': CellData(foreground: 0, background: 0, flags: 0, content: 0x61 | (2 << CellContent.widthShift)),
    };
    final keys = <Object, String>{};
    cells.forEach((name, data) {
      final key = painter.glyphKey(data);
      expect(keys[key], isNull, reason: '$name has the key of ${keys[key]}');
      keys[key] = name;
    });
  });

  test('cells that differ only in what is not part of the picture share one', () {
    final painter = painterOf();
    final plain = painter.glyphKey(cell('a', foreground: rgb(0x336699)));
    // The background of a cell that is not inverse is drawn on its own.
    expect(painter.glyphKey(cell('a', foreground: rgb(0x336699), background: rgb(0xff0000))), plain);
    // A link, blink and invisible are not drawn by the picture.
    expect(painter.glyphKey(cell('a', foreground: rgb(0x336699), flags: 77 << CellLink.shift)), plain);
    expect(painter.glyphKey(cell('a', foreground: rgb(0x336699), flags: CellFlags.blink)), plain);
    // An inverse cell is drawn in its background: its foreground is not in it.
    expect(
      painter.glyphKey(cell('a', flags: CellFlags.inverse, foreground: rgb(1), background: rgb(0x445566))),
      painter.glyphKey(cell('a', flags: CellFlags.inverse, foreground: rgb(2), background: rgb(0x445566))),
    );
  });

  test('no two of many cells have one key: every colour of a ramp, every letter, every style', () {
    final painter = painterOf();
    final keys = <Object>{};
    var count = 0;
    for (var colour = 0; colour < 4096; colour++) {
      // Red and green only change: the lowest bits of the colour stay.
      final foreground = rgb(((colour >> 6) << 16) | ((colour & 63) << 10));
      for (final letter in const ['A', 'B', '\u{2580}']) {
        for (final flags in const [0, CellFlags.bold, CellFlags.underline]) {
          keys.add(painter.glyphKey(cell(letter, foreground: foreground, flags: flags)));
          count++;
        }
      }
    }
    expect(keys, hasLength(count));
    // And they are spread over the lowest bits, which a map goes by: a
    // picture of one character in thousands of colours is not one long chain.
    final low = <int>{for (final key in keys) (key as int) & 0x3fff};
    expect(low.length, greaterThan(count ~/ 4));
  });

  testWidgets('a run with ligatures is kept under its text and style, not a hash of them', (tester) async {
    final painter = TerminalPainter(
      theme: TerminalThemes.defaultTheme,
      textStyle: const TerminalStyle(enableLigatures: true),
      textScaler: TextScaler.noScaling,
    );
    final terminal = Terminal(maxLines: 100)..resize(20, 2);
    terminal.write('\x1b[38;2;219;206;218mab\x1b[38;2;191;205;214mcd');
    final ink = await inkOf(tester, painter, terminal.buffer.lines[0], 4);
    expect(ink.map((c) => c.toRadixString(16)), ['dbceda', 'dbceda', 'bfcdd6', 'bfcdd6']);
    expect(painter.cachedGlyphs, 2);
  });
}
