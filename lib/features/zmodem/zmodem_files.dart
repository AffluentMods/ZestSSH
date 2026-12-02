// The files of a ZMODEM transfer on this device (5.0): what a name the host
// gives may become here, where a file that comes is written while it comes,
// and how a file of this device is read to go.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:zestssh/features/zmodem/zmodem_session.dart';
import 'package:zestssh/services/sftp_transfer_safety.dart' show safeChildName;
import 'package:zestssh/ui/screens/sftp/widgets/overwrite_conflict_dialog.dart' show uniqueRenameFor;

/// The most a transfer from the host may bring, all its files together:
/// 8 GiB. A host's sz could otherwise fill this device's storage.
const int zmodemMostBytes = 8 * 1024 * 1024 * 1024;

/// Why a name the host gave was not taken.
enum ZmodemNameRefusal {
  /// No name, or only `.` or `..`.
  empty,

  /// Control characters in it (a NUL, an escape, a line end).
  controls,

  /// A name Windows keeps for a device (CON, NUL, COM1...), on Windows.
  reserved,
}

/// Windows device names, with or without an extension.
const _reserved = <String>{
  'con', 'prn', 'aux', 'nul', 'conin\$', 'conout\$', 'clock\$',
  'com0', 'com1', 'com2', 'com3', 'com4', 'com5', 'com6', 'com7', 'com8', 'com9', 'com¹', 'com²', 'com³',
  'lpt0', 'lpt1', 'lpt2', 'lpt3', 'lpt4', 'lpt5', 'lpt6', 'lpt7', 'lpt8', 'lpt9', 'lpt¹', 'lpt²', 'lpt³',
};

/// What the name [raw] that the host gave a file becomes on this device: its
/// last part only (a folder in front of it, with / or \, goes: a file never
/// lands outside the folder chosen), made one safe name as SFTP downloads
/// are ([safeChildName]). Refused outright ([ZmodemNameRefusal]) where it is
/// empty, `.` or `..`, holds a control character, or is a name Windows keeps
/// for a device (on Windows, [forWindows]): none of those is a file's honest
/// name.
({String? name, ZmodemNameRefusal? refused}) zmodemSaveName(String raw, {bool? forWindows}) {
  final windows = forWindows ?? Platform.isWindows;
  final last = raw.split('/').last.split('\\').last;
  if (last.trim().isEmpty || last.trim() == '.' || last.trim() == '..') {
    return (name: null, refused: ZmodemNameRefusal.empty);
  }
  if (RegExp(r'[\x00-\x1f\x7f-\x9f]').hasMatch(last)) {
    return (name: null, refused: ZmodemNameRefusal.controls);
  }
  if (windows) {
    final stem = last.split('.').first.trimRight().toLowerCase();
    if (_reserved.contains(stem)) return (name: null, refused: ZmodemNameRefusal.reserved);
  }
  final safe = safeChildName(last, forWindows: windows);
  if (safe.isEmpty || safe == '.' || safe == '..') return (name: null, refused: ZmodemNameRefusal.empty);
  return (name: safe, refused: null);
}

/// A file that comes, written as `<name>.zestpart` in [folder] while it
/// comes, and given its name when it is whole: [name], or `name (1).ext`
/// where a file of that name is there already (nothing is overwritten).
/// [allowed] says whether the transfer may take [n] bytes more.
class ZmodemFileSink implements ZmodemSink {
  ZmodemFileSink._(this.folder, this.name, this._part, this._out, this._allowed);

  /// Opens the part file; throws where it cannot be made.
  static Future<ZmodemFileSink> open(String folder, String name, {required bool Function(int n) allowed}) async {
    final dir = Directory(folder);
    if (!await dir.exists()) await dir.create(recursive: true);
    var partName = '$name.zestpart';
    if (await File(_join(folder, partName)).exists()) {
      partName = await uniqueRenameFor(partName, exists: (c) => File(_join(folder, c)).exists());
    }
    final part = File(_join(folder, partName));
    await debugAfterLook?.call(part.path);
    // Made only where nothing has the name (a file that appeared since the
    // look above is never emptied for it): throws then, as where it cannot
    // be made.
    await part.create(exclusive: true);
    final out = part.openWrite();
    return ZmodemFileSink._(folder, name, part, out, allowed);
  }

