// Remote screens on a computer: while the picture has the keyboard it also
// holds a hidden text input. Keys go as key events, and a key handled as one
// never reaches a text input; text that comes only through the system's text
// input (an input method's commit, Windows' text suggestions, Unicode another
// program types: key presses Windows gives no character) is typed on the
// remote from there. Without it such keys went nowhere while a terminal,
// which types by the key itself, went on typing. A phone's view keeps its own
// soft keyboard.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/screens/view/screen_controller.dart';
import 'package:zestssh/features/screens/view/screen_view.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';

import 'screen_view_fixture.dart';

void main() {
  /// The picture as a computer's tab has it ([catchText]), with a text field
  /// beside it (the toolbar's Send text, a question's field).
  Future<void> pump(WidgetTester tester, ScreenController c, {bool catchText = true}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 400);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: Column(children: [
        const SizedBox(height: 40, child: TextField(key: ValueKey('a-field'))),
        Expanded(child: ScreenView(controller: c, catchText: catchText)),
      ])),
    ));
    await tester.pump();
  }

  /// The hidden text input's value as an input method leaves it: [text]
  /// after the two spaces it holds, composing [composing] of it.
  void enter(WidgetTester tester, String text, {TextRange composing = TextRange.empty}) {
    final value = '  $text';
    tester.testTextInput.updateEditingValue(TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
      composing: composing,
    ));
  }

  testWidgets('a key press with no character, then its text through the text input: typed once', (tester) async {
    final rig = await ScreenRig.connect(tester);
    await pump(tester, rig.controller);
    expect(tester.testTextInput.hasAnyClients, isTrue, reason: 'the picture holds a text input');
    // As Windows gives a key whose character its text service took: the key
    // press with no character (nothing to send as a key)...
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyE, platform: 'windows', character: '');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyE, platform: 'windows');
    expect(rig.takeKeys(), isEmpty);
    // ...and its text through the text input.
    enter(tester, 'é');
    await tester.pump();
    expect(rig.takeKeys(), [(0xe9, 0, true), (0xe9, 0, false)]);
  });

  testWidgets('a key with its character goes as a key, once, and nothing comes through the text input',
      (tester) async {
    final rig = await ScreenRig.connect(tester);
    await pump(tester, rig.controller);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA, platform: 'windows');
    expect(rig.takeKeys(), [(0x61, 0x1e, true), (0x61, 0x1e, false)]);
    expect(tester.testTextInput.editingState?['text'], '  ', reason: 'the text input took nothing');
  });

  testWidgets("an input method's composition: only what it commits is typed", (tester) async {
    final rig = await ScreenRig.connect(tester);
    await pump(tester, rig.controller);
    enter(tester, 'ni', composing: const TextRange(start: 2, end: 4));
    await tester.pump();
    enter(tester, 'nihao', composing: const TextRange(start: 2, end: 7));
    await tester.pump();
    expect(rig.takeKeys(), isEmpty, reason: 'nothing while it composes');
    enter(tester, '你好');
    await tester.pump();
    expect(rig.takeKeys(), [
      (0x01004f60, 0, true), (0x01004f60, 0, false),
      (0x0100597d, 0, true), (0x0100597d, 0, false),
    ]);
    // A composition given up types nothing.
    enter(tester, 'xie', composing: const TextRange(start: 2, end: 5));
    await tester.pump();
    enter(tester, '');
    await tester.pump();
    expect(rig.takeKeys(), isEmpty);
  });

  testWidgets('a text field taking the keyboard has its own text input; back on the picture, the picture holds it',
      (tester) async {
    final rig = await ScreenRig.connect(tester);
    await pump(tester, rig.controller);
    await tester.tap(find.byKey(const ValueKey('a-field')));
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('a-field')), 'typed here');
    await tester.pump();
    expect(rig.takeKeys(), isEmpty, reason: "the field's text is the field's");
    await tester.tapAt(tester.getCenter(find.byType(ScreenView)));
    await tester.pump();
    rig.takePointers();
    enter(tester, 'x');
    await tester.pump();
    expect(rig.takeKeys(), [(0x78, 0, true), (0x78, 0, false)]);
  });

  testWidgets("a phone's view holds no text input of its own (its soft keyboard is the bar's)", (tester) async {
    final rig = await ScreenRig.connect(tester);
    await pump(tester, rig.controller, catchText: false);
    expect(tester.testTextInput.hasAnyClients, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    expect(rig.takeKeys(), [(0x61, 0x1e, true), (0x61, 0x1e, false)]);
  });
}
