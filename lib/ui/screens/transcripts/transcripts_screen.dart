import 'dart:convert';
import 'dart:io';

import 'package:lucide_icons/lucide_icons.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/time_ago.dart' show durationWords;
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/services/connection_share_service.dart';
import 'package:zestssh/services/session_transcript_service.dart';
import 'package:zestssh/services/transcript_file.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/load_error_state.dart';
import 'package:zestssh/ui/widgets/menu_dots_button.dart' show menuPositionAt;
import 'package:zestssh/ui/widgets/phone_list.dart';
import 'package:zestssh/ui/widgets/responsive_scaffold.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_sheet.dart';
import 'package:zestssh/utils/byte_size.dart';
import 'package:zestssh/utils/platform_utils.dart';
import 'package:zestssh/l10n/time_text.dart';
import 'package:zestssh/theme/ui_density.dart';

/// The folder the list reads: the app's own folder of transcripts.
final transcriptsFolderProvider = FutureProvider<Directory>(
    (ref) async => Directory(await SessionTranscriptService.defaultTranscriptsDirPath()));

/// What a transcript's menu does.
enum _Act { replay, text, share, delete }

/// The transcripts saved on this device, to replay, read, share and delete.
/// Each row names its host, when it was recorded, how long it ran and how big
/// it is, and says whether it can be played back (Replay) or only read
/// (Text); a tap does that. They are grouped into this week and earlier.
/// Delete is in each row's menu, with Replay, Open as text and Share, and
/// still asks first. A computer also opens one saved elsewhere.
class TranscriptsScreen extends ConsumerStatefulWidget {
  const TranscriptsScreen({super.key});

  @override
  ConsumerState<TranscriptsScreen> createState() => _TranscriptsScreenState();
}

class _TranscriptsScreenState extends ConsumerState<TranscriptsScreen> {
  late Future<List<SavedTranscript>> _list = _read();
  bool _searching = false;
  final _search = TextEditingController();

  Future<List<SavedTranscript>> _read() async =>
      SessionTranscriptService.listSaved(folder: await ref.read(transcriptsFolderProvider.future));

