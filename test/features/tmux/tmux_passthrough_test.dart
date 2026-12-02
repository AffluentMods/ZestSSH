import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/terminal/osc52_clipboard.dart';
import 'package:zestssh/features/tmux/tmux_controller.dart';

/// In tmux's control mode a pane's output reaches the app as the program
/// wrote it. A program there is told it runs in tmux (TMUX is set) and wraps
/// a copy to the clipboard (OSC 52) in tmux's passthrough, and tmux hands
/// that on as it is: the pane showed `]52;c;` and base64 on the screen, and
/// nothing was copied. The line below is what tmux 3.6 (and 3.4, with
/// allow-passthrough on or off) sent for a pane that printed a wrapped copy,
/// a link (OSC 8), a symbol and a plain copy, recorded from a real tmux.
void main() {
  const onePane = '%layout-change @1 bc62,80x24,0,0,0 bc62,80x24,0,0,0 *\n';
  const recorded = r'%output %0 \033Ptmux;\033\033]52;c;aMOpbGxvIOKPug==\007\033\134'
      r'\033]8;;https://example.com/a\033\134link\033]8;;\033\134 '
      '\u{23FA}'
      r' x\015\012\033]52;c;aMOpbGxvIOKPug==\007'
      '\n';

  String block(int n, List<String> lines) => '%begin 1 $n 1\n${lines.map((l) => '$l\n').join()}%end 1 $n 1\n';

  Future<(TmuxController, TmuxPane, List<(String, List<String>)>)> livePane() async {
    final c = TmuxController(sendBytes: (_) {}, expectMarker: false);
    addTearDown(c.dispose);
    final osc = <(String, List<String>)>[];
    c.onPrivateOSC = (code, args) => osc.add((code, args));
    c.onData(utf8.encode(onePane));
    c.onData(utf8.encode(block(1, ['%0 80 24 0 0 0 0 0 0 0 0 23 1 0 0 0 1 0 0 0 0 0 0 1 @1 bash'])));
    await pumpEventQueue();
    c.onData(utf8.encode(block(2, [''])));
    await pumpEventQueue();
    final pane = c.windows.single.panes['%0']!;
    expect(pane.awaitingCapture, isFalse);
    return (c, pane, osc);
  }

  String screen(TmuxPane pane) => pane.terminal.buffer.getText().trim();

  test("a copy wrapped for tmux's passthrough reaches the clipboard handler, and shows nothing", () async {
    final (c, pane, osc) = await livePane();
    c.onData(utf8.encode(recorded));
    // The two copies (the link's OSC 8 goes on to the handler too, which
    // takes only OSC 52).
    final copies = osc.where((o) => o.$1 == Osc52.code);
    expect(copies.map((o) => Osc52.decode(o.$2)), ['h\u{E9}llo \u{23FA}', 'h\u{E9}llo \u{23FA}']);
    expect(screen(pane), 'link \u{23FA} x');
  });

  test('a character cut in two by two %output lines is put together', () async {
    final (c, pane, _) = await livePane();
    final bytes = utf8.encode('\u{23FA}');
    String octal(int b) => '\\${b.toRadixString(8).padLeft(3, '0')}';
    // tmux escapes bytes below 0x20 and the backslash; the rest is raw. Here
    // the three bytes of the symbol arrive split over two lines.
    c.onData([...utf8.encode('%output %0 a'), bytes[0], 0x0a]);
    c.onData([...utf8.encode('%output %0 '), bytes[1], bytes[2], ...utf8.encode('b${octal(0x0d)}${octal(0x0a)}\n')]);
    expect(screen(pane), 'a\u{23FA}b');
  });
}
