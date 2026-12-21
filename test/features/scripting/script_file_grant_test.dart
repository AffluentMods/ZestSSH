import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_file_grant.dart';

void main() {
  late Directory tempRoot;
  late Directory granted;
  late Directory outside;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('zest_grant_test_');
    granted = Directory(p.join(tempRoot.path, 'granted'))..createSync();
    outside = Directory(p.join(tempRoot.path, 'outside'))..createSync();
    File(p.join(outside.path, 'secret.txt')).writeAsStringSync('top-secret');
  });

  tearDown(() {
    try {
      tempRoot.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('reads, writes, appends, lists, and deletes files inside granted folder', () {
    final grant = ScriptFileGrant.folder(granted.path);
    expect(grant.fileExists('notes.txt'), isFalse);

    grant.writeText('notes.txt', 'line 1\n');
    expect(grant.fileExists('notes.txt'), isTrue);
    expect(grant.readText('notes.txt'), 'line 1\n');

    grant.writeText('notes.txt', 'line 2\n', append: true);
    expect(grant.readText('notes.txt'), 'line 1\nline 2\n');

    grant.createFolder('sub/nested');
    expect(grant.folderExists('sub/nested'), isTrue);
    grant.writeText('sub/nested/out.txt', 'ok');
    expect(grant.listDirectory(''), containsAll(['notes.txt', 'sub']));

    grant.deleteFile('notes.txt');
    expect(grant.fileExists('notes.txt'), isFalse);
  });

  test('readOnly grant allows reads and refuses every write or delete', () {
    File(p.join(granted.path, 'ro.txt')).writeAsStringSync('hello');
    final grant = ScriptFileGrant.folder(granted.path, readOnly: true);
    expect(grant.readText('ro.txt'), 'hello');

    expect(
      () => grant.writeText('new.txt', 'nope'),
      throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'permission_denied')),
    );
    expect(
      () => grant.createFolder('dir'),
      throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'permission_denied')),
    );
    expect(
      () => grant.deleteFile('ro.txt'),
      throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'permission_denied')),
    );
  });

  test('rejects traversal, outside absolute paths, ADS, DOS device names, UNC, and NUL bytes', () {
    final grant = ScriptFileGrant.folder(granted.path);
    final blockedPaths = [
      '../outside/secret.txt',
      'sub/../../outside/secret.txt',
      p.join(outside.path, 'secret.txt'),
      'file.txt:evilstream',
      'sub/data.txt:Zone.Identifier',
      'CON',
      'nul.txt',
      'COM1',
      'LPT9.log',
      'PRN ',
      r'\\?\C:\Windows\win.ini',
      r'\\.\PhysicalDrive0',
      r'\\server\share\file.txt',
      '//server/share/file.txt',
      'C:relative.txt',
      'bad\x00name.txt',
    ];
    for (final bad in blockedPaths) {
      expect(
        () => grant.resolveFile(bad, forWrite: false),
        throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'permission_denied')),
        reason: 'Expected permission_denied for "$bad"',
      );
    }
  });

  test('rejects symlink or junction inside granted folder pointing outside', () {
    final grant = ScriptFileGrant.folder(granted.path);
    final linkPath = p.join(granted.path, 'escape_link');
    var created = false;
    try {
      Link(linkPath).createSync(outside.path);
      created = true;
    } on FileSystemException {
      // On Windows without Developer Mode, directory symlinks may require elevation;
      // fall back to NTFS junction via mklink /J (no elevation needed).
      if (Platform.isWindows) {
        final res = Process.runSync('cmd', ['/c', 'mklink', '/J', linkPath, outside.path]);
        created = res.exitCode == 0;
      }
    }
    if (!created) return;

    expect(
      () => grant.readText('escape_link/secret.txt'),
      throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'permission_denied')),
    );
    expect(
      () => grant.writeText('escape_link/pwn.txt', 'bad'),
      throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'permission_denied')),
    );
    // Out-of-grant target must retain original contents and no new file created outside.
    expect(File(p.join(outside.path, 'secret.txt')).readAsStringSync(), 'top-secret');
    expect(File(p.join(outside.path, 'pwn.txt')).existsSync(), isFalse);
  });

  test('enforces single-file read limit and cumulative write limit', () {
    File(p.join(granted.path, 'big.txt')).writeAsStringSync('A' * 200);
    final grant = ScriptFileGrant.folder(granted.path, maxReadBytes: 100, maxTotalWriteBytes: 150);

    expect(
      () => grant.readText('big.txt'),
      throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'limit')),
    );

    grant.writeText('a.txt', '1' * 100);
    expect(
      () => grant.writeText('b.txt', '2' * 60),
      throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'limit')),
    );
  });

  test('exact-file grant permits only the granted file and respects case sensitivity', () {
    final target = File(p.join(granted.path, 'Report.txt'))..writeAsStringSync('exact-content');
    File(p.join(granted.path, 'other.txt')).writeAsStringSync('sibling');

    final grant = ScriptFileGrant.file(target.path, readOnly: true, caseSensitive: true);
    expect(grant.readText('Report.txt'), 'exact-content');
    expect(
      () => grant.readText('other.txt'),
      throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'permission_denied')),
    );
    // On case-sensitive storage, a different-case name must not match the exact-file grant.
    expect(
      () => grant.readText('report.txt'),
      throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'permission_denied')),
    );
    expect(
      () => grant.writeText('Report.txt', 'overwrite'),
      throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'permission_denied')),
    );
  });

  test('blocks extended Windows device names and refuses hard links pointing outside granted folder', () {
    final grant = ScriptFileGrant.folder(granted.path);
    for (final bad in ['CONIN\$', 'CONOUT\$', 'COM\u00b9', 'LPT\u00b2', 'nul .txt', 'con   .log']) {
      expect(
        () => grant.resolveFile(bad, forWrite: true),
        throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'permission_denied')),
        reason: 'Must reject device name: $bad',
      );
    }

    if (Platform.isWindows) {
      final outsideFile = File(p.join(outside.path, 'hardlink_secret.txt'))..writeAsStringSync('OUTSIDE-SECRET');
      final insideLink = p.join(granted.path, 'linked.txt');
      final mk = Process.runSync('cmd', ['/c', 'mklink', '/H', insideLink, outsideFile.path]);
      if (mk.exitCode == 0) {
        expect(
          () => grant.readText('linked.txt'),
          throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'permission_denied')),
        );
        expect(
          () => grant.writeText('linked.txt', 'MUTATED', append: true),
          throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'permission_denied')),
        );
        expect(
          () => grant.writeText('linked.txt', 'OVERWRITTEN', append: false),
          throwsA(isA<ScriptCallError>().having((e) => e.code, 'code', 'permission_denied')),
        );
        expect(outsideFile.readAsStringSync(), 'OUTSIDE-SECRET');
      }
    }
  });
}
