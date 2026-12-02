import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/ui/screens/sftp/widgets/pane_file_source.dart';

/// A save of a file of this computer (the editor, through the pane's source)
/// wrote into the file itself, which is emptied as it is opened: a write that
/// stopped halfway (a full disk, a USB stick or a network share that went,
/// the app going down) left the file empty or cut short. It is written beside
/// the file now and then given its name.
void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('local_save_beside_');
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  String inDir(String name) => '${dir.path}${Platform.pathSeparator}$name';
  Uint8List text(String s) => Uint8List.fromList(utf8.encode(s));

  /// Writes the first half of what it is given, then fails as a full disk does.
  Future<void> stopsHalfway(File file, Uint8List bytes) async {
    await file.writeAsBytes(bytes.sublist(0, bytes.length ~/ 2), flush: true);
    throw const FileSystemException('No space left on device');
  }

  List<String> namesInDir() => [for (final e in dir.listSync()) e.uri.pathSegments.lastWhere((s) => s.isNotEmpty)]..sort();

  test('a save that stops halfway leaves the file as it was, and nothing beside it', () async {
    final path = inDir('deploy.yml');
    await File(path).writeAsString('replicas: 2\nimage: web:1.4\n');

    await expectLater(
      LocalPaneFileSource(debugWrite: stopsHalfway).writeBytes(path, text('replicas: 3\nimage: web:1.5\n')),
      throwsA(isA<FileSystemException>()),
    );

    expect(await File(path).readAsString(), 'replicas: 2\nimage: web:1.4\n');
    expect(namesInDir(), ['deploy.yml']);
  });

  test('a save that works: the new text under the name, nothing beside it', () async {
    final path = inDir('notes.txt');
    await File(path).writeAsString('old');
    await LocalPaneFileSource().writeBytes(path, text('new text'));
    expect(await File(path).readAsString(), 'new text');
    expect(namesInDir(), ['notes.txt']);
  });

  test('a file that is not there yet is made', () async {
    final path = inDir('new.txt');
    await LocalPaneFileSource().writeBytes(path, text('hello'));
    expect(await File(path).readAsString(), 'hello');
    expect(namesInDir(), ['new.txt']);
  });

  test('a link stays a link, and what it leads to is written', () async {
    final real = inDir('real.conf');
    await File(real).writeAsString('a=1');
    final link = inDir('link.conf');
    await Link(link).create(real);

    await LocalPaneFileSource().writeBytes(link, text('a=2'));

    expect(await FileSystemEntity.isLink(link), isTrue);
    expect(await File(real).readAsString(), 'a=2');
  }, skip: Platform.isWindows ? 'a link needs Developer Mode on Windows' : false);

  test('the file keeps its permissions', () async {
    final path = inDir('run.sh');
    await File(path).writeAsString('#!/bin/sh\necho 1\n');
    await Process.run('chmod', ['750', path]);

    await LocalPaneFileSource().writeBytes(path, text('#!/bin/sh\necho 2\n'));

    expect((await File(path).stat()).mode & 0xFFF, int.parse('750', radix: 8));
    expect(await File(path).readAsString(), '#!/bin/sh\necho 2\n');
  }, skip: Platform.isWindows ? 'no Unix permissions on Windows' : false);

  test('a hidden Windows file stays hidden', () async {
    final path = inDir('settings.ini');
    await File(path).writeAsString('x=1');
    await Process.run('attrib', ['+h', path]);

    await LocalPaneFileSource().writeBytes(path, text('x=2'));

    expect(windowsFileAttributes(path).hidden, isTrue);
    expect(await File(path).readAsString(), 'x=2');
  }, skip: Platform.isWindows ? false : 'Windows attributes');
}
