import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/zmodem/zmodem_protocol.dart';
import 'package:zestssh/features/zmodem/zmodem_session.dart';

/// One ZMODEM transfer (5.0) against a host played byte by byte, as lrzsz
/// writes: what this device answers, what it keeps, how it stops (the abort
/// sequence where the host still waits, nothing where it stopped waiting),
/// and what the terminal is given back.
void main() {
  Uint8List b(String s) => Uint8List.fromList(latin1.encode(s));

  // ── What a host sends ────────────────────────────────────────────────
  Uint8List bin32(int type, [int pos = 0]) {
    final h = ZmodemHeader.at(type, pos);
    final five = [h.type, h.p0, h.p1, h.p2, h.p3];
    final crc = zmCrc32(five);
    final out = BytesBuilder()..add([Zm.zpad, Zm.zdle, Zm.zbin32]);
    final esc = ZmodemEscaper();
    for (final x in [...five, crc & 0xff, (crc >> 8) & 0xff, (crc >> 16) & 0xff, (crc >> 24) & 0xff]) {
      esc.add(out, x);
    }
    return out.takeBytes();
  }

  Uint8List sub32(List<int> data, int end, {bool corrupt = false}) {
    final out = BytesBuilder();
    final esc = ZmodemEscaper();
    var crc = 0xffffffff;
    for (final x in data) {
      esc.add(out, x);
      crc = zmCrc32Byte(crc, x);
    }
    crc = (~zmCrc32Byte(crc, end)) & 0xffffffff;
    if (corrupt) crc ^= 1;
    out
      ..addByte(Zm.zdle)
      ..addByte(end);
    for (final x in [crc & 0xff, (crc >> 8) & 0xff, (crc >> 16) & 0xff, (crc >> 24) & 0xff]) {
      esc.add(out, x);
    }
    return out.takeBytes();
  }

  Uint8List hex(int type, [int pos = 0]) => ZmodemHeader.at(type, pos).hex();

  // ── What this device sent, read back ────────────────────────────────
  List<ZmodemHeader> headersIn(List<int> sent) {
    final found = <ZmodemHeader>[];
    ZmodemReader((e) {
      if (e is ZmodemHeaderEvent) found.add(e.header);
    }).feed(Uint8List.fromList(sent));
    return found;
  }

  bool hasAbort(List<int> sent) {
    for (var i = 0; i + 5 <= sent.length; i++) {
      if (sent.sublist(i, i + 5).every((x) => x == Zm.can)) return true;
    }
    return false;
  }

  group('download (sz on the host)', () {
    test('a file comes whole across damaged data, then the prompt is the terminal\'s', () {
      fakeAsync((async) {
        final h = _Harness(ZmodemDirection.download);
        h.session.receive(b('**\x18B00000000000000\r\x8a\x11'));
        async.flushMicrotasks();
        // Nothing is sent before the person answers.
        expect(h.sent, isEmpty);
        h.delegate.answer(ZmodemAnswer.accept);
        async.flushMicrotasks();
        expect(headersIn(h.sent).single.type, Zm.zrinit);
        expect(headersIn(h.sent).single.zf0 & Zm.canfc32, Zm.canfc32);
        h.sent.clear();

        final content = List.generate(3000, (i) => (i * 7) & 0xff);
        h.session.receive(Uint8List.fromList([
          ...bin32(Zm.zfile),
          ...sub32([...utf8.encode('../../etc/passwd'), 0, ...'3000 0 100644 0 1 3000'.codeUnits, 0], Zm.zcrcw),
        ]));
        async.flushMicrotasks();
        expect(h.delegate.offers.single.name, '../../etc/passwd');
        expect(headersIn(h.sent).single.type, Zm.zrpos);
        h.sent.clear();

        // The first subpacket damaged: the host is asked again from 0.
        h.session.receive(Uint8List.fromList([
          ...bin32(Zm.zdata, 0),
          ...sub32(content.sublist(0, 1024), Zm.zcrcg, corrupt: true),
          ...sub32(content.sublist(1024, 2048), Zm.zcrcg),
        ]));
        expect(headersIn(h.sent).map((x) => '${Zm.name(x.type)} ${x.position}'), ['ZRPOS 0']);
        h.sent.clear();
        h.session.receive(Uint8List.fromList([
          ...bin32(Zm.zdata, 0),
          ...sub32(content.sublist(0, 1024), Zm.zcrcg),
          ...sub32(content.sublist(1024, 2048), Zm.zcrcq),
          ...sub32(content.sublist(2048), Zm.zcrce),
          ...bin32(Zm.zeof, 3000),
        ]));
        async.flushMicrotasks();
        expect(h.delegate.sinks.single.bytes, content);
        expect(h.delegate.sinks.single.finished, isTrue);
        expect(headersIn(h.sent).map((x) => Zm.name(x.type)), ['ZACK', 'ZRINIT']);
        expect(headersIn(h.sent).first.position, 2048);
        h.sent.clear();

        h.session.receive(hex(Zm.zfin));
        expect(headersIn(h.sent).single.type, Zm.zfin);
        final taken = h.session.receive(b('OO\r\nuser@box:~\$ '));
        expect(taken, greaterThan(0));
        expect(h.session.isOver, isTrue);
        expect(h.delegate.ends, [ZmodemEnd.done]);
        expect(latin1.decode(h.shown), '\r\nuser@box:~\$ ');
      });
    });

    test('declined while sz waits: the abort sequence, and the prompt after it is shown', () {
      fakeAsync((async) {
        final h = _Harness(ZmodemDirection.download);
        h.session.receive(b('**\x18B00000000000000\r\x8a\x11'));
        h.delegate.answer(ZmodemAnswer.decline);
        async.flushMicrotasks();
        expect(hasAbort(h.sent), isTrue);
        expect(h.delegate.ends, [ZmodemEnd.declined]);
        // What sz still sends (its own abort), then the shell.
        h.session.receive(b('\x18\x18\x18\x18\x18\x08\x08\x08\x08\x08\r\nuser@box:~\$ '));
        expect(h.session.isOver, isFalse);
        async.elapse(const Duration(milliseconds: 600));
        expect(h.session.isOver, isTrue);
        expect(latin1.decode(h.shown), '\r\nuser@box:~\$ ');
      });
    });

    test('the app locked: refused with the abort sequence, nothing asked', () {
      fakeAsync((async) {
        final h = _Harness(ZmodemDirection.download);
        h.session.receive(b('**\x18B00000000000000\r\x8a\x11'));
        h.delegate.answer(ZmodemAnswer.locked);
        async.flushMicrotasks();
        expect(hasAbort(h.sent), isTrue);
        expect(h.delegate.ends, [ZmodemEnd.locked]);
      });
    });

    test('sz stopped waiting before the answer: nothing is sent, its prompt is shown', () {
      fakeAsync((async) {
        final h = _Harness(ZmodemDirection.download);
        h.session.receive(b('**\x18B00000000000000\r\x8a\x11'));
        async.elapse(const Duration(seconds: 20));
        h.session.receive(b('**\x18B00000000000000\r\x8a\x11'));
        async.elapse(const Duration(seconds: 10));
        // sz gave up; the shell printed its prompt.
        h.session.receive(b('user@box:~\$ '));
        h.delegate.answer(ZmodemAnswer.accept);
        async.flushMicrotasks();
        expect(h.sent, isEmpty);
        expect(h.delegate.ends, [ZmodemEnd.hostGaveUp]);
        expect(h.session.isOver, isTrue);
        expect(latin1.decode(h.shown), 'user@box:~\$ ');
      });
    });

    test('a quiet host past its time counts as gone; one that asks again does not', () {
      fakeAsync((async) {
        final quiet = _Harness(ZmodemDirection.download);
        quiet.session.receive(b('**\x18B00000000000000\r\x8a\x11'));
        async.elapse(const Duration(seconds: 25));
        quiet.delegate.answer(ZmodemAnswer.accept);
        async.flushMicrotasks();
        expect(quiet.delegate.ends, [ZmodemEnd.hostGaveUp]);
        expect(quiet.sent, isEmpty);

        final asking = _Harness(ZmodemDirection.download);
        asking.session.receive(b('**\x18B00000000000000\r\x8a\x11'));
        async.elapse(const Duration(seconds: 20));
        asking.session.receive(b('**\x18B00000000000000\r\x8a\x11'));
        async.elapse(const Duration(seconds: 5));
        asking.delegate.answer(ZmodemAnswer.accept);
        async.flushMicrotasks();
        expect(asking.delegate.ends, isEmpty);
        expect(headersIn(asking.sent).single.type, Zm.zrinit);
      });
    });

    test('Cancel in the middle: the abort sequence, the part file goes', () {
      fakeAsync((async) {
        final h = _Harness(ZmodemDirection.download);
        h.session.receive(b('**\x18B00000000000000\r\x8a\x11'));
        h.delegate.answer(ZmodemAnswer.accept);
        async.flushMicrotasks();
        h.session.receive(Uint8List.fromList([
          ...bin32(Zm.zfile),
          ...sub32([...'a.bin'.codeUnits, 0, ...'5000'.codeUnits, 0], Zm.zcrcw),
        ]));
        async.flushMicrotasks();
        h.session.receive(Uint8List.fromList([...bin32(Zm.zdata, 0), ...sub32(List.filled(1024, 1), Zm.zcrcg)]));
        h.sent.clear();
        h.session.cancel();
        expect(hasAbort(h.sent), isTrue);
        expect(h.delegate.ends, [ZmodemEnd.cancelled]);
        async.flushMicrotasks();
        expect(h.delegate.sinks.single.discarded, isTrue);
        // Data still on the way is not shown; the session ends once it stops.
        h.session.receive(sub32(List.filled(1024, 2), Zm.zcrcg));
        async.elapse(const Duration(seconds: 1));
        expect(h.session.isOver, isTrue);
        expect(h.shown, isEmpty);
      });
    });

    test('the host aborts (five CANs): ended by the host, nothing sent back', () {
      fakeAsync((async) {
        final h = _Harness(ZmodemDirection.download);
        h.session.receive(b('**\x18B00000000000000\r\x8a\x11'));
        h.delegate.answer(ZmodemAnswer.accept);
        async.flushMicrotasks();
        h.sent.clear();
        h.session.receive(b('\x18\x18\x18\x18\x18\x18\x18\x18'));
        expect(h.delegate.ends, [ZmodemEnd.hostCancelled]);
        expect(h.sent, isEmpty);
      });
    });

    test('the connection ends in the middle: ended as lost, the part file goes', () {
      fakeAsync((async) {
        final h = _Harness(ZmodemDirection.download);
        h.session.receive(b('**\x18B00000000000000\r\x8a\x11'));
        h.delegate.answer(ZmodemAnswer.accept);
        async.flushMicrotasks();
        h.session.receive(Uint8List.fromList([
          ...bin32(Zm.zfile),
          ...sub32([...'a.bin'.codeUnits, 0, ...'5000'.codeUnits, 0], Zm.zcrcw),
        ]));
        async.flushMicrotasks();
        h.session.receive(Uint8List.fromList([...bin32(Zm.zdata, 0), ...sub32(List.filled(1024, 1), Zm.zcrcg)]));
        h.session.connectionLost();
        async.flushMicrotasks();
        expect(h.delegate.ends, [ZmodemEnd.connectionLost]);
        expect(h.delegate.sinks.single.discarded, isTrue);
        expect(h.session.isOver, isTrue);
      });
    });

    test('the host stops answering in the middle: stopped after the silence limit', () {
      fakeAsync((async) {
        final h = _Harness(ZmodemDirection.download);
        h.session.receive(b('**\x18B00000000000000\r\x8a\x11'));
        h.delegate.answer(ZmodemAnswer.accept);
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 31));
        expect(h.delegate.ends, [ZmodemEnd.hostSilent]);
        expect(hasAbort(h.sent), isTrue);
      });
    });

    test('a ZCOMMAND is refused with the abort sequence', () {
      fakeAsync((async) {
        final h = _Harness(ZmodemDirection.download);
        h.session.receive(b('**\x18B00000000000000\r\x8a\x11'));
        h.delegate.answer(ZmodemAnswer.accept);
        async.flushMicrotasks();
        h.session.receive(Uint8List.fromList([...bin32(Zm.zcommand), ...sub32('rm -rf ~'.codeUnits, Zm.zcrcw)]));
        expect(h.delegate.ends, [ZmodemEnd.commandRefused]);
        expect(hasAbort(h.sent), isTrue);
      });
    });

    test('a file the delegate does not take is skipped, and the next one comes', () {
      fakeAsync((async) {
        final h = _Harness(ZmodemDirection.download)..delegate.refuse = {'skip.me'};
        h.session.receive(b('**\x18B00000000000000\r\x8a\x11'));
        h.delegate.answer(ZmodemAnswer.accept);
        async.flushMicrotasks();
        h.sent.clear();
        h.session.receive(Uint8List.fromList([
          ...bin32(Zm.zfile),
          ...sub32([...'skip.me'.codeUnits, 0, ...'10'.codeUnits, 0], Zm.zcrcw),
        ]));
        async.flushMicrotasks();
        expect(headersIn(h.sent).single.type, Zm.zskip);
      });
    });

    // A host's sz could offer empty files without end: only bytes counted
    // toward the limit (found in a review).
    test('a host that offers file after file is stopped at the most files a transfer brings', () {
      fakeAsync((async) {
        final h = _Harness(ZmodemDirection.download);
        h.session.receive(b('**\x18B00000000000000\r\x8a\x11'));
        h.delegate.answer(ZmodemAnswer.accept);
        async.flushMicrotasks();
        for (var i = 0; i <= zmodemMostFiles && h.delegate.ends.isEmpty; i++) {
          h.session.receive(Uint8List.fromList([
            ...bin32(Zm.zfile),
            ...sub32([...'empty$i'.codeUnits, 0, ...'0'.codeUnits, 0], Zm.zcrcw),
          ]));
          async.flushMicrotasks();
          h.session.receive(Uint8List.fromList(bin32(Zm.zeof, 0)));
          async.flushMicrotasks();
        }
        expect(h.delegate.offers, hasLength(zmodemMostFiles), reason: 'the one past the most is not offered');
        expect(h.delegate.ends, [ZmodemEnd.tooMany]);
        expect(hasAbort(h.sent), isTrue);
      });
    });

    // A time past what a date can hold threw out of the session's output
    // listener (found in a review).
    test('a file offer with a time no date can hold: offered with no time, and nothing throws', () {
      fakeAsync((async) {
        final h = _Harness(ZmodemDirection.download);
        h.session.receive(b('**\x18B00000000000000\r\x8a\x11'));
        h.delegate.answer(ZmodemAnswer.accept);
        async.flushMicrotasks();
        h.sent.clear();
        h.session.receive(Uint8List.fromList([
          ...bin32(Zm.zfile),
          ...sub32([...'late.txt'.codeUnits, 0, ...'5 400000000000000 100644'.codeUnits, 0], Zm.zcrcw),
        ]));
        async.flushMicrotasks();
        expect(h.delegate.offers.single.modified, isNull);
        expect(headersIn(h.sent).single.type, Zm.zrpos);
      });
      expect(ZmodemFileOffer.parse(Uint8List.fromList([...'a'.codeUnits, 0, ...'5 777777777777777777777 0'.codeUnits]))!.modified,
          isNull);
      expect(ZmodemFileOffer.parse(Uint8List.fromList([...'a'.codeUnits, 0, ...'5 14524770400 0'.codeUnits]))!.modified,
          DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000));
    });

    test('past the limit of a transfer: stopped as too large', () {
      fakeAsync((async) {
        final h = _Harness(ZmodemDirection.download)..delegate.limit = 1500;
        h.session.receive(b('**\x18B00000000000000\r\x8a\x11'));
        h.delegate.answer(ZmodemAnswer.accept);
        async.flushMicrotasks();
        h.session.receive(Uint8List.fromList([
          ...bin32(Zm.zfile),
          ...sub32([...'a.bin'.codeUnits, 0, ...'1000'.codeUnits, 0], Zm.zcrcw),
        ]));
        async.flushMicrotasks();
        h.session.receive(Uint8List.fromList([
          ...bin32(Zm.zdata, 0),
          ...sub32(List.filled(1024, 1), Zm.zcrcg),
          ...sub32(List.filled(1024, 1), Zm.zcrcg),
        ]));
        expect(h.delegate.ends, [ZmodemEnd.tooLarge]);
        expect(hasAbort(h.sent), isTrue);
      });
    });
  });

  group('what is shown after a stop', () {
    test('a stream cut mid-file, then what the shell printed on the same line', () {
      // As lrzsz's sz ends when it reads the abort: its last bytes, and the shell.
      final tail = [232, 24, 105, 5, 82, 45, 22, ...latin1.encode('SZ-EXIT=128\r\nuser@box:~\$ ')];
      expect(latin1.decode(zmodemTextAfterStop(tail)), 'SZ-EXIT=128\r\nuser@box:~\$ ');
    });

    test('an abort and its backspaces are not shown; a UTF-8 prompt is', () {
      final tail = [...List.filled(10, Zm.can), ...List.filled(10, Zm.bs), ...utf8.encode('\r\n➜ ~ ')];
      expect(utf8.decode(zmodemTextAfterStop(tail)), '\r\n➜ ~ ');
    });

    test('nothing but a file\'s bytes: nothing is shown', () {
      expect(zmodemTextAfterStop([0x18, 0x01, 0x02, 0xff, 0x00]), isEmpty);
    });
  });

  group('upload (rz on the host)', () {
    test('a file goes in subpackets with ZACKs asked for, then ZEOF, ZFIN and OO', () {
      fakeAsync((async) {
        final h = _Harness(ZmodemDirection.upload, ackEvery: 4096, window: 8192);
        final data = Uint8List.fromList(List.generate(20000, (i) => (i * 31) & 0xff));
        h.delegate.files = [_Bytes('up.bin', data)];
        // (The gate gives the session what is from the header on.)
        h.session.receive(b('**\x18B0100000023be50\r\x8a\x11'));
        h.delegate.answer(ZmodemAnswer.accept);
        async.flushMicrotasks();
        final offer = _Peer.read(h.sent);
        expect(offer.headers.single.type, Zm.zfile);
        expect(latin1.decode(offer.subpackets.single.data).split('\x00').first, 'up.bin');
        h.sent.clear();

        h.session.receive(hex(Zm.zrpos, 0));
        async.flushMicrotasks();
        // It stops at the window until an acknowledgement comes.
        var got = _Peer.read(h.sent);
        expect(got.headers.first.type, Zm.zdata);
        final sentSoFar = got.subpackets.fold<int>(0, (n, s) => n + s.data.length);
        expect(sentSoFar, lessThan(data.length));
        expect(got.subpackets.any((s) => s.end == Zm.zcrcq), isTrue);
        // An acknowledgement of more than was sent is none: nothing more goes.
        h.session.receive(hex(Zm.zack, 0xffffffff));
        async.flushMicrotasks();
        expect(_Peer.read(h.sent).subpackets.fold<int>(0, (n, s) => n + s.data.length), sentSoFar);
        // The host acknowledges as it reads; the rest goes.
        for (var i = 0; i < 10 && !_Peer.read(h.sent).headers.any((x) => x.type == Zm.zeof); i++) {
          h.session.receive(hex(Zm.zack, _Peer.read(h.sent).subpackets.fold<int>(0, (n, s) => n + s.data.length)));
          async.flushMicrotasks();
        }
        got = _Peer.read(h.sent);
        expect(got.bytes, data);
        expect(got.subpackets.last.end, Zm.zcrce);
        expect(got.headers.last.type, Zm.zeof);
        expect(got.headers.last.position, data.length);
        h.sent.clear();

        h.session.receive(hex(Zm.zrinit));
        async.flushMicrotasks();
        expect(_Peer.read(h.sent).headers.single.type, Zm.zfin);
        h.sent.clear();
        h.session.receive(hex(Zm.zfin));
        expect(latin1.decode(h.sent), 'OO');
        expect(h.delegate.ends, [ZmodemEnd.done]);
        expect(h.session.isOver, isTrue);
      });
    });

    test('a ZRPOS in the middle sends again from there', () {
      fakeAsync((async) {
        final h = _Harness(ZmodemDirection.upload, ackEvery: 4096, window: 1 << 20);
        final data = Uint8List.fromList(List.generate(10000, (i) => i & 0xff));
        h.delegate.files = [_Bytes('up.bin', data)];
        h.session.receive(b('**\x18B0100000023be50\r\x8a\x11'));
        h.delegate.answer(ZmodemAnswer.accept);
        async.flushMicrotasks();
        h.session.receive(hex(Zm.zrpos, 0));
        async.flushMicrotasks();
        h.sent.clear();
        h.session.receive(hex(Zm.zrpos, 4096));
        async.flushMicrotasks();
        final again = _Peer.read(h.sent);
        expect(again.headers.first.type, Zm.zdata);
        expect(again.headers.first.position, 4096);
        expect(again.bytes, data.sublist(4096));
      });
    });

    test('rz stopped waiting before the files were chosen: nothing is sent', () {
      fakeAsync((async) {
        final h = _Harness(ZmodemDirection.upload);
        h.delegate.files = [_Bytes('up.bin', Uint8List(10))];
        h.session.receive(b('**\x18B0100000023be50\r\x8a\x11'));
        async.elapse(const Duration(seconds: 12));
        h.delegate.answer(ZmodemAnswer.accept);
        async.flushMicrotasks();
        expect(h.sent, isEmpty);
        expect(h.delegate.ends, [ZmodemEnd.hostGaveUp]);
      });
    });

    test('a file the host skips is said, and the next goes', () {
      fakeAsync((async) {
        final h = _Harness(ZmodemDirection.upload);
        h.delegate.files = [_Bytes('a', Uint8List(5)), _Bytes('b', Uint8List(5))];
        h.session.receive(b('**\x18B0100000023be50\r\x8a\x11'));
        h.delegate.answer(ZmodemAnswer.accept);
        async.flushMicrotasks();
        h.sent.clear();
        h.session.receive(hex(Zm.zskip));
        async.flushMicrotasks();
        expect(h.delegate.skippedByHost, 1);
        final next = _Peer.read(h.sent);
        expect(next.headers.single.type, Zm.zfile);
        expect(latin1.decode(next.subpackets.single.data).split('\x00').first, 'b');
      });
    });
  });
}

