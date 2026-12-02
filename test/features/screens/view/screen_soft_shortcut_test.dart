// Remote screens: a shortcut typed on the on-screen keyboard (a modifier held on the key bar, then a
// letter), as it reaches the engine. An RDP session gets the letter's US scancode, which Windows
// takes as the key; a VNC session gets the keysym, as it did. And the key bar gone lets go of what
// it held.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_native/screen.dart';
import 'package:zest_native/screen_testing.dart';
import 'package:zestssh/features/screens/phone/screen_key_bar.dart';
import 'package:zestssh/features/screens/view/screen_controller.dart';
import 'package:zestssh/features/screens/view/screen_keyboard.dart';
import 'package:zestssh/features/screens/view/screen_soft_keyboard.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';

import 'screen_view_fixture.dart';

Future<(FakeScreenSession, ScreenController)> _connect(WidgetTester tester, ScreenConnectOptions options) async {
  final native = FakeScreenNative();
  final session = ScreenSession.open(options, native: native);
  final engine = native.sessions.single;
  engine.connect(width: 800, height: 500);
  await tester.pump();
  final controller = ScreenController(session, decodeTile: syncDecode);
  addTearDown(() {
    controller.dispose();
    session.close();
  });
  await tester.pump();
  return (engine, controller);
}

TextEditingValue _typed(String t) => TextEditingValue(text: '  $t', selection: TextSelection.collapsed(offset: t.length + 2));

void main() {
  testWidgets('RDP: Ctrl held on the key bar and c on the on-screen keyboard reach the engine as the Ctrl key and the '
      'C key (scancodes), not as a Unicode character', (tester) async {
    final (engine, c) = await _connect(tester, const ScreenConnectOptions.rdp());
    final soft = ScreenSoftKeyboard(c.keyboard);
    c.keyboard.latched.value = {ScreenModifier.ctrl};
    soft.updateEditingValue(_typed('c'));
    expect(engine.keys, [(0xffe3, 0x1d, true), (0x63, 0x2e, true), (0x63, 0x2e, false), (0xffe3, 0x1d, false)]);
    engine.keys.clear();
    // Plain text stays text: no scancode, so the engine sends the character itself.
    c.keyboard.latched.value = const {};
    soft.updateEditingValue(_typed('c'));
    expect(engine.keys, [(0x63, 0, true), (0x63, 0, false)]);
  });

  testWidgets('VNC: the same shortcut goes as keysyms, as it did', (tester) async {
    final (engine, c) = await _connect(tester, const ScreenConnectOptions.vnc());
    final soft = ScreenSoftKeyboard(c.keyboard);
    c.keyboard.latched.value = {ScreenModifier.ctrl};
    soft.updateEditingValue(_typed('c'));
    expect(engine.keys, [(0xffe3, 0x1d, true), (0x63, 0, true), (0x63, 0, false), (0xffe3, 0x1d, false)]);
  });

  testWidgets('the key bar put away lets go of the modifier it held: what is typed next goes without it',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final (engine, c) = await _connect(tester, const ScreenConnectOptions.vnc());
    Widget app({required bool bar}) => ProviderScope(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: Scaffold(body: bar ? ScreenKeyBar(keyboard: c.keyboard) : const SizedBox()),
          ),
        );
    await tester.pumpWidget(app(bar: true));
    await tester.pump();
    // Held for one key, and held until tapped again: both go with the bar.
    await tester.tap(find.byKey(const ValueKey('screen-key-ctrl')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('screen-key-alt')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('screen-key-alt')));
    await tester.pump();
    expect(c.keyboard.latched.value, {ScreenModifier.ctrl, ScreenModifier.alt});
    engine.keys.clear();

    await tester.pumpWidget(app(bar: false));
    await tester.pump();
    expect(c.keyboard.latched.value, isEmpty);
    // Send text's first character, and a hardware key.
    c.keyboard.typeText('password');
    expect(engine.keys.where((k) => k.$1 == 0xffe3 || k.$1 == 0xffe9), isEmpty, reason: 'neither Ctrl nor Alt goes');
    expect(engine.keys.first, (0x70, 0, true));
    engine.keys.clear();
    c.keyboard.handle(const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.keyA, logicalKey: LogicalKeyboardKey.keyA, character: 'a', timeStamp: Duration.zero));
    expect(engine.keys, [(0x61, 0x1e, true)]);
    await tester.pumpWidget(const SizedBox());
  });
}
