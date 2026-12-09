// The local crash report's format (docs/crash-reports.md), read and written by
// lib/services/crash_report_file.dart, against reports the native writers
// really wrote (test/fixtures/crash_reports: the Windows runner's, the Linux
// runner's handler and the Rust library's panic hook, each from a deliberate
// crash): each reads, writes back to the same text, and holds no path and no
// memory contents.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/services/crash_report_file.dart';

void main() {
  String fixture(String name) => File('test/fixtures/crash_reports/$name').readAsStringSync();
  const fixtures = ['windows-access-violation.txt', 'windows-threads.txt', 'linux-sigsegv.txt', 'rust-panic.txt'];

  group('reports the native writers wrote', () {
    for (final name in fixtures) {
      test('$name reads, and writes back to the same text', () {
        final text = fixture(name).replaceAll('\r\n', '\n');
        final report = CrashReport.parse(text)!;
        expect(report.complete, isTrue);
        expect(report.version, 1);
        expect(CrashReport.sources, contains(report.source));
        for (final key in ['app', 'os', 'arch', 'source', 'time', 'uptime-ms', 'thread', 'kind']) {
          expect(report.fields[key], isNotNull, reason: key);
        }
        expect(report.thread, isNotNull);
        expect(report.uptimeMs, isNotNull);
        expect(report.frames, isNotEmpty);
        expect(report.places, everyElement(isNotNull), reason: 'every native frame is a place');
        expect(report.modules.map(ModuleEntry.parse), everyElement(isNotNull));
        expect(report.format(), text);
        // And once more through the writer.
        final again = CrashReport.parse(report.format())!;
        expect(again.fields, report.fields);
        expect(again.frames, report.frames);
        expect(again.modules, report.modules);
        expect(again.threads, report.threads);
      });

      test('$name holds no path, no environment and no memory contents', () {
        final text = fixture(name);
        expect(text, isNot(matches(RegExp(r'[A-Za-z]:\\'))), reason: 'a Windows folder');
        expect(text, isNot(matches(RegExp(r'/(home|Users|tmp|root|mnt)/'))), reason: 'a Unix folder');
        expect(text, isNot(contains('PATH=')));
        expect(text, isNot(contains('--zest-crash-test')), reason: 'the command line');
        // Registers or bytes would be long runs of hex outside a place or an id.
        for (final line in text.split(RegExp(r'\r?\n'))) {
          if (line.startsWith('  ') || line.isEmpty) continue;
          expect(line, matches(RegExp(r'^([a-z-]+: .*|frames:|threads:|modules:|end|ZestSSH crash report 1)$')), reason: line);
        }
      });
    }

    test('the Windows report: the exception, its place, the module with its PDB id', () {
      final r = CrashReport.parse(fixture('windows-access-violation.txt'))!;
      expect(r.source, 'windows-runner');
      expect(r.kind, 'EXCEPTION_ACCESS_VIOLATION');
      expect(r.code, '0xc0000005');
      expect(r.fields['access'], 'write 0x0000000000000010');
      final first = r.places.first!;
      expect(first.module, 'zestssh.exe');
      expect(first.toString(), r.address);
      final exe = ModuleEntry.parse(r.modules.first)!;
      expect(exe.name, 'zestssh.exe');
      expect(exe.facts['pdb'], matches(RegExp(r'^zestssh\.pdb:[0-9A-F]{32}:\d+$')));
      expect(exe.facts['time'], matches(RegExp(r'^0x[0-9a-f]{8}$')));
    });

    test('the Windows report with the other threads (5.4): each start and frame a place, kept apart', () {
      final r = CrashReport.parse(fixture('windows-threads.txt'))!;
      expect(r.fields['thread-start'], 'harness.exe+0x2fe0');
      expect(r.frames, hasLength(3), reason: 'the crashing thread only');
      expect(r.threads, hasLength(12));
      for (final t in r.threads) {
        final parts = t.split(' ');
        expect(parts, hasLength(3), reason: t);
        expect(int.tryParse(parts[0]), isNotNull, reason: t);
        expect(parts[1] == 'start' || int.tryParse(parts[1]) != null, isTrue, reason: t);
        expect(FramePlace.parse(parts[2]), isNotNull, reason: t);
      }
    });

    test('the Linux report: the signal, the fault address, build ids', () {
      final r = CrashReport.parse(fixture('linux-sigsegv.txt'))!;
      expect(r.source, 'linux-runner');
      expect(r.kind, 'SIGSEGV');
      expect(r.code, '11/1');
      expect(r.fields['fault-address'], '0x0000000000000010');
      expect(ModuleEntry.parse(r.modules.first)!.facts['build-id'], matches(RegExp(r'^[0-9a-f]{40}$')));
    });

    test('the Rust report: the panic left out, its place from the crate on', () {
      final r = CrashReport.parse(fixture('rust-panic.txt'))!;
      expect(r.source, 'rust-panic');
      expect(r.kind, 'panic');
      expect(r.message, '(left out, 42 characters)');
      expect(r.location, startsWith('zest_native/src/'));
    });
  });

  group('the format', () {
    test('a report cut short reads, and says so', () {
      final whole = fixture('linux-sigsegv.txt').replaceAll('\r\n', '\n');
      final cut = whole.substring(0, whole.indexOf('modules:'));
      final r = CrashReport.parse(cut)!;
      expect(r.complete, isFalse);
      expect(r.kind, 'SIGSEGV');
      expect(r.frames, hasLength(5));
    });

    test('what is not a report reads as none', () {
      expect(CrashReport.parse(''), isNull);
      expect(CrashReport.parse('hello\nend\n'), isNull);
      expect(CrashReport.parse('ZestSSH crash report x\nend\n'), isNull);
    });

    test('unknown keys are kept; a later version still reads', () {
      final r = CrashReport.parse('ZestSSH crash report 2\napp: 6.0.0+400\nnew-key: something\nend\n')!;
      expect(r.version, 2);
      expect(r.fields['new-key'], 'something');
    });

    test('a Dart report keeps its trace lines as they are', () {
      final report = CrashReport(
        fields: {'app': '5.0.1+327', 'source': 'dart', 'kind': 'StateError', 'message': 'Bad state: <app data> gone'},
        frames: [
          '*** *** *** *** *** *** *** *** *** *** *** *** *** *** *** ***',
          "build_id: '0123456789abcdef0123456789abcdef'",
          'isolate_dso_base: 7ff6a0000000, vm_dso_base: 7ff6a0000000',
          '#00 abs 00007ff6a01b2c4f virt 00000000001b2c4f _kDartIsolateSnapshotInstructions+0x15a2cf',
        ],
      );
      final again = CrashReport.parse(report.format())!;
      expect(again.frames, report.frames);
      expect(again.places, everyElement(isNull), reason: 'trace lines are no module+offset');
    });

    test('a value is one line of at most 512 bytes, cut at a character', () {
      expect(CrashReport.cleanValue('a\nb\tc\x00d'), 'a b c d');
      final long = 'é' * 300; // 600 bytes
      final cut = CrashReport.cleanValue(long);
      expect(cut.runes.every((r) => r == 0xe9), isTrue);
      expect(cut.length, 256);
      final r = CrashReport.parse(CrashReport(fields: {'message': 'line one\nline two'}).format())!;
      expect(r.message, 'line one line two');
    });

    test('file names sort by time, and the .new marker beside each', () {
      final t = DateTime.utc(2026, 12, 2, 15, 4, 5);
      expect(CrashReport.fileNameFor(t), 'report-20261202T150405Z.txt');
      expect(CrashReport.fileNameFor(t, n: 2), 'report-20261202T150405Z-2.txt');
      expect(CrashReport.isReportName('report-20261202T150405Z.txt'), isTrue);
      expect(CrashReport.isReportName('report-20261202T150405Z-2.txt'), isTrue);
      expect(CrashReport.isReportName('report-20261202T150405Z.new'), isFalse);
      expect(CrashReport.isReportName('keep-dumps'), isFalse);
      expect(CrashReport.timeOfName('report-20261202T150405Z-2.txt'), t);
      expect(CrashReport.newMarkerFor('report-20261202T150405Z.txt'), 'report-20261202T150405Z.new');
    });

    test('places: a module, a region of memory, an address alone; never a path', () {
      final m = FramePlace.parse('flutter_windows.dll+0x3a1f2c')!;
      expect((m.module, m.offset), ('flutter_windows.dll', 0x3a1f2c));
      final r = FramePlace.parse('[0x0000020a51200000]+0x8a1c0')!;
      expect((r.regionBase, r.offset, r.isRegion), (0x20a51200000, 0x8a1c0, true));
      final a = FramePlace.parse('?+0x00007ffb12345678')!;
      expect((a.module, a.regionBase, a.offset), (null, null, 0x7ffb12345678));
      expect(FramePlace.parse(r'C:\x\zestssh.exe+0x10'), isNull);
      expect(FramePlace.parse('/usr/lib/libc.so.6+0x10'), isNull);
      expect(FramePlace.parse('zestssh.exe'), isNull);
      for (final text in ['zestssh.exe+0x1b2c4', '[0x0000020a51200000]+0x8a1c0', '?+0x00007ffb12345678']) {
        expect(FramePlace.parse(text).toString(), text);
      }
    });
  });
}