class _Harness {
  _Harness(ZmodemDirection d, {int ackEvery = 32 * 1024, int window = 256 * 1024}) {
    session = ZmodemSession(
      direction: d,
      write: sent.addAll,
      delegate: delegate,
      onOver: shown.addAll,
      ackEvery: ackEvery,
      window: window,
    )..start();
  }

  late final ZmodemSession session;
  final delegate = _Delegate();
  final sent = <int>[];
  final shown = <int>[];
}

class _Sink implements ZmodemSink {
  _Sink(this.limit);
  final int? limit;
  final bytes = <int>[];
  var finished = false;
  var discarded = false;

  @override
  bool add(Uint8List data) {
    if (limit != null && bytes.length + data.length > limit!) return false;
    bytes.addAll(data);
    return true;
  }

  @override
  Future<void> finish() async => finished = true;

  @override
  Future<void> discard() async => discarded = true;
}

class _Bytes implements ZmodemSource {
  _Bytes(this.name, this.data);
  @override
  final String name;
  final Uint8List data;
  @override
  int get length => data.length;
  @override
  DateTime? get modified => null;
  @override
  Future<Uint8List> read(int offset, int count) async => Uint8List.sublistView(data, offset, offset + count);
  @override
  Future<void> close() async {}
}

class _Delegate implements ZmodemDelegate {
  final _answers = <void Function(ZmodemAnswer)>[];
  final offers = <ZmodemFileOffer>[];
  final sinks = <_Sink>[];
  final ends = <ZmodemEnd>[];
  Set<String> refuse = {};
  int? limit;
  List<ZmodemSource> files = [];
  var skippedByHost = 0;

