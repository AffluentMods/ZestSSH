import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/services/store_handover.dart';
import 'package:zestssh/utils/windows_programs.dart';

/// Putting the hand-over's copy in over files that are there: each file was
/// deleted before the staged one was renamed onto its name, so where that
/// rename was refused (the staged file held open by another program, as a
/// scanner can) the file that was there was gone and the new one not in its
/// place (found while fixing the same pattern in local copies). It is now
/// one rename, which replaces the file or leaves it.
void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('zest_move_into_');
  });
  tearDown(() async {
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  });

  File write(Directory d, String rel, String text) {
    final f = File(p.join(d.path, rel));
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(text);
    return f;
  }

  test('files are moved in over the ones of their names, and the stage goes', () async {
    final stage = Directory(p.join(root.path, 'Roaming (taking in)'));
    final to = Directory(p.join(root.path, 'Roaming'));
    write(stage, 'shared_preferences.json', 'new');
    write(stage, p.join('sub', 'a.txt'), 'a');
    write(to, 'shared_preferences.json', 'old');
    write(to, 'kept.txt', 'kept');

    await StoreHandover.moveInto(stage, to);

    expect(File(p.join(to.path, 'shared_preferences.json')).readAsStringSync(), 'new');
    expect(File(p.join(to.path, 'sub', 'a.txt')).readAsStringSync(), 'a');
    expect(File(p.join(to.path, 'kept.txt')).readAsStringSync(), 'kept');
    expect(stage.existsSync(), isFalse);
  });

  test('a staged file that cannot be moved leaves the file of its name where it is', () async {
    final stage = Directory(p.join(root.path, 'Roaming (taking in)'));
    final to = Directory(p.join(root.path, 'Roaming'));
    final staged = write(stage, 'shared_preferences.json', 'new');
    write(to, 'shared_preferences.json', 'old');

    // Another program holding the staged file open, sharing reads only: it
    // cannot be renamed while that lasts.
    final ps = await Process.start(windowsPowerShell, [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      "\$f = [System.IO.File]::Open('${staged.path}', 'Open', 'Read', 'Read'); Write-Output 'held'; Start-Sleep -Seconds 60",
    ]);
    final held = Completer<void>();
    ps.stdout.transform(utf8.decoder).listen((s) {
      if (s.contains('held') && !held.isCompleted) held.complete();
    });
    ps.stderr.drain<void>();
    try {
      await held.future.timeout(const Duration(seconds: 30));
      await expectLater(StoreHandover.moveInto(stage, to), throwsA(isA<FileSystemException>()));
    } finally {
      ps.kill();
      await ps.exitCode;
    }

    final there = File(p.join(to.path, 'shared_preferences.json'));
    expect(there.existsSync(), isTrue, reason: 'the file was deleted before the refused rename');
    expect(there.readAsStringSync(), 'old');
    expect(staged.readAsStringSync(), 'new', reason: 'the hand-over\'s copy is still in the stage');
  }, skip: !Platform.isWindows, timeout: const Timeout(Duration(minutes: 2)));
}
