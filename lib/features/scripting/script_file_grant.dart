import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_file_handle.dart';

/// Maximum bytes read from a single file in a script run (16 MiB).
const kScriptFileReadMaxBytes = 16 * 1024 * 1024;

/// Maximum total bytes written across all files in a single script run (64 MiB).
const kScriptFileWriteTotalMaxBytes = 64 * 1024 * 1024;

/// Reserved Windows DOS device names (case-insensitive, including CONIN$/CONOUT$ and superscript digits).
final _dosReservedStem = RegExp(
  r'^(?:con|conin\$|conout\$|prn|aux|nul|com[0-9\u00b9\u00b2\u00b3]|lpt[0-9\u00b9\u00b2\u00b3])$',
  caseSensitive: false,
);

/// A run-scoped file access grant shared by Python open(), JScript Scripting.FileSystemObject,
/// and SecureCRT log/file helpers.
///
/// A script has NO file access unless the person explicitly granted a single root folder for
/// this run. Every path is resolved against that canonical root, rejecting:
/// - traversal segments ("..") and NUL bytes
/// - UNC / Windows extended / device paths (\\?\, \\.\, \\server\share)
/// - Windows Alternate Data Streams (':' in any component after a drive prefix)
/// - Windows reserved DOS device names (CON, PRN, AUX, NUL, COM1-9, LPT1-9)
/// - symlinks, directory junctions, or reparse points that resolve outside the granted root
/// - case-folding prefix escapes on case-insensitive filesystems
/// - reads past [maxReadBytes] or cumulative writes past [maxTotalWriteBytes]
class ScriptFileGrant {
  ScriptFileGrant._(
    this._rootCanonical, {
    required this.readOnly,
    required this.caseSensitive,
    this.exactFileCanonical,
    this.maxReadBytes = kScriptFileReadMaxBytes,
    this.maxTotalWriteBytes = kScriptFileWriteTotalMaxBytes,
  });

  /// Creates a grant rooted at an existing directory [rootPath].
  ///
  /// Defaults to strict exact-case path comparison (`caseSensitive = true`) so case-sensitive
  /// NTFS directories or APFS volumes never allow cross-case escapes.
  factory ScriptFileGrant.folder(
    String rootPath, {
    bool readOnly = false,
    bool caseSensitive = true,
    int maxReadBytes = kScriptFileReadMaxBytes,
    int maxTotalWriteBytes = kScriptFileWriteTotalMaxBytes,
  }) {
    final dir = Directory(rootPath);
    if (!dir.existsSync()) {
      throw ScriptCallError('bad_argument', 'Granted script folder does not exist.');
    }
    final canonical = _normalizeCanonical(dir.resolveSymbolicLinksSync());
    return ScriptFileGrant._(
      canonical,
      readOnly: readOnly,
      caseSensitive: caseSensitive,
      maxReadBytes: maxReadBytes,
      maxTotalWriteBytes: maxTotalWriteBytes,
    );
  }

  /// Creates a grant restricted to a single exact file [filePath] (e.g. from FileOpenDialog or
  /// FileSaveDialog). Relative requests matching only its basename or its exact canonical path
  /// are permitted; every other path is refused.
  factory ScriptFileGrant.file(
    String filePath, {
    bool readOnly = true,
    bool caseSensitive = true,
    int maxReadBytes = kScriptFileReadMaxBytes,
    int maxTotalWriteBytes = kScriptFileWriteTotalMaxBytes,
  }) {
    final f = File(filePath);
    final parent = f.parent;
    if (!parent.existsSync()) {
      throw ScriptCallError('bad_argument', 'Parent folder of granted file does not exist.');
    }
    final parentCanonical = _normalizeCanonical(parent.resolveSymbolicLinksSync());
    final fileName = p.basename(filePath);
    _checkSegment(fileName);
    final exactCanonical = _normalizeCanonical(
      f.existsSync() ? f.resolveSymbolicLinksSync() : p.join(parentCanonical, fileName),
    );
    return ScriptFileGrant._(
      parentCanonical,
      readOnly: readOnly,
      caseSensitive: caseSensitive,
      exactFileCanonical: exactCanonical,
      maxReadBytes: maxReadBytes,
      maxTotalWriteBytes: maxTotalWriteBytes,
    );
  }

