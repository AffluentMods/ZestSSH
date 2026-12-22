import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/features/scripting/script_api.dart';

/// Handle-bound filesystem operations used by [ScriptFileGrant] so authorization is verified
/// directly against the opened OS directory/file handle (eliminating pathname-vs-handle TOCTOU
/// races and refusing hard links with `nNumberOfLinks > 1` as well as symlinks/junctions).
abstract final class ScriptFileHandleOps {
  static const int _genericRead = 0x80000000;
  static const int _genericWrite = 0x40000000;
  static const int _deleteAccess = 0x00010000;
  static const int _fileListDirectory = 0x00000001;
  static const int _fileAddFile = 0x00000002;
  static const int _fileAppendData = 0x00000004;
  static const int _fileReadAttributes = 0x00000080;
  static const int _fileShareRead = 0x00000001;
  static const int _fileShareWrite = 0x00000002;
  static const int _fileShareDelete = 0x00000004;
  static const int _openExisting = 3;
  static const int _fileFlagOpenReparsePoint = 0x00200000;
  static const int _fileFlagBackupSemantics = 0x02000000;
  static const int _fileAttributeNormal = 0x00000080;
  static const int _fileAttributeReparsePoint = 0x00000400;
  static const int _fileAttributeDirectory = 0x00000010;
  static const int _invalidHandle = -1;
  static const int _synchronize = 0x00100000;
  static const int _ntFileRenameInformation = 10;
  static const int _ntFileNamesInformation = 12;
  static const int _ntFileDispositionInformation = 13;
  static const int _ntFileOpen = 1;
  static const int _ntFileCreate = 2;
  static const int _ntFileOpenIf = 3;
  static const int _ntFileDirectoryFile = 0x00000001;
  static const int _ntFileSynchronousIoNonalert = 0x00000020;
  static const int _ntFileNonDirectoryFile = 0x00000040;
  static const int _ntFileOpenReparsePoint = 0x00200000;
  static const int _ntObjCaseInsensitive = 0x00000040;
  static const int _ntStatusNoMoreFiles = 0x80000006;

  static DynamicLibrary? _kernel32;
  static DynamicLibrary get _k32 => _kernel32 ??= DynamicLibrary.open('kernel32.dll');
  static DynamicLibrary? _ntdll;
  static DynamicLibrary get _nt => _ntdll ??= DynamicLibrary.open('ntdll.dll');

