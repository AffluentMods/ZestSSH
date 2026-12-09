// The device's folder of local crash reports (docs/crash-reports.md): what is
// written, listed, marked new and seen, kept to the newest ten, deleted, and
// the Windows minidump switch's file.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/services/crash_report_file.dart';
import 'package:zestssh/services/crash_reports/crash_report_store.dart';

void main() {
  late Directory root;
  late CrashReportStore store;

  setUp(() {
    root = Directory.systemTemp.createTempSync('zest_crash_store_');
    store = CrashReportStore(Directory(p.join(root.path, CrashReport.folderName)));
  });

  tearDown(() => root.deleteSync(recursive: true));

  CrashReport report(String kind) => CrashReport(fields: {
        'app': '5.0.1+327',
        'os': 'windows 10.0.26300',
        'arch': 'x86_64',
        'source': 'dart',
        'time': '2026-12-02T15:04:05Z',
        'kind': kind,
      });

  test('a report is written whole, then marked new; the list is newest first', () {
    store.write(report('StateError'), at: DateTime.utc(2026, 12, 2, 15, 4, 5));
    store.write(report('RangeError'), at: DateTime.utc(2026, 12, 2, 15, 4, 5));
    store.write(report('FormatException'), at: DateTime.utc(2026, 12, 1, 9));
    final all = store.list();
    expect(all.map((r) => r.name), [
      'report-20261202T150405Z-2.txt',
      'report-20261202T150405Z.txt',
      'report-20261201T090000Z.txt',
    ]);
    expect(all.every((r) => r.isNew), isTrue);
    expect(all.first.read()!.kind, 'RangeError');
    expect(all.first.read()!.complete, isTrue);
  });

  test('marked seen once: no longer new, and the report stays', () {
    store.write(report('StateError'), at: DateTime.utc(2026, 12, 2));
    expect(store.unseen(), hasLength(1));
    store.markSeen(store.unseen());
    expect(store.unseen(), isEmpty);
    expect(store.list(), hasLength(1));
  });

  test('the newest ten are kept, each with its companions', () {
    for (var i = 0; i < 10; i++) {
      store.write(report('E$i'), at: DateTime.utc(2026, 12, 1, i));
    }
    // The oldest report's minidump goes with it.
    File(p.join(store.folder.path, 'report-20261201T000000Z.dmp')).writeAsStringSync('dump');
    for (var i = 10; i < 12; i++) {
      store.write(report('E$i'), at: DateTime.utc(2026, 12, 1, i));
    }
    final names = store.folder.listSync().map((e) => p.basename(e.path)).toSet();
    expect(store.list(), hasLength(CrashReport.kept));
    expect(names, isNot(contains('report-20261201T000000Z.txt')));
    expect(names, isNot(contains('report-20261201T000000Z.new')));
    expect(names, isNot(contains('report-20261201T000000Z.dmp')));
    expect(names, isNot(contains('report-20261201T010000Z.txt')));
    expect(names, contains('report-20261201T110000Z.txt'));
  });

  test('delete takes a report with its .new and .dmp; delete all leaves the switch', () {
    store.write(report('A'), at: DateTime.utc(2026, 12, 1));
    store.write(report('B'), at: DateTime.utc(2026, 12, 2));
    File(p.join(store.folder.path, 'report-20261202T000000Z.dmp')).writeAsStringSync('dump');
    expect(store.list().first.dumpName, 'report-20261202T000000Z.dmp');
    expect(store.setKeepDumps(true), isTrue);
    store.delete(store.list().first);
    expect(store.list().map((r) => r.name), ['report-20261201T000000Z.txt']);
    expect(File(p.join(store.folder.path, 'report-20261202T000000Z.dmp')).existsSync(), isFalse);
    store.deleteAll();
    expect(store.list(), isEmpty);
    expect(store.keepDumps, isTrue, reason: 'Delete all deletes reports, not the setting');
  });

  test('the minidump switch is the keep-dumps file: made, and removed', () {
    final marker = File(p.join(store.folder.path, CrashReport.keepDumpsFile));
    expect(store.keepDumps, isFalse);
    expect(store.setKeepDumps(true), isTrue);
    expect(marker.existsSync(), isTrue);
    expect(store.keepDumps, isTrue);
    expect(store.setKeepDumps(false), isTrue);
    expect(marker.existsSync(), isFalse);
    expect(store.keepDumps, isFalse);
  });

  test('a folder that is not there lists nothing; deleting it takes everything', () async {
    expect(store.list(), isEmpty);
    store.write(report('A'), at: DateTime.utc(2026, 12, 1));
    store.setKeepDumps(true);
    await store.deleteFolder();
    expect(store.folder.existsSync(), isFalse);
  });
}