  void _reload() => setState(() {
        _list = _read();
      });

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // The names are masked by a plain function: rebuilt when recording mode
    // flips.
    ref.watch(recordingModeProvider);
    return ResponsiveScaffold(
      title: l10n.transcriptsTitle,
      actions: [
        IconButton(
          key: const ValueKey('transcripts-search'),
          tooltip: l10n.transcriptsFind,
          icon: Icon(_searching ? LucideIcons.x : LucideIcons.search),
          onPressed: () => setState(() {
            _searching = !_searching;
            if (!_searching) _search.clear();
          }),
        ),
        if (isDesktopPlatform)
          IconButton(
            key: const ValueKey('transcripts-open-file'),
            tooltip: l10n.transcriptsOpenFile,
            icon: const Icon(LucideIcons.folderOpen),
            onPressed: _openFile,
          ),
      ],
      body: FutureBuilder<List<SavedTranscript>>(
        future: _list,
        builder: (context, snap) {
          if (snap.hasError) {
            return LoadErrorState(
              message: l10n.transcriptsNotListed,
              where: 'Listing the saved transcripts',
              error: snap.error!,
              stack: snap.stackTrace,
              onRetry: _reload,
            );
          }
          final items = snap.data;
          if (items == null) return const Center(child: CircularProgressIndicator());
          if (items.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  l10n.transcriptsEmpty,
                  key: const ValueKey('transcripts-empty'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 14),
                ),
              ),
            );
          }
          return _grouped(items, l10n);
        },
      ),
    );
  }

  Widget _grouped(List<SavedTranscript> all, AppLocalizations l10n) {
    final query = _search.text.trim().toLowerCase();
    final items = query.isEmpty
        ? all
        : [
            for (final t in all)
              if (_title(t).toLowerCase().contains(query) || t.name.toLowerCase().contains(query)) t,
          ];
    // This week as the person's calendar has it (MaterialLocalizations
    // says which day a week starts on).
    final now = DateTime.now();
    final first = MaterialLocalizations.of(context).firstDayOfWeekIndex;
    final weekStart = DateTime(now.year, now.month, now.day - (now.weekday % 7 - first) % 7);
    final thisWeek = [for (final t in items) if (!t.when.isBefore(weekStart)) t];
    final earlier = [for (final t in items) if (t.when.isBefore(weekStart)) t];
    return ListView(
      key: const ValueKey('transcripts-list'),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: [
        if (_searching)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: PhoneSearchField(
              controller: _search,
              hintText: l10n.transcriptsFind,
              onChanged: (_) => setState(() {}),
            ),
          ),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
              l10n.transcriptsNoMatch,
              key: const ValueKey('transcripts-no-match'),
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textSecondary, fontSize: 14),
            ),
          ),
        for (final (label, group) in [(l10n.transcriptsThisWeek, thisWeek), (l10n.transcriptsEarlier, earlier)])
          if (group.isNotEmpty) ...[
            PhoneListGroup(label),
            const SizedBox(height: 8),
            PhoneListCard(children: [for (final t in group) _row(t, l10n)]),
          ],
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 14, 4, 0),
          child: Text(
            l10n.transcriptsFooter,
            style: TextStyle(fontSize: 12.5, height: 1.5, color: ZestTokens.textTertiary),
          ),
        ),
      ],
    );
  }

  /// Its host's name, or its file's name when its header is not readable here.
  String _title(SavedTranscript t) {
    final host = t.header?.host ?? '';
    return host.isNotEmpty ? Redactable.host(host).display : Redactable.freeText(t.name).display;
  }

  String _when(SavedTranscript t, AppLocalizations l10n) =>
      DateFormat.MMMEd(l10n.localeName).add_Hm().formatPlain(t.when);

  /// The name a menu and a question use for it: its host and when.
  String _label(SavedTranscript t, AppLocalizations l10n) =>
      t.header?.host.isNotEmpty == true ? '${_title(t)}, ${_when(t, l10n)}' : _title(t);

  Widget _row(SavedTranscript t, AppLocalizations l10n) {
    final duration = t.header?.duration;
    // Each fact kept whole on one line (a narrow phone broke "2.1 KB" after
    // its number): their spaces do not break, only the gaps between them.
    final facts = [
      _when(t, l10n),
      if (duration != null) durationWords(l10n, duration),
      formatByteSize(t.size, l10n: l10n),
      if (t.unfinished) l10n.transcriptsUnfinished,
    ].map((f) => f.replaceAll(' ', ' ')).join(' · ');
    return InkWell(
      key: ValueKey('transcript-${t.name}'),
      onTap: () => _act(t.canReplay ? _Act.replay : _Act.text, t),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
        child: Row(
          children: [
            PhoneIconTile(LucideIcons.terminal, color: ZestTokens.textSecondary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _title(t),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PhoneListRow.titleStyle,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    facts,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, height: 1.35, color: AppColors.textSecondary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            _Tag(replay: t.canReplay, l10n: l10n),
            Builder(
              builder: (buttonContext) => IconButton(
                key: ValueKey('transcript-menu-${t.name}'),
                tooltip: l10n.transcriptsActions,
                icon: Icon(LucideIcons.moreVertical, size: 18, color: ZestTokens.textTertiary),
                onPressed: () => _openMenu(buttonContext, t, l10n),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// A phone's sheet, a computer's menu: Replay (one that can be played
  /// back), Open as text, Share and Delete.
  Future<void> _openMenu(BuildContext buttonContext, SavedTranscript t, AppLocalizations l10n) async {
    final acts = [
      if (t.canReplay) (_Act.replay, LucideIcons.play, l10n.transcriptsReplay),
      (_Act.text, LucideIcons.fileText, l10n.transcriptsOpenAsText),
      (_Act.share, LucideIcons.share2, l10n.transcriptsShare),
      (_Act.delete, LucideIcons.trash2, l10n.delete),
    ];
    _Act? picked;
    if (zestUsesSheets(context)) {
      picked = await showZestSheet<_Act>(
        context: context,
        child: ZestSheetFrame(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(
              key: const ValueKey('transcript-actions-sheet'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
                  child: Text(
                    _label(t, l10n),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: ZestTokens.textPrimary),
                  ),
                ),
                for (final (act, icon, label) in acts)
                  Builder(
                    builder: (sheetContext) => _SheetRow(
                      key: ValueKey('transcript-action-${act.name}'),
                      icon: icon,
                      label: label,
                      accent: act == _Act.replay,
                      destructive: act == _Act.delete,
                      onTap: () => Navigator.of(sheetContext).pop(act),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    } else {
      picked = await showMenu<_Act>(
        context: context,
        position: menuPositionAt(buttonContext, offset: const Offset(0, 36)),
        items: [
          for (final (act, icon, label) in acts)
            PopupMenuItem(
              height: menuRowHeight(context),
              key: ValueKey('transcript-action-${act.name}'),
              value: act,
              child: Row(
                children: [
                  Icon(icon, size: 16, color: act == _Act.delete ? ZestTokens.statusCritical : ZestTokens.textSecondary),
                  const SizedBox(width: 10),
                  Text(label, style: TextStyle(color: act == _Act.delete ? ZestTokens.statusCritical : null)),
                ],
              ),
            ),
        ],
      );
    }
    if (picked != null && mounted) await _act(picked, t);
  }

  Future<void> _act(_Act act, SavedTranscript t) async {
    switch (act) {
      case _Act.replay:
        await context.push(Routes.replay, extra: t.path);
      case _Act.text:
        await context.push(Routes.transcriptView, extra: t.path);
      case _Act.share:
        await _share(t);
      case _Act.delete:
        await _delete(t);
    }
  }

  /// Shared as text: an encrypted one opens on this device alone, so its
  /// words go to the share sheet as a text file, through a folder of its own
  /// that is removed when the sheet is done (ConnectionShareService, as every
  /// file the app shares). Its first lines warn that it may hold what was
  /// typed at a prompt.
  Future<void> _share(SavedTranscript t) async {
    final l10n = AppLocalizations.of(context)!;
    try {
      final List<int> bytes;
      if (t.encrypted) {
        final text = await SessionTranscriptService.readFromFile(t.path);
        if (text == null) throw SessionTranscriptService.lastReadError ?? StateError('Not opened');
        bytes = utf8.encode(TranscriptFile.text(text));
      } else {
        bytes = await File(t.path).readAsBytes();
      }
      if (!mounted) return;
      await ConnectionShareService.shareFiles(
        {'${p.basenameWithoutExtension(t.name)}.txt': bytes},
        subject: _label(t, l10n),
      );
    } catch (e) {
      if (mounted) showTopSnackBar(context, l10n.transcriptsNotShared, isError: true, details: '$e');
    }
  }

  /// Deleted after asking: a transcript is the only copy of what a session
  /// printed.
  Future<void> _delete(SavedTranscript t) async {
    final l10n = AppLocalizations.of(context)!;
    final sure = await ZestConfirmDialog.show(
      context,
      tone: ZestDialogTone.destructive,
      title: l10n.transcriptsDeleteTitle,
      body: l10n.transcriptsDeleteBody(_label(t, l10n)),
      confirmLabel: l10n.delete,
    );
    if (sure != true || !mounted) return;
    try {
      await File(t.path).delete();
    } catch (e) {
      if (mounted) showTopSnackBar(context, l10n.transcriptsNotDeleted, isError: true, details: '$e');
    }
    if (mounted) _reload();
  }

  /// A computer: a transcript saved anywhere, picked from its folder.
  Future<void> _openFile() async {
    final l10n = AppLocalizations.of(context)!;
    String? path;
    try {
      final folder = await ref.read(transcriptsFolderProvider.future);
      final picked = await FilePicker.platform.pickFiles(
        dialogTitle: l10n.transcriptsOpenFile,
        type: FileType.custom,
        allowedExtensions: const ['zesttx', 'txt'],
        initialDirectory: folder.path,
        lockParentWindow: true,
      );
      path = picked?.files.single.path;
    } catch (e) {
      if (mounted) showTopSnackBar(context, l10n.transcriptsPickerFailed, isError: true, details: '$e');
      return;
    }
    if (path == null || !mounted) return;
    await context.push(Routes.transcriptView, extra: path);
  }
}

/// Replay (the accent's) or Text (plain): what a tap does with it.
class _Tag extends StatelessWidget {
  const _Tag({required this.replay, required this.l10n});

  final bool replay;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) => Container(
        key: ValueKey(replay ? 'transcript-tag-replay' : 'transcript-tag-text'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: replay ? ZestTokens.brandBadge : ZestTokens.surfaceChip,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          replay ? l10n.transcriptsTagReplay : l10n.transcriptsTagText,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: replay ? ZestTokens.brandInk : ZestTokens.textSecondary,
          ),
        ),
      );
}

class _SheetRow extends StatelessWidget {
  const _SheetRow({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.accent = false,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool accent;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final fg = destructive ? ZestTokens.statusCritical : ZestTokens.textPrimary;
    final iconColor = destructive
        ? ZestTokens.statusCritical
        : accent
            ? ZestTokens.brandInk
            : ZestTokens.textTertiary;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 50),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          child: Row(
            children: [
              Icon(icon, size: 18, color: iconColor),
              const SizedBox(width: 14),
              Expanded(child: Text(label, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: fg))),
            ],
          ),
        ),
      ),
    );
  }
}
