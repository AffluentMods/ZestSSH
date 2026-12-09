import 'dart:io';

import 'package:test/test.dart';
import 'package:zest_native/zest_native.dart';

void main() {
  test('the Rust library is built, loaded and answers with its name and version', () {
    expect(zestNativeVersion(), 'zest_native 0.1.0');
  });

  test('crash reports are set up through the C function, and keep the newest ten', () {
    final folder = Directory.systemTemp.createTempSync('zest_crash_reports_');
    addTearDown(() => folder.deleteSync(recursive: true));
    for (var d = 10; d < 22; d++) {
      File('${folder.path}/report-202611${d}T120000Z.txt').writeAsStringSync('x');
      File('${folder.path}/report-202611${d}T120000Z.new').writeAsStringSync('');
    }
    expect(installCrashReports(folder.path, app: '9.8.7+654', os: 'TestOS 1.0'), isTrue);
    final names = folder.listSync().map((e) => e.uri.pathSegments.last).toSet();
    expect(names.where((n) => n.endsWith('.txt')), hasLength(10));
    expect(names, isNot(contains('report-20261110T120000Z.txt')));
    expect(names, isNot(contains('report-20261111T120000Z.new')));
    expect(names, contains('report-20261121T120000Z.txt'));
    expect(installCrashReports('', app: '9.8.7+654', os: 'TestOS 1.0'), isFalse, reason: 'no folder');
  });
}
