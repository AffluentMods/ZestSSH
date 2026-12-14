import 'dart:async';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:lucide_icons/lucide_icons.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/features/hosts/host_list_layout.dart' show hostsByIdProvider;
import 'package:zestssh/features/orchards/record/orchard_record.dart' show CrateSwitches;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/time_text.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/settings_providers.dart' show recordingModeProvider;
import 'package:zestssh/providers/sftp_pins_provider.dart';
import 'package:zestssh/providers/sftp_sessions_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ftps/ftps_pane_file_source.dart';
import 'package:zestssh/ui/screens/editor/editor_sftp_reconnect.dart';
import 'package:zestssh/services/ftps/ftps_session.dart';
import 'package:zestssh/services/session_ssh.dart';
import 'package:zestssh/services/sftp_error_messages.dart';
import 'package:zestssh/services/sftp_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/ui_density.dart' show touchSizedAt;
import 'package:zestssh/ui/screens/editor/editor_hosts.dart';
import 'package:zestssh/ui/screens/editor/editor_open_files.dart';
import 'package:zestssh/ui/screens/editor/editor_source.dart';
import 'package:zestssh/ui/screens/editor/editor_workspace.dart';
import 'package:zestssh/ui/screens/sftp/widgets/pane_file_source.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_file_icon.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_pane_source.dart';
import 'package:zestssh/ui/screens/sftp/widgets/this_computer.dart';
import 'package:zestssh/ui/widgets/copy_details_button.dart';
import 'package:zestssh/ui/widgets/host_row.dart' show HostGlyph;
import 'package:zestssh/ui/widgets/redacted_text.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_sheet.dart';
import 'package:zestssh/utils/byte_size.dart';
import 'package:zestssh/utils/error_report.dart';
import 'package:zestssh/utils/hidden_characters.dart';
import 'package:zestssh/utils/type_name.dart';

/// What a place in Open files is: the current file's host, another host
/// connected now, or this computer.
enum EditorPickKind { current, host, thisComputer }

/// One place Open files lists files of.
class EditorPickPlace {
  EditorPickPlace({
    required this.id,
    required this.label,
    required this.kind,
    required this.open,
    required this.sourceFor,
    this.labelIsHost = true,
    this.startFolder,
    this.hostId,
  });

  /// What tells it apart from the others in the dialog.
  final String id;

  /// Its name: a host's label (masked while recording mode is on, where
  /// [labelIsHost]), or this computer's.
  final String label;
  final bool labelIsHost;
  final EditorPickKind kind;

  /// Its files, opened where they are first shown (a host's file session is
  /// opened then, where none is open yet).
  final Future<PaneFileSource> Function() open;

  /// The editor's source for [entry], a file of [files].
  final EditorSource Function(PaneFileSource files, PaneFileEntry entry) sourceFor;

  /// The folder it opens in; its home folder where null.
  final String? startFolder;

  /// The saved host it is, where it is one: drawn with the host's own icon.
  final String? hostId;

  bool get isThisComputer => kind == EditorPickKind.thisComputer;
}

/// A place whose files may not be listed: what is said instead.
class EditorPickRefused implements Exception, HasTypeName {
  const EditorPickRefused(this.message);
  final String message;

  @override
  String get typeName => 'EditorPickRefused';

  @override
  String toString() => message;
}

