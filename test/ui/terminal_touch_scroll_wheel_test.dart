import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

/// A finger's swipe in a full-screen program that reads the mouse (Claude
/// Code's chat, which turns on modes 1000 and 1006, its "scroll" setting, or
/// 1000, 1002, 1003 and 1006) reaches it as the wheel, so its chat scrolls;
/// in one that reads no mouse it is the arrow keys, as a terminal does
/// (less, man). A report from an iPad: Claude Code's chat would not scroll
/// with a finger, only with Page Up and Page Down.
void main() {
  Future<List<String>> swipe(WidgetTester tester, String modes, {double dy = 120}) async {
    final terminal = Terminal(maxLines: 1000);
    final sent = <String>[];
    terminal.onOutput = sent.add;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SizedBox(width: 800, height: 600, child: TerminalView(terminal))),
    ));
    // The program's screen: the alternate one, and the modes it asks for.
    terminal.write('\x1b[?1049h$modes');
    for (var i = 0; i < 40; i++) {
      terminal.write('line $i\r\n');
    }
    await tester.pump();
    final gesture = await tester.startGesture(const Offset(400, 300), kind: PointerDeviceKind.touch);
    for (var i = 0; i < 12; i++) {
      await gesture.moveBy(Offset(0, dy / 12));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    return sent;
  }

  testWidgets("a finger's swipe down in Claude Code's chat (modes 1000 and 1006) is the wheel up, in SGR", (tester) async {
    final sent = await swipe(tester, '\x1b[?1000h\x1b[?1006h');
    expect(sent.where((s) => s.startsWith('\x1b[<64;')), isNotEmpty, reason: 'wheel up reports: $sent');
    expect(sent.where((s) => s == '\x1b[A' || s == '\x1bOA'), isEmpty, reason: 'no arrow keys: they would walk its prompt history');
  });

  testWidgets('the same with its full mouse (1000, 1002, 1003, 1006)', (tester) async {
    final sent = await swipe(tester, '\x1b[?1000h\x1b[?1002h\x1b[?1003h\x1b[?1006h');
    expect(sent.where((s) => s.startsWith('\x1b[<64;')), isNotEmpty, reason: '$sent');
  });

  testWidgets('a swipe up is the wheel down', (tester) async {
    final sent = await swipe(tester, '\x1b[?1000h\x1b[?1006h', dy: -120);
    expect(sent.where((s) => s.startsWith('\x1b[<65;')), isNotEmpty, reason: '$sent');
  });
}
