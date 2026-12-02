import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:share_plus/share_plus.dart';
import 'package:zestssh/features/zmodem/zmodem_files.dart';
import 'package:zestssh/features/zmodem/zmodem_link.dart';
import 'package:zestssh/features/zmodem/zmodem_session.dart';
import 'package:zestssh/features/zmodem/zmodem_words.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/settings_providers.dart' show recordingModeProvider;
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/screens/desktop/widgets/transcript_actions.dart';
import 'package:zestssh/ui/screens/sharing/share_widgets.dart';
import 'package:zestssh/ui/widgets/copy_details_button.dart';
import 'package:zestssh/ui/widgets/photo_or_file_sheet.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/utils/android_save_folder.dart';
import 'package:zestssh/utils/error_report.dart';

/// Whether this device is a phone or a tablet (files are saved where SFTP
/// saves them, and shared from there) rather than a computer (a folder is
/// chosen, Downloads first).
bool get _phone => defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.android;

/// The folder picker, for tests: given where it opens, the folder chosen.
@visibleForTesting
Future<String?> Function(String? initial)? debugZmodemPickFolder;

/// The file picker, for tests.
@visibleForTesting
Future<FilePickerResult?> Function(FileType type)? debugZmodemPickFiles;

/// The strip's Save in Downloads ([choose] false) and Choose folder: files
/// that come go to the downloads folder, or to the folder picked (a dialog
/// titled [folderTitle]; none picked accepts nothing). For the strip, and
/// for a terminal window's of its own, whose press the main window does.
Future<void> zmodemAcceptDownload(ZmodemLink link, {required bool choose, required String folderTitle}) async {
  final downloads = (await downloadSaveFolder()).path;
  String? folder = downloads;
  if (choose) {
    final pick = debugZmodemPickFolder ??
        (String? initial) => FilePicker.platform.getDirectoryPath(dialogTitle: folderTitle, initialDirectory: initial);
    folder = await pick(downloads);
  }
  if (folder != null) link.acceptDownload(folder);
}

/// The strip's Choose files: the files picked (of [type]) are sent; none
/// picked sends nothing.
Future<void> zmodemAcceptUpload(ZmodemLink link, {FileType type = FileType.any}) async {
  final pick = debugZmodemPickFiles ?? (FileType t) => FilePicker.platform.pickFiles(type: t, allowMultiple: true);
  final result = await pick(type);
  if (result == null) return;
  final files = <ZmodemSource>[
    for (final f in result.files)
      if (f.path != null)
        await ZmodemPathSource.open(zmodemSendName(f.name), f.path!)
      else if (f.bytes != null)
        ZmodemBytesSource(zmodemSendName(f.name), f.bytes!),
  ];
  if (files.isEmpty) return;
  link.acceptUpload(files);
}

/// What Copy details copies of a transfer that went wrong, said as [text].
String zmodemReport(ZmodemView view, String text) {
  final download = view.direction == ZmodemDirection.download;
  return ErrorReport.build(
    what: text,
    where: 'ZMODEM in a terminal (${download ? 'sz on the host' : 'rz on the host'})',
    details: [
      'ended: ${view.end?.name}',
      if (view.detail != null) view.detail!,
      'files: ${view.finished} whole, ${view.refused} not taken, ${view.hostSkipped} skipped by the host',
    ].join('\n'),
  );
}

