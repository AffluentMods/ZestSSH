import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

/// A program that is told it runs in tmux (TMUX is set) wraps a code meant
/// for tmux's terminal in tmux's passthrough: `ESC P tmux;`, the code with
/// its ESCs doubled, `ESC \`. Copies to the clipboard (OSC 52) are the
/// common case: Neovim's and Vim's yank plugins, the `osc52` and `yank`
/// scripts, and other programs that copy. The terminal read the doubled ESC
/// as the end of the string and showed the rest as text: `]52;c;` and the
/// base64 of what was copied, on the screen, and nothing copied.
void main() {
  String b64(String text) => base64.encode(utf8.encode(text));

  /// [code] (which begins with ESC) wrapped as a program in tmux wraps it.
  String wrapped(String code) => '\x1bPtmux;${code.replaceAll('\x1b', '\x1b\x1b')}\x1b\\';

  /// A terminal, and the OSC codes it hands on, each as `code;args`.
  ({Terminal terminal, List<String> osc}) terminalOf({bool unwrap = false}) {
    final osc = <String>[];
    final terminal = Terminal(maxLines: 100, onPrivateOSC: (code, args) => osc.add('$code;${args.join(';')}'));
    terminal.resize(80, 10);
    terminal.unwrapTmuxPassthrough = unwrap;
    return (terminal: terminal, osc: osc);
  }

  String screen(Terminal t) => t.buffer.getText().trim();

  group('in a pane of tmux control mode (unwrapped)', () {
    test('a wrapped copy ended by BEL reaches the clipboard handler, and nothing of it shows', () {
      final t = terminalOf(unwrap: true);
      t.terminal.write('before ${wrapped('\x1b]52;c;${b64('h\u{E9}llo \u{23FA}')}\x07')}after');
      expect(t.osc, ['52;c;${b64('h\u{E9}llo \u{23FA}')}']);
      expect(screen(t.terminal), 'before after');
    });

    test('a wrapped copy ended by ST reaches it too', () {
      final t = terminalOf(unwrap: true);
      t.terminal.write(wrapped('\x1b]52;c;${b64('x')}\x1b\\'));
      expect(t.osc, ['52;c;${b64('x')}']);
      expect(screen(t.terminal), isEmpty);
    });

    test('any wrapped code is carried out: a title', () {
      final t = terminalOf(unwrap: true);
      String? title;
      t.terminal.onTitleChange = (value) => title = value;
      t.terminal.write(wrapped('\x1b]2;build\x07'));
      expect(title, 'build');
    });

    test('cut in two anywhere, between the doubled ESCs too, it is the same', () {
      final whole = 'a${wrapped('\x1b]52;c;${b64('split')}\x1b\\')}b';
      for (var cut = 1; cut < whole.length; cut++) {
        final t = terminalOf(unwrap: true);
        t.terminal.write(whole.substring(0, cut));
        t.terminal.write(whole.substring(cut));
        expect(t.osc, ['52;c;${b64('split')}'], reason: 'cut at $cut');
        expect(screen(t.terminal), 'ab', reason: 'cut at $cut');
      }
    });

    test('CAN gives the wrapper up: nothing of it is carried out or shown', () {
      final t = terminalOf(unwrap: true);
      t.terminal.write('\x1bPtmux;\x1b\x1b]52;c;${b64('no')}\x18ok');
      expect(t.osc, isEmpty);
      expect(screen(t.terminal), 'ok');
    });

    test('another string for the terminal (not tmux;) is dropped as before', () {
      final t = terminalOf(unwrap: true);
      t.terminal.write('\x1bP+q544e\x1b\\ok');
      expect(t.osc, isEmpty);
      expect(screen(t.terminal), 'ok');
    });
  });

  group("in a session's own terminal (not unwrapped)", () {
    test('a wrapped copy shows nothing of itself on the screen', () {
      final t = terminalOf();
      t.terminal.write('before ${wrapped('\x1b]52;c;${b64('secret')}\x07')}after');
      expect(screen(t.terminal), 'before after');
      expect(screen(t.terminal), isNot(contains(b64('secret'))));
    });

    test('a wrapped copy ended by ST shows nothing of itself either', () {
      final t = terminalOf();
      t.terminal.write('before ${wrapped('\x1b]52;c;${b64('secret')}\x1b\\')}after');
      expect(screen(t.terminal), 'before after');
    });

    test('ESC ESC begins the code with the second ESC, as in xterm', () {
      final t = terminalOf();
      t.terminal.write('a\x1b\x1b[31mb');
      expect(screen(t.terminal), 'ab');
      expect(t.terminal.buffer.lines[0].getForeground(1), isNot(t.terminal.buffer.lines[0].getForeground(0)));
    });
  });
}