  void answer(ZmodemAnswer a) {
    for (final f in List.of(_answers)) {
      f(a);
    }
    _answers.clear();
  }

  @override
  Future<ZmodemAnswer> downloadAsked() {
    final c = _Wait<ZmodemAnswer>();
    _answers.add(c.complete);
    return c.future;
  }

  @override
  Future<({ZmodemAnswer answer, List<ZmodemSource>? files})> uploadAsked() {
    final c = _Wait<({ZmodemAnswer answer, List<ZmodemSource>? files})>();
    _answers.add((a) => c.complete((answer: a, files: a == ZmodemAnswer.accept ? files : null)));
    return c.future;
  }

  @override
  Future<ZmodemSink?> offered(ZmodemFileOffer offer) async {
    offers.add(offer);
    if (refuse.contains(offer.name)) return null;
    final s = _Sink(limit);
    sinks.add(s);
    return s;
  }

  @override
  void fileStarted(int index, String name, int? length) {}

  @override
  void fileProgress(int done) {}

  @override
  void fileFinished({bool skippedByHost = false}) {
    if (skippedByHost) this.skippedByHost++;
  }

  @override
  void ended(ZmodemEnd end, {String? detail}) => ends.add(end);
}

class _Wait<T> {
  final _c = Completer<T>();
  void complete(T v) {
    if (!_c.isCompleted) _c.complete(v);
  }

  Future<T> get future => _c.future;
}

/// What this device sent, read as the host's rz would.
class _Peer {
  _Peer(this.headers, this.subpackets);
  final List<ZmodemHeader> headers;
  final List<ZmodemDataEvent> subpackets;

  List<int> get bytes => [
        for (final s in subpackets)
          if (headers.isNotEmpty) ...s.data,
      ];

  static _Peer read(List<int> sent) {
    final headers = <ZmodemHeader>[];
    final subs = <ZmodemDataEvent>[];
    ZmodemReader((e) {
      if (e is ZmodemHeaderEvent) headers.add(e.header);
      if (e is ZmodemDataEvent) {
        expect(e.good, isTrue, reason: 'a subpacket this device sent has a bad check');
        subs.add(e);
      }
    }).feed(Uint8List.fromList(sent));
    // A ZFILE's subpacket is the file's offer, not its bytes.
    final data = headers.isNotEmpty && headers.first.type == Zm.zfile ? subs : subs.where((s) => true).toList();
    return _Peer(headers, data);
  }
}
