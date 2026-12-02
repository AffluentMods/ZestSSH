import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/zmodem/zmodem_files.dart';
import 'package:zestssh/features/zmodem/zmodem_protocol.dart';

/// What a name the host gives a file in a ZMODEM transfer (5.0) becomes on
/// this device, and how a file that comes is written: never outside the
/// folder chosen, never over a file that is there, nothing left of one that
/// did not come whole.
void main() {
  group('zmodemSaveName', () {
    String? name(String raw, {bool windows = false}) => zmodemSaveName(raw, forWindows: windows).name;
    ZmodemNameRefusal? refused(String raw, {bool windows = false}) => zmodemSaveName(raw, forWindows: windows).refused;

    test('a folder in front of the name goes, with / or \\', () {
      expect(name('report.pdf'), 'report.pdf');
      expect(name('/etc/passwd'), 'passwd');
      expect(name('../../.ssh/authorized_keys'), 'authorized_keys');
      expect(name(r'C:\Windows\System32\evil.dll'), 'evil.dll');
      expect(name(r'..\..\x.txt'), 'x.txt');
    });

    test('empty, . and .. are refused', () {
      expect(refused(''), ZmodemNameRefusal.empty);
      expect(refused('.'), ZmodemNameRefusal.empty);
      expect(refused('..'), ZmodemNameRefusal.empty);
      expect(refused('dir/..'), ZmodemNameRefusal.empty);
      expect(refused('dir/'), ZmodemNameRefusal.empty);
      expect(refused('   '), ZmodemNameRefusal.empty);
    });

    test('control characters are refused, not quietly dropped', () {
      expect(refused('a\x00b'), ZmodemNameRefusal.controls);
      expect(refused('evil\x1b[31m.txt'), ZmodemNameRefusal.controls);
      expect(refused('line\nbreak'), ZmodemNameRefusal.controls);
      expect(refused('c1\u009b.txt'), ZmodemNameRefusal.controls);
    });

    test('a name Windows keeps for a device is refused there, and allowed elsewhere', () {
      for (final n in ['CON', 'con.txt', 'NUL', 'aux.c', 'COM1.log', 'lpt9']) {
        expect(refused(n, windows: true), ZmodemNameRefusal.reserved, reason: n);
      }
      expect(name('aux.c'), 'aux.c');
      expect(name('console.log', windows: true), 'console.log');
    });

    test('the rest as SFTP downloads have it: direction overrides out, length fitted', () {
      expect(name('photo\u202egpj.exe'), 'photogpj.exe');
      expect(name('a:b.txt', windows: true), 'a_b.txt');
      final long = '${'x' * 400}.tar.gz';
      expect(name(long)!.length, lessThanOrEqualTo(200));
      expect(name(long), endsWith('.gz'));
    });
  });

  group('ZmodemFileSink', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('zm-sink-'));
    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    test('written as .zestpart, then given its name', () async {
      final sink = await ZmodemFileSink.open(dir.path, 'a.txt', allowed: (_) => true);
      expect(sink.add(Uint8List.fromList('hello'.codeUnits)), isTrue);
      expect(File('${dir.path}/a.txt').existsSync(), isFalse);
      await sink.finish();
      expect(File('${dir.path}/a.txt').readAsStringSync(), 'hello');
      expect(dir.listSync().map((e) => e.path.split(Platform.pathSeparator).last), ['a.txt']);
    });

    test('a file of that name is kept; the new one is "name (1).ext", then "(2)"', () async {
      File('${dir.path}/a.txt').writeAsStringSync('mine');
      for (final text in ['one', 'two']) {
        final sink = await ZmodemFileSink.open(dir.path, 'a.txt', allowed: (_) => true);
        sink.add(Uint8List.fromList(text.codeUnits));
        await sink.finish();
      }
      expect(File('${dir.path}/a.txt').readAsStringSync(), 'mine');
      expect(File('${dir.path}/a (1).txt').readAsStringSync(), 'one');
      expect(File('${dir.path}/a (2).txt').readAsStringSync(), 'two');
    });

    test('discarded: nothing of it is left', () async {
      final sink = await ZmodemFileSink.open(dir.path, 'a.txt', allowed: (_) => true);
      sink.add(Uint8List(100));
      await sink.discard();
      expect(dir.listSync(), isEmpty);
    });

    // The part file is made only where nothing has its name: one that appears between the look
    // for a free name and its making is never emptied and written over (openWrite truncates),
    // and the transfer stops there.
    test("a file that appears at the part file's name meanwhile is kept, and nothing is written", () async {
      ZmodemFileSink.debugAfterLook = (path) async => File(path).writeAsStringSync('mine, made meanwhile');
      addTearDown(() => ZmodemFileSink.debugAfterLook = null);
      await expectLater(ZmodemFileSink.open(dir.path, 'a.txt', allowed: (_) => true), throwsA(isA<FileSystemException>()));
      expect(File('${dir.path}/a.txt.zestpart').readAsStringSync(), 'mine, made meanwhile');
      expect(File('${dir.path}/a.txt').existsSync(), isFalse);
    });

    test('past the limit, no more is written', () async {
      var total = 0;
      final sink = await ZmodemFileSink.open(dir.path, 'a.bin', allowed: (n) => (total += n) <= 150);
      expect(sink.add(Uint8List(100)), isTrue);
      expect(sink.add(Uint8List(100)), isFalse);
      await sink.discard();
    });
  });

  test('ZMODEM offers: a file\'s name, length and time read from its subpacket', () {
    final info = zmFileInfo('n\u00e4me.txt', 1234, modified: DateTime.fromMillisecondsSinceEpoch(1700000000000));
    final offer = ZmodemFileOffer.parse(info)!;
    expect(offer.name, 'n\u00e4me.txt');
    expect(offer.length, 1234);
    expect(offer.modified, DateTime.fromMillisecondsSinceEpoch(1700000000000));
    expect(ZmodemFileOffer.parse(Uint8List.fromList([0, 0])), isNull);
  });

  test('the name a file goes to the host with has no folder and no control character', () {
    expect(zmodemSendName(r'C:\Users\me\photo 1.jpg'), 'photo 1.jpg');
    expect(zmodemSendName('a\x1bb.txt'), 'ab.txt');
    expect(zmodemSendName('..'), 'file');
  });
}
