// Send a file or photo to the server a terminal is signed in to (4.3).
//
// A program on the server reads a file by its path: Claude Code takes an
// image's path in its prompt. A photo on an iPad, or a file on this computer,
// is not on the server, and a path of this device typed there names nothing
// (a report from an iPad: "allow copy and paste in Claude from photo albums or
// attached files"). So the file goes up over the session's SFTP into a
// private folder in the home on the server, and its path there is typed where
// the cursor is, as a dropped file's path is typed: in single quotes, a space
// after it.
//
// The folder is ~/.cache/zestssh/sent, which only the account may open (mode
// 700); each file only the account may read (600), its name the time it was
// sent and its own name. What was sent more than a week ago goes when the
// next file is sent. A local terminal gets the file's own path on this device
// (a pasted image is written to this device's temporary folder first). A
// session with no SFTP (Telnet, serial, Mosh) takes none, and says so.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:pasteboard/pasteboard.dart';
import 'package:path_provider/path_provider.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/orchards/record/orchard_record.dart' show CrateSwitches;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/sftp_sessions_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/local_shell_service.dart';
import 'package:zestssh/services/session_ssh.dart';
import 'package:zestssh/services/sftp_service.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/redacted_text.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_sheet.dart';
import 'package:zestssh/utils/command_text.dart';
import 'package:zestssh/utils/error_report.dart';
import 'package:zestssh/utils/type_name.dart';

/// One file to send: its name, and its bytes or the path of it on this device.
@immutable
class FileToSend {
  const FileToSend.bytes(this.name, Uint8List this.bytes) : path = null;
  const FileToSend.path(this.name, String this.path) : bytes = null;

  final String name;
  final Uint8List? bytes;
  final String? path;
}

/// Where sent files go on the server, from the home folder.
const sentFolder = '.cache/zestssh/sent';

/// How long a sent file stays there.
const sentKeep = Duration(days: 7);

/// [name] as a file of the sent folder may be called: its letters, digits,
/// dots, dashes and underscores, every other run of characters one dash, at
/// most 80 long, `file` where nothing is left; never a hidden file.
@visibleForTesting
String sentFileName(String name) {
  var out = name.split(RegExp(r'[\\/]')).last.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-');
  out = out.replaceAll(RegExp(r'^[.-]+'), '');
  if (out.length > 80) {
    final dot = out.lastIndexOf('.');
    final ext = dot > 0 && out.length - dot <= 10 ? out.substring(dot) : '';
    out = out.substring(0, 80 - ext.length) + ext;
  }
  return out.isEmpty ? 'file' : out;
}

/// The time part of a sent file's name: 20261123-155501.
@visibleForTesting
String sentStamp(DateTime at) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${at.year}${two(at.month)}${two(at.day)}-${two(at.hour)}${two(at.minute)}${two(at.second)}';
}

/// Puts [files] in the sent folder of the server [sftp] is open on: the folder
/// made where it is not there (only the account may open it), the files
/// written (only the account may read them), and what was sent more than
/// [sentKeep] ago removed, as far as it can be. Their paths on the server, in
/// the order given.
/// [home]: the folder to take as the home one (tests); the server's own
/// where null.
Future<List<String>> putInSentFolder(SftpService sftp, List<FileToSend> files, {DateTime? now, String? home}) async {
  final at = now ?? DateTime.now();
  home ??= await sftp.getHomeDirectory();
  if (home.endsWith('/')) home = home.substring(0, home.length - 1);
  final dir = '$home/$sentFolder';
  await sftp.createDirectoryRecursive(dir);
  for (final folder in ['$home/.cache/zestssh', dir]) {
    try {
      await sftp.chmod(folder, 0x1C0); // 700
    } catch (_) {
      // A server that keeps its own modes: the files are still 600.
    }
  }
  final stamp = sentStamp(at);
  final taken = <String>{};
  final paths = <String>[];
  for (final f in files) {
    var name = '$stamp-${sentFileName(f.name)}';
    for (var n = 2; !taken.add(name); n++) {
      name = '$stamp-$n-${sentFileName(f.name)}';
    }
    final remote = '$dir/$name';
    if (f.bytes != null) {
      await sftp.uploadFile(remote, f.bytes!);
    } else {
      await sftp.uploadFileFromPath(f.path!, remote, preservePermissions: false, preserveTimestamp: false);
    }
    try {
      await sftp.chmod(remote, 0x180); // 600
    } catch (_) {}
    paths.add(remote);
  }
  unawaited(_removeOld(sftp, dir, at, keep: paths.toSet()));
  return paths;
}

