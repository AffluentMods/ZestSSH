// What the strip over a terminal says of a ZMODEM transfer (5.0), in the
// person's language. A file's name and a folder are masked in recording
// mode, as SFTP masks them.
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/features/zmodem/zmodem_session.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/utils/byte_size.dart';
import 'package:zestssh/utils/android_save_folder.dart';

/// The code of how a transfer ended, where it calls for one.
ErrorCode? zmodemEndCode(ZmodemEnd end) => switch (end) {
      ZmodemEnd.hostCancelled ||
      ZmodemEnd.hostGaveUp ||
      ZmodemEnd.hostSilent ||
      ZmodemEnd.protocol =>
        ErrorCodes.zmodemHostStopped,
      ZmodemEnd.connectionLost => ErrorCodes.zmodemConnectionLost,
      ZmodemEnd.localError || ZmodemEnd.tooLarge || ZmodemEnd.tooMany => ErrorCodes.zmodemNotSaved,
      ZmodemEnd.locked || ZmodemEnd.notAllowed || ZmodemEnd.commandRefused => ErrorCodes.zmodemRefused,
      ZmodemEnd.done || ZmodemEnd.declined || ZmodemEnd.cancelled => null,
    };

/// How a transfer ended, said with its code; null for one that went whole.
String? zmodemEndText(AppLocalizations l10n, ZmodemEnd end) {
  final text = switch (end) {
    ZmodemEnd.done => null,
    ZmodemEnd.declined => l10n.zmodemDeclined,
    ZmodemEnd.cancelled => l10n.zmodemCancelled,
    ZmodemEnd.hostCancelled => l10n.zmodemHostCancelled,
    ZmodemEnd.hostGaveUp => l10n.zmodemHostGaveUp,
    ZmodemEnd.hostSilent => l10n.zmodemHostSilent,
    ZmodemEnd.protocol => l10n.zmodemProtocol,
    ZmodemEnd.connectionLost => l10n.zmodemConnectionLost,
    ZmodemEnd.locked => l10n.zmodemLocked,
    ZmodemEnd.notAllowed => l10n.zmodemNotAllowed,
    ZmodemEnd.commandRefused => l10n.zmodemCommandRefused,
    ZmodemEnd.localError => l10n.zmodemLocalError,
    ZmodemEnd.tooLarge => l10n.zmodemTooLarge,
    ZmodemEnd.tooMany => l10n.zmodemTooMany(zmodemMostFiles),
  };
  if (text == null) return null;
  final code = zmodemEndCode(end);
  return code == null ? text : ErrorCodes.withCode(text, code);
}

/// How a folder files were saved in is named: Android's shared Download
/// folder and the Files app's ZestSSH folder (an iPhone shows no path) by
/// the names the device gives them, any other by its path, masked in
/// recording mode.
String zmodemPlaceName(AppLocalizations l10n, String folder) {
  if (folder == androidDownloadFolder) return l10n.sftpPlaceDownloads;
  if (downloadsGoToIosFiles) return l10n.sftpPlaceIosFiles;
  return Redactable.path(folder).display;
}

/// A file's name as the strip shows it.
String zmodemShownName(String name) => Redactable.freeText(name).display;

/// What a transfer under way says: the file, which of how many, and its bytes.
String zmodemRunningText(
  AppLocalizations l10n, {
  required bool download,
  required String? fileName,
  required int fileNumber,
  required int? fileCount,
  required int done,
  required int? length,
}) {
  if (fileName == null) return l10n.zmodemWaiting;
  final name = zmodemShownName(fileName);
  // (As the transfer queue's rows show bytes: "24.3 KB / 38.1 KB".)
  final progress =
      length != null && length > 0 ? '${formatByteSize(done)} / ${formatByteSize(length)}' : formatByteSize(done);
  final count = fileCount;
  if (count != null && count > 1) {
    return download
        ? l10n.zmodemReceivingOf(name, progress, fileNumber, count)
        : l10n.zmodemSendingOf(name, progress, fileNumber, count);
  }
  return download ? l10n.zmodemReceiving(name, progress) : l10n.zmodemSending(name, progress);
}
