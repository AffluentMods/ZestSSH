import 'dart:convert';
import 'dart:typed_data';

import 'package:zestssh/services/transfer_cancel_token.dart';
import 'package:zestssh/ui/screens/sftp/widgets/pane_file_source.dart';

/// A host's files held here, for the file pane's and Open files' tests: its
/// folders and what each lists, a file's text, and listings that fail as
/// told. Only made-up names.
class FakePaneFiles extends PaneFileSource {
  FakePaneFiles({this.home = '/home/deploy', this.id = 'fake-files'});

  final String home;
  final String id;

  /// Each folder's entries, by its path.
  final Map<String, List<PaneFileEntry>> dirs = {};

  /// What each file holds, by its path.
  final Map<String, String> texts = {};

  /// A listing of the folder at a path fails with what is given.
  final Map<String, Object> listErrors = {};

  final List<String> listed = [];

  /// Adds the folder [path] with [names]: a name ending in `/` is a folder,
  /// any other a file of [size] bytes (its own text's where [texts] has it).
  void folder(String path, List<String> names, {int size = 1200, DateTime? modified}) {
    dirs[path] = [
      for (final n in names)
        if (n.endsWith('/'))
          PaneFileEntry(
            name: n.substring(0, n.length - 1),
            path: join(path, n.substring(0, n.length - 1)),
            isDirectory: true,
            size: 0,
            modifiedAt: modified ?? DateTime(2026, 11, 20, 9, 30),
          )
        else
          PaneFileEntry(
            name: n,
            path: join(path, n),
            isDirectory: false,
            size: texts[join(path, n)]?.length ?? size,
            modifiedAt: modified ?? DateTime(2026, 11, 20, 9, 30),
          ),
    ];
  }

  @override
  String get sourceId => id;

  @override
  bool get isPosix => true;

  @override
  Future<String> homeDirectory() async => home;

  @override
  Future<List<PaneFileEntry>> list(String path, {bool includeHidden = true}) async {
    listed.add(path);
    final error = listErrors[path];
    if (error != null) throw error;
    final entries = dirs[path];
    if (entries == null) throw StateError('No such folder');
    return [...entries];
  }

  @override
  Future<PaneFileEntry?> stat(String path) async {
    if (dirs.containsKey(path)) {
      return PaneFileEntry(name: path.split('/').last, path: path, isDirectory: true, size: 0);
    }
    for (final entries in dirs.values) {
      for (final e in entries) {
        if (e.path == path) return e;
      }
    }
    return null;
  }

  @override
  Future<Uint8List> readBytes(String path, {int? maxBytes}) async => Uint8List.fromList(utf8.encode(texts[path] ?? ''));

  @override
  Future<void> writeBytes(String path, Uint8List bytes) async => texts[path] = utf8.decode(bytes);

  @override
  Future<bool> exists(String path) async => await stat(path) != null;
  @override
  Future<void> mkdir(String path, {bool recursive = false}) async {}
  @override
  Future<void> rename(String oldPath, String newPath) async {}
  @override
  Future<void> deleteFile(String path) async {}
  @override
  Future<void> deleteDirectoryRecursive(String path,
      {void Function(String deletedPath)? onDeleted, bool Function()? isCancelled}) async {}
  @override
  Future<int> countEntriesRecursive(String path) async => 0;
  @override
  Future<void> chmod(String path, int mode) async {}
  @override
  Future<void> chmodRecursive(String path, int mode,
      {void Function(String path)? onDone, bool Function()? isCancelled}) async {}
  @override
  Future<void> downloadFile(String remotePath, String localPath,
      {PaneTransferProgress? onProgress, TransferCancelToken? cancelToken, int? maxBytes, bool bulk = false}) async {}
  @override
  Future<void> uploadFile(String localPath, String remotePath,
      {PaneTransferProgress? onProgress, TransferCancelToken? cancelToken, bool bulk = false}) async {}
}