  static final _createFileW = _k32.lookupFunction<
      IntPtr Function(Pointer<Utf16>, Uint32, Uint32, Pointer<Void>, Uint32, Uint32, IntPtr),
      int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int)>('CreateFileW');

  static final _getFileInfoByHandle = _k32.lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint32>),
      int Function(int, Pointer<Uint32>)>('GetFileInformationByHandle');

  static final _getFinalPathNameByHandleW = _k32.lookupFunction<
      Uint32 Function(IntPtr, Pointer<Utf16>, Uint32, Uint32),
      int Function(int, Pointer<Utf16>, int, int)>('GetFinalPathNameByHandleW');

  static final _readFile = _k32.lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<Void>),
      int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>)>('ReadFile');

  static final _writeFile = _k32.lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<Void>),
      int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>)>('WriteFile');

  static final _ntCreateFile = _nt.lookupFunction<
      Int32 Function(
        Pointer<IntPtr>,
        Uint32,
        Pointer<Void>,
        Pointer<Uint64>,
        Pointer<Void>,
        Uint32,
        Uint32,
        Uint32,
        Uint32,
        Pointer<Void>,
        Uint32,
      ),
      int Function(
        Pointer<IntPtr>,
        int,
        Pointer<Void>,
        Pointer<Uint64>,
        Pointer<Void>,
        int,
        int,
        int,
        int,
        Pointer<Void>,
        int,
      )>('NtCreateFile');

  static final _ntQueryDirectoryFile = _nt.lookupFunction<
      Int32 Function(
        IntPtr,
        IntPtr,
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Uint64>,
        Pointer<Void>,
        Uint32,
        Uint32,
        Uint8,
        Pointer<Void>,
        Uint8,
      ),
      int Function(
        int,
        int,
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Uint64>,
        Pointer<Void>,
        int,
        int,
        int,
        Pointer<Void>,
        int,
      )>('NtQueryDirectoryFile');

  static final _ntSetInformationFile = _nt.lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint64>, Pointer<Void>, Uint32, Uint32),
      int Function(int, Pointer<Uint64>, Pointer<Void>, int, int)>('NtSetInformationFile');

  /// Opens or creates a bare single-segment [leafName] strictly relative to an already-open
  /// Windows directory [rootDirHandle] via `ntdll!NtCreateFile` (zero pathname resolution).
  static ({int status, int handle}) _ntOpenRelativeWindows({
    required int rootDirHandle,
    required String leafName,
    required int desiredAccess,
    required int fileAttributes,
    required int shareAccess,
    required int createDisposition,
    required int createOptions,
  }) {
    if (leafName.isEmpty || leafName.contains('/') || leafName.contains(r'\') || leafName.contains(':')) {
      throw const ScriptCallError('bad_argument', 'Relative NT handle operation requires a bare filename.');
    }
    final units = leafName.codeUnits;
    final byteLen = units.length * 2;
    final nameBuf = calloc<Uint16>(units.length + 1);
    final unicodeStr = calloc<Uint8>(16);
    final objAttr = calloc<Uint8>(48);
    final outHandle = calloc<IntPtr>(1);
    final ioStatus = calloc<Uint64>(2);
    try {
      for (var i = 0; i < units.length; i++) {
        nameBuf[i] = units[i];
      }
      nameBuf[units.length] = 0;

      final uBd = unicodeStr.asTypedList(16).buffer.asByteData();
      uBd.setUint16(0, byteLen, Endian.host);
      uBd.setUint16(2, byteLen + 2, Endian.host);
      uBd.setUint64(8, nameBuf.address, Endian.host);

      final oBd = objAttr.asTypedList(48).buffer.asByteData();
      oBd.setUint32(0, 48, Endian.host); // Length = sizeof(OBJECT_ATTRIBUTES) on x64
      oBd.setUint64(8, rootDirHandle, Endian.host); // RootDirectory
      oBd.setUint64(16, unicodeStr.address, Endian.host); // ObjectName
      oBd.setUint32(24, _ntObjCaseInsensitive, Endian.host); // Attributes

      final status = _ntCreateFile(
        outHandle,
        desiredAccess,
        objAttr.cast<Void>(),
        ioStatus,
        nullptr,
        fileAttributes,
        shareAccess,
        createDisposition,
        createOptions,
        nullptr,
        0,
      );
      return (status: status, handle: outHandle.value);
    } finally {
      calloc.free(nameBuf);
      calloc.free(unicodeStr);
      calloc.free(objAttr);
      calloc.free(outHandle);
      calloc.free(ioStatus);
    }
  }

  static final _closeHandle = _k32.lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
  static final _getLastError = _k32.lookupFunction<Uint32 Function(), int Function()>('GetLastError');

  /// Verifies an already-open Win32 directory [handle] is a real directory (not a reparse point)
  /// and resolves to a final path authorized by [authorizeDirPath].
  static void _verifyOpenDirectoryHandle(int handle, bool Function(String finalPath) authorizeDirPath) {
    final info = calloc<Uint32>(13);
    final pathBuf = calloc<Uint16>(4096);
    try {
      if (_getFileInfoByHandle(handle, info) == 0) {
        throw const ScriptCallError('permission_denied', 'Unable to verify parent directory handle metadata.');
      }
      final attrs = info[0];
      if ((attrs & _fileAttributeReparsePoint) != 0) {
        throw const ScriptCallError('permission_denied', 'Refusing to write inside a symbolic link or junction directory.');
      }
      if ((attrs & _fileAttributeDirectory) == 0) {
        throw const ScriptCallError('bad_argument', 'Parent handle does not refer to a directory.');
      }
      final len = _getFinalPathNameByHandleW(handle, pathBuf.cast<Utf16>(), 4096, 0);
      if (len == 0 || len >= 4096) {
        throw const ScriptCallError('permission_denied', 'Unable to resolve canonical path of parent directory handle.');
      }
      var finalPath = pathBuf.cast<Utf16>().toDartString(length: len);
      if (finalPath.startsWith(r'\\?\')) {
        finalPath = finalPath.substring(4);
      }
      if (!authorizeDirPath(finalPath)) {
        throw const ScriptCallError('permission_denied', 'Parent directory handle resolved outside the granted script folder.');
      }
    } finally {
      calloc.free(info);
      calloc.free(pathBuf);
    }
  }

  /// Verifies an already-open Win32 [handle]:
  /// - refuses reparse points (symlinks/junctions)
  /// - refuses directories
  /// - refuses hard links (`nNumberOfLinks > 1`)
  /// - resolves the handle's kernel final path and confirms [authorizePath] accepts it
  static void _verifyOpenHandle(int handle, bool Function(String finalPath) authorizePath) {
    final info = calloc<Uint32>(13); // sizeof(BY_HANDLE_FILE_INFORMATION) == 52 bytes
    final pathBuf = calloc<Uint16>(4096);
    try {
      if (_getFileInfoByHandle(handle, info) == 0) {
        throw const ScriptCallError('permission_denied', 'Unable to verify file handle metadata.');
      }
      final attrs = info[0];
      final nLinks = info[10];
      if ((attrs & _fileAttributeReparsePoint) != 0) {
        throw const ScriptCallError('permission_denied', 'Refusing to access symbolic link or reparse point.');
      }
      if ((attrs & _fileAttributeDirectory) != 0) {
        throw const ScriptCallError('bad_argument', 'Path refers to a folder, not a file.');
      }
      if (nLinks > 1) {
        throw const ScriptCallError('permission_denied', 'Refusing to access hard-linked file in script folder.');
      }
      final len = _getFinalPathNameByHandleW(handle, pathBuf.cast<Utf16>(), 4096, 0);
      if (len == 0 || len >= 4096) {
        throw const ScriptCallError('permission_denied', 'Unable to resolve canonical path of open file handle.');
      }
      var finalPath = pathBuf.cast<Utf16>().toDartString(length: len);
      if (finalPath.startsWith(r'\\?\')) {
        finalPath = finalPath.substring(4);
      }
      if (!authorizePath(finalPath)) {
        throw const ScriptCallError('permission_denied', 'Opened file handle resolved outside the granted script folder.');
      }
    } finally {
      calloc.free(info);
      calloc.free(pathBuf);
    }
  }

  /// Opens [path] directly on Windows with `FILE_FLAG_OPEN_REPARSE_POINT`, verifies the opened
  /// handle via [authorizePath] (rejecting symlinks and hard links), and reads up to [maxBytes].
  static Uint8List readBytesWindows(
    String path, {
    required int maxBytes,
    required bool Function(String finalPath) authorizePath,
  }) {
    final wPath = path.toNativeUtf16();
    final handle = _createFileW(
      wPath,
      _genericRead,
      _fileShareRead,
      nullptr,
      _openExisting,
      _fileAttributeNormal | _fileFlagOpenReparsePoint,
      0,
    );
    malloc.free(wPath);
    if (handle == _invalidHandle || handle == 0) {
      final err = _getLastError();
      if (err == 2 || err == 3) {
        throw const ScriptCallError('not_found', 'File not found in granted folder.');
      }
      throw ScriptCallError('permission_denied', 'Unable to open file in granted folder (Win32 error $err).');
    }
    try {
      _verifyOpenHandle(handle, authorizePath);
      final out = BytesBuilder(copy: false);
      const chunkSize = 65536;
      final buf = calloc<Uint8>(chunkSize);
      final readPtr = calloc<Uint32>(1);
      try {
        var total = 0;
        for (;;) {
          final ok = _readFile(handle, buf, chunkSize, readPtr, nullptr);
          if (ok == 0) {
            throw const ScriptCallError('io_error', 'Failed reading from file handle.');
          }
          final n = readPtr.value;
          if (n == 0) break;
          total += n;
          if (total > maxBytes) {
            throw ScriptCallError('limit', 'File exceeds the ${maxBytes ~/ (1024 * 1024)} MB read limit for scripts.');
          }
          out.add(Uint8List.fromList(buf.asTypedList(n)));
        }
        return out.takeBytes();
      } finally {
        calloc.free(buf);
        calloc.free(readPtr);
      }
    } finally {
      _closeHandle(handle);
    }
  }

  /// Appends [bytes] to [leafName] in [parentDirPath] through an opened, verified Win32 handle (never
  /// truncating and refusing symlinks/reparse points and hard links before writing a single byte).
  ///
  /// The parent directory handle is opened and authorized FIRST, and the file is opened or created
  /// strictly relative to it: a file that does not exist yet is never created anywhere the grant
  /// does not reach (opening the full path with OPEN_ALWAYS created it before anything was checked,
  /// outside the grant where a folder on the way was swapped for a junction meanwhile).
  static void appendBytesWindows(
    String parentDirPath,
    String leafName,
    Uint8List bytes, {
    required bool Function(String finalPath) authorizeParentDirPath,
    required bool Function(String finalPath) authorizePath,
  }) {
    final wParent = parentDirPath.toNativeUtf16();
    final parentHandle = _createFileW(
      wParent,
      _fileListDirectory | _fileAddFile | _fileReadAttributes | _synchronize,
      _fileShareRead | _fileShareWrite | _fileShareDelete,
      nullptr,
      _openExisting,
      _fileFlagBackupSemantics | _fileFlagOpenReparsePoint,
      0,
    );
    malloc.free(wParent);
    if (parentHandle == _invalidHandle || parentHandle == 0) {
      final err = _getLastError();
      throw ScriptCallError('permission_denied', 'Unable to open granted parent folder (Win32 error $err).');
    }
    try {
      _verifyOpenDirectoryHandle(parentHandle, authorizeParentDirPath);
      final res = _ntOpenRelativeWindows(
        rootDirHandle: parentHandle,
        leafName: leafName,
        desiredAccess: _fileAppendData | _fileReadAttributes | _synchronize,
        fileAttributes: _fileAttributeNormal,
        shareAccess: 0,
        createDisposition: _ntFileOpenIf,
        createOptions: _ntFileNonDirectoryFile | _ntFileOpenReparsePoint | _ntFileSynchronousIoNonalert,
      );
      if (res.status != 0 || res.handle == _invalidHandle || res.handle == 0) {
        throw ScriptCallError(
          'permission_denied',
          'Unable to open file for append (NTSTATUS 0x${(res.status & 0xFFFFFFFF).toRadixString(16)}).',
        );
      }
      try {
        _verifyOpenHandle(res.handle, authorizePath);
        _writeAllToHandle(res.handle, bytes);
      } finally {
        _closeHandle(res.handle);
      }
    } finally {
      _closeHandle(parentHandle);
    }
  }

  /// Opens and verifies the destination parent directory handle FIRST, exclusively creates
  /// [stagingPath] (`CREATE_NEW` + `FILE_FLAG_OPEN_REPARSE_POINT`), verifies the open staging
  /// handle stays inside the granted folder, writes [bytes] through that handle, verifies any
  /// existing target is not a symlink or hard link, and atomically renames the open staging
  /// handle strictly relative to the already-authorized `RootDirectory` handle with ONLY the
  /// bare destination leaf filename (`SetFileInformationByHandle(FileRenameInfo)`).
  static void atomicOverwriteWindows(
    String parentDirPath,
    String stagingPath,
    String destPath,
    Uint8List bytes, {
    required bool Function(String finalPath) authorizeParentDirPath,
    required bool Function(String finalPath) authorizeStagingPath,
    required bool Function(String finalPath) authorizeDestPath,
  }) {
    final destLeaf = p.basename(destPath);
    if (destLeaf.isEmpty || destLeaf.contains('/') || destLeaf.contains(r'\') || destLeaf.contains(':')) {
      throw const ScriptCallError('bad_argument', 'Invalid destination filename.');
    }

    // 1. Open and authorize the destination parent directory handle BEFORE staging or rename!
    final wParent = parentDirPath.toNativeUtf16();
    final parentHandle = _createFileW(
      wParent,
      _fileListDirectory | _fileAddFile | _fileReadAttributes,
      _fileShareRead | _fileShareWrite | _fileShareDelete,
      nullptr,
      _openExisting,
      _fileFlagBackupSemantics | _fileFlagOpenReparsePoint,
      0,
    );
    malloc.free(wParent);
    if (parentHandle == _invalidHandle || parentHandle == 0) {
      final err = _getLastError();
      throw ScriptCallError('permission_denied', 'Unable to open granted parent folder (Win32 error $err).');
    }

    try {
      _verifyOpenDirectoryHandle(parentHandle, authorizeParentDirPath);

      // 2. If destination already exists, open it strictly relative to parentHandle (zero path re-resolution)
      //    and verify it is not a reparse point or hard link!
      final existingRes = _ntOpenRelativeWindows(
        rootDirHandle: parentHandle,
        leafName: destLeaf,
        desiredAccess: _fileReadAttributes | _synchronize,
        fileAttributes: _fileAttributeNormal,
        shareAccess: _fileShareRead | _fileShareWrite | _fileShareDelete,
        createDisposition: _ntFileOpen,
        createOptions: _ntFileOpenReparsePoint | _ntFileSynchronousIoNonalert,
      );
      if (existingRes.status == 0 && existingRes.handle != _invalidHandle && existingRes.handle != 0) {
        try {
          _verifyOpenHandle(existingRes.handle, authorizeDestPath);
        } finally {
          _closeHandle(existingRes.handle);
        }
      }

      // 3. Exclusively create staging file strictly relative to parentHandle via NtCreateFile!
      final stagingLeaf = p.basename(stagingPath);
      final createRes = _ntOpenRelativeWindows(
        rootDirHandle: parentHandle,
        leafName: stagingLeaf,
        desiredAccess: _genericWrite | _deleteAccess | _fileReadAttributes | _synchronize,
        fileAttributes: _fileAttributeNormal,
        shareAccess: 0,
        createDisposition: _ntFileCreate,
        createOptions: _ntFileNonDirectoryFile | _ntFileOpenReparsePoint | _ntFileSynchronousIoNonalert,
      );
      if (createRes.status != 0 || createRes.handle == _invalidHandle || createRes.handle == 0) {
        throw const ScriptCallError('permission_denied', 'Refusing to overwrite an existing staging file.');
      }
      final handle = createRes.handle;
      var committed = false;
      try {
        _verifyOpenHandle(handle, authorizeStagingPath);
        _writeAllToHandle(handle, bytes);

        // 4. Bind FILE_RENAME_INFORMATION strictly to the already-authorized parentHandle as
        //    RootDirectory via ntdll!NtSetInformationFile(FileRenameInformation=10) with ONLY the
        //    bare leaf name (zero path re-resolution of parent directories at commit time!).
        // offset 0: ReplaceIfExists (BOOLEAN = 1 byte) + 7 bytes padding
        // offset 8: RootDirectory (HANDLE = 8 bytes = parentHandle)
        // offset 16: FileNameLength (DWORD = 4 bytes, byte length excluding NUL)
        // offset 20: FileName (WCHAR[] UTF-16LE, bare leaf only)
        final nameUnits = destLeaf.codeUnits;
        final nameByteLen = nameUnits.length * 2;
        final structSize = 20 + nameByteLen;
        final renameBuf = calloc<Uint8>(structSize);
        final ioStatus = calloc<Uint64>(2);
        try {
          final bd = renameBuf.asTypedList(structSize).buffer.asByteData();
          bd.setUint8(0, 1); // ReplaceIfExists = TRUE
          bd.setUint64(8, parentHandle, Endian.host); // RootDirectory = verified open parent directory handle!
          bd.setUint32(16, nameByteLen, Endian.host);
          for (var i = 0; i < nameUnits.length; i++) {
            bd.setUint16(20 + i * 2, nameUnits[i], Endian.host);
          }
          final status = _ntSetInformationFile(
            handle,
            ioStatus,
            renameBuf.cast<Void>(),
            structSize,
            _ntFileRenameInformation,
          );
          if (status != 0) {
            throw ScriptCallError(
              'permission_denied',
              'Atomic directory-bound rename failed (NTSTATUS 0x${(status & 0xFFFFFFFF).toRadixString(16)}).',
            );
          }
          committed = true;
        } finally {
          calloc.free(renameBuf);
          calloc.free(ioStatus);
        }
      } finally {
        _closeHandle(handle);
        if (!committed) {
          try {
            final f = File(stagingPath);
            if (f.existsSync()) f.deleteSync();
          } catch (_) {}
        }
      }
    } finally {
      _closeHandle(parentHandle);
    }
  }

  /// Creates [relativeDirs] one component at a time on Windows strictly relative to the opened
  /// verified grant root handle via `ntdll!NtCreateFile(FILE_OPEN_IF, FILE_DIRECTORY_FILE | FILE_OPEN_REPARSE_POINT)`.
  static void ensureSubdirectoriesWindows(
    String rootDirPath,
    List<String> relativeDirs, {
    required bool Function(String finalPath) authorizeDirPath,
  }) {
    final wRoot = rootDirPath.toNativeUtf16();
    var curHandle = _createFileW(
      wRoot,
      _fileListDirectory | _fileAddFile | _fileReadAttributes | _synchronize,
      _fileShareRead | _fileShareWrite | _fileShareDelete,
      nullptr,
      _openExisting,
      _fileFlagBackupSemantics | _fileFlagOpenReparsePoint,
      0,
    );
    malloc.free(wRoot);
    if (curHandle == _invalidHandle || curHandle == 0) {
      throw const ScriptCallError('permission_denied', 'Unable to open granted root directory handle.');
    }
    try {
      _verifyOpenDirectoryHandle(curHandle, authorizeDirPath);
      for (final seg in relativeDirs) {
        final next = _ntOpenRelativeWindows(
          rootDirHandle: curHandle,
          leafName: seg,
          desiredAccess: _fileListDirectory | _fileAddFile | _fileReadAttributes | _synchronize,
          fileAttributes: _fileAttributeDirectory,
          shareAccess: _fileShareRead | _fileShareWrite | _fileShareDelete,
          createDisposition: _ntFileOpenIf,
          createOptions: _ntFileDirectoryFile | _ntFileOpenReparsePoint | _ntFileSynchronousIoNonalert,
        );
        if (next.status != 0 || next.handle == _invalidHandle || next.handle == 0) {
          throw const ScriptCallError('permission_denied', 'Unable to open or create subdirectory inside granted folder.');
        }
        try {
          _verifyOpenDirectoryHandle(next.handle, authorizeDirPath);
        } catch (_) {
          _closeHandle(next.handle);
          rethrow;
        }
        _closeHandle(curHandle);
        curHandle = next.handle;
      }
    } finally {
      _closeHandle(curHandle);
    }
  }

  /// Lists entry names strictly from an already-opened, verified Windows directory handle via
  /// `ntdll!NtQueryDirectoryFile(FileNamesInformation = 12)` (zero pathname directory listing).
  static List<String> listDirectoryWindows(
    String rootDirPath,
    List<String> relativeDirs, {
    required bool Function(String finalPath) authorizeDirPath,
  }) {
    final wRoot = rootDirPath.toNativeUtf16();
    var curHandle = _createFileW(
      wRoot,
      _fileListDirectory | _fileReadAttributes | _synchronize,
      _fileShareRead | _fileShareWrite | _fileShareDelete,
      nullptr,
      _openExisting,
      _fileFlagBackupSemantics | _fileFlagOpenReparsePoint,
      0,
    );
    malloc.free(wRoot);
    if (curHandle == _invalidHandle || curHandle == 0) {
      throw const ScriptCallError('not_found', 'Folder not found in granted folder.');
    }
    try {
      _verifyOpenDirectoryHandle(curHandle, authorizeDirPath);
      for (final seg in relativeDirs) {
        final next = _ntOpenRelativeWindows(
          rootDirHandle: curHandle,
          leafName: seg,
          desiredAccess: _fileListDirectory | _fileReadAttributes | _synchronize,
          fileAttributes: _fileAttributeDirectory,
          shareAccess: _fileShareRead | _fileShareWrite | _fileShareDelete,
          createDisposition: _ntFileOpen,
          createOptions: _ntFileDirectoryFile | _ntFileOpenReparsePoint | _ntFileSynchronousIoNonalert,
        );
        if (next.status != 0 || next.handle == _invalidHandle || next.handle == 0) {
          throw const ScriptCallError('not_found', 'Folder not found in granted folder.');
        }
        try {
          _verifyOpenDirectoryHandle(next.handle, authorizeDirPath);
        } catch (_) {
          _closeHandle(next.handle);
          rethrow;
        }
        _closeHandle(curHandle);
        curHandle = next.handle;
      }

      const bufSize = 65536;
      final buf = calloc<Uint8>(bufSize);
      final ioStatus = calloc<Uint64>(2);
      final out = <String>[];
      try {
        var restart = 1;
        for (;;) {
          final status = _ntQueryDirectoryFile(
            curHandle,
            0,
            nullptr,
            nullptr,
            ioStatus,
            buf.cast<Void>(),
            bufSize,
            _ntFileNamesInformation,
            0,
            nullptr,
            restart,
          );
          restart = 0;
          final uStatus = status & 0xFFFFFFFF;
          if (uStatus == _ntStatusNoMoreFiles) break;
          if (status != 0) {
            throw const ScriptCallError('io_error', 'Failed querying directory handle.');
          }
          final bytes = buf.asTypedList(bufSize);
          final bd = bytes.buffer.asByteData();
          var offset = 0;
          for (;;) {
            final nextOffset = bd.getUint32(offset, Endian.host);
            final nameByteLen = bd.getUint32(offset + 8, Endian.host);
            final unitCount = nameByteLen ~/ 2;
            final units = List<int>.generate(unitCount, (i) => bd.getUint16(offset + 12 + i * 2, Endian.host));
            final name = String.fromCharCodes(units);
            if (name != '.' && name != '..') {
              out.add(name);
            }
            if (nextOffset == 0) break;
            offset += nextOffset;
          }
        }
        out.sort();
        return out;
      } finally {
        calloc.free(buf);
        calloc.free(ioStatus);
      }
    } finally {
      _closeHandle(curHandle);
    }
  }

  static void _writeAllToHandle(int handle, Uint8List bytes) {
    if (bytes.isEmpty) return;
    final ptr = calloc<Uint8>(bytes.length);
    final writtenPtr = calloc<Uint32>(1);
    try {
      ptr.asTypedList(bytes.length).setAll(0, bytes);
      var offset = 0;
      while (offset < bytes.length) {
        final ok = _writeFile(handle, ptr.elementAt(offset), bytes.length - offset, writtenPtr, nullptr);
        if (ok == 0) {
          throw const ScriptCallError('io_error', 'Failed writing to file handle.');
        }
        final n = writtenPtr.value;
        if (n <= 0) {
          throw const ScriptCallError('io_error', 'Short write on file handle.');
        }
        offset += n;
      }
    } finally {
      calloc.free(ptr);
      calloc.free(writtenPtr);
    }
  }

  /// Deletes [destLeaf] strictly relative to an already-verified Windows parent directory handle
  /// via `NtCreateFile(RootDirectory = parentHandle, FILE_OPEN_REPARSE_POINT)` -> `_verifyOpenHandle`
  /// -> `NtSetInformationFile(FileDispositionInformation = 13)` (zero pathname delete TOCTOU).
  static void deleteFileWindows(
    String parentDirPath,
    String destLeaf, {
    required bool Function(String finalPath) authorizeParentDirPath,
    required bool Function(String finalPath) authorizeTargetPath,
  }) {
    final wParent = parentDirPath.toNativeUtf16();
    final parentHandle = _createFileW(
      wParent,
      _fileListDirectory | _fileReadAttributes | _synchronize,
      _fileShareRead | _fileShareWrite | _fileShareDelete,
      nullptr,
      _openExisting,
      _fileFlagBackupSemantics | _fileFlagOpenReparsePoint,
      0,
    );
    malloc.free(wParent);
    if (parentHandle == _invalidHandle || parentHandle == 0) {
      throw const ScriptCallError('not_found', 'Parent folder not found in granted folder.');
    }
    try {
      _verifyOpenDirectoryHandle(parentHandle, authorizeParentDirPath);
      final openRes = _ntOpenRelativeWindows(
        rootDirHandle: parentHandle,
        leafName: destLeaf,
        desiredAccess: _deleteAccess | _fileReadAttributes | _synchronize,
        fileAttributes: _fileAttributeNormal,
        shareAccess: _fileShareDelete,
        createDisposition: _ntFileOpen,
        createOptions: _ntFileNonDirectoryFile | _ntFileOpenReparsePoint | _ntFileSynchronousIoNonalert,
      );
      if (openRes.status != 0 || openRes.handle == _invalidHandle || openRes.handle == 0) {
        throw const ScriptCallError('not_found', 'File not found in granted folder.');
      }
      try {
        _verifyOpenHandle(openRes.handle, authorizeTargetPath);
        final disp = calloc<Uint8>(1);
        final ioStatus = calloc<Uint64>(2);
        try {
          disp[0] = 1; // DeleteFile = TRUE
          final status = _ntSetInformationFile(
            openRes.handle,
            ioStatus,
            disp.cast<Void>(),
            1,
            _ntFileDispositionInformation,
          );
          if (status != 0) {
            throw const ScriptCallError('permission_denied', 'Unable to delete file via handle.');
          }
        } finally {
          calloc.free(disp);
          calloc.free(ioStatus);
        }
      } finally {
        _closeHandle(openRes.handle);
      }
    } finally {
      _closeHandle(parentHandle);
    }
  }

  // ---- POSIX directory-handle-confined I/O (macOS & Linux x86_64/arm64 via openat/renameat) ----

  static ({
    int oRdonly,
    int oWronly,
    int oCreat,
    int oExcl,
    int oAppend,
    int oNofollow,
    int oDirectory,
    int oCloexec,
    int oNonblock,
  })? _posixFlags() {
    if (Platform.isMacOS) {
      return (
        oRdonly: 0x0000,
        oWronly: 0x0001,
        oCreat: 0x0200,
        oExcl: 0x0800,
        oAppend: 0x0008,
        oNofollow: 0x0100,
        oDirectory: 0x100000,
        oCloexec: 0x1000000,
        oNonblock: 0x0004,
      );
    }
    if (Platform.isLinux) {
      final abi = Abi.current();
      if (abi == Abi.linuxX64) {
        return (
          oRdonly: 0x0000,
          oWronly: 0x0001,
          oCreat: 0x0040,
          oExcl: 0x0080,
          oAppend: 0x0400,
          oNofollow: 0x20000,
          oDirectory: 0x10000,
          oCloexec: 0x80000,
          oNonblock: 0x0800,
        );
      }
      if (abi == Abi.linuxArm64) {
        // Linux arm64 asm-generic/fcntl.h: O_DIRECTORY = 0x4000, O_NOFOLLOW = 0x8000 (0x10000 is O_DIRECT!).
        return (
          oRdonly: 0x0000,
          oWronly: 0x0001,
          oCreat: 0x0040,
          oExcl: 0x0080,
          oAppend: 0x0400,
          oNofollow: 0x8000,
          oDirectory: 0x4000,
          oCloexec: 0x80000,
          oNonblock: 0x0800,
        );
      }
    }
    return null;
  }

  static DynamicLibrary? _libc;
  static DynamicLibrary get _posix => _libc ??= DynamicLibrary.process();

  // Variadic bindings using VarArgs so Apple Silicon (macOS arm64 AAPCS64) passes O_CREAT mode correctly!
  static final _posixOpen = _posix.lookupFunction<
      Int32 Function(Pointer<Utf8>, Int32, VarArgs<(Uint32,)>),
      int Function(Pointer<Utf8>, int, int)>('open');
  static final _posixOpenAt = _posix.lookupFunction<
      Int32 Function(Int32, Pointer<Utf8>, Int32, VarArgs<(Uint32,)>),
      int Function(int, Pointer<Utf8>, int, int)>('openat');
  static final _posixRead = _posix.lookupFunction<
      IntPtr Function(Int32, Pointer<Uint8>, IntPtr),
      int Function(int, Pointer<Uint8>, int)>('read');
  static final _posixWrite = _posix.lookupFunction<
      IntPtr Function(Int32, Pointer<Uint8>, IntPtr),
      int Function(int, Pointer<Uint8>, int)>('write');
  static final _posixRenameAt = _posix.lookupFunction<
      Int32 Function(Int32, Pointer<Utf8>, Int32, Pointer<Utf8>),
      int Function(int, Pointer<Utf8>, int, Pointer<Utf8>)>('renameat');
  static final _posixUnlinkAt = _posix.lookupFunction<
      Int32 Function(Int32, Pointer<Utf8>, Int32),
      int Function(int, Pointer<Utf8>, int)>('unlinkat');
  static final _posixMkdirAt = _posix.lookupFunction<
      Int32 Function(Int32, Pointer<Utf8>, Uint32),
      int Function(int, Pointer<Utf8>, int)>('mkdirat');
  // On Intel macOS (x86_64), plain fdopendir/readdir use legacy 32-bit ino_t struct dirent;
  // prefer the $INODE64 64-bit symbols when present (falling back to plain symbols on arm64/Linux).
  static final _posixFdOpenDir = _lookupPosixDirOpen();
  static final _posixReadDir = _lookupPosixReadDir();

  static Pointer<Void> Function(int) _lookupPosixDirOpen() {
    if (Platform.isMacOS) {
      try {
        return _posix.lookupFunction<Pointer<Void> Function(Int32), Pointer<Void> Function(int)>(r'fdopendir$INODE64');
      } catch (_) {}
    }
    return _posix.lookupFunction<Pointer<Void> Function(Int32), Pointer<Void> Function(int)>('fdopendir');
  }

  static Pointer<Uint8> Function(Pointer<Void>) _lookupPosixReadDir() {
    if (Platform.isMacOS) {
      try {
        return _posix.lookupFunction<Pointer<Uint8> Function(Pointer<Void>), Pointer<Uint8> Function(Pointer<Void>)>(
            r'readdir$INODE64');
      } catch (_) {}
    }
    return _posix.lookupFunction<Pointer<Uint8> Function(Pointer<Void>), Pointer<Uint8> Function(Pointer<Void>)>(
        'readdir');
  }
  static final _posixCloseDir = _posix.lookupFunction<
      Int32 Function(Pointer<Void>),
      int Function(Pointer<Void>)>('closedir');
  static final _posixClose = _posix.lookupFunction<Int32 Function(Int32), int Function(int)>('close');

  /// Enumerates entries strictly from an open POSIX directory descriptor (`openat(O_DIRECTORY|O_NOFOLLOW)`
  /// + `fdopendir`/`readdir`/`closedir`, ZERO pathname listing). Refuses unsupported ABIs.
  static List<String> listDirectoryPosix(String rootDirPath, List<String> relativeDirs) {
    final int dNameOffset;
    if (Platform.isMacOS) {
      // macOS 64-bit struct dirent (64-bit ino_t): d_ino(8) + d_seekoff(8) + d_reclen(2) + d_namlen(2) + d_type(1) = 21.
      dNameOffset = 21;
    } else if (Platform.isLinux && (Abi.current() == Abi.linuxX64 || Abi.current() == Abi.linuxArm64)) {
      // Linux 64-bit struct dirent: d_ino(8) + d_off(8) + d_reclen(2) + d_type(1) = 19.
      dNameOffset = 19;
    } else {
      throw const ScriptCallError(
        'permission_denied',
        'Descriptor-bound directory listing is not supported on this platform.',
      );
    }
    final dirFd = _openConfinedDirPosix(rootDirPath, relativeDirs);
    final dirPtr = _posixFdOpenDir(dirFd);
    if (dirPtr == nullptr) {
      _posixClose(dirFd);
      throw const ScriptCallError('permission_denied', 'Unable to open directory stream from handle.');
    }
    final out = <String>[];
    try {
      for (;;) {
        final ent = _posixReadDir(dirPtr);
        if (ent == nullptr) break;
        final name = ent.elementAt(dNameOffset).cast<Utf8>().toDartString();
        if (name != '.' && name != '..') {
          out.add(name);
        }
      }
      out.sort();
      return out;
    } finally {
      _posixCloseDir(dirPtr); // closes dirFd as well
    }
  }

  /// Creates [relativeDirs] one component at a time on POSIX strictly relative to the opened
  /// directory descriptor via `mkdirat` + `openat(O_DIRECTORY | O_NOFOLLOW)`.
  static void ensureSubdirectoriesPosix(String rootDirPath, List<String> relativeDirs) {
    final f = _posixFlags();
    if (f == null) {
      throw const ScriptCallError('permission_denied', 'Directory-handle confinement is not supported on this platform.');
    }
    final rootPtr = rootDirPath.toNativeUtf8();
    var dirFd = _posixOpen(rootPtr, f.oRdonly | f.oDirectory | f.oNofollow | f.oCloexec, 0);
    calloc.free(rootPtr);
    if (dirFd < 0) {
      throw const ScriptCallError('permission_denied', 'Unable to open granted root directory handle.');
    }
    try {
      for (final seg in relativeDirs) {
        if (seg.isEmpty || seg == '.' || seg == '..' || seg.contains('/')) {
          throw const ScriptCallError('permission_denied', 'Invalid directory traversal segment.');
        }
        final segPtr = seg.toNativeUtf8();
        try {
          _posixMkdirAt(dirFd, segPtr, 0x1C0); // 0700 (EEXIST ignored because next openat verifies directory)
          final nextFd = _posixOpenAt(dirFd, segPtr, f.oRdonly | f.oDirectory | f.oNofollow | f.oCloexec, 0);
          if (nextFd < 0) {
            throw const ScriptCallError('permission_denied', 'Unable to open or create subdirectory without following links.');
          }
          _posixClose(dirFd);
          dirFd = nextFd;
        } finally {
          calloc.free(segPtr);
        }
      }
    } finally {
      _posixClose(dirFd);
    }
  }

  /// Walks [relativeDirs] strictly one component at a time from [rootDirPath] using
  /// `openat(dirfd, segment, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)` so no symlink
  /// or directory-swap race can escape the authorized directory handle.
  static int _openConfinedDirPosix(String rootDirPath, List<String> relativeDirs) {
    final f = _posixFlags();
    if (f == null) {
      throw const ScriptCallError(
        'permission_denied',
        'Directory-handle confinement is not supported on this platform.',
      );
    }
    final rootPtr = rootDirPath.toNativeUtf8();
    var dirFd = _posixOpen(rootPtr, f.oRdonly | f.oDirectory | f.oNofollow | f.oCloexec, 0);
    calloc.free(rootPtr);
    if (dirFd < 0) {
      throw const ScriptCallError('permission_denied', 'Unable to open granted root directory handle.');
    }
    for (final seg in relativeDirs) {
      if (seg.isEmpty || seg == '.' || seg == '..' || seg.contains('/')) {
        _posixClose(dirFd);
        throw const ScriptCallError('permission_denied', 'Invalid directory traversal segment.');
      }
      final segPtr = seg.toNativeUtf8();
      final nextFd = _posixOpenAt(dirFd, segPtr, f.oRdonly | f.oDirectory | f.oNofollow | f.oCloexec, 0);
      calloc.free(segPtr);
      _posixClose(dirFd);
      if (nextFd < 0) {
        throw const ScriptCallError('permission_denied', 'Unable to open subdirectory without following links.');
      }
      dirFd = nextFd;
    }
    return dirFd;
  }

  /// Reads [leafName] strictly through an open directory descriptor (`openat(..., O_NOFOLLOW)`).
  static Uint8List readBytesPosix(
    String rootDirPath,
    List<String> relativeDirs,
    String leafName, {
    required int maxBytes,
  }) {
    final f = _posixFlags();
    if (f == null) {
      throw const ScriptCallError('permission_denied', 'Directory-handle confinement is not supported on this platform.');
    }
    final dirFd = _openConfinedDirPosix(rootDirPath, relativeDirs);
    try {
      final leafPtr = leafName.toNativeUtf8();
      final fd = _posixOpenAt(dirFd, leafPtr, f.oRdonly | f.oNofollow | f.oNonblock | f.oCloexec, 0);
      calloc.free(leafPtr);
      if (fd < 0) {
        throw const ScriptCallError('not_found', 'File not found or symlink refused in granted folder.');
      }
      try {
        final out = BytesBuilder(copy: false);
        const chunkSize = 65536;
        final buf = calloc<Uint8>(chunkSize);
        try {
          var total = 0;
          for (;;) {
            final n = _posixRead(fd, buf, chunkSize);
            if (n < 0) throw const ScriptCallError('io_error', 'Failed reading from file descriptor.');
            if (n == 0) break;
            total += n;
            if (total > maxBytes) {
              throw ScriptCallError('limit', 'File exceeds the ${maxBytes ~/ (1024 * 1024)} MB read limit for scripts.');
            }
            out.add(Uint8List.fromList(buf.asTypedList(n)));
          }
          return out.takeBytes();
        } finally {
          calloc.free(buf);
        }
      } finally {
        _posixClose(fd);
      }
    } finally {
      _posixClose(dirFd);
    }
  }

  /// Appends [bytes] to [leafName] strictly relative to the opened parent `dirfd` (`O_NOFOLLOW`).
  static void appendBytesPosix(
    String rootDirPath,
    List<String> relativeDirs,
    String leafName,
    Uint8List bytes,
  ) {
    final f = _posixFlags();
    if (f == null) {
      throw const ScriptCallError('permission_denied', 'Directory-handle confinement is not supported on this platform.');
    }
    final dirFd = _openConfinedDirPosix(rootDirPath, relativeDirs);
    try {
      final leafPtr = leafName.toNativeUtf8();
      final fd = _posixOpenAt(
        dirFd,
        leafPtr,
        f.oWronly | f.oCreat | f.oAppend | f.oNofollow | f.oNonblock | f.oCloexec,
        0x180,
      );
      calloc.free(leafPtr);
      if (fd < 0) {
        throw const ScriptCallError('permission_denied', 'Unable to open file for append without following links.');
      }
      try {
        _writeAllPosix(fd, bytes);
      } finally {
        _posixClose(fd);
      }
    } finally {
      _posixClose(dirFd);
    }
  }

  /// Exclusively creates [stagingLeaf] inside the open parent `dirfd` (`O_CREAT|O_EXCL|O_NOFOLLOW`),
  /// writes [bytes], and atomically replaces [destLeaf] via `renameat(dirFd, stagingLeaf, dirFd, destLeaf)`.
  static void atomicOverwritePosix(
    String rootDirPath,
    List<String> relativeDirs,
    String stagingLeaf,
    String destLeaf,
    Uint8List bytes,
  ) {
    final f = _posixFlags();
    if (f == null) {
      throw const ScriptCallError('permission_denied', 'Directory-handle confinement is not supported on this platform.');
    }
    final dirFd = _openConfinedDirPosix(rootDirPath, relativeDirs);
    try {
      final stagingPtr = stagingLeaf.toNativeUtf8();
      final destPtr = destLeaf.toNativeUtf8();
      var committed = false;
      try {
        final fd = _posixOpenAt(dirFd, stagingPtr, f.oWronly | f.oCreat | f.oExcl | f.oNofollow | f.oCloexec, 0x180);
        if (fd < 0) {
          throw const ScriptCallError('permission_denied', 'Refusing to overwrite an existing staging file.');
        }
        try {
          _writeAllPosix(fd, bytes);
        } finally {
          _posixClose(fd);
        }
        if (_posixRenameAt(dirFd, stagingPtr, dirFd, destPtr) != 0) {
          throw const ScriptCallError('permission_denied', 'Atomic directory-bound renameat failed.');
        }
        committed = true;
      } finally {
        if (!committed) {
          _posixUnlinkAt(dirFd, stagingPtr, 0);
        }
        calloc.free(stagingPtr);
        calloc.free(destPtr);
      }
    } finally {
      _posixClose(dirFd);
    }
  }

  /// Unlinks [leafName] strictly relative to the opened parent `dirfd` (`unlinkat`).
  static void deleteFilePosix(String rootDirPath, List<String> relativeDirs, String leafName) {
    final dirFd = _openConfinedDirPosix(rootDirPath, relativeDirs);
    try {
      final leafPtr = leafName.toNativeUtf8();
      try {
        if (_posixUnlinkAt(dirFd, leafPtr, 0) != 0) {
          throw const ScriptCallError('not_found', 'File not found in granted folder.');
        }
      } finally {
        calloc.free(leafPtr);
      }
    } finally {
      _posixClose(dirFd);
    }
  }

  static void _writeAllPosix(int fd, Uint8List bytes) {
    if (bytes.isEmpty) return;
    final ptr = calloc<Uint8>(bytes.length);
    try {
      ptr.asTypedList(bytes.length).setAll(0, bytes);
      var offset = 0;
      while (offset < bytes.length) {
        final n = _posixWrite(fd, ptr.elementAt(offset), bytes.length - offset);
        if (n <= 0) throw const ScriptCallError('io_error', 'Failed writing to file descriptor.');
        offset += n;
      }
    } finally {
      calloc.free(ptr);
    }
  }
}
