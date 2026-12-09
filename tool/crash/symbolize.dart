// Turns a local crash report (docs/crash-reports.md) into function names and
// lines, with the symbols kept for the build that crashed:
//
//   dart run tool/crash/symbolize.dart <report.txt> <symbols folder>
//
// The symbols folder is a release's (kept privately, never shipped): the
// Windows runner's and zest_native's PDBs beside the shipped zestssh.exe and
// zest_native.dll, Linux's libzest_native.so with its .debug file, macOS's
// dSYMs, and the Dart split debug info (app.<platform>-<arch>.symbols). It is
// searched through, whatever its layout.
//
// What it uses, where installed: on Windows cdb (Debugging Tools for Windows,
// or WinDbg's cdbX64) or llvm-symbolizer; elsewhere addr2line or
// llvm-symbolizer, atos on a Mac; `flutter symbolize` for a Dart report. A
// frame it cannot name is printed as it is, with why.
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:zestssh/services/crash_report_file.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln('usage: dart run tool/crash/symbolize.dart <report.txt> <symbols folder>');
    exitCode = 64;
    return;
  }
  final report = CrashReport.parse(File(args[0]).readAsStringSync());
  if (report == null) {
    stderr.writeln('${args[0]} is not a ZestSSH crash report');
    exitCode = 65;
    return;
  }
  final symbols = Directory(args[1]);
  if (!symbols.existsSync()) {
    stderr.writeln('no folder ${args[1]}');
    exitCode = 66;
    return;
  }
  stdout.write(await symbolize(report, symbols));
}

/// The report's header and each frame with its function and line.
Future<String> symbolize(CrashReport report, Directory symbols) async {
  final out = StringBuffer();
  for (final key in ['app', 'os', 'arch', 'source', 'time', 'kind', 'code', 'message', 'location', 'address']) {
    final v = report.fields[key];
    if (v != null) out.writeln('$key: $v');
  }
  if (!report.complete) out.writeln('(the report was cut short: its last line is missing)');
  final files = symbols.listSync(recursive: true).whereType<File>().toList();
  final dirs = symbols.listSync(recursive: true).whereType<Directory>().toList();

  if (report.source == 'dart') {
    out.write(await _dart(report, files));
    return out.toString();
  }

  // Checks the binaries kept with the symbols against the build that crashed.
  for (final m in report.modules.map(ModuleEntry.parse).whereType<ModuleEntry>()) {
    final binary = _find(files, m.name);
    final time = m.facts['time'];
    final size = m.facts['size'];
    if (binary == null || time == null) continue;
    final pe = _peFacts(binary);
    if (pe == null) continue;
    final same = int.tryParse(time.substring(2), radix: 16) == pe.time &&
        (size == null || int.tryParse(size.substring(2), radix: 16) == pe.size);
    if (!same) {
      out.writeln('warning: ${binary.path} is not the ${m.name} that crashed '
          '(time 0x${pe.time.toRadixString(16)} size 0x${pe.size.toRadixString(16)}, the report has $time $size): '
          'its names can be wrong');
    }
  }

  final places = report.places;
  // The other threads' entries (5.4): `<id> start <place>` and `<id> <index> <place>`, after the
  // crashing thread's frames in one list of places, so each module is looked up once.
  final threadEntries = [
    for (final t in report.threads)
      () {
        final parts = t.split(' ');
        return parts.length < 3 ? null : (head: '${parts[0]} ${parts[1]}', exact: parts[1] == 'start' || parts[1] == '0',
            place: FramePlace.parse(parts.sublist(2).join(' ')));
      }(),
  ];
  final all = [
    for (var i = 0; i < places.length; i++) (place: places[i], exact: i == 0),
    for (final t in threadEntries) (place: t?.place, exact: t?.exact ?? true),
  ];
  final names = <int, String>{};
  // One tool run per module, with all of its frames.
  final byModule = <String, List<int>>{};
  for (var i = 0; i < all.length; i++) {
    final place = all[i].place;
    if (place != null && place.isModule) byModule.putIfAbsent(place.module!, () => []).add(i);
  }
  for (final entry in byModule.entries) {
    final module = entry.key;
    // A return address points after its call: the call is one byte before (a crashing frame and
    // a thread's start are where they are).
    final offsets = [for (final i in entry.value) all[i].place!.offset - (all[i].exact ? 0 : 1)];
    final found = await _module(module, offsets, files, dirs);
    for (var k = 0; k < entry.value.length; k++) {
      if (k < found.length && found[k] != null) names[entry.value[k]] = found[k]!;
    }
  }
  out.writeln('frames:');
  for (var i = 0; i < report.frames.length; i++) {
    final place = places[i];
    var name = names[i];
    if (name == null && place != null && place.isRegion) {
      name = '(memory that is no module: on Windows, Dart code; '
          'llvm-symbolizer --obj=<app.windows-x64.symbols> 0x${place.offset.toRadixString(16)})';
    }
    out.writeln('  ${i.toString().padLeft(2)} ${report.frames[i].padRight(40)} ${name ?? ''}'.trimRight());
  }
  if (report.threads.isNotEmpty) {
    out.writeln('threads:');
    for (var k = 0; k < report.threads.length; k++) {
      final t = threadEntries[k];
      if (t == null) {
        out.writeln('  ${report.threads[k]}');
        continue;
      }
      final place = t.place;
      var name = names[places.length + k];
      if (name == null && place != null && place.isRegion) name = '(memory that is no module: on Windows, Dart code)';
      final where = report.threads[k].substring(t.head.length + 1);
      out.writeln('  ${t.head.padRight(14)} ${where.padRight(40)} ${name ?? ''}'.trimRight());
    }
  }
  return out.toString();
}