  /// Canonical root path (no trailing separator unless filesystem root).
  final String _rootCanonical;

  /// When non-null, only this exact file is accessible through this grant.
  final String? exactFileCanonical;

  /// Whether path comparisons on this granted volume/directory are case-sensitive.
  final bool caseSensitive;

  /// When true, all write/append/create/delete calls are refused.
  final bool readOnly;

  final int maxReadBytes;
  final int maxTotalWriteBytes;

  var _bytesWritten = 0;

  /// Total bytes written through this grant so far.
  int get bytesWritten => _bytesWritten;

  /// Canonical root directory path.
  String get rootPath => _rootCanonical;

  /// Validates [requestedPath] and returns a canonical absolute [File] inside [_rootCanonical].
  ///
  /// Relative paths are resolved against [_rootCanonical]. Absolute paths are accepted only if
  /// they resolve cleanly inside [_rootCanonical] after symlink and case normalization.
  File resolveFile(String requestedPath, {bool forWrite = false}) {
    if (forWrite && readOnly) {
      throw const ScriptCallError(
        'permission_denied',
        'This script run only has read access to its granted folder.',
      );
    }
    final resolved = _resolveInsideRoot(requestedPath);
    if (exactFileCanonical != null && !_pathsEqual(resolved, exactFileCanonical!)) {
      throw const ScriptCallError(
        'permission_denied',
        'This script run only has access to its single granted file.',
      );
    }
    // Reject if the target itself is an existing symlink pointing outside root.
    final type = FileSystemEntity.typeSync(resolved, followLinks: false);
    if (type == FileSystemEntityType.link) {
      final linkTarget = _resolveLinkTargetSafely(resolved);
      if (!_isWithinRoot(linkTarget) ||
          (exactFileCanonical != null && !_pathsEqual(linkTarget, exactFileCanonical!))) {
        throw const ScriptCallError(
          'permission_denied',
          'File path escapes the granted script folder through a symbolic link.',
        );
      }
      return File(linkTarget);
    }
    if (type == FileSystemEntityType.directory) {
      throw const ScriptCallError(
        'bad_argument',
        'Path refers to a folder, not a file.',
      );
    }
    return File(resolved);
  }

  /// Validates [requestedPath] and returns a canonical absolute [Directory] inside [_rootCanonical].
  Directory resolveDirectory(String requestedPath, {bool forWrite = false}) {
    if (forWrite && readOnly) {
      throw const ScriptCallError(
        'permission_denied',
        'This script run only has read access to its granted folder.',
      );
    }
    final resolved = _resolveInsideRoot(requestedPath);
    final type = FileSystemEntity.typeSync(resolved, followLinks: false);
    if (type == FileSystemEntityType.link) {
      final linkTarget = _resolveLinkTargetSafely(resolved);
      if (!_isWithinRoot(linkTarget)) {
        throw const ScriptCallError(
          'permission_denied',
          'Folder path escapes the granted script folder through a symbolic link.',
        );
      }
      return Directory(linkTarget);
    }
    if (type == FileSystemEntityType.file) {
      throw const ScriptCallError(
        'bad_argument',
        'Path refers to a file, not a folder.',
      );
    }
    return Directory(resolved);
  }

