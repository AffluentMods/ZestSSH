import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/services/sftp_error_messages.dart';
import 'package:zestssh/ui/screens/editor/editor_source.dart';
import 'package:zestssh/ui/screens/editor/editor_workspace.dart';
import 'package:zestssh/ui/screens/editor/text_editor_screen.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';

/// The most files opened in the editor at once (the file manager's "Open N
/// in editor", Open files): more is said, and nothing opens.
const int kMaxFilesOpenedAtOnce = 20;

/// Extensions of files that are not text, refused before a byte is read:
/// a .lnk, a picture, an archive, a program, a font, a video.
const Set<String> _binaryExtensions = {
  // Windows-specific
  'lnk', 'exe', 'dll', 'sys', 'msi', 'cab', 'pdb', 'ocx',
  // Archives + compression
  'zip', 'rar', '7z', 'tar', 'gz', 'bz2', 'xz', 'zst', 'lz4',
  'iso', 'dmg', 'pkg', 'deb', 'rpm', 'apk', 'aab', 'ipa', 'jar',
  // Images
  'png', 'jpg', 'jpeg', 'gif', 'bmp', 'tiff', 'tif', 'webp', 'ico',
  'heic', 'heif', 'avif', 'svgz', 'psd', 'ai', 'eps', 'raw',
  // Audio / video
  'mp3', 'wav', 'flac', 'ogg', 'opus', 'aac', 'm4a',
  'mp4', 'mkv', 'mov', 'avi', 'webm', 'wmv', 'flv', 'm4v', 'vob',
  // Documents (binary)
  'pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'odt', 'ods',
  // Fonts
  'ttf', 'otf', 'woff', 'woff2', 'eot',
  // Compiled code / data
  'class', 'pyc', 'pyo', 'so', 'dylib', 'a', 'o', 'obj', 'lib',
  'wasm', 'bin', 'dat', 'db', 'sqlite', 'sqlite3', 'mdb',
};

/// Whether a file named [name] is one the editor refuses by its extension
/// alone (it is not text).
bool editorRefusesByName(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return false;
  return _binaryExtensions.contains(name.substring(dot + 1).toLowerCase());
}

/// Whether [bytes] look like a file that is not text, from its first 1 KB:
/// any NUL byte (every binary format has them, every text encoding but
/// UTF-16 and UTF-32 avoids them), or more than 30% control bytes (UTF-16,
/// and the formats the extension list misses).
bool bytesLookBinary(List<int> bytes) {
  if (bytes.isEmpty) return false;
  final sampleLen = bytes.length < 1024 ? bytes.length : 1024;
  var nulls = 0;
  var control = 0;
  for (var i = 0; i < sampleLen; i++) {
    final b = bytes[i];
    if (b == 0) nulls++;
    // Printable ASCII or common whitespace: tab, line feed and carriage
    // return, and 32 to 126. Above 127 is allowed (UTF-8 sequences).
    if (b < 9 || (b > 13 && b < 32) || b == 127) control++;
  }
  if (nulls > 0) return true;
  return control / sampleLen > 0.30;
}

/// One file to open in the editor, with what its folder's listing said of
/// it (its size and when it was changed), where it was listed.
class EditorOpenRequest {
  const EditorOpenRequest(this.source, {this.size, this.modified});

  final EditorSource source;
  final int? size;
  final DateTime? modified;
}

/// Opens [files] in the editor's tabs, each as its own tab, in the order
/// given ([openInEditor]): a file open already is not opened twice (it is
/// brought to the front where nothing else was opened). A file over [kMaxInlineEditBytes], or one that is not text,
/// is refused as one file opened alone is; what could not be read says why.
/// One file says what happened to it in its own words; several say how many
/// opened, with each one not opened and why in the details. Where the
/// question of which tab to close is answered Cancel, the rest are left.
/// How many are in a tab now.
Future<int> openFilesInEditor(BuildContext context, List<EditorOpenRequest> files) async {
  if (files.isEmpty) return 0;
  final l10n = AppLocalizations.of(context)!;
  final ws = ProviderScope.containerOf(context).read(editorWorkspaceProvider);
  final notOpened = <String>[];
  final why = <String>[];
  String? details;
  var opened = 0;
  var stopped = false;
  var anyNew = false;
  EditorSource? openAlready;
  for (final f in files) {
    final source = f.source;
    final name = source.fileName;
    if (stopped || !context.mounted) {
      notOpened.add(name);
      continue;
    }
    if (f.size != null && f.size! > kMaxInlineEditBytes) {
      notOpened.add(name);
      why.add(l10n.sftpTooLargeToEdit(name, kMaxInlineEditBytes ~/ (1024 * 1024)));
      continue;
    }
    if (editorRefusesByName(name)) {
      notOpened.add(name);
      why.add(l10n.sftpBinaryFile(name));
      continue;
    }
    // Open already here: not read again, nor opened twice. It is brought to
    // the front once the rest are open, where none of them was new (a new
    // tab goes after the one in front, so bringing it forward now would
    // break the order the rest were given in).
    if (ws.byIdentity(source.identity) != null) {
      openAlready = source;
      opened++;
      continue;
    }
    if (source.movesText) {
      if (await openInEditor(context, source)) {
        opened++;
        anyNew = true;
      } else {
        stopped = true;
        notOpened.add(name);
      }
      continue;
    }
    Uint8List bytes;
    try {
      bytes = await source.read();
    } catch (e) {
      notOpened.add(name);
      why.add(l10n.sftpNotOpened(sftpErrorMessage(e, name: name, op: SftpOp.download)));
      details = [?details, '$name: $e'].join('\n');
      continue;
    }
    if (bytesLookBinary(bytes)) {
      notOpened.add(name);
      why.add(l10n.sftpBinaryFile(name));
      continue;
    }
    if (!context.mounted) {
      notOpened.add(name);
      continue;
    }
    final ok = await openInEditor(
      context,
      source,
      bytes: bytes,
      version: FileVersion(modified: f.modified, size: bytes.length, sha256: sha256Of(bytes)),
    );
    if (ok) {
      opened++;
      anyNew = true;
    } else {
      // Which tab to close for it was answered Cancel: the rest are left.
      stopped = true;
      notOpened.add(name);
    }
  }
  final already = openAlready;
  if (already != null && !anyNew && context.mounted) await openInEditor(context, already);
  if (!context.mounted || why.isEmpty && notOpened.isEmpty) return opened;
  if (files.length == 1) {
    if (why.isNotEmpty) showTopSnackBar(context, why.single, isError: true, details: details);
    return opened;
  }
  showTopSnackBar(
    context,
    l10n.editorOpenSomeNotOpened(opened, files.length, notOpened.join(', ')),
    isError: opened == 0,
    isWarning: opened > 0,
    details: [...why, ?details].join('\n'),
  );
  return opened;
}
