import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/services/sftp_transfer_safety.dart';
import 'package:zestssh/services/transfer_cancel_token.dart';
import 'package:zestssh/ui/screens/sftp/widgets/pane_file_source.dart';

/// A copy on this device (both panes "This computer", or any
/// LocalPaneFileSource copy) of a file over the 8 MB flush threshold added to
/// the staging file's IOSink while a flush it had not waited for was still
/// running, and dart:io's IOSink throws "StreamSink is bound to a stream" for
/// that: every such copy failed, and the close in the cleanup threw the same,
/// so the staging file was left beside the destination (found in a
/// review).
void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('local_pane_copy_');
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  String inDir(String name) => '${dir.path}${Platform.pathSeparator}$name';

  Future<Uint8List> bigFile(String path, int megabytes) async {
    final rnd = Random(7);
    final data = Uint8List(megabytes * 1024 * 1024);
    for (var i = 0; i < data.length; i += 4096) {
      data[i] = rnd.nextInt(256);
    }
    await File(path).writeAsBytes(data, flush: true);
    return data;
  }

  test('a 24 MB file is copied whole, with nothing left beside it', () async {
    final data = await bigFile(inDir('big.bin'), 24);
    final dest = inDir('copy.bin');
    final progress = <int>[];

    await LocalPaneFileSource().downloadFile(inDir('big.bin'), dest, onProgress: (done, total) => progress.add(done));

    expect(await File('$dest.zestpart').exists(), isFalse);
    expect(await File(dest).readAsBytes(), data);
    expect(progress.last, data.length);
  });

  test('the same over an upload, onto a file that was there', () async {
    final data = await bigFile(inDir('big.bin'), 20);
    final dest = inDir('there.bin');
    await File(dest).writeAsString('old');

    await LocalPaneFileSource().uploadFile(inDir('big.bin'), dest);

    expect(await File('$dest.zestpart').exists(), isFalse);
    expect(await File(dest).length(), data.length);
  });

  test('a cancelled copy leaves the destination as it was and no staging file', () async {
    await bigFile(inDir('big.bin'), 24);
    final dest = inDir('there.bin');
    await File(dest).writeAsString('old');
    final cancel = TransferCancelToken();

    await expectLater(
      LocalPaneFileSource().downloadFile(inDir('big.bin'), dest, cancelToken: cancel, onProgress: (done, total) {
        if (done > 12 * 1024 * 1024) cancel.cancel();
      }),
      throwsA(isA<TransferCancelledException>()),
    );

    expect(await File('$dest.zestpart').exists(), isFalse);
    expect(await File(dest).readAsString(), 'old');
  });

  // The staging file was opened under the one name `<dest>.zestpart`, with
  // truncation: a file of the person's under that name was emptied, then
  // renamed onto the destination or removed (found in a review).
  group('a file already named like the staging file', () {
    test('survives a successful copy, untouched', () async {
      final src = File(inDir('source'))..writeAsStringSync('new');
      final dest = File(inDir('target'))..writeAsStringSync('old');
      final sibling = File('${dest.path}.zestpart')..writeAsStringSync('belongs to user');

      await LocalPaneFileSource().downloadFile(src.path, dest.path);

      expect(dest.readAsStringSync(), 'new');
      expect(sibling.existsSync(), isTrue, reason: 'the unselected sibling disappeared');
      expect(sibling.readAsStringSync(), 'belongs to user');
      expect(dir.listSync().map((e) => e.path.split(Platform.pathSeparator).last).toSet(),
          {'source', 'target', 'target.zestpart'},
          reason: 'nothing of the copy is left beside them');
    });

    test('survives a cancelled copy, untouched', () async {
      await bigFile(inDir('big.bin'), 24);
      final dest = inDir('there.bin');
      await File(dest).writeAsString('old');
      final sibling = File('$dest.zestpart')..writeAsStringSync('belongs to user');
      final cancel = TransferCancelToken();

      await expectLater(
        LocalPaneFileSource().uploadFile(inDir('big.bin'), dest, cancelToken: cancel, onProgress: (done, total) {
          if (done > 12 * 1024 * 1024) cancel.cancel();
        }),
        throwsA(isA<TransferCancelledException>()),
      );

      expect(sibling.readAsStringSync(), 'belongs to user');
      expect(await File(dest).readAsString(), 'old');
      expect(dir.listSync(), hasLength(3), reason: 'big.bin, there.bin and the sibling only');
    });
  });

  // The old destination was deleted before the staged copy was renamed onto
  // its name: when that rename was refused (a file held open by another
  // program, a virus scanner), the destination was gone and the new copy
  // under its staging name only (found in a review).
  test('a verified copy whose final rename is refused leaves the old destination as it was', () async {
    final src = File(inDir('src'))..writeAsStringSync('new version');
    final dest = File(inDir('dest'))..writeAsStringSync('old version');
    final part = File('${dest.path}.zestpart');
    final handles = <String, File>{src.path: src, dest.path: dest, part.path: _Unpublishable(part)};

    await expectLater(
      IOOverrides.runZoned(
        () => LocalPaneFileSource().downloadFile(src.path, dest.path),
        createFile: (name) => handles[name]!,
      ),
      throwsA(isA<FileSystemException>()),
    );

    expect(dest.existsSync(), isTrue, reason: 'the final rename failed after the old destination had been deleted');
    expect(dest.readAsStringSync(), 'old version');
    expect(part.existsSync(), isFalse, reason: 'the copy removes its own staging file; the source is still there');
    expect(src.readAsStringSync(), 'new version');
  });

  test('a copy onto a file that is there replaces it in one rename, never deleting it first', () async {
    final src = File(inDir('src'))..writeAsStringSync('new version');
    final dest = File(inDir('dest'))..writeAsStringSync('old version');
    final watched = _NoDelete(dest);
    final handles = <String, File>{src.path: src, dest.path: watched, '${dest.path}.zestpart': File('${dest.path}.zestpart')};

    await IOOverrides.runZoned(
      () => LocalPaneFileSource().uploadFile(src.path, dest.path),
      createFile: (name) => handles[name]!,
    );

    expect(watched.deletes, 0);
    expect(dest.readAsStringSync(), 'new version');
    expect(File('${dest.path}.zestpart').existsSync(), isFalse);
  });

  // The copy is staged in a new file, made with the system's defaults, that
  // takes the old file's name: the old file's permissions (a private file
  // made readable by everyone) and its Hidden and System attributes went
  // with it, where a save of the same file keeps them.
  test('a copy onto a hidden Windows file leaves it hidden', () async {
    final src = File(inDir('src.ini'))..writeAsStringSync('x=2');
    final dest = File(inDir('settings.ini'))..writeAsStringSync('x=1');
    await Process.run('attrib', ['+h', dest.path]);

    await LocalPaneFileSource().uploadFile(src.path, dest.path);

    expect(dest.readAsStringSync(), 'x=2');
    expect(windowsFileAttributes(dest.path).hidden, isTrue, reason: 'the copy put a visible file in its place');
    expect(windowsFileAttributes(src.path).hidden, isFalse);
  }, skip: Platform.isWindows ? false : 'Windows attributes');

  test('a copy onto a file keeps its permissions', () async {
    final src = File(inDir('new_id'))..writeAsStringSync('new key');
    final dest = File(inDir('id_demo'))..writeAsStringSync('old key');
    await Process.run('chmod', ['600', dest.path]);

    await LocalPaneFileSource().downloadFile(src.path, dest.path);

    expect(dest.readAsStringSync(), 'new key');
    expect((await dest.stat()).mode & 0xFFF, int.parse('600', radix: 8),
        reason: 'the copy put a file with the default permissions in its place');
  }, skip: Platform.isWindows ? 'no Unix permissions on Windows' : false);

  group('createStagingFile', () {
    test('makes <target>.zestpart, empty, where that name is free', () async {
      final staged = await createStagingFile(inDir('a.txt'));
      expect(staged.path, '${inDir('a.txt')}.zestpart');
      expect(staged.lengthSync(), 0);
    });

    test('makes another name of its own where a file or a folder has it', () async {
      File('${inDir('a.txt')}.zestpart').writeAsStringSync('mine');
      final first = await createStagingFile(inDir('a.txt'));
      expect(first.path, matches(RegExp(r'a\.txt\.[0-9a-f]{8}\.zestpart$')));
      expect(File('${inDir('a.txt')}.zestpart').readAsStringSync(), 'mine');

      Directory('${inDir('b.txt')}.zestpart').createSync();
      final second = await createStagingFile(inDir('b.txt'));
      expect(second.path, isNot('${inDir('b.txt')}.zestpart'));
      expect(second.existsSync(), isTrue);
    });

    test('never takes a name that is taken, after its tries are out it fails', () async {
      File('${inDir('c.txt')}.zestpart').writeAsStringSync('mine');
      await expectLater(createStagingFile(inDir('c.txt'), attempts: 1), throwsA(isA<FileSystemException>()));
      expect(File('${inDir('c.txt')}.zestpart').readAsStringSync(), 'mine');
    });

    test('a folder that is not there is the create\'s own failure, not tried again', () async {
      await expectLater(createStagingFile(inDir('gone/d.txt')), throwsA(isA<FileSystemException>()));
    });
  });
}

/// The staging file, with its real I/O, except that it cannot be renamed onto
/// its destination (as when another program holds the destination open).
class _Unpublishable implements File {
  _Unpublishable(this.actual);
  final File actual;

  @override
  String get path => actual.path;
  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) async {
    await actual.create(recursive: recursive, exclusive: exclusive);
    return this;
  }

  @override
  IOSink openWrite({FileMode mode = FileMode.write, Encoding encoding = utf8}) =>
      actual.openWrite(mode: mode, encoding: encoding);
  @override
  Future<int> length() => actual.length();
  @override
  Future<bool> exists() => actual.exists();
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) => actual.delete(recursive: recursive);
  @override
  Future<File> rename(String newPath) async => throw FileSystemException('fixture: rename refused', newPath);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The destination, counting the times something deleted it.
class _NoDelete implements File {
  _NoDelete(this.actual);
  final File actual;
  int deletes = 0;

  @override
  String get path => actual.path;
  @override
  Future<bool> exists() => actual.exists();
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) {
    deletes++;
    return actual.delete(recursive: recursive);
  }

  @override
  Future<void> setLastModified(DateTime time) => actual.setLastModified(time);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
