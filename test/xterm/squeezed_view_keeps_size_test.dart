// A terminal view squeezed to nothing keeps its terminal's size (4.2).
//
// An on-screen keyboard over a pane, a pane on its way in or out and a
// tablet turning all leave the view a few pixels high for a moment. It
// resized the terminal to one row and the host was told so: a shell or a
// full-screen program then redrew itself for a window one row high, and back
// at its size the screen was blank with the prompt somewhere above (a report
// of 4.0.0 on a tablet; seen on a tablet emulator, 21 November 2026).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

void main() {
  testWidgets('squeezed under two rows, or to a few columns, the terminal keeps its size and the host hears nothing',
      (tester) async {
    final terminal = Terminal();
    final told = <(int, int)>[];
    terminal.onResize = (w, h, pw, ph) => told.add((w, h));
    Widget at(Size size) => MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox.fromSize(
                size: size,
                child: TerminalView(terminal, padding: EdgeInsets.zero, hardwareKeyboardOnly: true),
              ),
            ),
          ),
        );
    await tester.pumpWidget(at(const Size(600, 300)));
    await tester.pump();
    final rows = terminal.viewHeight;
    final columns = terminal.viewWidth;
    expect(rows, greaterThan(5));
    expect(columns, greaterThan(20));
    expect(told.last, (columns, rows));
    told.clear();

    // The keyboard comes up over it: a few pixels are left.
    for (final height in [40.0, 12.0, 3.0, 0.0]) {
      await tester.pumpWidget(at(Size(600, height)));
      await tester.pump();
    }
    expect((terminal.viewWidth, terminal.viewHeight).$2, greaterThanOrEqualTo(2), reason: 'never one row');
    expect(told.where((s) => s.$2 < 2), isEmpty, reason: 'the host is never told of a window one row high');

    // Squeezed sideways (a pane sliding in).
    told.clear();
    final before = (terminal.viewWidth, terminal.viewHeight);
    await tester.pumpWidget(at(const Size(20, 300)));
    await tester.pump();
    expect((terminal.viewWidth, terminal.viewHeight).$1, before.$1, reason: 'not laid out again three columns wide');
    expect(told.where((s) => s.$1 < 4), isEmpty);

    // And back: its size again, said once.
    await tester.pumpWidget(at(const Size(600, 300)));
    await tester.pump();
    expect((terminal.viewWidth, terminal.viewHeight), (columns, rows));
  });

  testWidgets('a low view that still shows rows is resized to them, as before', (tester) async {
    final terminal = Terminal();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 600,
            height: 300,
            child: TerminalView(terminal, padding: EdgeInsets.zero, hardwareKeyboardOnly: true),
          ),
        ),
      ),
    ));
    await tester.pump();
    final full = terminal.viewHeight;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 600,
            height: 100,
            child: TerminalView(terminal, padding: EdgeInsets.zero, hardwareKeyboardOnly: true),
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(terminal.viewHeight, lessThan(full));
    expect(terminal.viewHeight, greaterThanOrEqualTo(2));
  });
}
