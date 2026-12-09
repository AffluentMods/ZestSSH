import 'dart:ui' show Locale;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/services/starting_window.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('StartingWindow.words: the steps in the language the person chose', () {
    test('a chosen language', () {
      final de = StartingWindow.words('de');
      expect(de.startingOpeningData, lookupAppLocalizations(const Locale('de')).startingOpeningData);
      expect(de.startingOpeningData, isNot(lookupAppLocalizations(const Locale('en')).startingOpeningData));
    });

    test('a language this version does not have: never a failure, the start goes on', () {
      expect(() => StartingWindow.words('xx'), returnsNormally);
      expect(StartingWindow.words('xx').startingReadingSettings, isNotEmpty);
    });

    test("none chosen: the system's", () {
      expect(StartingWindow.words(null).startingReadingSettings, isNotEmpty);
      expect(StartingWindow.words('').startingReadingSettings, isNotEmpty);
    });
  });

  test('a step and done never fail, with or without the window (a test has none)', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('zestssh/starting'), (call) async {
      calls.add(call);
      throw PlatformException(code: 'gone');
    });
    StartingWindow.step('Opening your data');
    StartingWindow.done();
    await Future<void>.delayed(Duration.zero);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('zestssh/starting'), null);
    StartingWindow.step('Opening your data');
    await Future<void>.delayed(Duration.zero);
  });
}