Future<void> _removeOld(SftpService sftp, String dir, DateTime now, {required Set<String> keep}) async {
  try {
    for (final e in await sftp.listDirectory(dir)) {
      final when = e.modifiedAt;
      if (e.isDirectory || e.isSymlink || keep.contains(e.path) || when == null) continue;
      if (now.difference(when) > sentKeep) await sftp.deleteFile(e.path);
    }
  } catch (_) {
    // Cleaning is a courtesy: the next file sent tries again.
  }
}

/// Why a session takes no files.
class SendRefused implements Exception, HasTypeName {
  SendRefused(this.message);
  final String message;
  @override
  String get typeName => 'SendRefused';
  @override
  String toString() => message;
}

/// What a session's files go into: the SFTP of an SSH session (the one its
/// file pane has open, or a new one registered with the session, as a file
/// pane's is), or this device for a local terminal. Throws [SendRefused] for
/// a session with no SFTP, or a team's host whose vault does not allow files.
Future<({SftpService? sftp, bool local})> _targetOf(WidgetRef ref, AppLocalizations l10n, String sessionId) async {
  final s = ref.read(activeSessionsProvider)[sessionId];
  final shell = s?.session?.shell;
  if (shell is LocalShellService) return (sftp: null, local: true);
  final ssh = sshServiceOfShell(shell);
  if (s == null || ssh == null) throw SendRefused(l10n.sendFileNoSftp);
  final notifier = ref.read(activeSessionsProvider.notifier);
  if (!await notifier.hostAllows(s.connectionId, CrateSwitches.sftp)) throw SendRefused(l10n.orchardSftpNotAllowed);
  final had = ref.read(sftpSessionsProvider.notifier).get(sessionId);
  if (had != null && had.isOpen) return (sftp: had, local: false);
  final service = SftpService(ssh.client);
  await service.open();
  ref.read(sftpSessionsProvider.notifier).register(sessionId, service);
  return (sftp: service, local: false);
}

/// Sends [files] for session [sessionId] and types their paths on the server
/// (or on this device, for a local terminal) into [terminal], each in single
/// quotes, a space after the last. Says what went wrong where it did.
Future<void> sendFilesToTerminal(
  BuildContext context,
  WidgetRef ref, {
  required String sessionId,
  required Terminal terminal,
  required List<FileToSend> files,
}) async {
  if (files.isEmpty) return;
  final l10n = AppLocalizations.of(context)!;
  final shown = files.length == 1 ? Redactable.freeText(files.single.name).displayIn(ref) : '${files.length}';
  // Said only where it takes a moment (a big file, a slow link), and briefly.
  final slow = Timer(const Duration(milliseconds: 600), () {
    if (context.mounted) {
      showTopSnackBar(context, l10n.sendFileSending(shown), isInfo: true, duration: const Duration(seconds: 3));
    }
  });
  try {
    final target = await _targetOf(ref, l10n, sessionId);
    final List<String> paths;
    if (target.local) {
      paths = [for (final f in files) f.path ?? await _onThisDevice(f)];
    } else {
      paths = await putInSentFolder(target.sftp!, files);
    }
    final typed = CommandText.quotedPaths(paths);
    if (typed == null) throw StateError('a path that may not be typed');
    // The paths, and a space after them for what is typed next.
    terminal.textInput(typed);
    terminal.textInput(' ');
  } on SendRefused catch (e) {
    if (context.mounted) showTopSnackBar(context, e.message, isWarning: true);
  } catch (e, st) {
    if (context.mounted) {
      showTopSnackBar(
        context,
        l10n.sendFileFailed(shown),
        isError: true,
        details: ErrorReport.build(what: 'Sending a file to the server', error: e, stack: st),
      );
    }
  } finally {
    slow.cancel();
  }
}

