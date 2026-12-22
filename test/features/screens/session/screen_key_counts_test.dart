// Remote screens: the keys a session's views took are counted, and said in
// its connection log as it ends, as numbers only, never which keys: key
// presses that reached the picture, the ones with no character and no named
// key (nothing to send), the ones sent, and characters typed from the
// system's text input. So a report of keys that reached nothing says where
// they stopped.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zest_native/screen.dart';
import 'package:zest_native/screen_testing.dart';
import 'package:zestssh/features/screens/session/screen_key_counts.dart';
import 'package:zestssh/features/screens/session/screen_shell_service.dart';
import 'package:zestssh/features/screens/session/screen_target.dart';
import 'package:zestssh/features/screens/view/screen_keyboard.dart';

class _Trust implements ScreenTrust {
  @override
  Future<String?> pinned() async => null;
  @override
  Future<bool> ask(ScreenCertificate presented, {String? previous}) async => true;
  @override
  Future<void> remember(ScreenCertificate cert) async {}
}

void main() {
  test('the keys are counted, never what they were', () {
    final counts = ScreenKeyCounts();
    final sent = <(int, int, bool)>[];
    final k = ScreenKeyboard((ks, sc, down) => sent.add((ks, sc, down)))..counts = counts;
    k.handle(const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.keyH, logicalKey: LogicalKeyboardKey.keyH, character: 'h', timeStamp: Duration.zero));
    k.handle(const KeyUpEvent(physicalKey: PhysicalKeyboardKey.keyH, logicalKey: LogicalKeyboardKey.keyH, timeStamp: Duration.zero));
    // A key press with no character and no named key: nothing to send.
    k.handle(const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.keyE, logicalKey: LogicalKeyboardKey.keyE, timeStamp: Duration.zero));
    expect((counts.pressed, counts.unsendable, counts.sent), (2, 1, 1));
    expect(counts.line, 'screen: Keys: 2 pressed on the picture, 1 with no character or key to send, 1 sent; '
        '0 characters typed from text input');
  });

  testWidgets("the session's connection log says the counts as it ends", (tester) async {
    final native = FakeScreenNative();
    final log = <String>[];
    final toServer = StreamController<List<int>>();
    final fromServer = StreamController<Uint8List>();
    toServer.stream.listen((_) {});
    addTearDown(() {
      unawaited(toServer.close());
      unawaited(fromServer.close());
    });
    final shell = ScreenShellService(
      target: const DirectTlsTarget('192.0.2.30', 5900),
      trust: _Trust(),
      native: native,
      inTeam: false,
      onLog: log.add,
      openDirect: (_, _) async => ScreenChannel(fromServer.stream, toServer.sink),
    );
    final connecting = shell.connect();
    for (var i = 0; i < 5; i++) {
      await tester.pump();
      if (native.sessions.isNotEmpty) break;
    }
    native.sessions.single.connect(width: 800, height: 500);
    await tester.pump();
    await connecting;
    shell.keyCounts
      ..pressed = 5
      ..unsendable = 2
      ..sent = 3
      ..typedAsText = 2;
    await shell.disconnect();
    await tester.pump();
    expect(log, contains('screen: Keys: 5 pressed on the picture, 2 with no character or key to send, 3 sent; '
        '2 characters typed from text input'));
  });
}