/// The file named [name]; of several, one with its PDB beside it (a folder can also keep the
/// shipped binaries, which a symbolizer cannot use without one).
File? _find(List<File> files, String name) {
  final named = [for (final f in files) if (p.basename(f.path).toLowerCase() == name.toLowerCase()) f];
  return named.where((f) => File(p.setExtension(f.path, '.pdb')).existsSync()).firstOrNull ?? named.firstOrNull;
}

/// Names for [offsets] in [module], in order; null where none was found.
Future<List<String?>> _module(String module, List<int> offsets, List<File> files, List<Directory> dirs) async {
  final ext = p.extension(module).toLowerCase();
  if (ext == '.exe' || ext == '.dll') {
    final binary = _find(files, module);
    if (binary == null) return [];
    final cdb = _which(['cdb.exe', 'cdbX64.exe', 'cdb']);
    if (cdb != null) return _cdb(cdb, binary, offsets);
    final llvm = _which(['llvm-symbolizer.exe', 'llvm-symbolizer']);
    if (llvm != null) {
      final pe = _peFacts(binary);
      return _llvm(llvm, binary.path, [for (final o in offsets) (pe?.imageBase ?? 0) + o]);
    }
    return [];
  }
  // A dSYM's DWARF on a Mac.
  final dsym = dirs.where((d) => p.basename(d.path).toLowerCase().startsWith('${module.toLowerCase()}.')).firstOrNull;
  if (Platform.isMacOS && dsym != null) {
    final dwarf = Directory(p.join(dsym.path, 'Contents', 'Resources', 'DWARF')).listSync().whereType<File>().firstOrNull;
    if (dwarf != null) {
      final base = module.contains('.') ? 0 : 0x100000000;
      final r = await Process.run('atos', [
        '-o',
        dwarf.path,
        '-l',
        '0x${base.toRadixString(16)}',
        for (final o in offsets) '0x${(base + o).toRadixString(16)}',
      ]);
      return '${r.stdout}'.split('\n').where((l) => l.trim().isNotEmpty).toList();
    }
  }
  // ELF: its .debug file, else the Dart symbols for libapp.so, else itself.
  File? elf = _find(files, '$module.debug');
  if (elf == null && module == 'libapp.so') {
    elf = files.where((f) => RegExp(r'^app\.(linux|android)-.*\.symbols$').hasMatch(p.basename(f.path))).firstOrNull;
  }
  elf ??= _find(files, module);
  if (elf == null) return [];
  final llvm = _which(['llvm-symbolizer', 'llvm-symbolizer.exe']);
  if (llvm != null) return _llvm(llvm, elf.path, offsets);
  final addr2line = _which(['addr2line']);
  if (addr2line == null) return [];
  final r = await Process.run(addr2line, ['-f', '-C', '-e', elf.path, for (final o in offsets) '0x${o.toRadixString(16)}']);
  final lines = '${r.stdout}'.split('\n');
  return [
    for (var i = 0; i + 1 < lines.length; i += 2) '${lines[i].trim()}  ${lines[i + 1].trim()}',
  ];
}

