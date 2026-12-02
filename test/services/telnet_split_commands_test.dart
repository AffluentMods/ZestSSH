import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/services/telnet_service.dart';

/// A Telnet command cut in two by a read.
///
/// The bytes of a host come as the network hands them over, and a read can
/// end anywhere: after the IAC that begins a command, after its verb, or in
/// the middle of a subnegotiation. Nothing was kept from one read to the
/// next, so the cut command was shown as text (a 255 and what followed) and
/// never answered, and the rest of a subnegotiation was printed into the
/// terminal. A command is now read to its end across reads. Commands of two
/// bytes that show nothing (NOP, Go Ahead) are not printed either.
void main() {
  const iac = 255, will = 251, wont = 252, doo = 253, dont = 254, sb = 250, se = 240;
  const echo = 1, naws = 31, ttype = 24;

  late ServerSocket server;
  late TelnetService telnet;
  late List<int> shown;
  late List<int> answered;

  setUp(() async {
    server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    answered = [];
    server.listen((s) => s.listen(answered.addAll, onError: (_) {}));
    telnet = TelnetService(host: '127.0.0.1', port: server.port);
    shown = [];
    telnet.stdout.listen(shown.addAll);
    await telnet.connect();
  });

  tearDown(() async {
    await telnet.disconnect();
    await server.close();
  });

  /// The host's bytes, each list a read of its own.
  Future<void> reads(List<List<int>> chunks) async {
    for (final chunk in chunks) {
      telnet.debugRead(Uint8List.fromList(chunk));
    }
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }

  List<int> text(String s) => s.codeUnits;

  test('a read that ends on IAC: the command is read with the next, answered, and nothing of it is shown', () async {
    await reads([
      [...text('login'), iac],
      [doo, echo, ...text(': ')],
    ]);
    expect(String.fromCharCodes(shown), 'login: ');
    expect(answered, [iac, wont, echo]);
  });

  test('a read that ends after the verb: the option comes with the next', () async {
    await reads([
      [...text('a'), iac, will],
      [echo, ...text('b')],
    ]);
    expect(String.fromCharCodes(shown), 'ab');
    expect(answered, [iac, dont, echo]);
  });

  test('a command that comes one byte to a read', () async {
    await reads([
      [iac],
      [doo],
      [naws],
      text('ok'),
    ]);
    expect(String.fromCharCodes(shown), 'ok');
    // The window size is taken: WILL NAWS, then the size (80 by 24).
    expect(answered, [iac, will, naws, iac, sb, naws, 0, 80, 0, 24, iac, se]);
  });

  test('a subnegotiation whose end is in the next read is not printed', () async {
    await reads([
      [...text('x'), iac, sb, ttype, 1],
      [...text('VT100'), iac, se, ...text('y')],
    ]);
    expect(String.fromCharCodes(shown), 'xy');
  });

  test('a subnegotiation cut between the IAC and the SE that end it', () async {
    await reads([
      [iac, sb, ttype, 1, iac],
      [se, ...text('z')],
    ]);
    expect(String.fromCharCodes(shown), 'z');
  });

  test('a 255 inside a subnegotiation is not its end, whatever follows it', () async {
    await reads([
      [iac, sb, ttype, iac, iac, se, 7, iac, se, ...text('w')],
    ]);
    expect(String.fromCharCodes(shown), 'w');
  });

  test('an escaped 255 cut in two is one 255', () async {
    await reads([
      [...text('p'), iac],
      [iac, ...text('q')],
    ]);
    expect(shown, [...text('p'), 255, ...text('q')]);
  });

  test('a command of two bytes that shows nothing (NOP, Go Ahead) is not printed, whole or cut', () async {
    await reads([
      [...text('a'), iac, 241, ...text('b'), iac],
      [249, ...text('c')],
    ]);
    expect(String.fromCharCodes(shown), 'abc');
    expect(answered, isEmpty);
  });

  test('commands whole in one read go on as before', () async {
    await reads([
      [iac, doo, echo, ...text('hi'), iac, will, ttype, iac, iac],
    ]);
    expect(shown, [...text('hi'), 255]);
    expect(answered, [iac, wont, echo, iac, dont, ttype]);
  });
}
