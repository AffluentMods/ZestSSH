import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show MethodCall, MethodChannel;
import 'package:path/path.dart' as p;
import 'package:zestssh/services/crash_report_file.dart';
import 'package:zestssh/services/crash_reports/crash_report_store.dart';
import 'package:zestssh/services/crash_reports/dart_crash_capture.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/logger.dart';

/// A phone's own records of the app's crashes, read at each start into local
/// crash reports (docs/crash-reports.md): Android's ApplicationExitInfo
/// (Android 11 and later: a Java crash, a native crash with its tombstone, an
/// ANR with its thread dump) as `source: android`, and iOS's MetricKit crash
/// diagnostics as `source: ios`.
///
/// Of a record only the frames' modules and offsets, the signal or the
/// exception's kind and the thread are kept: never a tombstone's registers,
/// memory, open files, logs or command line, never a message, never a device's
/// name. Each record is written once: what was read is noted in the folder
/// (`android-exits-seen`, `ios-seen`). The first start that finds no note reads
/// nothing, and notes what is there: a crash from before this version, or one
/// whose report was deleted with the app's data, is not brought back.
class PhoneCrashRecords {
  PhoneCrashRecords(this.store, {MethodChannel? channel, required this.app, required this.os})
      : channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'zestssh/crash_records';

  final CrashReportStore store;
  final MethodChannel channel;

  /// This app's version and build, `5.0.1+327`.
  final String app;

  /// The system as a report names it ([ErrorReport.systemLabel]).
  final String os;

  static const String androidSeenFile = 'android-exits-seen';
  static const String iosSeenFile = 'ios-seen';

  /// Reads what the phone recorded since the last start; how many reports
  /// were written. Never throws.
  Future<int> import({required bool android, required bool ios}) async {
    try {
      if (android) return await _importAndroid();
      if (ios) return await _importIos();
    } catch (e) {
      AppLogger.warning('The phone\'s crash records were not read (${errorKind(e)})');
    }
    return 0;
  }