/// The places Open files offers for [current] (the file in front, where
/// there is one): its host, the other hosts connected now (each once), and,
/// on a computer, this computer. A phone has no This computer: the editor
/// could not save a file picked from its storage back where it came from.
List<EditorPickPlace> editorPickPlaces(WidgetRef ref, AppLocalizations l10n, EditorSource? current,
    {bool? thisComputer}) {
  final places = <EditorPickPlace>[];
  final container = ProviderScope.containerOf(ref.context, listen: false);
  final local = const EditorHost.thisComputer().key;
  final currentFiles = current?.folderFiles;
  if (current != null && currentFiles != null && current.sibling(current.path) != null) {
    final isLocal = current.host.key == local;
    final folder = current.path.isEmpty ? null : currentFiles.parentOf(current.path);
    places.add(EditorPickPlace(
      id: 'current',
      label: isLocal ? thisComputerName(l10n) : (current.hostLabel ?? ''),
      labelIsHost: !isLocal,
      kind: isLocal ? EditorPickKind.thisComputer : EditorPickKind.current,
      open: () async => currentFiles,
      sourceFor: (_, entry) => current.sibling(entry.path)!,
      startFolder: folder == null || folder.isEmpty ? null : folder,
    ));
  }

  final notifier = ref.read(activeSessionsProvider.notifier);
  final sessions = ref.read(activeSessionsProvider);
  final seen = <String>{if (current != null) current.host.key};
  final currentService = current is SftpEditorSource ? current.service : null;
  for (final MapEntry(key: sid, value: s) in sessions.entries) {
    if (s.status != SessionStatus.connected || s.isHidden) continue;
    final shell = s.session?.shell;
    final ssh = sshServiceOfShell(shell);
    final ftps = shell is FtpsShellService && shell.client != null ? shell : null;
    if (ssh == null && ftps == null) continue;
    final registered = ref.read(sftpSessionsProvider.notifier).get(sid);
    if (currentService != null && identical(registered, currentService)) continue;
    final host = editorHostOf(notifier, s, sid);
    if (host.known && !seen.add(host.key)) continue;
    final label = s.connectionLabel.isNotEmpty ? s.connectionLabel : (s.host ?? sid);
    Future<void> mayList() async {
      if (!await notifier.hostAllows(s.connectionId, CrateSwitches.sftp)) {
        throw EditorPickRefused(ftps != null ? l10n.orchardFtpsNotAllowed : l10n.orchardSftpNotAllowed);
      }
    }

    if (ftps != null) {
      final files = FtpsPaneFileSource(client: ftps.client!, sourceId: sid, reconnect: ftps.reconnect);
      places.add(EditorPickPlace(
        id: 'session:$sid',
        label: label,
        kind: EditorPickKind.host,
        hostId: s.connectionId,
        open: () async {
          await mayList();
          return files;
        },
        sourceFor: (f, entry) => PaneEditorSource.ofPane(
          pane: FtpsPaneSource(sessionId: sid, hostLabel: label, files: files),
          files: f,
          path: entry.path,
          fileName: entry.name,
          thisComputer: thisComputerName(l10n),
          hostOfSession: (_) => host,
        ),
        startFolder: ref.read(lastSftpPathsProvider).get(sid),
      ));
      continue;
    }
    places.add(EditorPickPlace(
      id: 'session:$sid',
      label: label,
      kind: EditorPickKind.host,
      hostId: s.connectionId,
      open: () async {
        await mayList();
        final had = ref.read(sftpSessionsProvider.notifier).get(sid);
        if (had != null && had.isOpen) return RemotePaneFileSource(service: had, sourceId: sid);
        final live = sshServiceOfShell(ref.read(activeSessionsProvider)[sid]?.session?.shell);
        if (live == null) throw EditorPickRefused(l10n.sftpSessionGone);
        final service = SftpService(live.client);
        await service.open();
        // The session's, as a file pane's: closed with its tab.
        ref.read(sftpSessionsProvider.notifier).register(sid, service);
        return RemotePaneFileSource(service: service, sourceId: sid);
      },
      sourceFor: (f, entry) {
        final service = (f as RemotePaneFileSource).service;
        return SftpEditorSource(
          service: service,
          path: entry.path,
          hostLabel: label,
          host: host,
          // The app's container, not a widget's ref: the tab outlives this picker.
          reconnectWith: () => reconnectEditorSftp(container, sid, service),
        );
      },
      startFolder: ref.read(lastSftpPathsProvider).get(sid),
    ));
  }

  final computer = thisComputer ??
      const {TargetPlatform.windows, TargetPlatform.macOS, TargetPlatform.linux}.contains(defaultTargetPlatform);
  if (computer && !places.any((pl) => pl.isThisComputer)) {
    final files = LocalPaneFileSource();
    places.add(EditorPickPlace(
      id: 'local',
      label: thisComputerName(l10n),
      labelIsHost: false,
      kind: EditorPickKind.thisComputer,
      open: () async => files,
      sourceFor: (f, entry) => PaneEditorSource(
        files: f,
        path: entry.path,
        hostLabel: thisComputerName(l10n),
        fileName: entry.name,
        isLocal: true,
      ),
      startFolder: ref.read(lastSftpPathsProvider).get('local'),
    ));
  }
  return places;
}

