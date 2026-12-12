import 'dart:ffi' show Abi;
import 'dart:io' show File;
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:zestssh/services/crash_report_file.dart';
import 'package:zestssh/services/crash_reports/crash_report_store.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/error_report.dart';
import 'package:zestssh/utils/report_scrub.dart';

/// The app's own Dart errors that nothing caught, written as local crash
/// reports (`source: dart`, docs/crash-reports.md): what Flutter reports
/// ([flutterError]), what the zone and the platform dispatcher are left with
/// ([uncaught]), and what ends one of the app's isolates ([isolatePort]).
///
/// It only writes: how an error is logged or shown is left exactly as it was.
/// The message goes through [ReportScrub] first, and the stack is the trace's
/// lines (a release build's are addresses only, kept as they are so that
/// `flutter symbolize` can read them; any other line is scrubbed). Nothing is
/// sent anywhere.
abstract final class DartCrashCapture {
  /// Where reports go; null until [install], and nothing is written then.
  static CrashReportStore? store;

  /// The app's version and build, `5.0.1+327`.
  static String app = 'unknown';

  /// Whether errors are written: in a build for release or profiling. A debug
  /// build's errors (an overflow as a layout is worked on) are on its console.
  static bool active = !kDebugMode;

  /// The most reports one run writes, and the same error is written once: a
  /// widget that throws at every frame writes one report, not a folder of them.
  static const int maxPerRun = 5;

  static final Set<String> _written = {};
  static final Stopwatch _running = Stopwatch()..start();

  /// Sets where reports go and which app this is.
  static void install(CrashReportStore to, {required String appVersion}) {
    store = to;
    app = appVersion;
    // The watch is started here: a static is made on first use, and the first
    // use was the first report, which then said 0 ms of uptime (5.5.2).
    if (!_running.isRunning) _running.start();
  }

  /// For tests: back to nothing written.
  @visibleForTesting
  static void reset() {
    store = null;
    app = 'unknown';
    active = !kDebugMode;
    _written.clear();
    _running
      ..reset()
      ..start();
  }

  /// An error Flutter reports ([FlutterError.onError]). One it calls silent
  /// (an image that did not load, a lookup that is allowed to fail) is not a
  /// crash, nor [ignored] (a benign assertion the app already passes over).
  static void flutterError(FlutterErrorDetails details, {bool ignored = false}) {
    if (details.silent || ignored) return;
    record(details.exception, details.stack);
  }

  /// An error that nothing caught (the zone's, the platform dispatcher's).
  static void uncaught(Object error, StackTrace? stack) => record(error, stack);

  /// A port to give [Isolate.spawn] as `onError`: what ends that isolate is
  /// written as a report. One port for the run, whatever the isolates.
  static SendPort get isolatePort => (_isolatePort ??= _openIsolatePort()).sendPort;
  static RawReceivePort? _isolatePort;

  static RawReceivePort _openIsolatePort() {
    final port = RawReceivePort();
    port.handler = (Object? message) {
      // ([error as text, stack as text], as an isolate sends what ended it.)
      if (message is! List || message.isEmpty) return;
      final error = RemoteError('${message.first}', message.length > 1 ? '${message[1] ?? ''}' : '');
      record(error, error.stackTrace, kind: 'RemoteError');
    };
    // (It never keeps the app from ending.)
    port.keepIsolateAlive = false;
    return port;
  }

  /// Writes [error] as a report, where [active] and [store] say so; the file,
  /// or null. Never throws.
  static File? record(Object error, StackTrace? stack, {String? kind, DateTime? now}) {
    try {
      final to = store;
      if (!active || to == null || _written.length >= maxPerRun) return null;
      final report = build(
        error,
        stack,
        kind: kind,
        app: app,
        os: ErrorReport.systemLabel(),
        arch: archOf(Abi.current()),
        time: now ?? DateTime.now().toUtc(),
        uptimeMs: _running.elapsedMilliseconds,
      );
      // The same error, from the same place, once.
      final same = '${report.kind}|${report.message}|${report.frames.take(4).join('|')}';
      if (!_written.add(same)) return null;
      return to.write(report, at: now ?? DateTime.now().toUtc());
    } catch (_) {
      // A report is never in the way of the app.
      return null;
    }
  }

  /// The report of [error]: its kind, its message after [ReportScrub], and
  /// the stack's lines.
  @visibleForTesting
  static CrashReport build(
    Object error,
    StackTrace? stack, {
    String? kind,
    required String app,
    required String os,
    required String arch,
    required DateTime time,
    required int uptimeMs,
  }) {
    return CrashReport(
      fields: {
        'app': app,
        'os': os,
        'arch': arch,
        'source': 'dart',
        'time': isoSeconds(time),
        'uptime-ms': '$uptimeMs',
        'kind': kind ?? errorKind(error),
        'message': ReportScrub.scrub(error is RemoteError ? error.toString() : _said(error)),
      },
      frames: stackLines(stack),
    );
  }

  static String _said(Object error) {
    try {
      return '$error';
    } catch (_) {
      return '(the error could not be printed)';
    }
  }

  /// The lines of [stack], at most [CrashReport.maxFrames]. A release build's
  /// trace (the `*** *** ***` header, the `build_id`, `isolate_dso_base` and
  /// `isolate_instructions` lines, then `#00 abs ... virt ...` lines) is kept
  /// as it is, without its `pid:` line; any other line is scrubbed.
  @visibleForTesting
  static List<String> stackLines(StackTrace? stack) {
    if (stack == null) return const [];
    final out = <String>[];
    for (final raw in '$stack'.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('pid: ')) continue;
      out.add(_releaseLine.any((r) => r.hasMatch(line)) ? line : ReportScrub.scrub(line));
      if (out.length >= CrashReport.maxFrames) break;
    }
    return out;
  }

  static final List<RegExp> _releaseLine = [
    RegExp(r'^(\*\*\* )+\*\*\*$'),
    RegExp(r'^os: \S+ arch: \S+ comp: \S+ sim: \S+$'),
    RegExp(r"^build_id: '[0-9a-f]+'$"),
    RegExp(r'^isolate_dso_base: [0-9a-f]+, vm_dso_base: [0-9a-f]+$'),
    RegExp(r'^isolate_instructions: [0-9a-f]+, vm_instructions: [0-9a-f]+$'),
    RegExp(r'^#\d+ abs [0-9a-f]+(?: virt [0-9a-f]+)? _k[A-Za-z]+\+0x[0-9a-f]+$'),
    RegExp(r'^<asynchronous suspension>$'),
  ];

  /// The architecture as a report names it.
  static String archOf(Abi abi) {
    final name = abi.toString();
    if (name.endsWith('_x64')) return 'x86_64';
    if (name.endsWith('_arm64')) return 'arm64';
    if (name.endsWith('_arm')) return 'arm';
    if (name.endsWith('_ia32')) return 'x86';
    return name.substring(name.lastIndexOf('_') + 1);
  }

  /// [t] in UTC as a report's `time`: `2026-12-02T15:04:05Z`.
  static String isoSeconds(DateTime t) {
    final u = t.toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${u.year.toString().padLeft(4, '0')}-${two(u.month)}-${two(u.day)}T${two(u.hour)}:${two(u.minute)}:${two(u.second)}Z';
  }
}
