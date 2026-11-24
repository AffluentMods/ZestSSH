// Deleting and typing on an iPad (a report, 23 November 2026: "how can you
// speed up the back key or delete button", and "why do I have to hit that
// keyboard key once in order to type anything").
//
// - The on-screen keyboard's delete: each update of the hidden field sent one
//   backspace however much it took, so when iOS, its delete key held, goes
//   from letters to whole words, the remote lost one letter a step.
// - The row's keys that repeat (the arrows, DEL now too) waited for a long
//   press and 400 ms more, then went every 80 ms.
// - A hardware keyboard on iOS: its letters reach only the input view that is
//   the first responder, which only showing the input makes it; the terminal
//   did not show it once a hardware keyboard was typed on, so the letters went
//   nowhere until the keyboard key was tapped.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/ui/screens/terminal/widgets/terminal_soft_keyboard.dart';

void main() {
  group('the on-screen keyboard\'s delete', () {
    Future<(Terminal, List<String>)> pumpTerminal(WidgetTester tester, {bool keyboardOnTap = true}) async {
      final terminal = Terminal();
      final sent = <String>[];
      terminal.onOutput = sent.add;
      final focus = FocusNode();
      addTearDown(focus.dispose);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: TerminalView(terminal, focusNode: focus, deleteDetection: true, keyboardOnTap: keyboardOnTap),
        ),
      ));
      focus.requestFocus();
      await tester.pump();
      return (terminal, sent);
    }

    testWidgets('a delete that takes several characters (a word, as iOS takes while its key is held) is as many '
        'backspaces', (tester) async {
      final (_, sent) = await pumpTerminal(tester);
      final start = tester.testTextInput.editingState!['text'] as String;
      expect(start.trim(), isEmpty, reason: 'the field holds spaces only');
      expect(start.length, greaterThan(2), reason: 'room for a word to be taken');

      // One letter.
      tester.testTextInput.updateEditingValue(TextEditingValue(
          text: start.substring(1), selection: TextSelection.collapsed(offset: start.length - 1)));
      await tester.pump();
      expect(sent, ['\x7f']);

      // A word: all the field holds.
      sent.clear();
      tester.testTextInput
          .updateEditingValue(const TextEditingValue(text: '', selection: TextSelection.collapsed(offset: 0)));
      await tester.pump();
      expect(sent, List.filled(start.length, '\x7f'));
    });

    testWidgets('typing after the field\'s spaces is still the text typed', (tester) async {
      final (_, sent) = await pumpTerminal(tester);
      final start = tester.testTextInput.editingState!['text'] as String;
      tester.testTextInput.updateEditingValue(
          TextEditingValue(text: '${start}ls', selection: TextSelection.collapsed(offset: start.length + 2)));
      await tester.pump();
      expect(sent, ['ls']);
    });

    for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
      testWidgets('once a hardware keyboard is typed on, ${platform.name} '
          '${platform == TargetPlatform.iOS ? 'still shows the input (its letters come only so)' : 'leaves the on-screen keyboard down'}',
          (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await pumpTerminal(tester, keyboardOnTap: false);
        expect(tester.testTextInput.hasAnyClients, isTrue, reason: 'the input is connected on focus');
        expect(tester.testTextInput.isVisible, platform == TargetPlatform.iOS);
        debugDefaultTargetPlatformOverride = null;
      });
    }
  });

  group('the row\'s keys that repeat', () {
    Future<List<String>> pumpRow(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 1600);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({'soft_keyboard_scrollable_mode': false});
      final prefs = await SharedPreferences.getInstance();
      final sent = <String>[];
      await tester.pumpWidget(ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: Align(alignment: Alignment.bottomCenter, child: TerminalSoftKeyboard(onKey: sent.add)),
          ),
        ),
      ));
      await tester.pump();
      return sent;
    }

    testWidgets('DEL held repeats from ${TerminalSoftKeyboard.repeatDelay.inMilliseconds} ms, every '
        '${TerminalSoftKeyboard.repeatEvery.inMilliseconds} ms, until the finger lifts', (tester) async {
      final sent = await pumpRow(tester);
      final finger = await tester.startGesture(tester.getCenter(find.text('DEL')));
      await tester.pump(const Duration(milliseconds: 250));
      expect(sent, isEmpty, reason: 'not before its time');
      await tester.pump(const Duration(milliseconds: 50));
      expect(sent, ['\x1B[3~']);
      await tester.pump(const Duration(milliseconds: 100));
      expect(sent, List.filled(3, '\x1B[3~'));
      await finger.up();
      await tester.pump(const Duration(milliseconds: 500));
      expect(sent, hasLength(3), reason: 'it stopped when the finger lifted, and the lift sent nothing more');
    });

    testWidgets('a tap sends a key once', (tester) async {
      final sent = await pumpRow(tester);
      await tester.tap(find.text('DEL'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(sent, ['\x1B[3~']);
      sent.clear();
      await tester.tap(find.text('↑'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(sent, ['\x1B[A']);
    });

    testWidgets('a finger that moves off a key (the row scrolling) stops it repeating', (tester) async {
      final sent = await pumpRow(tester);
      final finger = await tester.startGesture(tester.getCenter(find.text('↑')));
      await tester.pump(const Duration(milliseconds: 320));
      final before = sent.length;
      expect(before, greaterThan(0));
      await finger.moveBy(const Offset(40, 0));
      await tester.pump(const Duration(milliseconds: 300));
      expect(sent.length, before);
      await finger.up();
      await tester.pump();
    });
  });
}