  /// Has [onArrived] run when iOS hands over new diagnostics while the app runs.
  void listen(Future<void> Function() onArrived) {
    channel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'arrived') await onArrived();
      return null;
    });
  }

  // ── Android ──────────────────────────────────────────────────────

  Future<int> _importAndroid() async {
    final answer = await channel.invokeMapMethod<String, Object?>('exits');
    if (answer == null || answer['supported'] != true) return 0;
    final updated = _int(answer['lastUpdateTime']) ?? 0;
    final exits = [
      for (final e in (answer['exits'] as List?) ?? const [])
        if (e is Map) AndroidExit.fromChannel(e),
    ];
    final seenFile = File(p.join(store.folder.path, androidSeenFile));
    final newest = exits.fold<int>(0, (m, e) => e.timestampMs > m ? e.timestampMs : m);
    final seen = _readInt(seenFile);
    var written = 0;
    if (seen != null) {
      for (final exit in exits.where((e) => e.timestampMs > seen).toList()
        ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs))) {
        final report = androidReport(exit,
            app: exit.timestampMs >= updated ? app : 'an earlier version than $app', os: os, arch: _thisArch());
        if (store.write(report, at: DateTime.fromMillisecondsSinceEpoch(exit.timestampMs, isUtc: true)) != null) {
          written++;
        }
      }
    }
    final mark = newest > (seen ?? 0) ? newest : (seen ?? DateTime.now().millisecondsSinceEpoch);
    _writeText(seenFile, '$mark\n');
    return written;
  }

  // ── iOS ──────────────────────────────────────────────────────────

  Future<int> _importIos() async {
    final answer = await channel.invokeListMethod<Object?>('diagnostics');
    final seenFile = File(p.join(store.folder.path, iosSeenFile));
    final firstStart = !seenFile.existsSync();
    final seen = firstStart ? <String>[] : _readLines(seenFile);
    var written = 0;
    for (final entry in answer ?? const []) {
      if (entry is! Map) continue;
      final json = entry['json'];
      if (json is! String) continue;
      final key = sha256.convert(utf8.encode(json)).toString().substring(0, 32);
      if (seen.contains(key)) continue;
      seen.add(key);
      if (firstStart) continue;
      final end = _int(entry['end']);
      final at = end == null ? DateTime.now().toUtc() : DateTime.fromMillisecondsSinceEpoch(end, isUtc: true);
      final report = iosReport(json, at: at, appFallback: app, osFallback: os);
      if (report != null && store.write(report, at: at) != null) written++;
    }
    // (The newest hundred: iOS hands over a few days' diagnostics at most.)
    _writeText(seenFile, '${seen.skip(seen.length > 100 ? seen.length - 100 : 0).join('\n')}\n');
    return written;
  }

  // ── Reading the records ──────────────────────────────────────────

  /// Android's reasons for an exit that are crashes (ApplicationExitInfo).
  static const int reasonCrash = 4;
  static const int reasonCrashNative = 5;
  static const int reasonAnr = 6;

  /// The report of an Android [exit].
  @visibleForTesting
  static CrashReport androidReport(AndroidExit exit, {required String app, required String os, required String arch}) {
    final fields = <String, String>{
      'app': app,
      'os': os,
      'arch': arch,
      'source': 'android',
      'time': DartCrashCapture.isoSeconds(DateTime.fromMillisecondsSinceEpoch(exit.timestampMs, isUtc: true)),
    };
    var frames = <String>[];
    var modules = <String>[];
    final trace = exit.trace;
    switch (exit.reason) {
      case reasonCrashNative:
        final tomb = trace == null ? null : (Tombstone.parse(trace) ?? TextTrace.parse(_text(trace)));
        fields['kind'] = tomb?.signalName ?? 'NATIVE_CRASH';
        if (tomb != null) {
          if (tomb.arch != null) fields['arch'] = tomb.arch!;
          if (tomb.uptimeMs != null) fields['uptime-ms'] = '${tomb.uptimeMs}';
          if (tomb.tid != null) fields['thread'] = '${tomb.tid}';
          if (tomb.signalNumber != null) fields['code'] = '${tomb.signalNumber}/${tomb.signalCode ?? 0}';
          if (tomb.faultAddress != null) fields['fault-address'] = tomb.faultAddress!;
          frames = tomb.frames;
          modules = tomb.modules;
        }
      case reasonAnr:
        fields['kind'] = 'ANR';
        final dump = trace == null ? null : TextTrace.parse(_text(trace), mainThread: true);
        if (dump != null) {
          if (dump.tid != null) fields['thread'] = '${dump.tid}';
          frames = dump.frames;
          modules = dump.modules;
        }
      default:
        // A Java crash: the exception's class, where the description starts
        // with one, and nothing else of it.
        fields['kind'] = javaExceptionClass(exit.description) ?? 'JAVA_CRASH';
    }
    if (frames.isNotEmpty) fields['address'] = frames.first;
    return CrashReport(fields: fields, frames: frames.take(CrashReport.maxFrames).toList(), modules: modules);
  }

  static final RegExp _javaClass = RegExp(r'^\s*((?:[A-Za-z_$][A-Za-z0-9_$]*\.)+[A-Za-z_$][A-Za-z0-9_$]*)(?=$|[:\s])');

  /// The exception's class a Java crash's description starts with.
  @visibleForTesting
  static String? javaExceptionClass(String? description) {
    if (description == null) return null;
    final m = _javaClass.firstMatch(description);
    if (m == null) return null;
    final name = m.group(1)!;
    final last = name.substring(name.lastIndexOf('.') + 1);
    // (A class's name, not a sentence that has a dot in it.)
    return RegExp('^[A-Z]').hasMatch(last) && name.length <= 200 ? name : null;
  }

  static String _text(Uint8List bytes) => utf8.decode(bytes, allowMalformed: true);

  /// The report of one iOS crash diagnostic ([json] as MetricKit writes it);
  /// null where it is not one.
  @visibleForTesting
  static CrashReport? iosReport(String json, {required DateTime at, required String appFallback, required String osFallback}) {
    final Object? decoded;
    try {
      decoded = jsonDecode(json);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) return null;
    final meta = decoded['diagnosticMetaData'];
    final m = meta is Map ? meta : const {};
    final version = m['appVersion'];
    final build = m['appBuildVersion'];
    final type = _int(m['exceptionType']);
    final code = _int(m['exceptionCode']);
    final signal = _int(m['signal']);
    final fields = <String, String>{
      'app': version is String && version.isNotEmpty ? (build is String && build.isNotEmpty ? '$version+$build' : version) : appFallback,
      'os': m['osVersion'] is String ? 'ios ${(m['osVersion'] as String).replaceFirst(RegExp(r'^iPhone OS |^iPadOS |^iOS '), '')}' : osFallback,
      'arch': _iosArch(m['platformArchitecture']),
      'source': 'ios',
      'time': DartCrashCapture.isoSeconds(at),
      'kind': type != null ? (_machExceptions[type] ?? 'EXC_$type') : (signal != null ? _darwinSignal(signal) : 'CRASH'),
      if (code != null) 'code': '0x${code.toUnsigned(64).toRadixString(16)}',
      if (signal != null) 'signal': _darwinSignal(signal),
    };
    final stack = _iosFrames(decoded['callStackTree']);
    if (stack.frames.isNotEmpty) fields['address'] = stack.frames.first;
    return CrashReport(fields: fields, frames: stack.frames, modules: stack.modules);
  }

  static ({List<String> frames, List<String> modules}) _iosFrames(Object? tree) {
    final frames = <String>[];
    final modules = <String, String>{};
    if (tree is! Map) return (frames: frames, modules: const []);
    final stacks = tree['callStacks'];
    if (stacks is! List || stacks.isEmpty) return (frames: frames, modules: const []);
    final attributed = stacks.whereType<Map>().where((s) => s['threadAttributed'] == true);
    final stack = attributed.isNotEmpty ? attributed.first : stacks.whereType<Map>().firstOrNull;
    final roots = stack?['callStackRootFrames'];
    Object? frame = roots is List && roots.isNotEmpty ? roots.first : null;
    while (frame is Map && frames.length < CrashReport.maxFrames) {
      final name = frame['binaryName'];
      final offset = _int(frame['offsetIntoBinaryTextSegment']);
      final module = name is String && name.isNotEmpty ? _moduleName(name) : null;
      if (module != null && offset != null) {
        frames.add('$module+0x${offset.toUnsigned(64).toRadixString(16)}');
        final uuid = frame['binaryUUID'];
        if (uuid is String && RegExp(r'^[0-9A-Fa-f-]{32,36}$').hasMatch(uuid)) {
          modules.putIfAbsent(module, () => '$module uuid=${uuid.replaceAll('-', '').toUpperCase()}');
        } else {
          modules.putIfAbsent(module, () => module);
        }
      } else {
        frames.add('?+0x${(offset ?? 0).toUnsigned(64).toRadixString(16).padLeft(16, '0')}');
      }
      final next = frame['subFrames'];
      frame = next is List && next.isNotEmpty ? next.first : null;
    }
    return (frames: frames, modules: modules.values.toList());
  }

  static String _iosArch(Object? arch) {
    if (arch is! String || arch.isEmpty) return 'arm64';
    return arch.startsWith('arm64') ? 'arm64' : arch;
  }

  static const Map<int, String> _machExceptions = {
    1: 'EXC_BAD_ACCESS', 2: 'EXC_BAD_INSTRUCTION', 3: 'EXC_ARITHMETIC', 4: 'EXC_EMULATION', //
    5: 'EXC_SOFTWARE', 6: 'EXC_BREAKPOINT', 7: 'EXC_SYSCALL', 8: 'EXC_MACH_SYSCALL', 9: 'EXC_RPC_ALERT', //
    10: 'EXC_CRASH', 11: 'EXC_RESOURCE', 12: 'EXC_GUARD', 13: 'EXC_CORPSE_NOTIFY',
  };

  static String _darwinSignal(int n) => const {
        1: 'SIGHUP', 2: 'SIGINT', 3: 'SIGQUIT', 4: 'SIGILL', 5: 'SIGTRAP', 6: 'SIGABRT', 7: 'SIGEMT', //
        8: 'SIGFPE', 9: 'SIGKILL', 10: 'SIGBUS', 11: 'SIGSEGV', 12: 'SIGSYS', 13: 'SIGPIPE', 15: 'SIGTERM',
      }[n] ??
      'SIG$n';

  static String _thisArch() => DartCrashCapture.archOf(Abi.current());
}