/// The system's own file picker, several files at once: their paths.
Future<List<String>> pickComputerFiles(String title) async {
  final picked = await FilePicker.platform.pickFiles(allowMultiple: true, dialogTitle: title);
  return [for (final f in picked?.files ?? const <PlatformFile>[]) if (f.path != null) f.path!];
}

/// Open files (the editor's "+", its More menu): a folder of one of
/// [places] listed as the file manager lists it, files ticked (with their
/// boxes, Ctrl and Shift on a computer), a path typed to go to a folder or
/// open a file, and the files ticked opened, in the order ticked. [browse]:
/// the system's own picker for this computer's files ([pickComputerFiles]
/// where null).
Future<List<EditorOpenRequest>?> showEditorFilePicker(
  BuildContext context, {
  required List<EditorPickPlace> places,
  Future<List<String>> Function(String title)? browse,
}) {
  return showZestModal<List<EditorOpenRequest>>(
    context: context,
    size: ZestModalSize.large,
    child: EditorFilePicker(places: places, browse: browse ?? pickComputerFiles),
  );
}

/// A file ticked: where it is, and what its listing said of it.
class _Chosen {
  _Chosen(this.place, this.files, this.entry);
  final EditorPickPlace place;
  final PaneFileSource files;
  final PaneFileEntry entry;
}

class EditorFilePicker extends ConsumerStatefulWidget {
  const EditorFilePicker({super.key, required this.places, required this.browse});

  final List<EditorPickPlace> places;
  final Future<List<String>> Function(String title) browse;

  @override
  ConsumerState<EditorFilePicker> createState() => _EditorFilePickerState();
}

class _EditorFilePickerState extends ConsumerState<EditorFilePicker> {
  int _place = 0;
  final Map<String, PaneFileSource> _opened = {};
  final Map<String, String> _folders = {};
  String _folder = '';
  List<PaneFileEntry> _entries = const [];
  bool _loading = false;
  String? _error;
  String? _errorReport;
  String? _pathError;

  /// What each listing asked for, so an answer that came late (another
  /// place, another folder chosen meanwhile) is left.
  int _asked = 0;

  /// The files ticked, in the order ticked, by place and path.
  final Map<String, _Chosen> _chosen = {};

  /// Where a Shift click's range starts, in the rows shown.
  int? _anchor;

  /// A second click on the same file soon after the first opens it.
  String? _lastTapped;
  DateTime? _lastTapAt;

  final _path = TextEditingController();
  final _pathFocus = FocusNode();
  final _listFocus = FocusNode(debugLabel: 'editor-pick-list');
  final _scroll = ScrollController();

  EditorPickPlace? get _current => widget.places.isEmpty ? null : widget.places[_place];

  @override
  void initState() {
    super.initState();
    if (widget.places.isNotEmpty) unawaited(_show(0));
  }