/// A pasted image on this device, for a local terminal: a file of its own in
/// the temporary folder, which only this account may read.
Future<String> _onThisDevice(FileToSend f) async {
  final dir = Directory('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}zestssh-sent');
  await dir.create(recursive: true);
  final file = File('${dir.path}${Platform.pathSeparator}${sentStamp(DateTime.now())}-${sentFileName(f.name)}');
  await file.writeAsBytes(f.bytes!, flush: true);
  return file.path;
}

/// A paste with no text: the image on the clipboard, where there is one, sent
/// for [sessionId] as pasted-image.png. True where there was one.
Future<bool> pasteImageToServer(BuildContext context, WidgetRef ref,
    {required String sessionId, required Terminal terminal}) async {
  Uint8List? image;
  try {
    image = await readPastedImage();
  } catch (_) {
    return false;
  }
  if (image == null || image.isEmpty || !context.mounted) return false;
  await sendFilesToTerminal(context, ref,
      sessionId: sessionId, terminal: terminal, files: [FileToSend.bytes('pasted-image.png', image)]);
  return true;
}

/// Reads the clipboard's image (the system's; tests give their own, and the
/// test runner one with none).
Future<Uint8List?> Function() readPastedImage = () => Pasteboard.image;

/// Send a file or photo: on a phone or a tablet a sheet offers a photo or a
/// file; on a computer the files are chosen at once. Then [sendFilesToTerminal].
Future<void> pickAndSendToTerminal(BuildContext context, WidgetRef ref,
    {required String sessionId, required Terminal terminal}) async {
  final phone = defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.android;
  var type = FileType.any;
  if (phone) {
    final picked = await _askPhotoOrFile(context);
    if (picked == null) return;
    type = picked;
  }
  final result = await (debugPickFiles ?? (FileType t) => FilePicker.platform.pickFiles(type: t, allowMultiple: true))(type);
  if (result == null || !context.mounted) return;
  final files = [
    for (final f in result.files)
      if (f.path != null)
        FileToSend.path(f.name, f.path!)
      else if (f.bytes != null)
        FileToSend.bytes(f.name, f.bytes!),
  ];
  await sendFilesToTerminal(context, ref, sessionId: sessionId, terminal: terminal, files: files);
}

/// The file picker, for tests.
@visibleForTesting
Future<FilePickerResult?> Function(FileType type)? debugPickFiles;

Future<FileType?> _askPhotoOrFile(BuildContext context) {
  final l10n = AppLocalizations.of(context)!;
  return showZestSheet<FileType>(
    context: context,
    child: ZestSheetFrame(
      child: Column(
        key: const ValueKey('send-file-sheet'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
            child: Text(l10n.sendFileTitle,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(l10n.sendFileExplain,
                style: TextStyle(fontSize: 13, height: 1.4, color: ZestTokens.textSecondary)),
          ),
          for (final (type, icon, label) in [
            (FileType.image, LucideIcons.image, l10n.sendFileChoosePhoto),
            (FileType.any, LucideIcons.file, l10n.sendFileChooseFile),
          ])
            Builder(
              builder: (context) => ListTile(
                key: ValueKey('send-file-${type.name}'),
                minTileHeight: 52,
                leading: Icon(icon, color: ZestTokens.textSecondary),
                title: Text(label, style: TextStyle(color: ZestTokens.textPrimary)),
                onTap: () => Navigator.pop(context, type),
              ),
            ),
          SizedBox(height: math.max(8, MediaQuery.paddingOf(context).bottom)),
        ],
      ),
    ),
  );
}