/// One exit Android recorded, as the channel hands it over.
class AndroidExit {
  const AndroidExit({required this.reason, required this.timestampMs, this.description, this.trace});

  factory AndroidExit.fromChannel(Map<dynamic, dynamic> m) => AndroidExit(
        reason: _int(m['reason']) ?? 0,
        timestampMs: _int(m['timestamp']) ?? 0,
        description: m['description'] is String ? m['description'] as String : null,
        trace: m['trace'] is Uint8List ? m['trace'] as Uint8List : null,
      );

  final int reason;
  final int timestampMs;
  final String? description;
  final Uint8List? trace;
}

/// What a native crash's tombstone or an ANR's dump says of the crash, the
/// little a report keeps.
class CrashFacts {
  CrashFacts({
    this.arch,
    this.tid,
    this.uptimeMs,
    this.signalNumber,
    this.signalName,
    this.signalCode,
    this.faultAddress,
    this.frames = const [],
    this.modules = const [],
  });

  final String? arch;
  final int? tid;
  final int? uptimeMs;
  final int? signalNumber;
  final String? signalName;
  final int? signalCode;
  final String? faultAddress;
  final List<String> frames;
  final List<String> modules;
}

/// Android's tombstone as Android 12 and later hand it over: a protocol
/// buffer (system/core/debuggerd/proto/tombstone.proto). Read here field by
/// field; of it only the architecture, the crashing thread's id and frames,
/// the signal and the process's uptime are kept.
abstract final class Tombstone {
  static CrashFacts? parse(Uint8List bytes) {
    try {
      final top = _Pb(bytes);
      String? arch;
      int? tid;
      int? uptime;
      int? sigNumber;
      String? sigName;
      int? sigCode;
      String? fault;
      final threads = <int, Uint8List>{};
      var any = false;
      while (top.more) {
        final (field, wire) = top.key();
        any = true;
        switch ((field, wire)) {
          case (1, 0):
            arch = const {0: 'arm', 1: 'arm64', 2: 'x86', 3: 'x86_64', 4: 'riscv64'}[top.varint()];
          case (6, 0):
            tid = top.varint();
          case (20, 0):
            uptime = top.varint() * 1000;
          case (10, 2):
            final s = _Pb(top.bytes());
            var hasFault = false;
            int? address;
            while (s.more) {
              final (f, w) = s.key();
              switch ((f, w)) {
                case (1, 0):
                  sigNumber = s.varint();
                case (2, 2):
                  sigName = _word(s.bytes());
                case (3, 0):
                  sigCode = s.varint().toSigned(32);
                case (8, 0):
                  hasFault = s.varint() != 0;
                case (9, 0):
                  address = s.varint();
                default:
                  s.skip(w);
              }
            }
            if (hasFault && address != null) fault = _hex(address);
          case (16, 2):
            // A map entry: the thread's id (1) and the thread (2).
            final entry = _Pb(top.bytes());
            int? id;
            Uint8List? thread;
            while (entry.more) {
              final (f, w) = entry.key();
              if (f == 1 && w == 0) {
                id = entry.varint();
              } else if (f == 2 && w == 2) {
                thread = entry.bytes();
              } else {
                entry.skip(w);
              }
            }
            if (id != null && thread != null) threads[id] = thread;
          default:
            top.skip(wire);
        }
      }
      if (!any || (sigNumber == null && threads.isEmpty)) return null;
      final crashing = threads[tid] ?? (threads.isEmpty ? null : threads.values.first);
      final frames = <String>[];
      final modules = <String, String>{};
      if (crashing != null) {
        final t = _Pb(crashing);
        while (t.more && frames.length < CrashReport.maxFrames) {
          final (f, w) = t.key();
          if (f != 4 || w != 2) {
            t.skip(w);
            continue;
          }
          final frame = _Pb(t.bytes());
          var relPc = 0;
          var pc = 0;
          String? file;
          String? buildId;
          while (frame.more) {
            final (ff, fw) = frame.key();
            switch ((ff, fw)) {
              case (1, 0):
                relPc = frame.varint();
              case (2, 0):
                pc = frame.varint();
              case (6, 2):
                file = utf8.decode(frame.bytes(), allowMalformed: true);
              case (8, 2):
                buildId = _word(frame.bytes());
              default:
                frame.skip(fw);
            }
          }
          final module = file == null ? null : _moduleName(file);
          if (module == null) {
            frames.add('?+0x${_hex16(pc)}');
          } else {
            frames.add('$module+0x${_hexShort(relPc)}');
            modules.putIfAbsent(
                module, () => buildId != null && RegExp(r'^[0-9a-fA-F]+$').hasMatch(buildId) ? '$module build-id=$buildId' : module);
          }
        }
      }
      return CrashFacts(
        arch: arch,
        tid: tid,
        uptimeMs: uptime,
        signalNumber: sigNumber,
        signalName: sigName != null && RegExp(r'^SIG[A-Z0-9]+$').hasMatch(sigName) ? sigName : null,
        signalCode: sigCode,
        faultAddress: fault,
        frames: frames,
        modules: modules.values.toList(),
      );
    } on FormatException {
      return null;
    } on RangeError {
      return null;
    }
  }