  /// Reads a UTF-8 text file inside the granted root, enforcing [maxReadBytes].
  /// On Windows reads directly through an opened, verified OS handle (refusing symlinks & hard links).
  String readText(String requestedPath) {
    final file = resolveFile(requestedPath, forWrite: false);
    if (Platform.isWindows) {
      final bytes = ScriptFileHandleOps.readBytesWindows(
        file.path,
        maxBytes: maxReadBytes,
        authorizePath: (finalPath) {
          final norm = _normalizeCanonical(finalPath);
          return _isWithinRoot(norm) && (exactFileCanonical == null || _pathsEqual(norm, exactFileCanonical!));
        },
      );
      return utf8.decode(bytes, allowMalformed: true);
    }
    final rel = p.relative(file.path, from: _rootCanonical);
    final parts = p.split(rel);
    if (parts.isEmpty || parts.any((s) => s.isEmpty || s == '.' || s == '..')) {
      throw const ScriptCallError('permission_denied', 'Path resolved outside granted folder.');
    }
    final bytes = ScriptFileHandleOps.readBytesPosix(
      _rootCanonical,
      parts.sublist(0, parts.length - 1),
      parts.last,
      maxBytes: maxReadBytes,
    );
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// Writes or appends UTF-8 text inside the granted root, enforcing [maxTotalWriteBytes].
  int writeText(String requestedPath, String text, {bool append = false, bool createParents = false}) {
    final file = resolveFile(requestedPath, forWrite: true);
    final bytes = Uint8List.fromList(utf8.encode(text));
    if (_bytesWritten + bytes.length > maxTotalWriteBytes) {
      throw ScriptCallError(
        'limit',
        'Script file writes exceeded the ${maxTotalWriteBytes ~/ (1024 * 1024)} MB run limit.',
      );
    }
    if (createParents) {
      _ensureParentDirectoriesSafe(file.parent.path);
    } else if (!file.parent.existsSync()) {
      throw const ScriptCallError('not_found', 'Parent folder does not exist in granted folder.');
    }
    // Re-verify parent directory canonical realpath right before write.
    final parentReal = _normalizeCanonical(file.parent.resolveSymbolicLinksSync());
    if (!_isWithinRoot(parentReal)) {
      throw const ScriptCallError(
        'permission_denied',
        'Parent folder changed outside the granted script folder before write.',
      );
    }
    if (Platform.isWindows) {
      if (!append) {
        final nonce = List.generate(12, (_) => _random.nextInt(36).toRadixString(36)).join();
        final tmpName = '.zest_tmp_${DateTime.now().microsecondsSinceEpoch}_$nonce';
        final stagingPath = p.join(parentReal, tmpName);
        ScriptFileHandleOps.atomicOverwriteWindows(
          parentReal,
          stagingPath,
          file.path,
          bytes,
          authorizeParentDirPath: (finalPath) => _isWithinRoot(_normalizeCanonical(finalPath)),
          authorizeStagingPath: (finalPath) => _isWithinRoot(_normalizeCanonical(finalPath)),
          authorizeDestPath: (finalPath) {
            final norm = _normalizeCanonical(finalPath);
            return _isWithinRoot(norm) && (exactFileCanonical == null || _pathsEqual(norm, exactFileCanonical!));
          },
        );
      } else {
        ScriptFileHandleOps.appendBytesWindows(
          parentReal,
          p.basename(file.path),
          bytes,
          authorizeParentDirPath: (finalPath) => _isWithinRoot(_normalizeCanonical(finalPath)),
          authorizePath: (finalPath) {
            final norm = _normalizeCanonical(finalPath);
            return _isWithinRoot(norm) && (exactFileCanonical == null || _pathsEqual(norm, exactFileCanonical!));
          },
        );
      }
      _bytesWritten += bytes.length;
      return bytes.length;
    }
    // POSIX directory-handle-confined I/O (openat/renameat with O_NOFOLLOW; refuses unsupported ABIs).
    final rel = p.relative(file.path, from: _rootCanonical);
    final parts = p.split(rel);
    if (parts.isEmpty || parts.any((s) => s.isEmpty || s == '.' || s == '..')) {
      throw const ScriptCallError('permission_denied', 'Path resolved outside granted folder.');
    }
    final parentDirs = parts.sublist(0, parts.length - 1);
    final destLeaf = parts.last;
    if (!append) {
      final nonce = List.generate(12, (_) => _random.nextInt(36).toRadixString(36)).join();
      final tmpName = '.zest_tmp_${DateTime.now().microsecondsSinceEpoch}_$nonce';
      ScriptFileHandleOps.atomicOverwritePosix(
        _rootCanonical,
        parentDirs,
        tmpName,
        destLeaf,
        bytes,
      );
    } else {
      ScriptFileHandleOps.appendBytesPosix(
        _rootCanonical,
        parentDirs,
        destLeaf,
        bytes,
      );
    }
    _bytesWritten += bytes.length;
    return bytes.length;
  }

  /// Checks whether a file exists inside the granted root.
  bool fileExists(String requestedPath) {
    try {
      final file = resolveFile(requestedPath, forWrite: false);
      return file.existsSync();
    } on ScriptCallError {
      return false;
    }
  }

  /// Checks whether a folder exists inside the granted root.
  bool folderExists(String requestedPath) {
    try {
      final dir = resolveDirectory(requestedPath, forWrite: false);
      return dir.existsSync();
    } on ScriptCallError {
      return false;
    }
  }

  /// Creates a directory inside the granted root.
  void createFolder(String requestedPath) {
    final dir = resolveDirectory(requestedPath, forWrite: true);
    _ensureParentDirectoriesSafe(dir.path);
  }

  /// Deletes a file inside the granted root strictly relative to its open parent directory handle.
  void deleteFile(String requestedPath) {
    final file = resolveFile(requestedPath, forWrite: true);
    final parentReal = _normalizeCanonical(file.parent.resolveSymbolicLinksSync());
    if (!_isWithinRoot(parentReal)) {
      throw const ScriptCallError('permission_denied', 'Parent folder changed outside the granted script folder.');
    }
    if (Platform.isWindows) {
      ScriptFileHandleOps.deleteFileWindows(
        parentReal,
        p.basename(file.path),
        authorizeParentDirPath: (finalPath) => _isWithinRoot(_normalizeCanonical(finalPath)),
        authorizeTargetPath: (finalPath) {
          final norm = _normalizeCanonical(finalPath);
          return _isWithinRoot(norm) && (exactFileCanonical == null || _pathsEqual(norm, exactFileCanonical!));
        },
      );
      return;
    }
    final rel = p.relative(file.path, from: _rootCanonical);
    final parts = p.split(rel);
    if (parts.isEmpty || parts.any((s) => s.isEmpty || s == '.' || s == '..')) {
      throw const ScriptCallError('permission_denied', 'Path resolved outside granted folder.');
    }
    ScriptFileHandleOps.deleteFilePosix(_rootCanonical, parts.sublist(0, parts.length - 1), parts.last);
  }

  /// Lists entry names inside a directory within the granted root via directory-handle enumeration.
  List<String> listDirectory(String requestedPath) {
    final dir = resolveDirectory(requestedPath.isEmpty ? '.' : requestedPath, forWrite: false);
    final normalized = _normalizeCanonical(dir.path);
    if (!_isWithinRoot(normalized)) {
      throw const ScriptCallError('permission_denied', 'Folder path escapes the granted script folder.');
    }
    final rel = p.relative(normalized, from: _rootCanonical);
    final parts = (rel == '.' || rel.isEmpty) ? const <String>[] : p.split(rel);
    if (parts.any((s) => s.isEmpty || s == '.' || s == '..')) {
      throw const ScriptCallError('permission_denied', 'Folder path escapes the granted script folder.');
    }
    if (Platform.isWindows) {
      return ScriptFileHandleOps.listDirectoryWindows(
        _rootCanonical,
        parts,
        authorizeDirPath: (finalPath) => _isWithinRoot(_normalizeCanonical(finalPath)),
      );
    }
    return ScriptFileHandleOps.listDirectoryPosix(_rootCanonical, parts);
  }

  void _ensureParentDirectoriesSafe(String targetDir) {
    final normalized = _normalizeCanonical(targetDir);
    if (!_isWithinRoot(normalized)) {
      throw const ScriptCallError(
        'permission_denied',
        'Folder path escapes the granted script folder.',
      );
    }
    final rel = p.relative(normalized, from: _rootCanonical);
    if (rel == '.' || rel.isEmpty) return;
    final parts = p.split(rel);
    for (final seg in parts) {
      _checkSegment(seg);
    }
    if (Platform.isWindows) {
      ScriptFileHandleOps.ensureSubdirectoriesWindows(
        _rootCanonical,
        parts,
        authorizeDirPath: (finalPath) => _isWithinRoot(_normalizeCanonical(finalPath)),
      );
      return;
    }
    ScriptFileHandleOps.ensureSubdirectoriesPosix(_rootCanonical, parts);
  }

  String _resolveInsideRoot(String rawPath) {
    if (rawPath.isEmpty) {
      throw const ScriptCallError('bad_argument', 'File path must not be empty.');
    }
    if (rawPath.contains('\x00')) {
      throw const ScriptCallError('permission_denied', 'File path contains a NUL character.');
    }
    // Reject Windows extended paths, device paths, and UNC shares up front.
    if (rawPath.startsWith(r'\\?\') ||
        rawPath.startsWith(r'\\.\') ||
        rawPath.startsWith(r'\\') ||
        rawPath.startsWith('//')) {
      throw const ScriptCallError(
        'permission_denied',
        'UNC and device paths are not allowed in scripts.',
      );
    }

    // Normalize slashes so Windows-style and POSIX-style relative scripts both work cleanly.
    final slashFixed = Platform.isWindows ? rawPath.replaceAll('/', r'\') : rawPath.replaceAll(r'\', '/');

    // Reject drive-relative Windows paths like "C:foo.txt" (no slash after colon).
    if (RegExp(r'^[a-zA-Z]:(?![\\/])').hasMatch(slashFixed)) {
      throw const ScriptCallError(
        'permission_denied',
        'Drive-relative paths are not allowed in scripts.',
      );
    }

    // Check raw segments BEFORE normalization so ".." traversal and ADS/DOS names are caught early.
    final rawParts = _splitRawSegments(slashFixed);
    for (var i = 0; i < rawParts.length; i++) {
      final seg = rawParts[i];
      if (seg == '..') {
        throw const ScriptCallError(
          'permission_denied',
          'Parent directory traversal ("..") is not allowed in scripts.',
        );
      }
      // Allow drive prefix on segment 0 only when absolute (e.g. "C:\").
      final isDriveRoot = i == 0 && RegExp(r'^[a-zA-Z]:[\\/]?$').hasMatch(seg);
      if (!isDriveRoot && seg != '.' && seg != '/' && seg != r'\') {
        _checkSegment(seg);
      }
    }

    final candidate = p.isAbsolute(slashFixed)
        ? p.normalize(slashFixed)
        : p.normalize(p.join(_rootCanonical, slashFixed));

    if (!_isWithinRoot(_normalizeCanonical(candidate))) {
      throw const ScriptCallError(
        'permission_denied',
        'File path is outside the granted script folder.',
      );
    }
    if (exactFileCanonical != null && !_pathsEqual(_normalizeCanonical(candidate), exactFileCanonical!)) {
      throw const ScriptCallError(
        'permission_denied',
        'This script run only has access to its single granted file.',
      );
    }

    // Walk every existing ancestor from the deepest existing path up to root, resolving symlinks
    // and junctions so a link anywhere along the path cannot escape [_rootCanonical].
    final rel = p.relative(candidate, from: _rootCanonical);
    if (rel == '.' || rel.isEmpty) {
      return _rootCanonical;
    }
    var current = _rootCanonical;
    final parts = p.split(rel);
    for (var i = 0; i < parts.length; i++) {
      final seg = parts[i];
      if (seg == '..') {
        throw const ScriptCallError(
          'permission_denied',
          'File path escapes the granted script folder.',
        );
      }
      _checkSegment(seg);
      final next = p.join(current, seg);
      final entityType = FileSystemEntity.typeSync(next, followLinks: false);
      if (entityType == FileSystemEntityType.link) {
        final resolvedLink = _resolveLinkTargetSafely(next);
        if (!_isWithinRoot(resolvedLink)) {
          throw const ScriptCallError(
            'permission_denied',
            'Path escapes the granted script folder through a symbolic link or junction.',
          );
        }
        current = resolvedLink;
      } else if (entityType == FileSystemEntityType.directory) {
        final realDir = _normalizeCanonical(Directory(next).resolveSymbolicLinksSync());
        if (!_isWithinRoot(realDir)) {
          throw const ScriptCallError(
            'permission_denied',
            'Folder resolves outside the granted script folder.',
          );
        }
        current = realDir;
      } else if (entityType == FileSystemEntityType.file) {
        final realFile = _normalizeCanonical(File(next).resolveSymbolicLinksSync());
        if (!_isWithinRoot(realFile)) {
          throw const ScriptCallError(
            'permission_denied',
            'File resolves outside the granted script folder.',
          );
        }
        current = realFile;
      } else {
        // Non-existent tail (e.g. a file to be created): keep appending safely validated segments.
        current = next;
      }
    }

    final finalCanonical = _normalizeCanonical(current);
    if (!_isWithinRoot(finalCanonical)) {
      throw const ScriptCallError(
        'permission_denied',
        'File path is outside the granted script folder.',
      );
    }
    return finalCanonical;
  }

  String _resolveLinkTargetSafely(String linkPath) {
    try {
      final resolved = File(linkPath).resolveSymbolicLinksSync();
      return _normalizeCanonical(resolved);
    } on FileSystemException {
      try {
        final resolved = Directory(linkPath).resolveSymbolicLinksSync();
        return _normalizeCanonical(resolved);
      } on FileSystemException {
        throw const ScriptCallError(
          'permission_denied',
          'Broken or unreadable symbolic link is not allowed in scripts.',
        );
      }
    }
  }

  static void _checkSegment(String seg) {
    if (seg.isEmpty || seg == '.') return;
    if (seg == '..') {
      throw const ScriptCallError(
        'permission_denied',
        'Parent directory traversal ("..") is not allowed in scripts.',
      );
    }
    // Reject Alternate Data Streams (e.g. "file.txt:stream") and colon characters in filenames.
    if (seg.contains(':')) {
      throw const ScriptCallError(
        'permission_denied',
        'Alternate data streams and ":" characters are not allowed in script file paths.',
      );
    }
    // Reject reserved DOS device names even with trailing spaces/dots before extension (e.g. "nul .txt").
    final dotIdx = seg.indexOf('.');
    final baseStem = (dotIdx >= 0 ? seg.substring(0, dotIdx) : seg).replaceFirst(RegExp(r'[. ]+$'), '');
    final fullTrimmed = seg.replaceFirst(RegExp(r'[. ]+$'), '');
    if (_dosReservedStem.hasMatch(baseStem) || _dosReservedStem.hasMatch(fullTrimmed)) {
      throw const ScriptCallError(
        'permission_denied',
        'Reserved Windows device names are not allowed in script file paths.',
      );
    }
  }

  static List<String> _splitRawSegments(String pathStr) {
    final normalized = pathStr.replaceAll(r'\', '/');
    return [
      for (final part in normalized.split('/'))
        if (part.isNotEmpty) part,
    ];
  }

  bool _pathsEqual(String a, String b) {
    final na = caseSensitive ? a : a.toLowerCase();
    final nb = caseSensitive ? b : b.toLowerCase();
    return na == nb;
  }

  bool _isWithinRoot(String canonicalPath) {
    final root = caseSensitive ? _rootCanonical : _rootCanonical.toLowerCase();
    final target = caseSensitive ? canonicalPath : canonicalPath.toLowerCase();
    if (target == root) return true;
    final sep = Platform.pathSeparator;
    final rootPrefix = root.endsWith(sep) ? root : '$root$sep';
    return target.startsWith(rootPrefix);
  }

  static final _random = Random.secure();
  static String _normalizeCanonical(String pathStr) {
    var norm = p.normalize(pathStr);
    // Strip Windows extended-length prefix if resolveSymbolicLinksSync returned \\?\C:\...
    if (Platform.isWindows && norm.startsWith(r'\\?\')) {
      norm = norm.substring(4);
    }
    final sep = Platform.pathSeparator;
    if (norm.length > 1 && norm.endsWith(sep) && !RegExp(r'^[a-zA-Z]:\\$').hasMatch(norm)) {
      norm = norm.substring(0, norm.length - 1);
    }
    return norm;
  }
}
