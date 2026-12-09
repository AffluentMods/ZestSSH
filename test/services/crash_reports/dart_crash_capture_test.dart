// The app's own Dart errors that nothing caught, written as local crash
// reports (source: dart): the message scrubbed, a release trace kept as it is
// for `flutter symbolize`, the same error once, and nothing in a build that
// does not write them.

import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/services/crash_report_file.dart';
import 'package:zestssh/services/crash_reports/crash_report_store.dart';
import 'package:zestssh/services/crash_reports/dart_crash_capture.dart';

void main() {
  late Directory root;
  late CrashReportStore store;

  setUp(() {
    root = Directory.systemTemp.createTempSync('zest_dart_crash_');
    store = CrashReportStore(Directory(p.join(root.path, CrashReport.folderName)));
    DartCrashCapture.reset();
    DartCrashCapture.install(store, appVersion: '5.0.1+327');
    DartCrashCapture.active = true;
  });

  tearDown(() {
    DartCrashCapture.reset();
    root.deleteSync(recursive: true);
  });

  test('an uncaught error is written scrubbed: a token in its message never reaches the file', () {
    const token = 'ghp_A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8';
    DartCrashCapture.uncaught(StateError('sign-in to 192.168.10.12 failed, token=$token'), StackTrace.current);
    final reports = store.list();
    expect(reports, hasLength(1));
    expect(reports.single.isNew, isTrue);
    final text = reports.single.text()!;
    expect(text, isNot(contains(token)));
    expect(text, isNot(contains('192.168.10.12')));
    final read = CrashReport.parse(text)!;
    expect(read.source, 'dart');
    expect(read.kind, 'StateError');
    expect(read.app, '5.0.1+327');
    expect(read.arch, DartCrashCapture.archOf(Abi.current()));
    expect(read.message, contains('[removed]'));
    expect(read.frames, isNotEmpty);
    expect(read.complete, isTrue);
  });

  test('a release build\'s trace is kept as flutter symbolize reads it, without its pid line', () {
    final trace = StackTrace.fromString('''
*** *** *** *** *** *** *** *** *** *** *** *** *** *** *** ***
pid: 4242, tid: 4243, name 1.ui
os: windows arch: x64 comp: yes sim: no
build_id: '0a1b2c3d4e5f60718293a4b5c6d7e8f9'
isolate_dso_base: 7ff6a0000000, vm_dso_base: 7ff6a0000000
isolate_instructions: 7ff6a0010000, vm_instructions: 7ff6a0008000
    #00 abs 00007ff6a01ed6d7 virt 00000000001ed6d7 _kDartIsolateSnapshotInstructions+0x1dd6d7
    #01 abs 00007ff6a01e0011 virt 00000000001e0011 _kDartIsolateSnapshotInstructions+0x1d0011
''');
    final lines = DartCrashCapture.stackLines(trace);
    expect(lines, [
      '*** *** *** *** *** *** *** *** *** *** *** *** *** *** *** ***',
      'os: windows arch: x64 comp: yes sim: no',
      "build_id: '0a1b2c3d4e5f60718293a4b5c6d7e8f9'",
      'isolate_dso_base: 7ff6a0000000, vm_dso_base: 7ff6a0000000',
      'isolate_instructions: 7ff6a0010000, vm_instructions: 7ff6a0008000',
      '#00 abs 00007ff6a01ed6d7 virt 00000000001ed6d7 _kDartIsolateSnapshotInstructions+0x1dd6d7',
      '#01 abs 00007ff6a01e0011 virt 00000000001e0011 _kDartIsolateSnapshotInstructions+0x1d0011',
    ]);
  });

  test('a debug trace\'s folders are scrubbed', () {
    final trace = StackTrace.fromString(
        '#0      main (file:///C:/Users/alex/projects/acme-billing/lib/main.dart:12:5)\n');
    final lines = DartCrashCapture.stackLines(trace);
    expect(lines.single, isNot(contains('alex')));
    expect(lines.single, isNot(contains('acme-billing')));
  });

  test('the same error once, at most five a run', () {
    final stack = StackTrace.current;
    for (var i = 0; i < 3; i++) {
      DartCrashCapture.uncaught(StateError('the same'), stack);
    }
    expect(store.list(), hasLength(1));
    for (var i = 0; i < 10; i++) {
      DartCrashCapture.uncaught(ArgumentError('number $i'), stack);
    }
    expect(store.list(), hasLength(DartCrashCapture.maxPerRun));
  });

  test('Flutter\'s silent errors and the ones the app passes over are not written', () {
    DartCrashCapture.flutterError(FlutterErrorDetails(exception: StateError('an image'), silent: true));
    DartCrashCapture.flutterError(FlutterErrorDetails(exception: StateError('benign')), ignored: true);
    expect(store.list(), isEmpty);
    DartCrashCapture.flutterError(FlutterErrorDetails(exception: StateError('a build threw'), stack: StackTrace.current));
    expect(store.list().single.read()!.kind, 'StateError');
  });

  test('nothing is written where it is not active (a debug build) or not set up', () {
    DartCrashCapture.active = false;
    DartCrashCapture.uncaught(StateError('x'), null);
    expect(store.list(), isEmpty);
    DartCrashCapture.reset();
    DartCrashCapture.active = true;
    DartCrashCapture.uncaught(StateError('x'), null);
    expect(store.folder.existsSync(), isFalse);
  });

  test('what ends an isolate is written as a RemoteError', () async {
    final done = ReceivePortDone();
    await done.spawnFailing(DartCrashCapture.isolatePort);
    for (var i = 0; i < 50 && store.list().isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final read = store.list().single.read()!;
    expect(read.kind, 'RemoteError');
    expect(read.message, contains('worker gave up'));
  });
}

/// Spawns an isolate that throws, its error sent to a port.
class ReceivePortDone {
  Future<void> spawnFailing(SendPort onError) async {
    await Isolate.spawn(_fail, null, onError: onError, errorsAreFatal: true);
  }

  static void _fail(Object? _) => throw StateError('worker gave up');
}
