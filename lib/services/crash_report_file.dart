/// The local crash report's file format (docs/crash-reports.md): read and
/// written here, by the app and by tool/crash/symbolize.dart. Plain Dart, no
/// Flutter, so a command-line tool can use it.
///
/// A report is written on the device only, by the desktop runners, the Rust
/// library or the app, and never sent anywhere.
library;

/// One crash report, as [CrashReport.parse] reads it.
class CrashReport {
  CrashReport({
    required this.fields,
    this.frames = const [],
    this.threads = const [],
    this.modules = const [],
    this.version = CrashReport.formatVersion,
    this.complete = true,
  });

  /// The format's version this library writes.
  static const int formatVersion = 1;

  /// The first line, before the version.
  static const String magic = 'ZestSSH crash report';

  /// The folder inside the app's local data folder (ProfilePaths.base()).
  static const String folderName = 'crash-reports';

  /// The marker file whose presence turns the Windows minidump on.
  static const String keepDumpsFile = 'keep-dumps';

  /// A report's companion that says it has not been shown yet.
  static const String newSuffix = '.new';

  /// How many reports the folder keeps.
  static const int kept = 10;

  /// The longest value a writer keeps, in UTF-8 bytes.
  static const int maxValueBytes = 512;

  /// The most frames a report lists.
  static const int maxFrames = 64;

  /// The writers ([source] values) this version knows.
  static const Set<String> sources = {
    'windows-runner', 'linux-runner', 'macos-runner', 'rust-panic', 'dart', //
    // A phone's own record of a crash, read by the app at its next start.
    'android', 'ios',
  };

  /// Every `key: value` line, in the order read (or to be written).
  final Map<String, String> fields;

  /// The `frames:` entries, crashing frame first, without their index.
  final List<String> frames;

  /// The `threads:` entries (5.4, the Windows runner): every other thread of the process at the
  /// moment of the crash, as written: `<id> start <place>`, then `<id> <index> <place>` for each
  /// of its frames.
  final List<String> threads;

  /// The `modules:` entries, as written.
  final List<String> modules;

  /// The format version on the first line.
  final int version;

  /// Whether the report ended with its `end` line (false: cut short).
  final bool complete;

  String? get app => fields['app'];
  String? get os => fields['os'];
  String? get arch => fields['arch'];
  String? get source => fields['source'];
  String? get time => fields['time'];
  String? get kind => fields['kind'];
  String? get code => fields['code'];
  String? get message => fields['message'];
  String? get location => fields['location'];
  String? get address => fields['address'];
  int? get thread => int.tryParse(fields['thread'] ?? '');
  int? get uptimeMs => int.tryParse(fields['uptime-ms'] ?? '');

  /// The frames read as places; an entry that is not a module+offset (a Dart
  /// trace's line) is null.
  List<FramePlace?> get places => [for (final f in frames) FramePlace.parse(f)];

  /// Reads [text]; null when it is not a crash report (no first line naming
  /// the format). A report cut short reads with [complete] false.
  static CrashReport? parse(String text) {
    final lines = text.replaceAll('\r\n', '\n').split('\n');
    if (lines.isEmpty) return null;
    final first = lines.first.trim();
    if (!first.startsWith('$magic ')) return null;
    final version = int.tryParse(first.substring(magic.length + 1).trim());
    if (version == null || version < 1) return null;
    final fields = <String, String>{};
    final frames = <String>[];
    final threads = <String>[];
    final modules = <String>[];
    List<String>? list;
    var complete = false;
    for (final line in lines.skip(1)) {
      if (line.isEmpty) continue;
      if (line == 'end') {
        complete = true;
        break;
      }
      if (line.startsWith('  ')) {
        if (list == null) continue;
        final entry = line.substring(2);
        if (identical(list, frames)) {
          // "<index> <place>": the index is the entry's position.
          final space = entry.indexOf(' ');
          frames.add(space < 0 ? entry : entry.substring(space + 1));
        } else {
          list.add(entry);
        }
        continue;
      }
      if (line == 'frames:') {
        list = frames;
        continue;
      }
      if (line == 'threads:') {
        list = threads;
        continue;
      }
      if (line == 'modules:') {
        list = modules;
        continue;
      }
      list = null;
      final colon = line.indexOf(': ');
      if (colon <= 0) continue;
      fields[line.substring(0, colon)] = line.substring(colon + 2);
    }
    return CrashReport(
        fields: fields, frames: frames, threads: threads, modules: modules, version: version, complete: complete);
  }