  /// What a test does between the look for the part file's name and its
  /// making (a file that appears meanwhile); null in the app.
  @visibleForTesting
  static Future<void> Function(String partPath)? debugAfterLook;

  final String folder;
  final String name;
  final File _part;
  final IOSink _out;
  final bool Function(int n) _allowed;
  var _closed = false;
  var _written = 0;

  /// Where it was put, once it is whole.
  String? savedPath;

  /// The bytes written.
  int get written => _written;

  @override
  bool add(Uint8List data) {
    if (_closed) return false;
    if (!_allowed(data.length)) return false;
    _out.add(data);
    _written += data.length;
    return true;
  }

  @override
  Future<void> finish() async {
    if (_closed) return;
    _closed = true;
    await _out.flush();
    await _out.close();
    // The name is taken first (made empty, where nothing of that name is),
    // then the file put in its place: nothing that was there is replaced,
    // whatever appears meanwhile.
    var target = name;
    for (var tries = 0;; tries++) {
      try {
        await File(_join(folder, target)).create(exclusive: true);
        break;
      } on FileSystemException {
        if (tries > 20) rethrow;
        target = await uniqueRenameFor(name, exists: (c) async => File(_join(folder, c)).exists());
      }
    }
    final done = await _part.rename(_join(folder, target));
    savedPath = done.path;
  }

  @override
  Future<void> discard() async {
    if (_closed) return;
    _closed = true;
    try {
      await _out.close();
    } catch (_) {
      // (A write that failed is said where it failed.)
    }
    try {
      if (await _part.exists()) await _part.delete();
    } catch (_) {}
  }
}

String _join(String folder, String name) {
  final sep = Platform.pathSeparator;
  return folder.endsWith(sep) || folder.endsWith('/') ? '$folder$name' : '$folder$sep$name';
}

/// A file of this device that goes to the host, read from its path.
class ZmodemPathSource implements ZmodemSource {
  ZmodemPathSource(this.name, this.path, this.length, this.modified);

  /// Reads what a file is now.
  static Future<ZmodemPathSource> open(String name, String path) async {
    final f = File(path);
    final stat = await f.stat();
    if (stat.type != FileSystemEntityType.file) throw FileSystemException('Not a file', path);
    return ZmodemPathSource(name, path, stat.size, stat.modified);
  }

  @override
  final String name;
  final String path;
  @override
  final int length;
  @override
  final DateTime? modified;
  RandomAccessFile? _raf;

  @override
  Future<Uint8List> read(int offset, int count) async {
    final raf = _raf ??= await File(path).open();
    await raf.setPosition(offset);
    return raf.read(count);
  }

  @override
  Future<void> close() async {
    final raf = _raf;
    _raf = null;
    await raf?.close();
  }
}

/// A file of this device that goes to the host, from its bytes (a photo a
/// phone's picker hands over without a path).
class ZmodemBytesSource implements ZmodemSource {
  ZmodemBytesSource(this.name, this.bytes);

  @override
  final String name;
  final Uint8List bytes;

  @override
  int get length => bytes.length;

  @override
  DateTime? get modified => null;

  @override
  Future<Uint8List> read(int offset, int count) async =>
      Uint8List.sublistView(bytes, offset, offset + count > bytes.length ? bytes.length : offset + count);

  @override
  Future<void> close() async {}
}

/// The name a file of this device is given to the host: its own, without a
/// folder, and without the characters rz on the host would read as a path
/// or that a terminal would act on.
String zmodemSendName(String name) {
  var s = name.split('/').last.split('\\').last.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '');
  s = s.trim();
  if (s.isEmpty || s == '.' || s == '..') s = 'file';
  return s;
}