/// The words of the strip for [view]: the question, the file under way, or
/// how it ended (with its code where it went wrong). [phone]: a phone's
/// question names where the files go, as it has no folder to choose.
String zmodemStripText(AppLocalizations l10n, ZmodemView view, {required bool phone, String? phonePlace}) {
  final download = view.direction == ZmodemDirection.download;
  switch (view.stage) {
    case ZmodemStage.asking:
      if (!download) return l10n.zmodemAskUpload;
      return phone && phonePlace != null ? l10n.zmodemAskDownloadTo(phonePlace) : l10n.zmodemAskDownload;
    case ZmodemStage.running:
      return zmodemRunningText(l10n,
          download: download,
          fileName: view.fileName,
          fileNumber: view.fileNumber,
          fileCount: view.fileCount,
          done: view.done,
          length: view.length);
    case ZmodemStage.ended:
      final end = view.end ?? ZmodemEnd.done;
      final parts = <String>[];
      final ended = zmodemEndText(l10n, end);
      if (ended != null) parts.add(ended);
      if (end == ZmodemEnd.done) {
        final folder = view.folder;
        parts.add(download
            ? l10n.zmodemReceived(view.finished, folder == null ? '' : zmodemPlaceName(l10n, folder))
            : l10n.zmodemSent(view.finished));
      }
      if (view.refused > 0) parts.add(l10n.zmodemRefusedNote(view.refused));
      if (view.hostSkipped > 0) parts.add(l10n.zmodemHostSkippedNote(view.hostSkipped));
      return parts.join('. ');
  }
}

/// A transfer the host started with sz or rz in the session [sessionId]
/// (5.0), over its terminal: the question (where the files go, which files
/// go), the file under way with its progress and Cancel, and how it ended.
/// Nothing while none was asked for since the session connected.
class ZmodemStrip extends ConsumerStatefulWidget {
  const ZmodemStrip({super.key, required this.sessionId});

  final String sessionId;

  @override
  ConsumerState<ZmodemStrip> createState() => _ZmodemStripState();
}

class _ZmodemStripState extends ConsumerState<ZmodemStrip> {
  /// A picker is open: its buttons wait.
  var _picking = false;

  /// Where a phone saves (named in its question).
  String? _phoneFolder;

  ZmodemLink? get _link => ref.read(activeSessionsProvider.notifier).zmodemOf(widget.sessionId);

  @override
  void initState() {
    super.initState();
    if (_phone) {
      unawaited(downloadSaveFolder().then((d) {
        if (mounted) setState(() => _phoneFolder = d.path);
      }, onError: (Object _) {}));
    }
  }

