import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

/// Whether the folder [dir] on this computer takes `A` and `a` for one name.
///
/// The operating system alone does not say: a folder on Windows can be made
/// case-sensitive (WSL does it), a Mac's disk can be formatted case-sensitive,
/// and a USB stick or a network share on Linux can ignore case. So the folder
/// is asked. A folder that does not exist yet (one a transfer is about to
/// make) is answered for its nearest existing parent, whose way a new folder
/// takes. First a name already there is looked up with its case swapped,
/// which writes nothing; where nothing there has a letter, a small empty file
/// is made, looked up the same way and deleted. Throws when neither could be
/// done (the caller then takes the safe side).
Future<bool> localFolderIgnoresCase(String dir) async {
  var folder = Directory(dir);
  while (!await folder.exists()) {
    final parent = folder.parent;
    if (parent.path == folder.path) throw FileSystemException('No folder to ask', dir);
    folder = parent;
  }

  // A name already there, with a letter whose case can be swapped.
  await for (final entity in folder.list(followLinks: false).take(64)) {
    final name = p.basename(entity.path);
    final swapped = swapCase(name);
    if (swapped == name) continue;
    return FileSystemEntity.typeSync(p.join(folder.path, swapped), followLinks: false) !=
        FileSystemEntityType.notFound;
  }

  // Nothing to look up: a probe of its own.
  final tag = Random.secure().nextInt(1 << 32).toRadixString(16);
  final probe = File(p.join(folder.path, '.zestssh-case-probe-$tag-a'));
  await probe.create(exclusive: true);
  try {
    return await File(p.join(folder.path, '.ZESTSSH-CASE-PROBE-${tag.toUpperCase()}-A')).exists();
  } finally {
    try {
      await probe.delete();
    } catch (_) {}
  }
}

/// [name] with each letter's case swapped (`Makefile` -> `mAKEFILE`).
String swapCase(String name) {
  final out = StringBuffer();
  for (final rune in name.runes) {
    final c = String.fromCharCode(rune);
    final up = c.toUpperCase();
    out.write(up == c ? c.toLowerCase() : up);
  }
  return out.toString();
}
