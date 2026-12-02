import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/src/ui/painter.dart';
import 'package:xterm/src/ui/render.dart' show cellStylesFor;
import 'package:xterm/xterm.dart';

// A highlight that styles the text it covers: a foreground colour, bold,
// underline and reverse, drawn by the painter cell by cell, a later highlight
// winning where two cover a cell, and a foreground too close to its
// background moved until it reads.

TerminalPainter _painter({TerminalTheme theme = TerminalThemes.defaultTheme}) => TerminalPainter(
      theme: theme,
      textStyle: const TerminalStyle(),
      textScaler: TextScaler.noScaling,
    );

void main() {
  group('applyCellStyle', () {
    test('sets the foreground, bold and underline, and flips inverse, on the cells it covers only', () {
      final p = _painter();
      const style = TerminalHighlightStyle(
        foreground: Color(0xFF10B981),
        bold: true,
        underline: true,
        reverse: true,
      );
      final styles = [const TerminalCellStyle(2, 5, style)];

      final inside = CellData.empty()..content = 0x41 | (1 << CellContent.widthShift);
      p.applyCellStyle(inside, 3, styles);
      expect(inside.foreground & CellColor.typeMask, CellColor.rgb);
      expect(inside.foreground & CellColor.valueMask, 0x10B981);
      expect(inside.flags & CellFlags.bold, isNonZero);
      expect(inside.flags & CellFlags.underline, isNonZero);
      expect(inside.flags & CellFlags.inverse, isNonZero);

      // Reverse flips: a cell the program already drew inverse is drawn plain.
      final inverse = CellData.empty()..flags = CellFlags.inverse;
      p.applyCellStyle(inverse, 2, styles);
      expect(inverse.flags & CellFlags.inverse, 0);

      // The end is not covered, nor what is before the start.
      for (final cell in [1, 5]) {
        final outside = CellData.empty();
        p.applyCellStyle(outside, cell, styles);
        expect(outside.foreground, 0);
        expect(outside.flags, 0);
      }
    });

    test('a null end covers the rest of the line, and the last style that covers a cell wins', () {
      final p = _painter();
      final styles = [
        const TerminalCellStyle(0, null, TerminalHighlightStyle(bold: true)),
        const TerminalCellStyle(4, 6, TerminalHighlightStyle(underline: true)),
      ];
      final far = CellData.empty();
      p.applyCellStyle(far, 200, styles);
      expect(far.flags, CellFlags.bold);
      final both = CellData.empty();
      p.applyCellStyle(both, 5, styles);
      expect(both.flags, CellFlags.underline);
    });
  });

  group('readableOn', () {
    test('a colour that reads on the background is kept', () {
      final p = _painter();
      const green = Color(0xFF10B981);
      expect(TerminalPainter.contrastRatio(green, TerminalThemes.defaultTheme.background),
          greaterThanOrEqualTo(TerminalPainter.minHighlightContrast));
      expect(p.readableOn(green, TerminalThemes.defaultTheme.background), green);
    });

    test('yellow on a light terminal is darkened until it reads', () {
      const light = TerminalTheme(
        cursor: Color(0xFF000000),
        selection: Color(0x33000000),
        foreground: Color(0xFF1A1A1A),
        background: Color(0xFFFFFFFF),
        black: Color(0xFF000000),
        red: Color(0xFFCD3131),
        green: Color(0xFF00BC00),
        yellow: Color(0xFF949800),
        blue: Color(0xFF0451A5),
        magenta: Color(0xFFBC05BC),
        cyan: Color(0xFF0598BC),
        white: Color(0xFF555555),
        brightBlack: Color(0xFF666666),
        brightRed: Color(0xFFCD3131),
        brightGreen: Color(0xFF14CE14),
        brightYellow: Color(0xFFB5BA00),
        brightBlue: Color(0xFF0451A5),
        brightMagenta: Color(0xFFBC05BC),
        brightCyan: Color(0xFF0598BC),
        brightWhite: Color(0xFFA5A5A5),
        searchHitBackground: Color(0xFFFFFF2B),
        searchHitBackgroundCurrent: Color(0xFF31FF26),
        searchHitForeground: Color(0xFF000000),
      );
      final p = _painter(theme: light);
      const yellow = Color(0xFFF59E0B);
      expect(TerminalPainter.contrastRatio(yellow, light.background), lessThan(3));
      final shown = p.readableOn(yellow, light.background);
      expect(shown, isNot(yellow));
      expect(TerminalPainter.contrastRatio(shown, light.background),
          greaterThanOrEqualTo(TerminalPainter.minHighlightContrast));
    });

    test('a colour on a background of its own kind moves to the theme colour that reads there', () {
      final p = _painter();
      // Near-black text on the dark default theme's background.
      const dark = Color(0xFF202020);
      final shown = p.readableOn(dark, TerminalThemes.defaultTheme.background);
      expect(TerminalPainter.contrastRatio(shown, TerminalThemes.defaultTheme.background),
          greaterThanOrEqualTo(TerminalPainter.minHighlightContrast));
    });
  });

  group('the controller and the view', () {
    test('an empty style is no style', () {
      final terminal = Terminal();
      terminal.write('hello world\r\n');
      final controller = TerminalController();
      final h = controller.highlight(
        p1: terminal.buffer.createAnchor(0, 0),
        p2: terminal.buffer.createAnchor(5, 0),
        color: Colors.transparent,
        style: const TerminalHighlightStyle(),
      );
      expect(h.style, isNull);
      final styled = controller.highlight(
        p1: terminal.buffer.createAnchor(6, 0),
        p2: terminal.buffer.createAnchor(11, 0),
        color: Colors.transparent,
        style: const TerminalHighlightStyle(bold: true),
      );
      expect(styled.style, const TerminalHighlightStyle(bold: true));
    });

    test('cellStylesFor gives each line the cells its styled highlights cover, in order', () {
      final terminal = Terminal();
      terminal.write('first line\r\nsecond line\r\nthird\r\n');
      final controller = TerminalController();
      // A plain highlight (no style) gives nothing.
      controller.highlight(
        p1: terminal.buffer.createAnchor(0, 0),
        p2: terminal.buffer.createAnchor(5, 0),
        color: const Color(0x55FF0000),
      );
      expect(cellStylesFor(controller.highlights, 0, 10), isNull);

      controller.highlight(
        p1: terminal.buffer.createAnchor(0, 1),
        p2: terminal.buffer.createAnchor(6, 1),
        color: Colors.transparent,
        style: const TerminalHighlightStyle(underline: true),
      );
      controller.highlight(
        p1: terminal.buffer.createAnchor(2, 1),
        p2: terminal.buffer.createAnchor(4, 1),
        color: Colors.transparent,
        style: const TerminalHighlightStyle(reverse: true),
      );
      final styles = cellStylesFor(controller.highlights, 0, 10)!;
      expect(styles.keys, [1]);
      expect([for (final s in styles[1]!) (s.start, s.end)], [(0, 6), (2, 4)]);
      expect(styles[1]!.last.style.reverse, isTrue);
      // A line out of the painted range is left out.
      expect(cellStylesFor(controller.highlights, 2, 10), isNull);
    });

    testWidgets('a terminal with styled highlights paints', (tester) async {
      final terminal = Terminal();
      final controller = TerminalController();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: TerminalView(terminal, controller: controller)),
      ));
      terminal.write('--More-- (50%)\r\nerror: disk full\r\n');
      controller.highlight(
        p1: terminal.buffer.createAnchor(0, 0),
        p2: terminal.buffer.createAnchor(8, 0),
        color: Colors.transparent,
        style: const TerminalHighlightStyle(reverse: true, bold: true),
      );
      controller.highlight(
        p1: terminal.buffer.createAnchor(0, 1),
        p2: terminal.buffer.createAnchor(5, 1),
        color: const Color(0x52EF4444),
        style: const TerminalHighlightStyle(foreground: Color(0xFFEF4444), underline: true),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });
}
