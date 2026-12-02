// Remote screens: keys reach a real VNC server (x11vnc, TigerVNC) and the
// program on its desktop, through the Rust engine and the keyboard the app's
// view hands every key to (ScreenController.keyboard), as a computer's
// keyboard and a phone's soft keyboard give them.
//
// Runs only when ZESTSSH_TEST_KEYS_VNC names a server as host:port, reached
// directly with no password, whose desktop has a terminal in front writing
// every byte it gets, in hex, to a file that ZESTSSH_TEST_KEYS_TYPED prints
// (a shell command), and ZESTSSH_TEST_KEYS_CLEAR empties: tool/vnc_keys_lab.sh
// in WSL (x11vnc of this Ubuntu, of 24.04 or 22.04, or TigerVNC's Xvnc):
//
//   wsl -d Ubuntu -u root -e bash tool/vnc_keys_lab.sh x11vnc "-nopw -nolookup" us
//   ZESTSSH_TEST_KEYS_VNC=<wsl hostname -I>:5920
//   ZESTSSH_TEST_KEYS_TYPED="wsl -d Ubuntu -u root -e bash tool/vnc_keys_lab.sh typed"
//   ZESTSSH_TEST_KEYS_CLEAR="wsl -d Ubuntu -u root -e bash tool/vnc_keys_lab.sh clear"
//   flutter test test/native/vnc_keys_real_test.dart
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zest_native/screen.dart';
import 'package:zestssh/features/screens/model/screen_options.dart';
import 'package:zestssh/features/screens/session/screen_shell_service.dart';
import 'package:zestssh/features/screens/view/screen_controller.dart';
import 'package:zestssh/features/screens/view/screen_soft_keyboard.dart';

class _NoTrust implements ScreenTrust {
  @override
  Future<String?> pinned() async => null;
  @override
  Future<bool> ask(ScreenCertificate presented, {String? previous}) async => false;
  @override
  Future<void> remember(ScreenCertificate cert) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final server = env['ZESTSSH_TEST_KEYS_VNC'];
  final typedCommand = env['ZESTSSH_TEST_KEYS_TYPED'];
  final clearCommand = env['ZESTSSH_TEST_KEYS_CLEAR'];
  final skip = server == null || typedCommand == null || clearCommand == null
      ? 'ZESTSSH_TEST_KEYS_VNC, ZESTSSH_TEST_KEYS_TYPED and ZESTSSH_TEST_KEYS_CLEAR are not set'
      : null;

  Future<String> shell(String command) async {
    final r = await Process.run(Platform.isWindows ? 'cmd' : 'sh', [Platform.isWindows ? '/c' : '-c', command]);
    return '${r.stdout}';
  }

