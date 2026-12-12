// The first Dart report of a run says how long the app had been running.
// The stopwatch starts with install(), not with the first report: a lazily
// made static started at that report and said 0 ms for it (5.5.2's reports).
//
// Its own file: nothing touches DartCrashCapture before install() here, as in
// a run of the app (the other file's setUp resets it, which starts the watch).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/services/crash_report_file.dart';
import 'package:zestssh/services/crash_reports/crash_report_store.dart';
import 'package:zestssh/services/crash_reports/dart_crash_capture.dart';

void main() {
  test('the first report of a run carries the time since install(), not 0', () async {
    final root = Directory.systemTemp.createTempSync('zest_dart_crash_uptime_');
    addTearDown(() {
      DartCrashCapture.reset();
      root.deleteSync(recursive: true);
    });
    final store = CrashReportStore(Directory(p.join(root.path, CrashReport.folderName)));
    DartCrashCapture.install(store, appVersion: '5.5.2+339');
    DartCrashCapture.active = true;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(DartCrashCapture.record(StateError('the first error of the run'), StackTrace.current), isNotNull);
    final read = CrashReport.parse(store.list().single.text()!)!;
    expect(read.uptimeMs, greaterThan(0), reason: 'the watch ran since install(), 50 ms and more ago');
  });
}
