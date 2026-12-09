// A phone's own records of the app's crashes, read into local crash reports:
// Android's ApplicationExitInfo (a tombstone as a protocol buffer and as text,
// an ANR's dump, a Java crash) and iOS's MetricKit crash diagnostics. Every
// sample here is made up: the shape of the system's own, none of a real
// device's data. Of each, only modules and offsets, the signal or exception's
// kind and the thread are kept.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/services/crash_report_file.dart';
import 'package:zestssh/services/crash_reports/crash_report_store.dart';
import 'package:zestssh/services/crash_reports/phone_crash_records.dart';

// ── A protocol buffer, written as tombstone.proto lays one out ──────────

List<int> _varint(int v) {
  final out = <int>[];
  var x = v;
  while (true) {
    if (x >= 0 && x < 0x80) {
      out.add(x);
      return out;
    }
    out.add((x & 0x7f) | 0x80);
    x = x >>> 7;
  }
}

List<int> _int(int field, int v) => [..._varint(field << 3), ..._varint(v)];
List<int> _bytes(int field, List<int> b) => [..._varint((field << 3) | 2), ..._varint(b.length), ...b];
List<int> _str(int field, String s) => _bytes(field, utf8.encode(s));

List<int> _frame({required int relPc, required int pc, required String file, String? buildId, String? function}) => [
      ..._int(1, relPc),
      ..._int(2, pc),
      ..._int(3, 0x7ffc0000aa00), // sp: never kept
      if (function != null) ..._str(4, function),
      ..._str(6, file),
      if (buildId != null) ..._str(8, buildId),
    ];

List<int> _thread(int id, String name, List<List<int>> frames) => [
      ..._int(1, id),
      ..._str(2, name),
      // A register and a memory dump: never kept.
      ..._bytes(3, [..._str(1, 'x0'), ..._int(2, 0x4141414141)]),
      for (final f in frames) ..._bytes(4, f),
      ..._bytes(5, [..._str(1, 'x0'), ..._bytes(3, utf8.encode('secret-in-memory'))]),
    ];

List<int> _mapEntry(int key, List<int> value) => _bytes(16, [..._int(1, key), ..._bytes(2, value)]);

Uint8List tombstone() => Uint8List.fromList([
      ..._int(1, 1), // ARM64
      ..._str(2, 'demo/demo_phone/demo:16/BP1A.0001/1:user/release-keys'),
      ..._int(5, 8100),
      ..._int(6, 8123),
      ..._str(9, 'com.affluentlabs.zestssh'),
      ..._int(20, 734),
      ..._bytes(10, [
        ..._int(1, 11),
        ..._str(2, 'SIGSEGV'),
        ..._int(3, 1),
        ..._str(4, 'SEGV_MAPERR'),
        ..._int(8, 1),
        ..._int(9, 0x10),
      ]),
      ..._str(14, 'abort message with deploy@192.168.10.7 in it'),
      ..._mapEntry(8100, _thread(8100, 'main', [
        _frame(relPc: 0x1000, pc: 0x7a00001000, file: '/system/lib64/libc.so'),
      ])),
      ..._mapEntry(8123, _thread(8123, '1.ui', [
        _frame(
            relPc: 0x3a1f2c,
            pc: 0x7b003a1f2c,
            file: '/data/app/~~Zx9=/com.affluentlabs.zestssh-Q1w=/lib/arm64/libflutter.so',
            buildId: 'a1b2c3d4e5f60718',
            function: 'flutter::Shell::Something'),
        _frame(relPc: 0x8a1c0, pc: 0x7b1008a1c0, file: '/data/app/~~Zx9=/com.affluentlabs.zestssh-Q1w=/base.apk!libapp.so'),
        _frame(relPc: 0, pc: 0x7c00004242, file: '[anon:dart-code]'),
      ])),
      // A memory mapping and a log line: never kept.
      ..._bytes(17, [..._int(1, 0x7b00000000), ..._str(7, '/data/user/0/com.affluentlabs.zestssh/files/hosts')]),
      ..._bytes(18, [..._str(1, 'main'), ..._bytes(2, _str(7, 'connected to deploy@192.168.10.7'))]),
    ]);

const textTombstone = '''
*** *** *** *** *** *** *** *** *** *** *** *** *** *** *** ***
Build fingerprint: 'demo/demo_phone/demo:12/SP1A.0001/1:user/release-keys'
pid: 8100, tid: 8123, name: 1.ui  >>> com.affluentlabs.zestssh <<<
signal 6 (SIGABRT), code -1 (SI_QUEUE), fault addr --------
Abort message: 'failed for alex at 10.50.0.3'
    x0  0000000000000000  x1  0000000000001fbb  x2  0000000000000006
backtrace:
      #00 pc 000000000004f0c4  /apex/com.android.runtime/lib64/bionic/libc.so (abort+164) (BuildId: 0b1c2d3e4f)
      #01 pc 0000000000123abc  /data/app/~~Zx9=/com.affluentlabs.zestssh-Q1w=/lib/arm64/libzest_native.so

stack:
         0000007fe0001000  0000000000000041  /data/user/0/secret
''';