Future<List<String?>> _cdb(String cdb, File binary, List<int> offsets) async {
  final name = p.basenameWithoutExtension(binary.path);
  final commands = [
    for (final o in offsets) ...['.echo ZEST-FRAME', 'ln $name+0x${o.toRadixString(16)}'],
    '.echo ZEST-END',
    'q',
  ].join(';');
  final r = await Process.run(cdb, ['-z', binary.path, '-y', binary.parent.path, '-lines', '-c', commands]);
  final text = '${r.stdout}';
  // The marks as cdb echoes them, each on a line of its own (the command line it
  // repeats first holds them too).
  final parts = text.split(RegExp(r'^ZEST-FRAME\r?$', multiLine: true)).skip(1).toList();
  return [
    for (final part in parts)
      () {
        // "C:\...\crash_report.cpp(612)+0x5" where lines are known, then
        // "(00000001`40012345)   zestssh!CrashOnThread+0x12   |  (...)   zestssh!Next".
        final block = part.split(RegExp(r'^ZEST-END\r?$', multiLine: true)).first;
        // (A name can hold spaces: `anonymous namespace'.)
        final function = RegExp(r'^\([0-9a-f`]+\)\s+(.+?)(?:\s+\|.*)?\r?$', multiLine: true).firstMatch(block);
        if (function == null) return null;
        final source = RegExp(r'^(.+)\((\d+)\)(?:\+0x[0-9a-f]+)?\s*$', multiLine: true).firstMatch(block);
        return source == null
            ? function.group(1)
            : '${function.group(1)}  ${_shortSource(source.group(1)!.trim())}:${source.group(2)}';
      }(),
  ];
}

Future<List<String?>> _llvm(String llvm, String obj, List<int> addresses) async {
  final r = await Process.run(llvm, [
    '--obj=$obj',
    '--functions=linkage',
    '--demangle',
    for (final a in addresses) '0x${a.toRadixString(16)}',
  ]);
  final blocks = '${r.stdout}'.split(RegExp(r'\r?\n\r?\n'));
  return [
    for (final b in blocks)
      if (b.trim().isNotEmpty)
        () {
          final lines = b.trim().split(RegExp(r'\r?\n'));
          return lines.length >= 2 ? '${lines[0]}  ${_shortSource(lines[1])}' : lines[0];
        }(),
  ];
}

/// A source path from its repository or crate folder on.
String _shortSource(String path) {
  final norm = path.replaceAll(r'\', '/');
  for (final top in ['/windows/runner/', '/linux/runner/', '/native/', '/packages/', '/src/']) {
    final i = norm.indexOf(top);
    if (i >= 0) return norm.substring(i + 1);
  }
  return norm;
}

Future<String> _dart(CrashReport report, List<File> files) async {
  final os = switch (report.os?.split(' ').first.toLowerCase()) {
    'windows' => 'windows',
    'linux' => 'linux',
    'macos' => 'darwin',
    'android' => 'android',
    'ios' => 'ios',
    _ => '',
  };
  final arch = switch (report.arch) {
    'x86_64' => 'x64',
    'arm64' => 'arm64',
    'arm' => 'arm',
    _ => '',
  };
  final symbols = files.where((f) => p.basename(f.path) == 'app.$os-$arch.symbols').firstOrNull;
  if (symbols == null) return '(no app.$os-$arch.symbols in the symbols folder)\n';
  final trace = File(p.join(Directory.systemTemp.path, 'zest_dart_trace_$pid.txt'))
    ..writeAsStringSync('${report.frames.join('\n')}\n');
  try {
    final r = await Process.run(
      Platform.isWindows ? 'flutter.bat' : 'flutter',
      ['symbolize', '-i', trace.path, '-d', symbols.path],
    );
    return '${r.stdout}${r.stderr}';
  } finally {
    trace.deleteSync();
  }
}

String? _which(List<String> names) {
  final sep = Platform.isWindows ? ';' : ':';
  final dirs = [
    ...(Platform.environment['PATH'] ?? '').split(sep),
    if (Platform.isWindows) p.join(Platform.environment['LOCALAPPDATA'] ?? '', 'Microsoft', 'WindowsApps'),
  ];
  for (final d in dirs) {
    if (d.isEmpty) continue;
    for (final n in names) {
      final path = p.join(d, n);
      // WinDbg's cdbX64 is an app execution alias, which reads as no file.
      if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound) return path;
    }
  }
  return null;
}

/// A PE file's TimeDateStamp, SizeOfImage and ImageBase.
({int time, int size, int imageBase})? _peFacts(File file) {
  try {
    final raf = file.openSync();
    try {
      final head = raf.readSync(4096);
      final b = ByteData.sublistView(head);
      if (head.length < 0x40 || b.getUint16(0, Endian.little) != 0x5A4D) return null;
      final nt = b.getUint32(0x3C, Endian.little);
      if (nt + 24 + 64 > head.length || b.getUint32(nt, Endian.little) != 0x4550) return null;
      final time = b.getUint32(nt + 8, Endian.little);
      final opt = nt + 24;
      final magic = b.getUint16(opt, Endian.little);
      final imageBase = magic == 0x20B ? b.getUint64(opt + 24, Endian.little) : b.getUint32(opt + 28, Endian.little);
      return (time: time, size: b.getUint32(opt + 56, Endian.little), imageBase: imageBase);
    } finally {
      raf.closeSync();
    }
  } on FileSystemException {
    return null;
  }
}