  @override
  void dispose() {
    _path.dispose();
    _pathFocus.dispose();
    _listFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  String _key(EditorPickPlace place, String path) => '${place.id}\u0000$path';

  Future<void> _show(int index) async {
    final place = widget.places[index];
    final asked = ++_asked;
    setState(() {
      _place = index;
      _loading = true;
      _error = null;
      _errorReport = null;
      _pathError = null;
      _entries = const [];
      _anchor = null;
    });
    try {
      final files = _opened[place.id] ??= await place.open();
      final folder = _folders[place.id] ?? place.startFolder ?? await files.homeDirectory();
      if (asked != _asked || !mounted) return;
      await _list(folder, asked: asked);
    } catch (e, stack) {
      if (asked != _asked || !mounted) return;
      _failed(e, stack, where: 'Editor: Open files: opening a place');
    }
  }

  Future<void> _list(String folder, {int? asked}) async {
    final place = _current;
    final files = place == null ? null : _opened[place.id];
    if (place == null || files == null) return;
    final mine = asked ?? ++_asked;
    setState(() {
      _loading = true;
      _error = null;
      _errorReport = null;
      _pathError = null;
      _folder = folder;
    });
    try {
      final listed = await files.list(folder, includeHidden: true);
      if (mine != _asked || !mounted) return;
      final sorted = [...listed]..sort((a, b) {
          if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
      setState(() {
        _entries = sorted;
        _loading = false;
        _folders[place.id] = folder;
        _anchor = null;
        if (!_pathFocus.hasFocus) _path.text = folder;
      });
      if (_scroll.hasClients) _scroll.jumpTo(0);
    } catch (e, stack) {
      if (mine != _asked || !mounted) return;
      _failed(e, stack, where: 'Editor: Open files: listing a folder');
      if (!_pathFocus.hasFocus) _path.text = folder;
    }
  }

  void _failed(Object e, StackTrace stack, {required String where}) {
    final said = e is EditorPickRefused ? e.message : sftpErrorMessage(e, name: _lastSegment(_folder), op: SftpOp.list);
    setState(() {
      _loading = false;
      _entries = const [];
      _error = said;
      _errorReport = e is EditorPickRefused
          ? null
          : ErrorReport.build(what: sftpErrorMessage(e, op: SftpOp.list), where: where, error: e, stack: stack);
    });
  }

  String _lastSegment(String path) {
    final parts = path.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty);
    return parts.isEmpty ? path : parts.last;
  }

  void _retry() {
    final place = _current;
    if (place == null) return;
    if (_opened[place.id] == null) {
      unawaited(_show(_place));
    } else {
      unawaited(_list(_folder));
    }
  }

  PaneFileSource? get _files => _current == null ? null : _opened[_current!.id];

  void _up() {
    final files = _files;
    if (files == null || _folder.isEmpty) return;
    final parent = files.parentOf(_folder);
    if (parent != _folder) unawaited(_list(parent));
  }

  bool _isAbsolute(PaneFileSource files, String path) =>
      files.isPosix ? path.startsWith('/') : p.windows.isAbsolute(path);

  /// A path typed and Enter: a folder is gone to; a file is ticked, and what
  /// is ticked opens.
  Future<void> _goTo(String typed) async {
    final files = _files;
    final place = _current;
    final text = typed.trim();
    if (files == null || place == null || text.isEmpty) return;
    final l10n = AppLocalizations.of(context)!;
    final path = _isAbsolute(files, text) ? text : files.join(_folder, text);
    PaneFileEntry? entry;
    try {
      entry = await files.stat(path);
    } catch (_) {
      entry = null;
    }
    if (!mounted) return;
    if (entry == null) {
      setState(() => _pathError = l10n.editorPickNothingAt(path));
      return;
    }
    if (entry.isDirectory) {
      _pathFocus.unfocus();
      await _list(path);
      return;
    }
    final at = PaneFileEntry(
      name: _lastSegment(path),
      path: path,
      isDirectory: false,
      size: entry.size,
      modifiedAt: entry.modifiedAt,
    );
    _chosen.putIfAbsent(_key(place, path), () => _Chosen(place, files, at));
    _open();
  }

  List<PaneFileEntry> _visible(SftpHiddenLevel level) => [
        for (final e in _entries)
          if (!switch (level) {
            SftpHiddenLevel.none => false,
            SftpHiddenLevel.systemOnly => e.isSystemHidden,
            SftpHiddenLevel.hiddenAndSystem => e.isSystemHidden || e.isHidden,
          })
            e,
      ];

  bool _isChosen(PaneFileEntry e) => _current != null && _chosen.containsKey(_key(_current!, e.path));

  void _toggle(PaneFileEntry e) {
    final place = _current;
    final files = _files;
    if (place == null || files == null || e.isDirectory) return;
    final key = _key(place, e.path);
    setState(() {
      if (_chosen.remove(key) == null) _chosen[key] = _Chosen(place, files, e);
    });
  }

  void _onlyThis(PaneFileEntry e) {
    final place = _current;
    final files = _files;
    if (place == null || files == null) return;
    setState(() {
      _chosen.clear();
      _chosen[_key(place, e.path)] = _Chosen(place, files, e);
    });
  }

  void _range(List<PaneFileEntry> rows, int to) {
    final place = _current;
    final files = _files;
    final from = _anchor;
    if (place == null || files == null || from == null) return;
    setState(() {
      for (var i = math.min(from, to); i <= math.max(from, to); i++) {
        final e = rows[i];
        if (!e.isDirectory) _chosen.putIfAbsent(_key(place, e.path), () => _Chosen(place, files, e));
      }
    });
  }

  /// A link: a folder it leads to is gone to, a file is ticked.
  Future<bool> _linkIsFolder(PaneFileEntry e) async {
    final files = _files;
    if (files == null) return false;
    try {
      return (await files.stat(e.path))?.isDirectory ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> _tap(PaneFileEntry e, int index, List<PaneFileEntry> rows, {bool ctrl = false, bool shift = false}) async {
    _listFocus.requestFocus();
    if (e.isDirectory || (e.isSymlink && await _linkIsFolder(e))) {
      if (mounted) await _list(e.path);
      return;
    }
    if (!mounted) return;
    final touch = ZestSheetScope.of(context) || touchSizedAt(context);
    final now = DateTime.now();
    final again = !touch &&
        !ctrl &&
        !shift &&
        _lastTapped == e.path &&
        _lastTapAt != null &&
        now.difference(_lastTapAt!) < const Duration(milliseconds: 450);
    _lastTapped = e.path;
    _lastTapAt = now;
    if (again) {
      // A double click opens it (with whatever else is ticked).
      if (!_isChosen(e)) _toggle(e);
      _open();
      return;
    }
    if (touch || ctrl) {
      _toggle(e);
      _anchor = index;
    } else if (shift && _anchor != null) {
      _range(rows, index);
    } else {
      _onlyThis(e);
      _anchor = index;
    }
  }

  void _open() {
    if (_chosen.isEmpty || _chosen.length > kMaxFilesOpenedAtOnce) return;
    zestDialogPop(context, [
      for (final c in _chosen.values)
        EditorOpenRequest(c.place.sourceFor(c.files, c.entry), size: c.entry.size, modified: c.entry.modifiedAt),
    ]);
  }

  /// The system's own picker (This computer): what is picked opens with
  /// what is ticked.
  Future<void> _browse() async {
    final place = _current;
    if (place == null || !place.isThisComputer) return;
    final l10n = AppLocalizations.of(context)!;
    final paths = await widget.browse(l10n.editorOpenFilesTitle);
    if (!mounted || paths.isEmpty) return;
    final files = _opened[place.id] ??= await place.open();
    for (final path in paths) {
      final at = await files.stat(path);
      if (at == null || at.isDirectory) continue;
      final entry = PaneFileEntry(
        name: _lastSegment(path),
        path: path,
        isDirectory: false,
        size: at.size,
        modifiedAt: at.modifiedAt,
      );
      _chosen.putIfAbsent(_key(place, path), () => _Chosen(place, files, entry));
    }
    if (!mounted) return;
    setState(() {});
    if (_chosen.isNotEmpty && _chosen.length <= kMaxFilesOpenedAtOnce) _open();
  }

  KeyEventResult _keys(FocusNode node, KeyEvent event, List<PaneFileEntry> rows) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      _open();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.backspace) {
      _up();
      return KeyEventResult.handled;
    }
    final ctrl = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
    if (ctrl && key == LogicalKeyboardKey.keyA) {
      final place = _current;
      final files = _files;
      if (place != null && files != null) {
        setState(() {
          for (final e in rows) {
            if (!e.isDirectory) _chosen.putIfAbsent(_key(place, e.path), () => _Chosen(place, files, e));
          }
        });
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final sheet = ZestSheetScope.of(context);
    final level = ref.watch(sftpHiddenLevelProvider);
    ref.watch(recordingModeProvider);
    final rows = _visible(level);
    final count = _chosen.length;
    final over = count > kMaxFilesOpenedAtOnce;
    final screenH = MediaQuery.sizeOf(context).height;
    final browser = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _pathBar(l10n),
        if (_pathError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
            child: Text(
              _pathError!,
              key: const ValueKey('editor-pick-path-error'),
              style: TextStyle(fontSize: 12, color: AppColors.v3Error),
            ),
          ),
        Expanded(
          child: Focus(
            focusNode: _listFocus,
            onKeyEvent: (node, event) => _keys(node, event, rows),
            child: _body(l10n, rows, sheet),
          ),
        ),
      ],
    );
    final body = widget.places.isEmpty
        ? Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
              l10n.editorPickNoPlaces,
              key: const ValueKey('editor-pick-no-places'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: AppColors.v3TextSecondary),
            ),
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (sheet) ...[
                _placeChips(l10n),
                const SizedBox(height: 10),
              ],
              SizedBox(
                height: sheet ? math.max(240, screenH * 0.5) : math.min(540, math.max(300, screenH * 0.58)),
                child: Container(
                  decoration: BoxDecoration(
                    color: AppColors.v3Background,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.v3BorderSubtle),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: sheet
                      ? browser
                      : Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(width: 210, child: _placeList(l10n)),
                            VerticalDivider(width: 1, thickness: 1, color: AppColors.v3BorderSubtle),
                            Expanded(child: browser),
                          ],
                        ),
                ),
              ),
              if (over)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    l10n.editorOpenCap(count, kMaxFilesOpenedAtOnce),
                    key: const ValueKey('editor-pick-cap'),
                    style: TextStyle(fontSize: 12.5, color: AppColors.warning),
                  ),
                ),
            ],
          );
    final browseHere = _current?.isThisComputer ?? false;
    return ZestDialogShell(
      size: ZestModalSize.large,
      tone: ZestDialogTone.neutral,
      icon: LucideIcons.folderOpen,
      title: l10n.editorOpenFilesTitle,
      bodyScrolls: false,
      body: body,
      footerLeading: count == 0
          ? null
          : Row(
              children: [
                Flexible(
                  child: Text(
                    l10n.editorPickSelectedCount(count),
                    key: const ValueKey('editor-pick-count'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, color: AppColors.v3TextSecondary),
                  ),
                ),
                const SizedBox(width: 4),
                TextButton(
                  key: const ValueKey('editor-pick-clear'),
                  onPressed: () => setState(_chosen.clear),
                  child: Text(l10n.zestCommonClear),
                ),
              ],
            ),
      tertiaryAction: browseHere ? (label: l10n.editorPickBrowse, onPressed: () => unawaited(_browse())) : null,
      tertiaryKey: const ValueKey('editor-pick-browse'),
      secondaryAction: (label: l10n.cancel, onPressed: () => zestDialogPop(context)),
      primaryAction: (
        label: l10n.editorPickOpenCount(count),
        onPressed: count == 0 || over ? null : _open,
        icon: LucideIcons.filePlus,
      ),
      primaryKey: const ValueKey('editor-pick-open'),
    );
  }

  Widget _placeLabel(EditorPickPlace place, TextStyle style) => Text(
        place.labelIsHost ? Redactable.host(place.label).displayIn(ref) : place.label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      );

  IconData _placeIcon(EditorPickPlace place) => place.isThisComputer ? LucideIcons.hardDrive : LucideIcons.server;

  /// A saved host's own icon, as every list of hosts draws it; this computer,
  /// or a host this device has no record of, a glyph of its kind.
  Widget _placeGlyph(EditorPickPlace place, bool on) {
    final host = place.hostId == null ? null : ref.watch(hostsByIdProvider)[place.hostId]?.connection;
    if (host != null) return HostGlyph(host: host, size: 15);
    return Icon(_placeIcon(place), size: 15, color: on ? AppColors.v3AccentPrimary : AppColors.v3TextSecondary);
  }

  /// A computer's places, down the left.
  Widget _placeList(AppLocalizations l10n) {
    final hostsAt = widget.places.indexWhere((pl) => pl.kind == EditorPickKind.host);
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        for (var i = 0; i < widget.places.length; i++) ...[
          if (i == hostsAt)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
              child: Text(
                l10n.editorPickConnectedHosts.toUpperCase(),
                style: TextStyle(
                  fontSize: 10.5,
                  letterSpacing: 0.6,
                  fontWeight: FontWeight.w600,
                  color: AppColors.v3TextTertiary,
                ),
              ),
            )
          else if (i > 0 && widget.places[i].isThisComputer)
            const SizedBox(height: 12),
          _placeRow(l10n, i),
        ],
      ],
    );
  }

  Widget _placeRow(AppLocalizations l10n, int i) {
    final place = widget.places[i];
    final on = i == _place;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      child: Material(
        color: on ? AppColors.v3AccentPrimary.withValues(alpha: 0.10) : Colors.transparent,
        borderRadius: BorderRadius.circular(7),
        child: InkWell(
          key: ValueKey('editor-pick-place-${place.id}'),
          borderRadius: BorderRadius.circular(7),
          onTap: on ? null : () => unawaited(_show(i)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                _placeGlyph(place, on),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _placeLabel(
                        place,
                        TextStyle(
                          fontSize: 13,
                          fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                          color: AppColors.v3TextPrimary,
                        ),
                      ),
                      if (place.id == 'current')
                        Text(
                          l10n.editorPickCurrentFile,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: AppColors.v3TextTertiary),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// A phone's places, across the top.
  Widget _placeChips(AppLocalizations l10n) {
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: widget.places.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final place = widget.places[i];
          final on = i == _place;
          return Material(
            color: on ? AppColors.v3AccentPrimary.withValues(alpha: 0.14) : AppColors.v3Background,
            shape: StadiumBorder(side: BorderSide(color: on ? AppColors.v3AccentPrimary : AppColors.v3BorderSubtle)),
            child: InkWell(
              key: ValueKey('editor-pick-place-${place.id}'),
              customBorder: const StadiumBorder(),
              onTap: on ? null : () => unawaited(_show(i)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _placeGlyph(place, on),
                    const SizedBox(width: 7),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 160),
                      child: _placeLabel(
                        place,
                        TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500, color: AppColors.v3TextPrimary),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _pathBar(AppLocalizations l10n) {
    final files = _files;
    final canGoUp = files != null && _folder.isNotEmpty && files.parentOf(_folder) != _folder;
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.v3BorderSubtle))),
      child: Row(
        children: [
          IconButton(
            key: const ValueKey('editor-pick-up'),
            tooltip: l10n.sftpUp,
            onPressed: canGoUp ? _up : null,
            icon: const Icon(LucideIcons.arrowUp, size: 16),
            visualDensity: VisualDensity.compact,
          ),
          const SizedBox(width: 2),
          Expanded(
            child: Semantics(label: l10n.editorPickPathHint, child: TextField(
              key: const ValueKey('editor-pick-path'),
              controller: _path,
              focusNode: _pathFocus,
              autocorrect: false,
              enableSuggestions: false,
              style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5),
              decoration: InputDecoration(
                isDense: true,
                hintText: l10n.editorPickPathHint,
                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                filled: true,
                fillColor: AppColors.v3Surface,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(7),
                  borderSide: BorderSide(color: AppColors.v3BorderSubtle),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(7),
                  borderSide: BorderSide(color: AppColors.v3BorderSubtle),
                ),
              ),
              onChanged: (_) {
                if (_pathError != null) setState(() => _pathError = null);
              },
              onSubmitted: (v) => unawaited(_goTo(v)),
            )),
          ),
          const SizedBox(width: 2),
          IconButton(
            key: const ValueKey('editor-pick-refresh'),
            tooltip: l10n.refresh,
            onPressed: files == null ? null : () => unawaited(_list(_folder)),
            icon: const Icon(LucideIcons.refreshCw, size: 15),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  Widget _body(AppLocalizations l10n, List<PaneFileEntry> rows, bool sheet) {
    if (_loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.4, color: AppColors.brandOrange),
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                _folder.isEmpty ? l10n.sftpLoading : l10n.sftpLoadingPath(_folder),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, fontFamily: 'JetBrainsMono', color: AppColors.v3TextSecondary),
              ),
            ),
          ],
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.alertCircle, size: 30, color: AppColors.v3Error),
              const SizedBox(height: 12),
              Text(
                _error!,
                key: const ValueKey('editor-pick-error'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: AppColors.v3TextPrimary),
              ),
              if (_folder.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  _folder,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, fontFamily: 'JetBrainsMono', color: AppColors.v3TextTertiary),
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                children: [
                  OutlinedButton.icon(
                    key: const ValueKey('editor-pick-retry'),
                    onPressed: _retry,
                    icon: const Icon(LucideIcons.refreshCw, size: 14),
                    label: Text(l10n.retry),
                  ),
                  if (_errorReport != null) CopyDetailsButton(detail: _errorReport!),
                ],
              ),
            ],
          ),
        ),
      );
    }
    if (rows.isEmpty) {
      return Center(
        child: Text(
          l10n.sftpEmptyDirectory,
          style: TextStyle(fontSize: 13, color: AppColors.v3TextTertiary),
        ),
      );
    }
    final ws = ref.watch(editorWorkspaceProvider);
    final open = {for (final d in ws.docs) d.source.identity};
    final place = _current!;
    final files = _files!;
    return Scrollbar(
      controller: _scroll,
      child: ListView.builder(
        controller: _scroll,
        itemExtent: sheet ? 52 : 34,
        itemCount: rows.length,
        itemBuilder: (context, i) {
          final e = rows[i];
          final inTab = !e.isDirectory && open.contains(place.sourceFor(files, e).identity);
          return _row(l10n, e, i, rows, sheet: sheet, inTab: inTab);
        },
      ),
    );
  }

  Widget _row(AppLocalizations l10n, PaneFileEntry e, int i, List<PaneFileEntry> rows,
      {required bool sheet, required bool inTab}) {
    final chosen = _isChosen(e);
    final glyph = e.isSymlink
        ? (icon: LucideIcons.link, color: AppColors.v3TextSecondary)
        : e.isDirectory
            ? (icon: LucideIcons.folder, color: AppColors.brandHi)
            : (icon: resolveSftpFileIcon(e.name).icon, color: resolveSftpFileIcon(e.name).color);
    final hidden = e.isHidden || e.isSystemHidden;
    final name = visibleCommand(e.name);
    final meta = TextStyle(fontSize: 11.5, fontFamily: 'JetBrainsMono', color: AppColors.v3TextTertiary);
    var ctrl = false;
    var shift = false;
    return Semantics(
      key: ValueKey('editor-pick-row-${e.name}'),
      container: true,
      button: true,
      selected: chosen,
      label: e.isDirectory ? '$name, ${l10n.a11yFileKindFolder}' : name,
      child: Material(
        color: chosen ? AppColors.brandOrange.withValues(alpha: 0.08) : Colors.transparent,
        child: InkWell(
          onTapDown: (_) {
            ctrl = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
            shift = HardwareKeyboard.instance.isShiftPressed;
          },
          onTap: () => unawaited(_tap(e, i, rows, ctrl: ctrl, shift: shift)),
          child: Opacity(
            opacity: hidden ? 0.6 : 1,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: sheet ? 8 : 6),
              child: Row(
                children: [
                  SizedBox(
                    width: sheet ? 44 : 32,
                    child: e.isDirectory
                        ? null
                        : Checkbox(
                            key: ValueKey('editor-pick-check-${e.name}'),
                            value: chosen,
                            visualDensity: sheet ? VisualDensity.standard : VisualDensity.compact,
                            materialTapTargetSize:
                                sheet ? MaterialTapTargetSize.padded : MaterialTapTargetSize.shrinkWrap,
                            onChanged: (_) {
                              _toggle(e);
                              _anchor = i;
                            },
                          ),
                  ),
                  Icon(glyph.icon, size: sheet ? 18 : 16, color: glyph.color),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: sheet ? 14 : 13,
                        color: e.isDirectory ? AppColors.v3TextPrimary : AppColors.onSurfaceVariant,
                        fontWeight: chosen ? FontWeight.w600 : FontWeight.w400,
                      ),
                    ),
                  ),
                  if (inTab) ...[
                    const SizedBox(width: 8),
                    Container(
                      key: ValueKey('editor-pick-in-tab-${e.name}'),
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppColors.v3Elevated,
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(color: AppColors.v3BorderSubtle),
                      ),
                      child: Text(l10n.editorPickInTab, style: TextStyle(fontSize: 10.5, color: AppColors.v3TextSecondary)),
                    ),
                  ],
                  if (!e.isDirectory) ...[
                    const SizedBox(width: 12),
                    SizedBox(
                      width: 72,
                      child: Text(formatByteSize(e.size), textAlign: TextAlign.right, style: meta),
                    ),
                  ],
                  if (!sheet) ...[
                    const SizedBox(width: 14),
                    SizedBox(
                      width: 132,
                      child: Text(
                        e.modifiedAt == null
                            ? ''
                            : DateFormat.yMMMd(l10n.localeName).add_Hm().formatPlain(e.modifiedAt!.toLocal()),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: meta,
                      ),
                    ),
                  ],
                  const SizedBox(width: 6),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
