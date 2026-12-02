// The terminal widget's own paste (its PasteTextIntent, on Ctrl+V or Cmd+V
// where whoever shows it keeps the widget's keys, and wherever a paste is
// asked of it): with nothing on the clipboard, or nothing the system lets
// the app read, it sends nothing. It sent an empty bracketed paste, which a
// program can take for an image paste (Claude Code looks for an image on its
// own clipboard then), and never the key in its place.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? clipboard;
  late List<String> sent;
  late Terminal terminal;

  Future<void> pump(WidgetTester tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return clipboard == null ? null : <String, Object?>{'text': clipboard};
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    sent = [];
    terminal = Terminal()..onOutput = sent.add;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: TerminalView(terminal, autofocus: true))));
    await tester.pump();
    // The program asked for bracketed paste.
    terminal.write('\x1b[?2004h');
    await tester.pump();
  }

  Future<void> pasteByKeys(WidgetTester tester, LogicalKeyboardKey modifier) async {
    await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(modifier);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  for (final (platform, modifier) in [
    (TargetPlatform.android, LogicalKeyboardKey.controlLeft),
    (TargetPlatform.iOS, LogicalKeyboardKey.metaLeft),
  ]) {
    testWidgets('${modifier == LogicalKeyboardKey.metaLeft ? 'Cmd' : 'Ctrl'}+V on ${platform.name}: the text in '
        'brackets; nothing for no text, an empty clipboard or only control characters', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      await pump(tester);
      clipboard = 'uptime';
      await pasteByKeys(tester, modifier);
      expect(sent, ['\x1b[200~uptime\x1b[201~']);
      sent.clear();
      for (final nothing in [null, '', '\x16\x1b']) {
        clipboard = nothing;
        await pasteByKeys(tester, modifier);
        expect(sent, isEmpty, reason: 'the clipboard held ${nothing?.codeUnits}');
      }
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('a paste asked of the terminal with nothing to paste sends nothing', (tester) async {
    await pump(tester);
    clipboard = '';
    final at = FocusManager.instance.primaryFocus!.context!;
    Actions.invoke(at, const PasteTextIntent(SelectionChangedCause.toolbar));
    await tester.pump();
    expect(sent, isEmpty);
    terminal.paste('');
    expect(sent, isEmpty, reason: 'Terminal.paste of nothing sends no empty brackets');
  });
}
