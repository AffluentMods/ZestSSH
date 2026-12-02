// The iPhone and iPad app declares no background mode it does not use. It
// declared "fetch" and nothing handled a background fetch, a question App
// Review asks (platform parity audit, November 2026). The little time the app
// takes as it leaves (lib/services/background_grace.dart) is
// beginBackgroundTask, which needs no mode.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  String read(String path) => File(path).readAsStringSync().replaceAll('\r\n', '\n');

  List<String> declaredModes(String plist) {
    final modes =
        RegExp(r'<key>UIBackgroundModes</key>\s*<array>(.*?)</array>', dotAll: true).firstMatch(plist)?.group(1) ?? '';
    return [for (final m in RegExp(r'<string>(.*?)</string>').allMatches(modes)) m.group(1)!];
  }

  test('Info.plist declares no background mode: nothing in the app handles one', () {
    final plist = read('ios/Runner/Info.plist');
    expect(declaredModes(plist), isEmpty,
        reason: 'A mode declared needs what handles it in ios/Runner, and a line here saying what that is.');
    final delegate = read('ios/Runner/AppDelegate.swift');
    expect(delegate, isNot(contains('performFetchWithCompletionHandler')));
    expect(delegate, isNot(contains('BGTaskScheduler')));
    // What the grace time is: a task begun as the app leaves, no mode needed.
    expect(delegate, contains('beginBackgroundTask'));
  });
}