const anrDump = '''
----- pid 8100 at 2026-12-02 15:04:05.000000000+0000 -----
Cmd line: com.affluentlabs.zestssh
Build fingerprint: 'demo/demo_phone/demo:14/UP1A.0001/1:user/release-keys'

"main" prio=5 tid=1 Native
  | group="main" sCount=1 ucsCount=0 flags=1 obj=0x72a4c3b8 self=0xb4000071c5a3b7b0
  | sysTid=8100 nice=-10 cgrp=top-app sched=0/0 handle=0x7293d394f8
  native: #00 pc 000000000009c5b8  /apex/com.android.runtime/lib64/bionic/libc.so (__epoll_pwait+8) (BuildId: 3c3b0d)
  native: #01 pc 0000000000017e10  /system/lib64/libutils.so (android::Looper::pollOnce+176)
  at android.os.MessageQueue.nativePollOnce(Native method)
  at com.affluentlabs.zestssh.MainActivity.onCreate(MainActivity.kt:90)

"1.ui" prio=5 tid=12 Native
  native: #00 pc 0000000000001234  /data/app/lib/arm64/libflutter.so
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Android', () {
    test('a native crash\'s tombstone (protocol buffer): signal, thread and module+offset frames only', () {
      final report = PhoneCrashRecords.androidReport(
        AndroidExit(reason: PhoneCrashRecords.reasonCrashNative, timestampMs: 1796223845000, trace: tombstone()),
        app: '5.0.1+327',
        os: 'android 16',
        arch: 'x86_64',
      );
      final text = report.format();
      final read = CrashReport.parse(text)!;
      expect(read.source, 'android');
      expect(CrashReport.sources, contains(read.source));
      expect(read.kind, 'SIGSEGV');
      expect(read.code, '11/1');
      expect(read.fields['fault-address'], '0x10');
      expect(read.arch, 'arm64');
      expect(read.thread, 8123);
      expect(read.uptimeMs, 734000);
      expect(read.frames, ['libflutter.so+0x3a1f2c', 'libapp.so+0x8a1c0', '?+0x0000007c00004242']);
      expect(read.address, 'libflutter.so+0x3a1f2c');
      expect(read.modules, ['libflutter.so build-id=a1b2c3d4e5f60718', 'libapp.so']);
      expect(read.places, everyElement(isNotNull));
      for (final never in ['192.168.10.7', 'deploy', 'secret-in-memory', 'Shell::Something', 'files/hosts', 'demo_phone', '/data/app']) {
        expect(text, isNot(contains(never)), reason: never);
      }
    });

    test('a tombstone as text: the backtrace\'s frames, never its registers, memory or abort message', () {
      final report = PhoneCrashRecords.androidReport(
        AndroidExit(
            reason: PhoneCrashRecords.reasonCrashNative,
            timestampMs: 1796223845000,
            trace: Uint8List.fromList(utf8.encode(textTombstone))),
        app: '5.0.1+327',
        os: 'android 12',
        arch: 'arm64',
      );
      final text = report.format();
      final read = CrashReport.parse(text)!;
      expect(read.kind, 'SIGABRT');
      expect(read.code, '6/-1');
      expect(read.thread, 8123);
      expect(read.frames, ['libc.so+0x4f0c4', 'libzest_native.so+0x123abc']);
      expect(read.modules, ['libc.so build-id=0b1c2d3e4f', 'libzest_native.so']);
      for (final never in ['alex', '10.50.0.3', '0000000000001fbb', 'secret', 'abort+164']) {
        expect(text, isNot(contains(never)), reason: never);
      }
    });

    test('an ANR: the main thread\'s native frames and its system id, no Java frame', () {
      final report = PhoneCrashRecords.androidReport(
        AndroidExit(reason: PhoneCrashRecords.reasonAnr, timestampMs: 1796223845000, trace: Uint8List.fromList(utf8.encode(anrDump))),
        app: '5.0.1+327',
        os: 'android 14',
        arch: 'arm64',
      );
      final read = CrashReport.parse(report.format())!;
      expect(read.kind, 'ANR');
      expect(read.thread, 8100);
      expect(read.frames, ['libc.so+0x9c5b8', 'libutils.so+0x17e10']);
      expect(report.format(), isNot(contains('MainActivity')));
      expect(report.format(), isNot(contains('libflutter.so')), reason: 'another thread');
    });

    test('a Java crash: the exception\'s class, never its message', () {
      final report = PhoneCrashRecords.androidReport(
        const AndroidExit(
            reason: PhoneCrashRecords.reasonCrash,
            timestampMs: 1796223845000,
            description: 'java.lang.IllegalStateException: no host demo-db.example.invalid for deploy'),
        app: '5.0.1+327',
        os: 'android 14',
        arch: 'arm64',
      );
      expect(report.kind, 'java.lang.IllegalStateException');
      expect(report.format(), isNot(contains('deploy')));
      expect(PhoneCrashRecords.javaExceptionClass('crash'), isNull);
      expect(PhoneCrashRecords.javaExceptionClass('the app. stopped'), isNull);
    });

    test('a native crash with no tombstone (Android 11) still says what it was', () {
      final report = PhoneCrashRecords.androidReport(
        const AndroidExit(reason: PhoneCrashRecords.reasonCrashNative, timestampMs: 1796223845000),
        app: '5.0.1+327',
        os: 'android 11',
        arch: 'arm64',
      );
      expect(report.kind, 'NATIVE_CRASH');
      expect(report.frames, isEmpty);
    });

    test('a tombstone that is neither: nothing is made up of it', () {
      expect(Tombstone.parse(Uint8List.fromList([0xff, 0xff, 0xff])), isNull);
      expect(TextTrace.parse('nothing here'), isNull);
    });
  });

  group('iOS', () {
    String diagnostic({bool attributed = true}) => jsonEncode({
          'version': '1.0.0',
          'callStackTree': {
            'callStackPerThread': true,
            'callStacks': [
              {
                'threadAttributed': false,
                'callStackRootFrames': [
                  {'binaryName': 'libsystem_kernel.dylib', 'binaryUUID': '11111111-2222-3333-4444-555555555555', 'offsetIntoBinaryTextSegment': 4096, 'address': 7170766264, 'sampleCount': 1},
                ],
              },
              {
                'threadAttributed': attributed,
                'callStackRootFrames': [
                  {
                    'binaryName': 'Flutter',
                    'binaryUUID': 'A1B2C3D4-E5F6-0718-293A-4B5C6D7E8F90',
                    'offsetIntoBinaryTextSegment': 3809068,
                    'address': 4372631596,
                    'sampleCount': 1,
                    'subFrames': [
                      {
                        'binaryName': 'App',
                        'binaryUUID': '0A1B2C3D-4E5F-6071-8293-A4B5C6D7E8F9',
                        'offsetIntoBinaryTextSegment': 565696,
                        'address': 4364000000,
                        'sampleCount': 1,
                        'subFrames': [
                          {'binaryName': 'Runner', 'binaryUUID': 'FFEEDDCC-BBAA-0099-8877-665544332211', 'offsetIntoBinaryTextSegment': 1234, 'sampleCount': 1},
                        ],
                      },
                    ],
                  },
                ],
              },
            ],
          },
          'diagnosticMetaData': {
            'appVersion': '5.0.1',
            'appBuildVersion': '327',
            'osVersion': 'iPhone OS 18.1 (22B83)',
            'deviceType': 'iPhone15,2',
            'platformArchitecture': 'arm64e',
            'exceptionType': 1,
            'exceptionCode': 1,
            'signal': 11,
            'terminationReason': 'Namespace SIGNAL, Code 11 Segmentation fault: 11 for alex',
            'virtualMemoryRegionInfo': '0x10 is not in any region. secret-region',
            'regionFormat': 'US',
            'bundleIdentifier': 'com.affluentlabs.zestssh',
            'pid': 4242,
            'exceptionReason': {'composedMessage': 'host 192.168.20.9 refused', 'className': 'NSException'},
          },
        });

    test('a crash diagnostic: the exception, the signal, and the attributed thread as module+offset', () {
      final report = PhoneCrashRecords.iosReport(diagnostic(),
          at: DateTime.utc(2026, 12, 2, 15, 4, 5), appFallback: '5.0.1+327', osFallback: 'ios 18.1')!;
      final text = report.format();
      final read = CrashReport.parse(text)!;
      expect(read.source, 'ios');
      expect(read.app, '5.0.1+327');
      expect(read.os, 'ios 18.1 (22B83)');
      expect(read.arch, 'arm64');
      expect(read.kind, 'EXC_BAD_ACCESS');
      expect(read.code, '0x1');
      expect(read.fields['signal'], 'SIGSEGV');
      expect(read.time, '2026-12-02T15:04:05Z');
      expect(read.frames, ['Flutter+0x3a1f2c', 'App+0x8a1c0', 'Runner+0x4d2']);
      expect(read.modules, [
        'Flutter uuid=A1B2C3D4E5F60718293A4B5C6D7E8F90',
        'App uuid=0A1B2C3D4E5F60718293A4B5C6D7E8F9',
        'Runner uuid=FFEEDDCCBBAA00998877665544332211',
      ]);
      for (final never in ['iPhone15,2', 'alex', 'secret-region', '192.168.20.9', '4372631596', 'NSException']) {
        expect(text, isNot(contains(never)), reason: never);
      }
    });

    test('no attributed thread: the first', () {
      final report = PhoneCrashRecords.iosReport(diagnostic(attributed: false),
          at: DateTime.utc(2026, 12, 2), appFallback: '5.0.1+327', osFallback: 'ios 18.1')!;
      expect(report.frames, ['libsystem_kernel.dylib+0x1000']);
    });

    test('what is no diagnostic is none', () {
      expect(PhoneCrashRecords.iosReport('not json', at: DateTime.utc(2026), appFallback: 'a', osFallback: 'b'), isNull);
    });
  });

  group('reading at the start', () {
    late Directory root;
    late CrashReportStore store;
    const channel = MethodChannel(PhoneCrashRecords.channelName);
    late Object? Function(MethodCall call) answer;

    setUp(() {
      root = Directory.systemTemp.createTempSync('zest_phone_crash_');
      store = CrashReportStore(Directory(p.join(root.path, CrashReport.folderName)));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => answer(call));
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      root.deleteSync(recursive: true);
    });

    PhoneCrashRecords records() => PhoneCrashRecords(store, app: '5.0.1+327', os: 'android 14');

    test('Android: the first start notes what is there; later starts write each new exit once', () async {
      var exits = <Map<String, Object?>>[
        {'reason': PhoneCrashRecords.reasonCrashNative, 'timestamp': 1000, 'trace': tombstone()},
      ];
      answer = (call) => {'supported': true, 'lastUpdateTime': 500, 'exits': exits};
      expect(await records().import(android: true, ios: false), 0, reason: 'an exit from before is not brought back');
      expect(store.list(), isEmpty);

      exits = [
        {'reason': PhoneCrashRecords.reasonAnr, 'timestamp': 3000, 'trace': Uint8List.fromList(utf8.encode(anrDump))},
        {'reason': PhoneCrashRecords.reasonCrash, 'timestamp': 2000, 'description': 'java.lang.OutOfMemoryError'},
        {'reason': PhoneCrashRecords.reasonCrashNative, 'timestamp': 1000, 'trace': tombstone()},
      ];
      expect(await records().import(android: true, ios: false), 2);
      expect(store.unseen().map((r) => r.read()!.kind), ['ANR', 'java.lang.OutOfMemoryError']);
      expect(await records().import(android: true, ios: false), 0, reason: 'once');
    });

    test('Android: an exit from before the last update names an earlier version', () async {
      // (A first start with no exit notes the time it started.)
      answer = (call) => {'supported': true, 'lastUpdateTime': 0, 'exits': <Object?>[]};
      await records().import(android: true, ios: false);
      final now = DateTime.now().millisecondsSinceEpoch;
      answer = (call) => {
            'supported': true,
            'lastUpdateTime': now + 5000,
            'exits': [
              {'reason': PhoneCrashRecords.reasonCrash, 'timestamp': now + 4000, 'description': 'java.lang.RuntimeException'},
            ],
          };
      await records().import(android: true, ios: false);
      expect(store.list().single.read()!.app, 'an earlier version than 5.0.1+327');
    });

    test('iOS: a diagnostic is written once, the first start\'s only noted', () async {
      final first = jsonEncode({'diagnosticMetaData': {'exceptionType': 10, 'signal': 6}});
      final second = jsonEncode({'diagnosticMetaData': {'exceptionType': 1, 'signal': 11}});
      var given = [
        {'json': first, 'end': 1796223845000},
      ];
      answer = (call) => given;
      expect(await records().import(android: false, ios: true), 0);
      given = [
        {'json': first, 'end': 1796223845000},
        {'json': second, 'end': 1796310245000},
      ];
      expect(await records().import(android: false, ios: true), 1);
      expect(store.list().single.read()!.kind, 'EXC_BAD_ACCESS');
      expect(await records().import(android: false, ios: true), 0);
    });

    test('a channel that fails writes nothing and does not throw', () async {
      answer = (call) => throw PlatformException(code: 'exits_failed');
      expect(await records().import(android: true, ios: false), 0);
    });
  });
}
