import 'dart:io' show Platform;

import 'package:package_info_plus/package_info_plus.dart';
import 'package:zest_native/zest_native.dart' show installCrashReports;
import 'package:zestssh/services/crash_reports/crash_report_store.dart';
import 'package:zestssh/services/crash_reports/dart_crash_capture.dart';
import 'package:zestssh/services/crash_reports/phone_crash_records.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/error_report.dart';
import 'package:zestssh/utils/logger.dart';

/// Local crash reports on this device, once [startCrashReports] has run: the
/// folder, and which app and system a report names.
class CrashReportsHere {
  const CrashReportsHere({required this.store, required this.app, required this.os});

  final CrashReportStore store;
  final String app;
  final String os;

  /// Set by [startCrashReports]; null before, and where it could not start.
  static CrashReportsHere? current;
}

/// Starts local crash reports (docs/crash-reports.md), early in the app's
/// start: the Rust library writes a report of a panic from now on
/// ([installCrashReports], with [native]), and the app's own Dart errors that
/// nothing caught are written too ([DartCrashCapture]). Nothing is sent
/// anywhere. Never throws; null where the folder could not be found.
Future<CrashReportsHere?> startCrashReports({bool native = true}) async {
  try {
    final store = await CrashReportStore.onThisDevice();
    var app = 'unknown';
    try {
      final info = await PackageInfo.fromPlatform();
      app = info.buildNumber.isEmpty ? info.version : '${info.version}+${info.buildNumber}';
    } catch (_) {
      // (The report says unknown.)
    }
    final os = ErrorReport.systemLabel();
    if (native) {
      try {
        installCrashReports(store.folder.path, app: app, os: os);
      } catch (e) {
        // A build without the native library has no Rust panic to write.
        AppLogger.warning('Crash reports of the native library were not set up (${errorKind(e)})');
      }
    }
    DartCrashCapture.install(store, appVersion: app);
    return CrashReportsHere.current = CrashReportsHere(store: store, app: app, os: os);
  } catch (e) {
    AppLogger.warning('Crash reports were not set up (${errorKind(e)})');
    return null;
  }
}

/// Reads what the phone itself recorded of the app's crashes since the last
/// start into reports (Android's exits, iOS's MetricKit). Nothing on a
/// computer, whose runners write their own.
Future<int> importPhoneCrashRecords({PhoneCrashRecords? records}) async {
  final here = CrashReportsHere.current;
  if (here == null || !(Platform.isAndroid || Platform.isIOS)) return 0;
  final reader = records ?? PhoneCrashRecords(here.store, app: here.app, os: here.os);
  return reader.import(android: Platform.isAndroid, ios: Platform.isIOS);
}
