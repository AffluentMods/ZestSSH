import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/services/local_case_sensitivity.dart';
import 'package:zestssh/services/sftp_drop_names.dart';
import 'package:zestssh/ui/screens/sftp/widgets/pane_file_source.dart';

/// Whether `A` and `a` are one name at a drop's destination (5.3, the
/// platform parity audit): it was taken from this computer's OS alone, so on
/// Windows and macOS a folder that tells them apart (Windows' per-folder case
/// sensitivity, a case-sensitive Mac disk) had the second file of a drop
/// renamed for nothing. Each folder is asked now, once per drop; a folder
/// that ignores case keeps the protection, and one that cannot be asked is
/// taken to ignore case.
void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('zest_drop_case_'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<bool> noFile(String path) async => File(path).existsSync();

  /// A folder of this computer that tells `A` from `a`, where one can be made
  /// here: Windows (fsutil, with WSL's support on) or Linux (any ext4 folder).
  Directory? caseSensitiveFolder() {
    final dir = Directory(p.join(tmp.path, 'sensitive'))..createSync();
    if (Platform.isWindows) {
      final r = Process.runSync('fsutil', ['file', 'setCaseSensitiveInfo', dir.path, 'enable']);
      if (r.exitCode != 0) return null;
    } else if (Platform.isMacOS) {
      return null; // the usual Mac disk ignores case; a sensitive one needs a disk image
    }
    return dir;
  }

  group("a drop onto this computer's disk", () {
    test('a folder that tells A from a: both keep their names', () async {
      final dir = caseSensitiveFolder();
      if (dir == null) {
        markTestSkipped('no case-sensitive folder can be made here');
        return;
      }
      final names = DropDestinationNames.forDestination(LocalPaneFileSource());
      expect(await names.claim(dir.path, 'Makefile', join: p.join, exists: noFile), 'Makefile');
      expect(await names.claim(dir.path, 'makefile', join: p.join, exists: noFile), 'makefile');
      // The same name twice is still one place.
      expect(await names.claim(dir.path, 'makefile', join: p.join, exists: noFile), 'makefile (1)');
      // And a folder the drop is about to make in it is answered for it.
      final inner = p.join(dir.path, 'src');
      expect(await names.claim(inner, 'A.txt', join: p.join, exists: noFile), 'A.txt');
      expect(await names.claim(inner, 'a.txt', join: p.join, exists: noFile), 'a.txt');
    });

    test('a folder that ignores case: the second gets a name of its own', () async {
      final dir = Directory(p.join(tmp.path, 'plain'))..createSync();
      if (!await localFolderIgnoresCase(dir.path)) {
        markTestSkipped("this computer's temp folder tells A from a");
        return;
      }
      final names = DropDestinationNames.forDestination(LocalPaneFileSource());
      expect(await names.claim(dir.path, 'Makefile', join: p.join, exists: noFile), 'Makefile');
      expect(names.isTaken(p.join(dir.path, 'makefile')), isTrue);
      expect(await names.claim(dir.path, 'makefile', join: p.join, exists: noFile), 'makefile (1)');
    });
  });

  test('each folder is asked once per drop, and one that cannot be asked takes the safe side', () async {
    final asked = <String>[];
    final names = DropDestinationNames(caseInsensitiveIn: (dir) async {
      asked.add(dir);
      if (dir == '/broken') throw const FileSystemException('denied');
      return dir == '/fold';
    });
    Future<bool> none(String _) async => false;
    expect(await names.claim('/keep', 'A', join: p.posix.join, exists: none), 'A');
    expect(await names.claim('/keep', 'a', join: p.posix.join, exists: none), 'a');
    expect(await names.claim('/fold', 'A', join: p.posix.join, exists: none), 'A');
    expect(await names.claim('/fold', 'a', join: p.posix.join, exists: none), 'a (1)');
    expect(await names.claim('/broken', 'A', join: p.posix.join, exists: none), 'A');
    expect(await names.claim('/broken', 'a', join: p.posix.join, exists: none), 'a (1)');
    expect(asked, ['/keep', '/fold', '/broken']);
  });

  test("a host's paths are told apart by case, as before", () async {
    final names = DropDestinationNames.forDestination(_Host());
    Future<bool> none(String _) async => false;
    expect(await names.claim('/srv', 'Makefile', join: p.posix.join, exists: none), 'Makefile');
    expect(await names.claim('/srv', 'makefile', join: p.posix.join, exists: none), 'makefile');
  });

  group('localFolderIgnoresCase', () {
    test('answers from a name already there, writing nothing', () async {
      final dir = Directory(p.join(tmp.path, 'held'))..createSync();
      File(p.join(dir.path, 'Report.txt')).writeAsStringSync('demo');
      final answer = await localFolderIgnoresCase(dir.path);
      expect(answer, Platform.isLinux ? isFalse : isTrue);
      expect(dir.listSync().map((e) => p.basename(e.path)), ['Report.txt'], reason: 'nothing written');
    });

    test('an empty folder is probed with a file of its own, which is gone after', () async {
      final dir = Directory(p.join(tmp.path, 'empty'))..createSync();
      final answer = await localFolderIgnoresCase(dir.path);
      expect(answer, Platform.isLinux ? isFalse : isTrue);
      expect(dir.listSync(), isEmpty);
    });

    test('a folder not made yet is answered for its parent', () async {
      expect(await localFolderIgnoresCase(p.join(tmp.path, 'new', 'deeper')),
          await localFolderIgnoresCase(tmp.path));
    });

    test('swapCase', () {
      expect(swapCase('Makefile'), 'mAKEFILE');
      expect(swapCase('123_.'), '123_.');
    });
  });
}

class _Host implements PaneFileSource {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
