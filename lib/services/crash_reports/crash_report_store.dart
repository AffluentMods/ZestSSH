import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:zestssh/services/crash_report_file.dart';
import 'package:zestssh/services/profiles/active_profile.dart';

/// The device's folder of local crash reports (docs/crash-reports.md): the
/// reports the desktop runners, the Rust library and the app wrote, what is
/// not yet shown, the switch for a Windows minidump, and deleting them.
///
/// The folder is the device's, not a profile's: it is inside the app's local
/// data folder ([ProfilePaths.base]), beside the profiles. A report holds no
/// person's data (docs/crash-reports.md, "What a report never holds"), and
/// nothing in it is ever sent: it stays here until the person shares one.
///
/// Every call is synchronous and small, so that the Dart side can write a
/// report from an error handler, and none throws: a folder that cannot be
/// read lists nothing.
class CrashReportStore {
  CrashReportStore(this.folder);

  final Directory folder;

  /// The folder on this device: `crash-reports` inside the app's local data
  /// folder, on a computer and on a phone.
  static Future<CrashReportStore> onThisDevice() async =>
      CrashReportStore(Directory(p.join((await ProfilePaths.base()).path, CrashReport.folderName)));

  /// The reports here, the newest first.
  List<StoredCrashReport> list() {
    final names = <String>{};
    final all = <String>[];
    try {
      if (!folder.existsSync()) return const [];
      for (final entry in folder.listSync(followLinks: false)) {
        if (entry is! File) continue;
        final name = p.basename(entry.path);
        names.add(name);
        if (CrashReport.isReportName(name)) all.add(name);
      }
    } on FileSystemException {
      return const [];
    }
    all.sort(_newestFirst);
    return [
      for (final name in all)
        StoredCrashReport._(
          File(p.join(folder.path, name)),
          isNew: names.contains(CrashReport.newMarkerFor(name)),
          dumpName: names.contains(_dumpNameFor(name)) ? _dumpNameFor(name) : null,
        ),
    ];
  }

  /// The reports not yet shown (a `.new` beside them), the newest first.
  List<StoredCrashReport> unseen() => [for (final r in list()) if (r.isNew) r];

  /// Takes the `.new` beside each of [reports]: they have been shown.
  void markSeen(Iterable<StoredCrashReport> reports) {
    for (final r in reports) {
      _delete(File(p.join(folder.path, CrashReport.newMarkerFor(r.name))));
    }
  }

  /// Writes [report] as a crash at [at] (the report's own time), with a `.new`
  /// beside it unless [markNew] is false, then keeps the newest
  /// [CrashReport.kept]. The file written, or null where it could not be.
  File? write(CrashReport report, {required DateTime at, bool markNew = true}) {
    try {
      folder.createSync(recursive: true);
      File? file;
      for (var n = 1; n < 1000; n++) {
        final candidate = File(p.join(folder.path, CrashReport.fileNameFor(at, n: n)));
        if (!candidate.existsSync()) {
          file = candidate;
          break;
        }
      }
      if (file == null) return null;
      file.writeAsStringSync(report.format(), flush: true);
      // Written after the report is whole: it means "not yet shown".
      if (markNew) File(p.join(folder.path, CrashReport.newMarkerFor(p.basename(file.path)))).writeAsStringSync('');
      prune();
      return file;
    } on FileSystemException {
      return null;
    }
  }

  /// Keeps the newest [keep] reports, deleting the older ones with their
  /// `.new` and `.dmp`.
  void prune({int keep = CrashReport.kept}) {
    final all = list();
    for (final old in all.skip(keep)) {
      delete(old);
    }
  }

  /// Deletes [report], its `.new` and its minidump.
  void delete(StoredCrashReport report) {
    _delete(report.file);
    _delete(File(p.join(folder.path, CrashReport.newMarkerFor(report.name))));
    _delete(File(p.join(folder.path, _dumpNameFor(report.name))));
  }

  /// Deletes every report here, with their `.new` and minidumps. The switch
  /// for minidumps ([keepDumps]) stays as it is.
  void deleteAll() {
    try {
      if (!folder.existsSync()) return;
      for (final entry in folder.listSync(followLinks: false)) {
        if (entry is! File) continue;
        final name = p.basename(entry.path);
        if (_reportFile.hasMatch(name)) _delete(entry);
      }
    } on FileSystemException {
      // (What could not be listed stays.)
    }
  }

  /// Whether a crash on Windows also writes a minidump: the `keep-dumps`
  /// file's presence (read by the runner at the moment of the crash).
  bool get keepDumps {
    try {
      return File(p.join(folder.path, CrashReport.keepDumpsFile)).existsSync();
    } on FileSystemException {
      return false;
    }
  }

  /// Turns the minidump on (makes `keep-dumps`) or off (removes it). False
  /// where the file could not be made or removed.
  bool setKeepDumps(bool on) {
    final marker = File(p.join(folder.path, CrashReport.keepDumpsFile));
    try {
      if (on) {
        folder.createSync(recursive: true);
        marker.writeAsStringSync('');
      } else if (marker.existsSync()) {
        marker.deleteSync();
      }
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// Deletes the whole folder: every report, minidump, marker and what the
  /// phone's own crash records were last read up to (Delete all local data).
  Future<void> deleteFolder() async {
    try {
      if (await folder.exists()) await folder.delete(recursive: true);
    } on FileSystemException {
      // (A folder that would not go is left; the next wipe tries again.)
    }
  }

  static void _delete(File file) {
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // (Left for the next delete.)
    }
  }

  static String _dumpNameFor(String reportName) => '${reportName.substring(0, reportName.length - 4)}.dmp';

  /// A report and its companions: `.txt`, `.new`, `.dmp`.
  static final RegExp _reportFile = RegExp(r'^report-\d{8}T\d{6}Z(?:-\d+)?\.(?:txt|new|dmp)$');

  /// By time, then by the number of a second report in the same second.
  static int _newestFirst(String a, String b) {
    final ta = CrashReport.timeOfName(a)!;
    final tb = CrashReport.timeOfName(b)!;
    final byTime = tb.compareTo(ta);
    if (byTime != 0) return byTime;
    return _nth(b).compareTo(_nth(a));
  }

  static int _nth(String name) {
    final m = RegExp(r'-(\d+)\.txt$').firstMatch(name);
    return m == null ? 1 : int.parse(m.group(1)!);
  }
}

/// One report in the folder.
class StoredCrashReport {
  StoredCrashReport._(this.file, {required this.isNew, this.dumpName});

  final File file;

  /// Whether it has not been shown yet (a `.new` beside it).
  final bool isNew;

  /// The minidump's file name beside it (Windows, with the switch on).
  final String? dumpName;

  String get name => p.basename(file.path);

  /// When it crashed, from the file's name (UTC).
  DateTime get time => CrashReport.timeOfName(name)!;

  /// The most of a report read: a writer keeps one to 64 KB.
  static const int _maxRead = 256 * 1024;

  /// The file's text as it was written; null where it cannot be read.
  String? text() {
    try {
      final raf = file.openSync();
      try {
        return utf8.decode(raf.readSync(_maxRead), allowMalformed: true);
      } finally {
        raf.closeSync();
      }
    } on FileSystemException {
      return null;
    }
  }

  /// The report read, or null where it is none.
  CrashReport? read() {
    final t = text();
    return t == null ? null : CrashReport.parse(t);
  }
}