  Future<void> _save({required bool choose}) async {
    final link = _link;
    if (link == null || _picking) return;
    final l10n = AppLocalizations.of(context)!;
    setState(() => _picking = true);
    try {
      await zmodemAcceptDownload(link, choose: choose, folderTitle: l10n.zmodemFolderTitle);
    } catch (e, st) {
      if (mounted) {
        showTopSnackBar(context, l10n.zmodemLocalError, isError: true,
            details: ErrorReport.build(what: 'Choosing where ZMODEM files go', error: e, stack: st));
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _chooseFiles() async {
    final link = _link;
    if (link == null || _picking) return;
    final l10n = AppLocalizations.of(context)!;
    setState(() => _picking = true);
    try {
      var type = FileType.any;
      if (_phone) {
        final picked = await askPhotoOrFile(context, title: l10n.zmodemPickTitle, explain: l10n.zmodemPickExplain);
        if (picked == null) return;
        type = picked;
      }
      await zmodemAcceptUpload(link, type: type);
    } catch (e, st) {
      if (mounted) {
        showTopSnackBar(context, l10n.zmodemLocalError, isError: true,
            details: ErrorReport.build(what: 'Choosing files to send with ZMODEM', error: e, stack: st));
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _showSaved(String path) async {
    final l10n = AppLocalizations.of(context)!;
    if (_phone) {
      await Share.shareXFiles([XFile(path)]);
      return;
    }
    if (await TranscriptActions.revealInFileManager(path) || !mounted) return;
    showTopSnackBar(context, l10n.logViewCouldNotOpenFolder, isError: true);
  }

  @override
  Widget build(BuildContext context) {
    final view = ref.watch(zmodemViewProvider(widget.sessionId));
    if (view == null) return const SizedBox.shrink();
    // (Masked names follow recording mode as it changes.)
    ref.watch(recordingModeProvider);
    final l10n = AppLocalizations.of(context)!;
    final id = widget.sessionId;
    final download = view.direction == ZmodemDirection.download;
    final phonePlace = _phoneFolder == null ? null : zmodemPlaceName(l10n, _phoneFolder!);
    final text = zmodemStripText(l10n, view, phone: _phone, phonePlace: phonePlace);
    final end = view.end;
    final failed = end != null && zmodemEndCode(end) != null;
    final saved = view.lastSaved;
    final actions = <Widget>[
      if (view.stage == ZmodemStage.asking && download && !_phone) ...[
        shareButton(
          key: ValueKey('zmodem-save-$id'),
          label: l10n.zmodemSaveInDownloads,
          kind: ShareButtonKind.primary,
          onPressed: _picking ? null : () => _save(choose: false),
          dense: true,
        ),
        shareButton(
          key: ValueKey('zmodem-choose-folder-$id'),
          label: l10n.zmodemChooseFolder,
          onPressed: _picking ? null : () => _save(choose: true),
          dense: true,
        ),
      ],
      if (view.stage == ZmodemStage.asking && download && _phone)
        shareButton(
          key: ValueKey('zmodem-save-$id'),
          label: l10n.zmodemSave,
          kind: ShareButtonKind.primary,
          onPressed: _picking ? null : () => _save(choose: false),
          dense: true,
        ),
      if (view.stage == ZmodemStage.asking && !download)
        shareButton(
          key: ValueKey('zmodem-choose-files-$id'),
          label: l10n.zmodemChooseFiles,
          kind: ShareButtonKind.primary,
          onPressed: _picking ? null : _chooseFiles,
          dense: true,
        ),
      if (view.stage == ZmodemStage.asking)
        shareButton(
          key: ValueKey('zmodem-decline-$id'),
          label: l10n.zmodemDecline,
          kind: ShareButtonKind.ghost,
          onPressed: () => _link?.decline(),
          dense: true,
        ),
      if (view.stage == ZmodemStage.running)
        shareButton(
          key: ValueKey('zmodem-cancel-$id'),
          label: l10n.cancel,
          kind: ShareButtonKind.danger,
          onPressed: () => _link?.cancel(),
          dense: true,
        ),
      if (view.stage == ZmodemStage.ended && saved != null && download)
        shareButton(
          key: ValueKey('zmodem-show-$id'),
          label: _phone ? l10n.zmodemShare : l10n.zmodemShowFolder,
          onPressed: () => _showSaved(saved),
          dense: true,
        ),
      if (view.stage == ZmodemStage.ended && failed)
        CopyDetailsButton(
          key: ValueKey('zmodem-details-$id'),
          detail: zmodemReport(view, text),
        ),
      if (view.stage == ZmodemStage.ended)
        shareButton(
          key: ValueKey('zmodem-dismiss-$id'),
          label: l10n.zmodemDismiss,
          kind: ShareButtonKind.ghost,
          onPressed: () => _link?.dismiss(),
          dense: true,
        ),
    ];
    final length = view.length;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ShareStateStrip(
          key: ValueKey('zmodem-strip-$id'),
          icon: switch (view.stage) {
            ZmodemStage.asking => download ? LucideIcons.download : LucideIcons.upload,
            ZmodemStage.running => download ? LucideIcons.download : LucideIcons.upload,
            ZmodemStage.ended => failed
                ? LucideIcons.alertTriangle
                : end == ZmodemEnd.done
                    ? LucideIcons.check
                    : LucideIcons.stopCircle,
          },
          text: text,
          tone: view.stage == ZmodemStage.asking || failed ? ShareStripTone.warning : ShareStripTone.neutral,
          actions: actions,
        ),
        if (view.stage == ZmodemStage.running)
          LinearProgressIndicator(
            key: ValueKey('zmodem-progress-$id'),
            value: length != null && length > 0 ? (view.done / length).clamp(0.0, 1.0) : null,
            minHeight: 2,
            color: AppColors.brandOrange,
            backgroundColor: AppColors.surfaceLight,
          ),
      ],
    );
  }
}