  /// The bytes the terminal on the remote got (hex), once they stop changing.
  Future<String> typed() async {
    var last = '';
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final now = (await shell(typedCommand!)).replaceAll(RegExp(r'[\s\x00]+'), ' ').trim();
      if (now == last && now.isNotEmpty) return now;
      last = now;
    }
    return last;
  }

  Future<ScreenController> connect() async {
    await shell(clearCommand!);
    final (host, port) = (server!.split(':').first, int.parse(server.split(':').last));
    final session = await ScreenSession.connectTrusting(
      ScreenConnectOptions.vnc(encodings: screenEncodingsFor(ScreenQuality.auto)),
      openChannel: () => openDirectScreenSocket(host, port, const Duration(seconds: 5)),
      trust: _NoTrust(),
    );
    final c = ScreenController(session);
    addTearDown(() {
      c.dispose();
      session.close();
    });
    // As a person types: once the picture is there.
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    return c;
  }

  // Key events as a computer's keyboard gives them (Windows: the character
  // with Shift applied, none with Ctrl).
  void down(ScreenController c, PhysicalKeyboardKey p, LogicalKeyboardKey l, [String? ch]) =>
      c.keyboard.handle(KeyDownEvent(physicalKey: p, logicalKey: l, character: ch, timeStamp: Duration.zero));
  void up(ScreenController c, PhysicalKeyboardKey p, LogicalKeyboardKey l) =>
      c.keyboard.handle(KeyUpEvent(physicalKey: p, logicalKey: l, timeStamp: Duration.zero));
  void tap(ScreenController c, PhysicalKeyboardKey p, LogicalKeyboardKey l, [String? ch]) {
    down(c, p, l, ch);
    up(c, p, l);
  }

  test('a hardware keyboard: letters, Shift, digits, Space, BackSpace, Tab, an arrow, Ctrl+C and Enter arrive',
      () async {
    final c = await connect();
    tap(c, PhysicalKeyboardKey.keyH, LogicalKeyboardKey.keyH, 'h');
    tap(c, PhysicalKeyboardKey.keyI, LogicalKeyboardKey.keyI, 'i');
    down(c, PhysicalKeyboardKey.shiftLeft, LogicalKeyboardKey.shiftLeft);
    tap(c, PhysicalKeyboardKey.keyA, LogicalKeyboardKey.keyA, 'A');
    tap(c, PhysicalKeyboardKey.digit1, LogicalKeyboardKey.digit1, '!');
    up(c, PhysicalKeyboardKey.shiftLeft, LogicalKeyboardKey.shiftLeft);
    tap(c, PhysicalKeyboardKey.digit7, LogicalKeyboardKey.digit7, '7');
    tap(c, PhysicalKeyboardKey.space, LogicalKeyboardKey.space, ' ');
    tap(c, PhysicalKeyboardKey.backspace, LogicalKeyboardKey.backspace);
    tap(c, PhysicalKeyboardKey.tab, LogicalKeyboardKey.tab);
    tap(c, PhysicalKeyboardKey.arrowUp, LogicalKeyboardKey.arrowUp);
    down(c, PhysicalKeyboardKey.controlLeft, LogicalKeyboardKey.controlLeft);
    tap(c, PhysicalKeyboardKey.keyC, LogicalKeyboardKey.keyC);
    up(c, PhysicalKeyboardKey.controlLeft, LogicalKeyboardKey.controlLeft);
    tap(c, PhysicalKeyboardKey.enter, LogicalKeyboardKey.enter);
    final got = await typed();
    // ignore: avoid_print
    print('hardware keyboard typed: $got');
    // h i A ! 7 space DEL TAB ESC [ A ^C CR
    expect(got, '68 69 41 21 37 20 7f 09 1b 5b 41 03 0d');
  }, skip: skip);

  test('with the clipboard shared, as the picture taking the keyboard sends it: the keys still arrive', () async {
    final c = await connect();
    c.session.shareClipboard(on: true);
    c.session.sendClipboard('kept here: héllo, 世界\nsecond line');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    tap(c, PhysicalKeyboardKey.keyH, LogicalKeyboardKey.keyH, 'h');
    tap(c, PhysicalKeyboardKey.keyI, LogicalKeyboardKey.keyI, 'i');
    tap(c, PhysicalKeyboardKey.enter, LogicalKeyboardKey.enter);
    final got = await typed();
    // ignore: avoid_print
    print('after the clipboard typed: $got');
    expect(got, '68 69 0d');
  }, skip: skip);

  test('the number pad: digits, operators, the decimal point and its Enter arrive, Num Lock on', () async {
    final c = await connect();
    // As Windows gives them with Num Lock on: the keypad's own logical keys, each with its character.
    tap(c, PhysicalKeyboardKey.numpad1, LogicalKeyboardKey.numpad1, '1');
    tap(c, PhysicalKeyboardKey.numpad2, LogicalKeyboardKey.numpad2, '2');
    tap(c, PhysicalKeyboardKey.numpadAdd, LogicalKeyboardKey.numpadAdd, '+');
    tap(c, PhysicalKeyboardKey.numpadSubtract, LogicalKeyboardKey.numpadSubtract, '-');
    tap(c, PhysicalKeyboardKey.numpadMultiply, LogicalKeyboardKey.numpadMultiply, '*');
    tap(c, PhysicalKeyboardKey.numpadDivide, LogicalKeyboardKey.numpadDivide, '/');
    tap(c, PhysicalKeyboardKey.numpadDecimal, LogicalKeyboardKey.numpadDecimal, '.');
    tap(c, PhysicalKeyboardKey.numpad0, LogicalKeyboardKey.numpad0, '0');
    tap(c, PhysicalKeyboardKey.numpadEnter, LogicalKeyboardKey.numpadEnter);
    final got = await typed();
    // ignore: avoid_print
    print('number pad typed: $got');
    // 1 2 + - * / . 0 CR
    expect(got, '31 32 2b 2d 2a 2f 2e 30 0d');
  }, skip: skip);

  test("a phone's soft keyboard: text, BackSpace and Enter arrive", () async {
    final c = await connect();
    final soft = ScreenSoftKeyboard(c.keyboard);
    soft.updateEditingValue(const TextEditingValue(text: '  Hi!', selection: TextSelection.collapsed(offset: 5)));
    soft.updateEditingValue(const TextEditingValue(text: ' ', selection: TextSelection.collapsed(offset: 1)));
    soft.updateEditingValue(const TextEditingValue(text: '  \n', selection: TextSelection.collapsed(offset: 3)));
    final got = await typed();
    // ignore: avoid_print
    print('soft keyboard typed: $got');
    expect(got, '48 69 21 7f 0d');
  }, skip: skip);
}
