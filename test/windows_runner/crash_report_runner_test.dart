// The Windows runner's crash_report.cpp (local crash reports,
// docs/crash-reports.md), built with the C++ compiler of the PC's Visual
// Studio beside a harness of its own (crash_report_harness.cpp) with the
// deliberate crashes of Debug builds, and crashed: on the main thread and
// another, by stack overflow, an illegal instruction and abort(). Each run's
// LOCALAPPDATA is a folder of the test's own. The report must read as the
// format says, name the right exception and a frame in the harness, hold no
// path and no command line; the process must still end with its exception; a
// minidump only with keep-dumps. Where cdb is installed, tool/crash/symbolize
// must turn the report back into the function that crashed.
// Skipped where no Visual Studio with the C++ tools is installed.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/services/crash_report_file.dart';

import '../../tool/crash/symbolize.dart' as tool;

const _vswhere = r'C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe';

void main() {
  test(
    'a crash leaves a report, the process ends as before, and the report names the function',
    () async {
      final found = await Process.run(_vswhere, [
        '-latest',
        '-products',
        '*',
        '-requires',
        'Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
        '-property',
        'installationPath',
      ]);
      final install = '${found.stdout}'.trim();
      final vcvars = p.join(install, 'VC', 'Auxiliary', 'Build', 'vcvars64.bat');
      if (install.isEmpty || !File(vcvars).existsSync()) {
        markTestSkipped('No Visual Studio with the C++ tools on this PC');
        return;
      }
      final dir = await Directory.systemTemp.createTemp('zest_crash_report_');
      addTearDown(() => dir.delete(recursive: true));
      final runner = p.absolute('windows', 'runner');
      // As the runner is compiled (windows/CMakeLists.txt, runner/CMakeLists.txt),
      // with a PDB as a release has one. %% is one % in a .cmd file.
      final build = File(p.join(dir.path, 'build.cmd'))
        ..writeAsStringSync(
          [
            '@echo off',
            'call "$vcvars" >nul',
            'cd /d "${dir.path}"',
            'cl /nologo /EHsc /std:c++17 /W4 /WX /wd4100 /DNOMINMAX /DUNICODE /D_UNICODE /D_HAS_EXCEPTIONS=0 '
                '/DZEST_CRASH_TEST_TRIGGER "/DFLUTTER_VERSION=\\"9.8.7+654\\"" /O2 /Zi /I "$runner" '
                '"${p.absolute('test', 'windows_runner', 'crash_report_harness.cpp')}" '
                '"${p.join(runner, 'crash_report.cpp')}" /Fe:harness.exe '
                '/link /DEBUG:FULL /OPT:REF /OPT:ICF /PDBALTPATH:%%_PDB%%',
          ].join('\r\n'),
        );
      final built = await Process.run('cmd.exe', ['/d', '/c', build.path]);
      expect(built.exitCode, 0, reason: '${built.stdout}${built.stderr}');
      final harness = p.join(dir.path, 'harness.exe');

      // The report a run with --zest-crash-test=[how] leaves, and how it ended.
      Future<(CrashReport, String, int)> crash(String how, {bool keepDumps = false}) async {
        final local = await Directory(p.join(dir.path, 'local-$how${keepDumps ? '-dumps' : ''}')).create();
        final folder = Directory(p.join(local.path, 'com.affluentlabs.zestssh', 'crash-reports'));
        if (keepDumps) {
          folder.createSync(recursive: true);
          File(p.join(folder.path, CrashReport.keepDumpsFile)).createSync();
        }
        final run = await Process.run(
          harness,
          ['--zest-crash-test=$how'],
          environment: {'LOCALAPPDATA': local.path},
        ).timeout(const Duration(minutes: 1));
        final reports = folder.listSync().whereType<File>().where((f) => CrashReport.isReportName(p.basename(f.path)));
        expect(reports, hasLength(1), reason: '$how: one report in ${folder.path}');
        final file = reports.single;
        expect(File(p.join(folder.path, CrashReport.newMarkerFor(p.basename(file.path)))).existsSync(), isTrue,
            reason: '$how: the .new marker');
        final text = file.readAsStringSync();
        final report = CrashReport.parse(text);
        expect(report, isNotNull, reason: text);
        return (report!, text, run.exitCode);
      }

      final cases = {
        'access-violation': ('EXCEPTION_ACCESS_VIOLATION', 0xC0000005),
        'thread-access-violation': ('EXCEPTION_ACCESS_VIOLATION', 0xC0000005),
        // A call through a null pointer (5.4): the walk goes past frame 0 to its caller.
        'null-call': ('EXCEPTION_ACCESS_VIOLATION', 0xC0000005),
        'stack-overflow': ('EXCEPTION_STACK_OVERFLOW', 0xC00000FD),
        'illegal-instruction': ('EXCEPTION_ILLEGAL_INSTRUCTION', 0xC000001D),
        'abort': ('SIGABRT', 3),
      };
      for (final MapEntry(key: how, value: (kind, code)) in cases.entries) {
        final (report, text, exit) = await crash(how);
        expect(exit.toUnsigned(32), code, reason: '$how: ends with its exception, as before');
        expect(report.complete, isTrue, reason: text);
        expect(report.source, 'windows-runner');
        expect(report.app, '9.8.7+654');
        expect(report.arch, 'x86_64');
        expect(report.os, matches(RegExp(r'^Windows \d+\.\d+\.\d+$')));
        expect(report.kind, kind, reason: text);
        expect(report.thread, isNotNull);
        expect(report.places.any((pl) => pl?.module == 'harness.exe'), isTrue, reason: text);
        expect(ModuleEntry.parse(report.modules.first)!.facts['pdb'], startsWith('harness.pdb:'), reason: text);
        expect(report.fields.containsKey('dump'), isFalse, reason: '$how: no minidump without keep-dumps');
        for (final named in [dir.path, Platform.environment['USERPROFILE'] ?? '', r':\', '--zest-crash-test']) {
          if (named.isNotEmpty) expect(text, isNot(contains(named)), reason: '$how names $named');
        }
        if (how == 'access-violation') expect(report.fields['access'], 'write 0x0000000000000010');
        // The module the crashing thread was started in: the harness's own (its CRT start, or
        // CrashOnThread's).
        expect(report.fields['thread-start'], startsWith('harness.exe+'), reason: text);
        // Every other thread (5.4): on the thread case, the main thread waiting for it is listed,
        // started in the harness and waiting in it.
        if (how == 'thread-access-violation') {
          final main = report.threads.where((t) => t.contains(' start harness.exe+')).map((t) => t.split(' ').first);
          expect(main, isNotEmpty, reason: 'the main thread, started in the harness: $text');
          final id = main.first;
          expect(report.threads.where((t) => t.startsWith('$id ') && !t.contains(' start ')), isNotEmpty,
              reason: 'its frames: $text');
          expect(report.threads.any((t) => t.startsWith('${report.thread} ')), isFalse,
              reason: 'the crashing thread is not listed again: $text');
          expect(report.modules.any((m) => m.startsWith('ntdll.dll ')), isTrue, reason: text);
          expect(report.complete, isTrue);
        }
        if (how == 'null-call') {
          expect(report.fields['access'], 'execute 0x0000000000000000', reason: text);
          expect(report.places.first?.module, isNull, reason: 'frame 0 is the null it jumped to: $text');
          expect(report.places.length, greaterThan(1), reason: 'the caller is named: $text');
          expect(report.places[1]?.module, 'harness.exe', reason: text);
        }

        // The function that crashed, from the report and the build's PDB.
        if (how == 'access-violation' || how == 'thread-access-violation') {
          final named = await tool.symbolize(report, dir);
          if (named.contains('harness!')) {
            // Frame 0's function; CrashForTestIfAsked may be inlined into wmain at /O2.
            final first = named.split('\n').firstWhere((l) => l.trimLeft().startsWith('0 '), orElse: () => named);
            expect(
              first,
              how == 'access-violation' ? matches(RegExp('CrashForTestIfAsked|wmain')) : contains('CrashOnThread'),
              reason: named,
            );
            expect(first, contains('crash_report'), reason: 'the source file and line: $named');
          } else {
            printOnFailure('No cdb or llvm-symbolizer here: names not checked');
          }
        }
      }

      final (dumped, _, _) = await crash('thread-access-violation', keepDumps: true);
      final dump = dumped.fields['dump'];
      expect(dump, matches(RegExp(r'^report-\d{8}T\d{6}Z\.dmp$')));
    },
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 6)),
  );
}