  static String? _word(Uint8List b) {
    final s = utf8.decode(b, allowMalformed: true);
    return s.length > 128 ? null : s;
  }
}

/// A tombstone or an ANR's dump written as text: the signal line, the thread,
/// and the native frames (`#00 pc 000000000004f0c4  /apex/.../libc.so (...)`).
/// Java frames and every other line (registers, memory, open files, logs, the
/// command line) are passed over.
abstract final class TextTrace {
  static final RegExp _signal = RegExp(r'signal (\d+) \((SIG[A-Z0-9]+)\), code (-?\d+)[^,]*, fault addr (0x[0-9a-fA-F]+)?');
  static final RegExp _tid = RegExp(r'\bpid: \d+, tid: (\d+)');
  static final RegExp _sysTid = RegExp(r'\bsysTid=(\d+)');
  static final RegExp _frame = RegExp(r'#(\d+) pc ([0-9a-fA-F]+)\s+(\S+)(?:.*\(BuildId: ([0-9a-fA-F]+)\))?');

  /// [mainThread]: an ANR's dump, whose "main" thread is the one read.
  static CrashFacts? parse(String text, {bool mainThread = false}) {
    final lines = const LineSplitter().convert(text);
    var start = 0;
    var end = lines.length;
    if (mainThread) {
      start = lines.indexWhere((l) => l.startsWith('"main"'));
      if (start < 0) return null;
      final blank = lines.indexWhere((l) => l.trim().isEmpty, start);
      if (blank > 0) end = blank;
    } else {
      final at = lines.indexWhere((l) => l.trim() == 'backtrace:');
      if (at >= 0) {
        start = at;
        final blank = lines.indexWhere((l) => l.trim().isEmpty, at);
        if (blank > 0) end = blank;
      }
    }
    int? tid;
    int? number;
    String? name;
    int? code;
    String? fault;
    for (final l in lines) {
      final s = _signal.firstMatch(l);
      if (s != null && number == null) {
        number = int.parse(s.group(1)!);
        name = s.group(2);
        code = int.parse(s.group(3)!);
        fault = s.group(4);
      }
      if (!mainThread && tid == null) {
        final t = _tid.firstMatch(l);
        if (t != null) tid = int.parse(t.group(1)!);
      }
    }
    final frames = <String>[];
    final modules = <String, String>{};
    for (final l in lines.sublist(start, end)) {
      if (mainThread && tid == null) {
        final t = _sysTid.firstMatch(l);
        if (t != null) tid = int.parse(t.group(1)!);
      }
      final f = _frame.firstMatch(l);
      if (f == null || frames.length >= CrashReport.maxFrames) continue;
      final pc = int.tryParse(f.group(2)!, radix: 16) ?? 0;
      final module = _moduleName(f.group(3)!);
      if (module == null) {
        frames.add('?+0x${_hex16(pc)}');
      } else {
        frames.add('$module+0x${_hexShort(pc)}');
        final id = f.group(4);
        modules.putIfAbsent(module, () => id != null ? '$module build-id=${id.toLowerCase()}' : module);
      }
    }
    if (frames.isEmpty && number == null) return null;
    return CrashFacts(
      tid: tid,
      signalNumber: number,
      signalName: name,
      signalCode: code,
      faultAddress: fault == null ? null : _hex(int.tryParse(fault.substring(2), radix: 16) ?? 0),
      frames: frames,
      modules: modules.values.toList(),
    );
  }
}

