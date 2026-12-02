// What passes between the main window and a terminal window: what was typed
// goes back as what the person did, a terminal's screen is rebuilt cell for
// cell with what its program set (a full-screen program's screen over the
// main one, the mouse it reads), and its look arrives as it was.
import 'dart:convert';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/terminal_windows/terminal_window_protocol.dart';

Terminal _term([int c = 30, int r = 5]) => Terminal(maxLines: 1000)..resize(c, r);

void main() {
  test('what was typed goes back as what the person did, and types the same into another terminal', () {
    const all = <TerminalTyped>[
      TypedText('ls -la\r'),
      TypedPaste('echo one\necho two'),
      TypedChar(0x63, ctrl: true),
      TypedKey(TerminalKey.arrowUp, shift: true, altIsMeta: true, character: 'x'),
      TypedKey(TerminalKey.f5),
    ];
    for (final t in all) {
      final back = decodeTyped(jsonDecode(jsonEncode(encodeTyped(t))));
      expect(back, isNotNull, reason: '$t');
      // The same bytes come out of a terminal in the same modes.
      final a = _term(), b = _term();
      a.write('\x1b[?1h\x1b[?2004h');
      b.write('\x1b[?1h\x1b[?2004h');
      final outA = StringBuffer(), outB = StringBuffer();
      a.onOutput = outA.write;
      b.onOutput = outB.write;
      t.typeInto(a);
      back!.typeInto(b);
      expect(outB.toString(), outA.toString(), reason: '$t');
    }
    expect(decodeTyped({'k': 'key', 'key': 'noSuchKey'}), isNull);
    expect(decodeTyped('text'), isNull);
  });

  test('a screen is rebuilt as it stands: text, colours, the cursor and the modes keys and the mouse follow', () {
    final t = _term();
    t.write('plain \x1b[1;31mred bold\x1b[0m\r\nsecond');
    t.write('\x1b[?1h\x1b[?2004h\x1b[?1002h\x1b[?1006h');
    final m = _term()..write(terminalWindowSnapshot(t));
    expect(m.buffer.getText(), t.buffer.getText());
    expect((m.buffer.cursorX, m.buffer.cursorY), (t.buffer.cursorX, t.buffer.cursorY));
    final line = m.buffer.lines[m.buffer.scrollBack];
    expect(line.getForeground(6), t.buffer.lines[t.buffer.scrollBack].getForeground(6));
    expect(m.cursorKeysMode, isTrue);
    expect(m.bracketedPasteMode, isTrue);
    expect(m.mouseMode, MouseMode.upDownScrollDrag);
    expect(m.mouseReportMode, MouseReportMode.sgr);
  });

  test('a full-screen program\'s screen comes with the main screen under it, which shows again when it ends', () {
    final t = _term();
    for (var i = 0; i < 12; i++) {
      t.write('history $i\r\n');
    }
    t.write('\$ vim');
    t.write('\x1b[?1049h\x1b[H\x1b[2Jvim screen');
    final m = _term()..write(terminalWindowSnapshot(t));
    expect(m.isUsingAltBuffer, isTrue);
    expect(m.buffer.getText(), contains('vim screen'));
    // The program ends: both show the main screen as it was, scrollback too.
    t.write('\x1b[?1049l');
    m.write('\x1b[?1049l');
    expect(m.isUsingAltBuffer, isFalse);
    expect(m.buffer.getText().trim(), t.buffer.getText().trim());
    expect(m.buffer.getText(), contains('history 0'));
    expect((m.buffer.cursorX, m.buffer.cursorY), (t.buffer.cursorX, t.buffer.cursorY));
  });

  test('a terminal\'s colours and look arrive as they were', () {
    const theme = TerminalThemes.whiteOnBlack;
    final back = decodeTerminalTheme(encodeTerminalTheme(theme))!;
    expect(encodeTerminalTheme(back), encodeTerminalTheme(theme));
    expect(back.background, theme.background);
    expect(decodeTerminalTheme(const [1, 2, 3]), isNull);

    const look = TermWindowLook(
      fontSize: 17,
      fontFamily: 'Fira Code',
      fontFallback: ['Symbols'],
      ligatures: true,
      cursor: 'verticalBar',
      cursorBlink: true,
      margin: 8,
      copyOnSelect: false,
      rightClickPaste: false,
      middleClickPaste: true,
      dangerGuard: false,
      altIsMeta: true,
      scrollback: 2000,
      shortcuts: '{"paste":{"keyId":1}}',
    );
    final read = TermWindowLook.fromJson(jsonDecode(jsonEncode(look.toJson())));
    expect(jsonEncode(read.toJson()), jsonEncode(look.toJson()));
    expect(read.cursorType, TerminalCursorType.verticalBar);
    expect(read.style.fontFamily, 'Fira Code');
    // What cannot be read is the default.
    expect(TermWindowLook.fromJson('nonsense').fontSize, 14);
    expect(const Color(0xFF000000), isNot(back.foreground));
  });

  test('a window\'s state and a terminal\'s pieces read back as written; what is not one is dropped', () {
    const state = TermWindowState(
      tabs: [
        TermWindowTab(id: 't1', label: 'web-01', tree: {'type': 'leaf', 'id': 'l1', 'sessionIds': ['s1'], 'activeIndex': 0}),
      ],
      sessions: {'s1': TermWindowSession(id: 's1', label: 'web-01', status: TermWindowStatus.connecting, theme: [1, 2])},
      locked: true,
    );
    final back = TermWindowState.fromJson(jsonDecode(jsonEncode(state.toJson())));
    expect(back.tabs.single.id, 't1');
    expect(back.sessions['s1']!.status, TermWindowStatus.connecting);
    expect(back.sessions['s1']!.theme, [1, 2]);
    expect(back.locked, isTrue);
    expect(TermWindowState.fromJson({'tabs': ['x', 3], 'sessions': [null]}).tabs, isEmpty);
    expect(TermWindowOutput.fromJson({'s': 's1', 'd': 'x'}), isNull);
    expect(TermWindowAttach.fromJson({'s': 's1'}), isNull);
    expect(TermWindowHost.fromJson({'id': 'h', 'label': 'a', 'telnet': true})!.unencrypted, isTrue);
  });
}
