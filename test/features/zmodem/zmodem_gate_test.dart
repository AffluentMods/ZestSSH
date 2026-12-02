import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/zmodem/zmodem_gate.dart';
import 'package:zestssh/features/zmodem/zmodem_protocol.dart';
import 'package:zestssh/features/zmodem/zmodem_session.dart';

/// The start of a ZMODEM transfer in a terminal's output (5.0): found where
/// the host's sz (ZRQINIT) or rz (ZRINIT) asks for one, however the
/// connection cuts its header, and never in ordinary output, which passes to
/// the terminal untouched.
void main() {
  Uint8List b(String s) => Uint8List.fromList(latin1.encode(s));
  // What lrzsz prints: sz's "rz\r" and ZRQINIT; rz's line and ZRINIT.
  final szStart = b('rz\r**\x18B00000000000000\r\x8a\x11');
  final rzStart = b('rz waiting to receive.**\x18B0100000023be50\r\x8a\x11');

  group('findZmodemStart', () {
    test('finds sz and rz, at the first *', () {
      final sz = findZmodemStart(szStart);
      expect(sz, isA<ZmodemScanFound>());
      expect((sz as ZmodemScanFound).start.at, 3);
      expect(sz.start.direction, ZmodemDirection.download);
      final rz = findZmodemStart(rzStart) as ZmodemScanFound;
      expect(rz.start.at, 'rz waiting to receive.'.length);
      expect(rz.start.direction, ZmodemDirection.upload);
    });

    test('a header our own encoder writes is found too', () {
      final h = const ZmodemHeader(Zm.zrinit, 0, 0, 0, Zm.canfdx | Zm.canovio).hex();
      expect(findZmodemStart(h), isA<ZmodemScanFound>());
    });

    test('ordinary output, and look-alikes, are not a start', () {
      for (final text in [
        'ls -la\r\n',
        '**bold** text with stars ***\r\n',
        '\x1b[1;31mred\x1b[0m and a CAN \x18 alone',
        // The right shape, a wrong check.
        '**\x18B00000000000001\r\n',
        // Another kind of header (ZFILE is never a start).
        '**\x18B0400000000a5b1\r\n',
        // Not hex.
        '**\x18B00zz0000000000\r\n',
        // One * only.
        '*\x18B00000000000000\r\n',
      ]) {
        expect(findZmodemStart(b(text)), isA<ZmodemScanNone>(), reason: text);
      }
    });

    test('a header cut short is kept back from its *, a non-header is not', () {
      expect(findZmodemStart(b('hello **\x18B000')), isA<ZmodemScanPartial>());
      expect((findZmodemStart(b('hello **\x18B000')) as ZmodemScanPartial).from, 6);
      expect(findZmodemStart(b('hello **\x18')), isA<ZmodemScanPartial>());
      // A * at the end alone is shown at once (it is not held for ever).
      expect(findZmodemStart(b('hello **')), isA<ZmodemScanNone>());
    });

    test('a header whose ** came in the piece before', () {
      final r = findZmodemStart(b('\x18B00000000000000\r\x8a'), lastTwo: [Zm.zpad, Zm.zpad]);
      expect(r, isA<ZmodemScanFound>());
      expect((r as ZmodemScanFound).start.padsBefore, isTrue);
    });
  });

  group('ZmodemGate', () {
    test('ordinary output passes whole and in order, one piece at a time', () {
      final shown = <int>[];
      final gate = ZmodemGate(passthrough: shown.addAll, enabled: () => true, onStart: (_) => fail('no start'));
      final text = 'Linux box 6.8\r\n\x1b[32muser@box\x1b[0m:~\$ cat notes\r\n**not a header** \x18\r\n';
      for (final piece in text.split(' ')) {
        gate.addBytes(b('$piece '));
      }
      expect(latin1.decode(shown), '${text.split(' ').join(' ')} ');
    });

    test('a start cut at every place is found, and none of the header is shown', () {
      for (var cut = 1; cut < szStart.length; cut++) {
        final shown = <int>[];
        final starts = <ZmodemDirection>[];
        late ZmodemGate gate;
        gate = ZmodemGate(
          passthrough: shown.addAll,
          enabled: () => true,
          onStart: (d) {
            starts.add(d);
            return _quietSession(d, (s, t) => gate.released(s, t));
          },
        );
        gate.addBytes(Uint8List.sublistView(szStart, 0, cut));
        gate.addBytes(Uint8List.sublistView(szStart, cut));
        expect(starts, [ZmodemDirection.download], reason: 'cut at $cut');
        expect(gate.active, isTrue, reason: 'cut at $cut');
        // At most the two * of a header cut right after them were shown.
        final shownText = latin1.decode(shown);
        expect(shownText.startsWith('rz\r'), isTrue, reason: 'cut at $cut');
        expect(shownText.length <= 5, isTrue, reason: 'cut at $cut: "$shownText"');
        expect(shown.contains(Zm.zdle), isFalse, reason: 'cut at $cut');
      }
    });

    test('off: nothing is looked for, and a header shows as text', () {
      final shown = <int>[];
      final gate = ZmodemGate(passthrough: shown.addAll, enabled: () => false, onStart: (_) => fail('no start'));
      gate.addBytes(szStart);
      expect(shown, szStart);
    });

    test('a start the app does not take (null) shows as text', () {
      final shown = <int>[];
      final gate = ZmodemGate(passthrough: shown.addAll, enabled: () => true, onStart: (_) => null);
      gate.addBytes(szStart);
      expect(shown, szStart);
      expect(gate.active, isFalse);
    });

    test('the beginning of a header that never ends is shown after a moment', () {
      fakeAsync((async) {
        final shown = <int>[];
        final gate = ZmodemGate(passthrough: shown.addAll, enabled: () => true, onStart: (_) => fail('no start'));
        gate.addBytes(b('abc **\x18B00'));
        expect(latin1.decode(shown), 'abc ');
        async.elapse(const Duration(milliseconds: 300));
        expect(latin1.decode(shown), 'abc **\x18B00');
      });
    });

    test('a long output with no CAN costs one scan and passes as it is', () {
      final shown = <int>[];
      final gate = ZmodemGate(passthrough: shown.addAll, enabled: () => true, onStart: (_) => fail('no start'));
      final big = Uint8List.fromList(List.generate(4 << 20, (i) => 0x20 + i % 90));
      final sw = Stopwatch()..start();
      gate.addBytes(big);
      sw.stop();
      expect(shown.length, big.length);
      // (Generous: a scan of 4 MB takes a few milliseconds.)
      expect(sw.elapsedMilliseconds, lessThan(500));
    });
  });
}

/// A session that asks the person and waits: what the tests of the gate
/// need, the transfer itself being the session's.
ZmodemSession _quietSession(ZmodemDirection d, void Function(ZmodemSession, Uint8List) released) {
  late ZmodemSession s;
  s = ZmodemSession(
    direction: d,
    write: (_) {},
    delegate: _Waiting(),
    onOver: (t) => released(s, t),
  );
  return s;
}

class _Waiting implements ZmodemDelegate {
  @override
  Future<ZmodemAnswer> downloadAsked() => Future.delayed(const Duration(days: 1), () => ZmodemAnswer.decline);

  @override
  Future<({ZmodemAnswer answer, List<ZmodemSource>? files})> uploadAsked() =>
      Future.delayed(const Duration(days: 1), () => (answer: ZmodemAnswer.decline, files: null));

  @override
  Future<ZmodemSink?> offered(ZmodemFileOffer offer) async => null;

  @override
  void ended(ZmodemEnd end, {String? detail}) {}

  @override
  void fileFinished({bool skippedByHost = false}) {}

  @override
  void fileProgress(int done) {}

  @override
  void fileStarted(int index, String name, int? length) {}
}
