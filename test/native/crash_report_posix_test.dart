// Local crash reports on Linux (native/crash_reports/zest_crash_posix.c, the
// Linux and macOS runners' handler): native/crash_reports/test/run_posix_test.sh
// builds a test program with the handler, crashes it with SIGSEGV (on the
// main thread and another), SIGABRT, SIGILL and SIGFPE, and checks each report
// (the format, the signal, frames addr2line turns into the function that
// crashed, no path, no environment), the newest 10 kept, and the folder
// path_provider gives the app. Linux only (a C compiler and addr2line).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'a crash leaves a report in the app folder, and the process ends as before',
    () async {
      final run = await Process.run('bash', ['native/crash_reports/test/run_posix_test.sh']);
      final said = '${run.stdout}${run.stderr}';
      expect(run.exitCode, 0, reason: said);
      expect(said, isNot(contains('FAIL')));
      expect(said, contains('failed 0'));
    },
    skip: !Platform.isLinux,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