/// A module's name as a report gives it: its file's name only (after the
/// last `/`, and after `!` for a library inside an APK), a blank as `_`. Null
/// for what names no file (`[anon:...]`, `<anonymous>`, an empty name).
String? _moduleName(String path) {
  var name = path.trim();
  name = name.substring(name.lastIndexOf('/') + 1);
  name = name.substring(name.lastIndexOf('!') + 1);
  name = name.substring(name.lastIndexOf(r'\') + 1);
  if (name.isEmpty || name.startsWith('[') || name.startsWith('<') || name == '???') return null;
  return name.replaceAll(RegExp(r'\s'), '_');
}

String _hex(int v) => '0x${v.toUnsigned(64).toRadixString(16)}';
String _hexShort(int v) => v.toUnsigned(64).toRadixString(16);
String _hex16(int v) => v.toUnsigned(64).toRadixString(16).padLeft(16, '0');

int? _int(Object? v) => v is int ? v : (v is num ? v.toInt() : (v is String ? int.tryParse(v) : null));

int? _readInt(File f) {
  try {
    return f.existsSync() ? int.tryParse(f.readAsStringSync().trim()) : null;
  } on FileSystemException {
    return null;
  }
}

List<String> _readLines(File f) {
  try {
    return f.readAsLinesSync().map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
  } on FileSystemException {
    return [];
  }
}

void _writeText(File f, String text) {
  try {
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(text, flush: true);
  } on FileSystemException {
    // (Read again at the next start.)
  }
}

/// A protocol buffer read field by field.
class _Pb {
  _Pb(this._b) : _end = _b.length;

  final Uint8List _b;
  final int _end;
  int _i = 0;

  bool get more => _i < _end;

  (int, int) key() {
    final k = varint();
    return (k >> 3, k & 7);
  }

  int varint() {
    var result = 0;
    var shift = 0;
    while (true) {
      if (_i >= _end) throw const FormatException('cut short');
      final b = _b[_i++];
      if (shift < 64) result |= (b & 0x7f) << shift;
      if (b < 0x80) return result;
      shift += 7;
      if (shift > 70) throw const FormatException('varint too long');
    }
  }

  Uint8List bytes() {
    final n = varint();
    if (n < 0 || _i + n > _end) throw const FormatException('length past the end');
    final out = Uint8List.sublistView(_b, _i, _i + n);
    _i += n;
    return out;
  }

  void skip(int wire) {
    switch (wire) {
      case 0:
        varint();
      case 1:
        _i += 8;
      case 2:
        bytes();
      case 5:
        _i += 4;
      default:
        throw const FormatException('unknown wire type');
    }
    if (_i > _end) throw const FormatException('past the end');
  }
}