  /// The report as a file holds it.
  String format() {
    final out = StringBuffer('$magic $version\n');
    for (final e in fields.entries) {
      out.write('${cleanValue(e.key)}: ${cleanValue(e.value)}\n');
    }
    if (frames.isNotEmpty) {
      out.write('frames:\n');
      for (var i = 0; i < frames.length && i < maxFrames; i++) {
        out.write('  $i ${cleanValue(frames[i])}\n');
      }
    }
    if (threads.isNotEmpty) {
      out.write('threads:\n');
      for (final t in threads) {
        out.write('  ${cleanValue(t)}\n');
      }
    }
    if (modules.isNotEmpty) {
      out.write('modules:\n');
      for (final m in modules) {
        out.write('  ${cleanValue(m)}\n');
      }
    }
    out.write('end\n');
    return out.toString();
  }

  /// [value] as one line: control characters as spaces, at most
  /// [maxValueBytes] bytes of UTF-8 (cut at a character's start).
  static String cleanValue(String value) {
    final one = value.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ');
    var bytes = 0;
    final out = StringBuffer();
    for (final rune in one.runes) {
      final size = rune < 0x80 ? 1 : (rune < 0x800 ? 2 : (rune < 0x10000 ? 3 : 4));
      if (bytes + size > maxValueBytes) break;
      bytes += size;
      out.writeCharCode(rune);
    }
    return out.toString();
  }

  /// A report's file name for a crash at [utc]: `report-20261202T150405Z.txt`,
  /// or with `-<n>` for the [n]th in the same second (n from 2).
  static String fileNameFor(DateTime utc, {int n = 1}) {
    final t = utc.toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    final stamp = '${t.year.toString().padLeft(4, '0')}${two(t.month)}${two(t.day)}'
        'T${two(t.hour)}${two(t.minute)}${two(t.second)}Z';
    return n <= 1 ? 'report-$stamp.txt' : 'report-$stamp-$n.txt';
  }

  /// Whether [name] is a report's file name.
  static bool isReportName(String name) => _reportName.hasMatch(name);

  /// The UTC time a report's file name gives, or null.
  static DateTime? timeOfName(String name) {
    final m = _reportName.firstMatch(name);
    if (m == null) return null;
    int g(int i) => int.parse(m.group(i)!);
    return DateTime.utc(g(1), g(2), g(3), g(4), g(5), g(6));
  }

  /// A report file's `.new` companion's name (`report-...new`).
  static String newMarkerFor(String reportName) => '${reportName.substring(0, reportName.length - 4)}$newSuffix';

  static final RegExp _reportName = RegExp(r'^report-(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z(?:-\d+)?\.txt$');
}

/// Where a frame is: a module and an offset into it, a region of memory that
/// is no module and an offset into it, or an address alone.
class FramePlace {
  const FramePlace({this.module, this.regionBase, required this.offset});

  /// The module's file name; null for a region or an address alone.
  final String? module;

  /// Where the region starts (`[0x...]`); null for a module or an address.
  final int? regionBase;

  /// The offset into the module or region; the address itself otherwise.
  final int offset;

  bool get isModule => module != null;
  bool get isRegion => regionBase != null;

  /// Reads `zestssh.exe+0x1b2c4`, `[0x20a51200000]+0x8a1c0` or `?+0x7ffb1234`.
  static FramePlace? parse(String text) {
    final plus = text.lastIndexOf('+0x');
    if (plus <= 0) return null;
    final offset = int.tryParse(text.substring(plus + 3), radix: 16);
    if (offset == null) return null;
    final where = text.substring(0, plus);
    if (where == '?') return FramePlace(offset: offset);
    if (where.startsWith('[0x') && where.endsWith(']')) {
      final base = int.tryParse(where.substring(3, where.length - 1), radix: 16);
      return base == null ? null : FramePlace(regionBase: base, offset: offset);
    }
    if (where.contains(' ') || where.contains('/') || where.contains(r'\')) return null;
    return FramePlace(module: where, offset: offset);
  }

  @override
  String toString() {
    final off = '+0x${offset.toRadixString(16)}';
    if (module != null) return '$module$off';
    if (regionBase != null) return '[0x${regionBase!.toRadixString(16).padLeft(16, '0')}]$off';
    return '?+0x${offset.toRadixString(16).padLeft(16, '0')}';
  }
}

/// A `modules:` entry: the module's name and its `key=value` facts
/// (`pdb`, `build-id`, `uuid`, `time`, `size`).
class ModuleEntry {
  const ModuleEntry(this.name, this.facts);

  final String name;
  final Map<String, String> facts;

  static ModuleEntry? parse(String text) {
    final parts = text.split(' ').where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return null;
    final facts = <String, String>{};
    for (final p in parts.skip(1)) {
      final eq = p.indexOf('=');
      if (eq > 0) facts[p.substring(0, eq)] = p.substring(eq + 1);
    }
    return ModuleEntry(parts.first, facts);
  }
}
