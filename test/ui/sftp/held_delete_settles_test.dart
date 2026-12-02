import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/providers/sftp_delete_hold_provider.dart';
import 'package:zestssh/providers/sftp_transfers_provider.dart';
import 'package:zestssh/services/transfer_cancel_token.dart';
import 'package:zestssh/ui/screens/sftp/widgets/pane_file_source.dart';
import 'package:zestssh/ui/screens/sftp/widgets/transfer_queue_panel.dart';

/// A delete that is held for its Undo time, or still running, is made before
/// anything is written where it deletes. Its rows are gone from the pane at
/// once and it removes its paths as they were named, so a folder that was
/// deleted and then replaced by a new one of its name (the usual way to put
/// up a new build) lost the new files when the hold ended: Activity showed
/// the upload done and the delete done, and the host had neither.
void main() {
  late ProviderContainer container;
  late SftpTransfersNotifier transfers;
  late SftpDeleteHoldManager holds;
  late _Host host;

  setUp(() {
    container = ProviderContainer();
    transfers = container.read(sftpTransfersProvider.notifier);
    holds = container.read(sftpDeleteHoldProvider);
    host = _Host('s1')
      ..files.addAll({
        '/srv/app/dist/index.html',
        '/srv/app/dist/assets/app.js',
        '/srv/app/notes.txt',
      });
  });
  tearDown(() => container.dispose());

  /// Holds a delete of [paths] (a path ending in `/` is a folder) for an hour.
  void hold(String id, List<String> paths, {PaneFileSource? on, DateTime? deadline}) {
    transfers.add(
      TransferItem.operation(
        id: id,
        kind: SftpOperationKind.delete,
        title: 'Deleting',
        status: TransferStatus.holding,
      ),
    );
    holds.hold(
      DeleteHold(
        opId: id,
        sessionId: 's1',
        hostLabel: 'web-01',
        source: on ?? host,
        targets: [
          for (final path in paths)
            if (path.endsWith('/'))
              PaneFileEntry(
                name: path.split('/').reversed.elementAt(1),
                path: path.substring(0, path.length - 1),
                isDirectory: true,
                size: 0,
              )
            else
              PaneFileEntry(
                name: path.split('/').last,
                path: path,
                isDirectory: false,
                size: 1,
              ),
        ],
        deadline: deadline ?? DateTime.now().add(const Duration(hours: 1)),
        connectionLostText: 'Not deleted, connection lost',
        skippedText: (n) => '$n skipped',
        failedText: (n) => '$n not deleted',
      ),
    );
  }

  test(
    'a folder deleted and a new one of its name put in its place: the delete is made first, the new files stay',
    () async {
      hold('h1', ['/srv/app/dist/']);
      expect(
        host.files,
        contains('/srv/app/dist/index.html'),
        reason: 'held: nothing is sent yet',
      );

      // What a drop of a new `dist` does before it compares or writes anything.
      await holds.settle(host, ['/srv/app/dist']);
      expect(host.files, {
        '/srv/app/notes.txt',
      }, reason: 'the old folder is gone before the new one comes');
      expect(holds.hasHolds, isFalse);
      expect(transfers.findById('h1')!.status, TransferStatus.completed);

      // The new build lands, and nothing is left to remove it.
      host.files.addAll({
        '/srv/app/dist/index.html',
        '/srv/app/dist/assets/app.2.js',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        host.files,
        containsAll([
          '/srv/app/dist/index.html',
          '/srv/app/dist/assets/app.2.js',
        ]),
      );
    },
  );

  test(
    'made for a path in a held folder, and for a folder that holds a held file',
    () async {
      hold('h1', ['/srv/app/dist/']);
      await holds.settle(host, ['/srv/app/dist/assets/app.js']);
      expect(host.files, {'/srv/app/notes.txt'});

      hold('h2', ['/srv/app/notes.txt']);
      await holds.settle(host, ['/srv/app']);
      expect(host.files, isEmpty);
      expect(holds.hasHolds, isFalse);
    },
  );

  test(
    'left held for a path that has nothing to do with it, and for another host',
    () async {
      hold('h1', ['/srv/app/dist/']);
      // A name that only begins the same, a sibling, and the same path elsewhere.
      await holds.settle(host, [
        '/srv/app/dist2',
        '/srv/app/notes.txt',
        '/srv/other/dist',
      ]);
      await holds.settle(_Host('s2'), ['/srv/app/dist']);
      expect(holds.holdCount, 1);
      expect(host.files, hasLength(3));
      expect(transfers.findById('h1')!.status, TransferStatus.holding);
    },
  );

  test('one that is already running is waited for', () async {
    host.deleting = Completer<void>();
    hold('h1', ['/srv/app/notes.txt']);
    unawaited(holds.commitNow('h1'));
    await Future<void>.delayed(Duration.zero);
    expect(holds.hasHolds, isFalse, reason: 'it runs: no hold any more');

    var settled = false;
    unawaited(
      holds.settle(host, ['/srv/app/notes.txt']).then((_) => settled = true),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(settled, isFalse, reason: 'the delete has not been answered yet');

    host.deleting!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(settled, isTrue);
    expect(host.files, isNot(contains('/srv/app/notes.txt')));
  });

  test('a delete that fails does not stop what waited for it', () async {
    host.deleteError = StateError('refused');
    hold('h1', ['/srv/app/notes.txt']);
    await holds.settle(host, ['/srv/app/notes.txt']);
    expect(transfers.findById('h1')!.status, TransferStatus.failed);
  });

  group('looked at once before it is deleted', () {
    final t0 = DateTime(2026, 11, 2, 9, 30);
    PaneFileEntry entry(String path, {bool folder = false, int size = 10, DateTime? at}) => PaneFileEntry(
      name: path.split('/').last,
      path: path,
      isDirectory: folder,
      size: size,
      modifiedAt: at ?? t0,
    );

    test('a file written during the hold is left, and said so; the rest is deleted', () async {
      host.looks['/srv/app/notes.txt'] = entry('/srv/app/notes.txt');
      host.looks['/srv/app/dist'] = entry('/srv/app/dist', folder: true);
      hold('h1', ['/srv/app/notes.txt', '/srv/app/dist/']);
      await Future<void>.delayed(Duration.zero);

      // Rewritten by a program on the host while the delete waited.
      host.looks['/srv/app/notes.txt'] = entry('/srv/app/notes.txt', size: 12, at: t0.add(const Duration(seconds: 8)));
      await holds.commitNow('h1');

      expect(host.files, {'/srv/app/notes.txt'});
      final item = transfers.findById('h1')!;
      expect(item.status, TransferStatus.completed);
      expect(item.errorMessage, '1 skipped');
    });

    test('a folder something was put in during the hold is left', () async {
      host.looks['/srv/app/dist'] = entry('/srv/app/dist', folder: true);
      hold('h1', ['/srv/app/dist/']);
      await Future<void>.delayed(Duration.zero);
      host.files.add('/srv/app/dist/new.html');
      host.looks['/srv/app/dist'] = entry('/srv/app/dist', folder: true, at: t0.add(const Duration(seconds: 3)));
      await holds.commitNow('h1');
      expect(host.files, contains('/srv/app/dist/new.html'));
      expect(transfers.findById('h1')!.errorMessage, '1 skipped');
    });

    test('a path that did not change is deleted, and one with nothing to compare too', () async {
      host.looks['/srv/app/notes.txt'] = entry('/srv/app/notes.txt');
      hold('h1', ['/srv/app/notes.txt', '/srv/app/dist/']);
      await holds.commitNow('h1');
      expect(host.files, isEmpty);
      expect(transfers.findById('h1')!.errorMessage, isNull);
    });

    test('a delete with no hold is not looked at: it is made as asked', () async {
      host.looks['/srv/app/notes.txt'] = entry('/srv/app/notes.txt');
      hold('h1', ['/srv/app/notes.txt'], deadline: DateTime.now());
      host.looks['/srv/app/notes.txt'] = entry('/srv/app/notes.txt', size: 99);
      await holds.commitNow('h1');
      expect(host.files, isNot(contains('/srv/app/notes.txt')));
      expect(host.lookedAt, isEmpty);
    });
  });

  test('nothing held: nothing waited for', () async {
    await holds.settle(host, ['/srv/app/dist']);
    expect(host.files, hasLength(3));
  });
}

/// A host's files held in memory, by path; folders are where files lie.
class _Host extends PaneFileSource {
  _Host(this.sourceId);

  @override
  final String sourceId;
  final files = <String>{};

  /// What each delete waits for, where the test gives something.
  Completer<void>? deleting;
  Object? deleteError;

  @override
  bool get isPosix => true;
  @override
  Future<String> homeDirectory() async => '/srv/app';

  @override
  Future<void> deleteFile(String path) async {
    await deleting?.future;
    if (deleteError != null) throw deleteError!;
    files.remove(path);
  }

  @override
  Future<void> deleteDirectoryRecursive(
    String path, {
    void Function(String deletedPath)? onDeleted,
    bool Function()? isCancelled,
  }) async {
    await deleting?.future;
    if (deleteError != null) throw deleteError!;
    // Whatever lies under it at the moment it runs, as a host removes a folder.
    for (final file in files.where((f) => f.startsWith('$path/')).toList()) {
      files.remove(file);
      onDeleted?.call(file);
    }
  }

  @override
  Future<List<PaneFileEntry>> list(
    String path, {
    bool includeHidden = true,
  }) async => const [];
  /// What a look at a path finds, where the test says.
  final looks = <String, PaneFileEntry>{};
  final lookedAt = <String>[];

  @override
  Future<PaneFileEntry?> stat(String path) async {
    lookedAt.add(path);
    return looks[path];
  }
  @override
  Future<bool> exists(String path) async => files.contains(path);
  @override
  Future<void> mkdir(String path, {bool recursive = false}) async {}
  @override
  Future<void> rename(String oldPath, String newPath) async {}
  @override
  Future<int> countEntriesRecursive(String path) async => 0;
  @override
  Future<void> chmod(String path, int mode) async {}
  @override
  Future<void> chmodRecursive(
    String path,
    int mode, {
    void Function(String path)? onDone,
    bool Function()? isCancelled,
  }) async {}
  @override
  Future<Uint8List> readBytes(String path, {int? maxBytes}) async =>
      Uint8List(0);
  @override
  Future<void> writeBytes(String path, Uint8List bytes) async {}
  @override
  Future<void> downloadFile(
    String remotePath,
    String localPath, {
    PaneTransferProgress? onProgress,
    TransferCancelToken? cancelToken,
    int? maxBytes,
    bool bulk = false,
  }) async {}
  @override
  Future<void> uploadFile(
    String localPath,
    String remotePath, {
    PaneTransferProgress? onProgress,
    TransferCancelToken? cancelToken,
    bool bulk = false,
  }) async {}
}
