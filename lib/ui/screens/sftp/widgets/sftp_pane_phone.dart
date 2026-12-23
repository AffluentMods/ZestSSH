part of 'sftp_pane.dart';

// The phone's one pane (5.2, [SftpPane.phone]): the same pane and the same
// actions, under a finger. A tap opens (a folder, a link's target, a file as a
// double click does on a computer); a long press starts selecting, with a box
// on every row and the selection's actions in a bar at the bottom; every row has
// a ... button for its own sheet of actions. No drag, no menu at a pointer, no
// columns.

/// The height of a row of the phone's pane: two lines, a finger's target.
const double kSftpPhoneRowHeight = 56;

extension _PhonePane on SftpPaneState {
  /// The phone's pane: its header, the list, and the selection's bar while
  /// something is selected (the system's Back ends the selection first).
  Widget _buildPhone(List<PaneFileEntry> visible) {
    final selecting = _selected.isNotEmpty;
    return PopScope(
      canPop: !selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _set(_selected.clear);
      },
      child: Container(
        color: AppColors.sftpPanel,
        child: Column(
          children: [
            _buildPhoneHeader(),
            Expanded(
              // A pull lists the folder again, the rows staying meanwhile.
              child: RefreshIndicator(
                key: const ValueKey('sftp-phone-refresh'),
                color: AppColors.brandOrange,
                onRefresh: () => _loadDirectory(record: false, forceFreeSpace: true, quiet: true),
                child: _buildPhoneBody(visible),
              ),
            ),
            if (selecting) _buildPhoneSelectionBar(visible),
          ],
        ),
      ),
    );
  }

  /// The head of the phone's pane: the place switcher with the folder's ...,
  /// the folder on one row, and the search, always there.
  Widget _buildPhoneHeader() {
    final l10n = AppLocalizations.of(context)!;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(6, 2, 4, 8),
      decoration: BoxDecoration(
        color: AppColors.sftpPanel,
        border: Border(bottom: BorderSide(color: AppColors.divider, width: 1)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: widget.phoneSourceSwitcher ?? const SizedBox(height: 48),
                ),
              ),
              IconButton(
                key: const ValueKey('sftp-phone-more'),
                tooltip: l10n.zestCommonMoreActions,
                icon: Icon(LucideIcons.moreVertical, size: 20, color: AppColors.textSecondary),
                onPressed: () => unawaited(_showPhoneFolderSheet()),
              ),
            ],
          ),
          Padding(padding: const EdgeInsetsDirectional.only(end: 4), child: _buildPhonePathBar()),
          const SizedBox(height: 6),
          Padding(padding: const EdgeInsetsDirectional.only(start: 2, end: 4), child: _buildPhoneSearch()),
          if (_notice != null || _pinSuggestion != null) _buildNoticeLine(),
        ],
      ),
    );
  }

  /// [text] cut at its start to fit [maxWidth] in [style] ("…/releases/2026"):
  /// the end of a path is what tells where one is.
  String _cutAtStart(String text, TextStyle style, double maxWidth) {
    final scaler = MediaQuery.textScalerOf(context);
    double widthOf(String t) {
      final painter = TextPainter(
        text: TextSpan(text: t, style: style),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final w = painter.width;
      painter.dispose();
      return w;
    }

    if (widthOf(text) <= maxWidth) return text;
    var lo = 0, hi = text.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (widthOf('…${text.substring(mid)}') <= maxWidth) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    return '…${text.substring(lo)}';
  }

  /// Starts typing a path in the folder's row.
  void _startPhonePathEdit() {
    _set(() {
      _pathEditing = true;
      _pathEditController.text = _path;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _pathEditFocus.requestFocus();
    });
  }

  /// The folder on one row: Up, then the path (cut at its start, never
  /// scrolled sideways); a tap on it lets a path be typed.
  Widget _buildPhonePathBar() {
    final l10n = AppLocalizations.of(context)!;
    final atTop = _path.isEmpty || widget.source.parentOf(_path) == _path;
    final shown = Redactable.path(_path).displayIn(ref);
    final style = TextStyle(fontSize: 13, fontFamily: 'JetBrainsMono', color: AppColors.onSurfaceVariant);
    final pill = BoxDecoration(
      color: AppColors.sftpSunken,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: AppColors.divider, width: 1),
    );
    return Row(
      children: [
        IconButton(
          key: const ValueKey('sftp-phone-up'),
          tooltip: l10n.sftpUp,
          icon: const Icon(LucideIcons.arrowUp, size: 18),
          onPressed: atTop ? null : () => unawaited(_navigateUp()),
        ),
        Expanded(
          child: _pathEditing
              ? Container(
                  height: 48,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  alignment: AlignmentDirectional.centerStart,
                  decoration: pill.copyWith(border: Border.all(color: AppColors.brandOrange.withValues(alpha: 0.4))),
                  child: _buildPathEditor(),
                )
              : Semantics(
                  button: true,
                  label: shown,
                  hint: l10n.sftpPhoneEditPath,
                  excludeSemantics: true,
                  onTap: _startPhonePathEdit,
                  child: InkWell(
                    key: const ValueKey('sftp-phone-path'),
                    borderRadius: BorderRadius.circular(10),
                    onTap: _startPhonePathEdit,
                    child: Container(
                      height: 48,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      alignment: AlignmentDirectional.centerStart,
                      decoration: pill,
                      child: LayoutBuilder(
                        builder: (context, box) => Text(
                          _cutAtStart(shown, style, box.maxWidth),
                          key: const ValueKey('sftp-phone-path-text'),
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.clip,
                          style: style,
                        ),
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  /// The search, always on screen: typing filters the folder; on a host the
  /// keyboard's Search looks through the folders under it too.
  Widget _buildPhoneSearch() {
    final l10n = AppLocalizations.of(context)!;
    final remote = widget.source is RemotePaneFileSource;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: AppColors.divider),
    );
    return SizedBox(
      height: 48,
      child: Semantics(label: l10n.sftpFilterFilesHint, child: TextField(
        key: const ValueKey('sftp-phone-search'),
        controller: _searchController,
        focusNode: _searchFocus,
        style: const TextStyle(fontSize: 14),
        textInputAction: remote ? TextInputAction.search : TextInputAction.done,
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: AppColors.sftpSunken,
          visualDensity: VisualDensity.standard,
          contentPadding: centredLinePadding(context, height: 48, fontSize: 14),
          prefixIcon: Icon(LucideIcons.search, size: 18, color: AppColors.textSecondary),
          hintText: remote ? l10n.sftpFilterRemoteHint(Redactable.path(_path).displayIn(ref)) : l10n.sftpFilterFilesHint,
          hintMaxLines: 1,
          hintStyle: TextStyle(fontSize: 13, color: AppColors.textSecondary, overflow: TextOverflow.ellipsis),
          suffixIcon: _searchQuery.isEmpty
              ? null
              : IconButton(
                  key: const ValueKey('sftp-phone-search-clear'),
                  tooltip: l10n.zestCommonClear,
                  icon: const Icon(LucideIcons.x, size: 18),
                  onPressed: () => _set(() {
                    _searchQuery = '';
                    _searchController.clear();
                  }),
                ),
          border: border,
          enabledBorder: border,
          focusedBorder: border.copyWith(borderSide: BorderSide(color: AppColors.brandOrange.withValues(alpha: 0.5))),
        ),
        onChanged: (v) => _set(() => _searchQuery = v),
        onSubmitted: (_) {
          if (remote) unawaited(_runRecursiveSearch());
        },
        onTapOutside: (_) => _searchFocus.unfocus(),
      )),
    );
  }

  /// A heading in the folder's sheet.
  Widget _phoneSheetHeading(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
        child: Text(text,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.textSecondary, letterSpacing: 0.3)),
      );

  /// The folder's sheet, the header's ...: Upload, New folder, New file,
  /// Refresh, a terminal here, Copy current path; then the sort, which hidden
  /// files show, and this place's bookmarks.
  Future<void> _showPhoneFolderSheet() async {
    final l10n = AppLocalizations.of(context)!;
    final upload = widget.onUploadHere;
    final terminal = widget.onOpenTerminalHere;
    final level = ref.read(sftpHiddenLevelProvider);
    final pinned = widget.pinnedPaths.contains(_path);
    String? sortNote(_SortColumn col) =>
        _sortBy == col ? (_sortAsc ? l10n.sftpPhoneSortAscending : l10n.sftpPhoneSortDescending) : null;
    final run = await showZestSheet<VoidCallback>(
      context: context,
      child: ZestSheetFrame(
        child: Column(
          key: const ValueKey('sftp-phone-folder-sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l10n.sftpPhoneThisFolder,
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: AppColors.onSurface)),
                  Text(Redactable.path(_path).displayIn(ref),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, fontFamily: 'JetBrainsMono', color: AppColors.textSecondary)),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  if (upload != null)
                    _phoneSheetTile('folder-upload', LucideIcons.upload, l10n.sftpUpload, () => upload(_path)),
                  _phoneSheetTile('folder-new-folder', LucideIcons.folderPlus, l10n.sftpNewFolderEllipsis,
                      () => unawaited(_runMkdir())),
                  _phoneSheetTile('folder-new-file', LucideIcons.filePlus, l10n.sftpNewFileEllipsis,
                      () => unawaited(_runNewFile())),
                  _phoneSheetTile('folder-refresh', LucideIcons.refreshCw, l10n.refresh,
                      () => unawaited(_loadDirectory(record: false, forceFreeSpace: true))),
                  if (terminal != null)
                    _phoneSheetTile('folder-terminal', LucideIcons.terminal, l10n.sftpOpenTerminalHere,
                        () => terminal(_path)),
                  _phoneSheetTile('folder-copy-path', LucideIcons.clipboardCopy, l10n.sftpCopyCurrentPath,
                      () => unawaited(_copyPathToClipboard(_path))),
                  _phoneSheetHeading(l10n.sftpPhoneSortBy),
                  for (final (col, label) in [
                    (_SortColumn.name, l10n.sftpColumnName),
                    (_SortColumn.size, l10n.sftpColumnSize),
                    (_SortColumn.modified, l10n.sftpColumnModified),
                  ])
                    _phoneSheetTile(
                      'sort-${col.name}',
                      _sortBy == col
                          ? (_sortAsc ? LucideIcons.arrowUpNarrowWide : LucideIcons.arrowDownWideNarrow)
                          : LucideIcons.arrowUpDown,
                      label,
                      () => _onHeaderTap(col),
                      checked: _sortBy == col,
                      subtitle: sortNote(col),
                    ),
                  _phoneSheetHeading(l10n.sftpPhoneHiddenFiles),
                  for (final (hide, label) in [
                    (SftpHiddenLevel.systemOnly, l10n.sftpHideSystemOnly),
                    (SftpHiddenLevel.hiddenAndSystem, l10n.sftpHideHiddenAndSystem),
                    (SftpHiddenLevel.none, l10n.sftpShowAllFiles),
                  ])
                    _phoneSheetTile(
                      'hidden-${hide.name}',
                      hide == SftpHiddenLevel.none ? LucideIcons.eye : LucideIcons.eyeOff,
                      label,
                      () => ref.read(sftpHiddenLevelProvider.notifier).setLevel(hide),
                      checked: level == hide,
                    ),
                  if (widget.onTogglePin != null || widget.phonePins.isNotEmpty) ...[
                    _phoneSheetHeading(l10n.sftpPhoneBookmarks),
                    if (widget.onTogglePin != null)
                      _phoneSheetTile(
                        'bookmark-toggle',
                        pinned ? LucideIcons.bookmarkMinus : LucideIcons.bookmarkPlus,
                        pinned ? l10n.sftpRemoveBookmark : l10n.sftpBookmarkThisFolder,
                        () => widget.onTogglePin!(_path),
                      ),
                    for (final (i, pin) in widget.phonePins.indexed)
                      _phoneSheetTile(
                        'pin-$i',
                        LucideIcons.bookmark,
                        Redactable.freeText(pin.label).displayIn(ref),
                        () => unawaited(_navigateTo(pin.path)),
                        checked: pin.path == _path,
                        subtitle: Redactable.path(pin.path).displayIn(ref),
                      ),
                  ],
                  if (widget.phoneTeamPins.isNotEmpty) ...[
                    _phoneSheetHeading(l10n.sftpTeamBookmarks),
                    for (final (i, pin) in widget.phoneTeamPins.indexed)
                      _phoneSheetTile(
                        'team-pin-$i',
                        LucideIcons.folder,
                        Redactable.freeText(pin.label).displayIn(ref),
                        () => unawaited(_navigateTo(pin.path)),
                        checked: pin.path == _path,
                        subtitle: Redactable.path(pin.path).displayIn(ref),
                      ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (run == null || !mounted) return;
    run();
  }

  /// The list, or what is there instead of one (loading, an error, nothing).
  Widget _buildPhoneBody(List<PaneFileEntry> visible) {
    final l10n = AppLocalizations.of(context)!;
    // What stands in for the list fills it, and scrolls (a pull refreshes).
    Widget filling(Widget child) => LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: box.maxHeight, minWidth: box.maxWidth),
              child: Center(child: child),
            ),
          ),
        );
    // (The first load's rows as shapes fill the list's place themselves.)
    if (_loading) return _buildLoadingState(phone: true);
    if (_error != null) return filling(_buildErrorState());
    if (visible.isEmpty) {
      return filling(_searchQuery.isNotEmpty
          ? ZestEmptyState(icon: LucideIcons.searchX, title: l10n.sftpNoFilesMatching(_searchQuery))
          : ZestEmptyState(icon: LucideIcons.folderOpen, title: l10n.sftpEmptyDirectory));
    }
    return ListView.builder(
      key: const ValueKey('sftp-phone-list'),
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: 8),
      itemCount: visible.length,
      itemExtent: kSftpPhoneRowHeight,
      itemBuilder: (context, i) => _buildPhoneRow(visible[i]),
    );
  }

  /// Selects [entry], or takes it out of the selection.
  void _togglePhoneSelected(PaneFileEntry entry) {
    haptic(ref, Haptic.selection);
    _set(() {
      if (!_selected.remove(entry.path)) _selected.add(entry.path);
    });
  }

  /// What a row's second line says: a file's size and date, a folder's date, a
  /// link's target.
  String _phoneRowMeta(PaneFileEntry entry) {
    final l10n = AppLocalizations.of(context)!;
    final brokenLink = entry.isSymlink && entry.linkTarget == null;
    if (brokenLink || (entry.permissions == null && entry.modifiedAt == null)) return l10n.sftpOverwriteNotReadable;
    if (entry.isSymlink) return l10n.sftpLinkTo(visibleCommand(entry.linkTarget!));
    final date = entry.modifiedAt == null ? '' : _timeFormat.dateTime(entry.modifiedAt!);
    if (entry.isDirectory) return date;
    return [if (entry.formattedSize.isNotEmpty) entry.formattedSize, if (date.isNotEmpty) date].join('  •  ');
  }

  /// One row: its icon (a box while selecting), its name over its size and
  /// date, and its ... button.
  Widget _buildPhoneRow(PaneFileEntry entry) {
    final l10n = AppLocalizations.of(context)!;
    final selecting = _selected.isNotEmpty;
    final selected = _selected.contains(entry.path);
    final glyph = _iconForEntry(entry);
    final meta = _phoneRowMeta(entry);
    final unreadable = meta == l10n.sftpOverwriteNotReadable;
    final hidden = entry.isHidden || entry.isSystemHidden;
    void open() => _onFileDoubleTap(entry);
    void toggle() => _togglePhoneSelected(entry);
    return Semantics(
      container: true,
      button: true,
      selected: selecting ? selected : null,
      label: _rowSentence(entry),
      excludeSemantics: true,
      onTap: selecting ? toggle : open,
      onLongPress: toggle,
      customSemanticsActions: {
        if (!selecting) CustomSemanticsAction(label: l10n.a11yRowMenu): () => unawaited(_showPhoneItemSheet(entry)),
      },
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey('sftp-phone-row-${entry.name}'),
          onTap: selecting ? toggle : open,
          onLongPress: toggle,
          child: Container(
            height: kSftpPhoneRowHeight,
            color: selected ? AppColors.brandOrange.withValues(alpha: 0.10) : null,
            padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
            child: Row(
              children: [
                SizedBox(
                  width: 32,
                  child: selecting
                      ? IgnorePointer(
                          child: Checkbox(
                            key: ValueKey('sftp-phone-row-check-${entry.name}'),
                            value: selected,
                            onChanged: (_) {},
                            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            visualDensity: VisualDensity.compact,
                          ),
                        )
                      : Icon(glyph.icon, size: 22, color: unreadable ? AppColors.onSurfaceDim : glyph.color),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Opacity(
                    opacity: hidden ? 0.55 : 1,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          visibleCommand(entry.name),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            color: _fileColor(entry.name, entry.isDirectory),
                            fontWeight: entry.isDirectory ? FontWeight.w500 : FontWeight.w400,
                          ),
                        ),
                        if (meta.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            meta,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: unreadable ? AppColors.onSurfaceDim : AppColors.textSecondary,
                              fontStyle: unreadable ? FontStyle.italic : FontStyle.normal,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (selecting)
                  const SizedBox(width: 48)
                else
                  IconButton(
                    key: ValueKey('sftp-phone-row-more-${entry.name}'),
                    tooltip: l10n.zestCommonMoreActions,
                    icon: Icon(LucideIcons.moreVertical, size: 18, color: AppColors.textSecondary),
                    onPressed: () => unawaited(_showPhoneItemSheet(entry)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// A row of one of the phone's sheets: closes it, then [run] runs. Greyed
  /// with [why] under it where it cannot be done.
  Widget _phoneSheetTile(String id, IconData icon, String label, VoidCallback? run,
      {String? why, bool danger = false, bool checked = false, String? subtitle}) {
    final color = run == null ? AppColors.onSurfaceDim : (danger ? AppColors.error : AppColors.onSurface);
    final note = why ?? subtitle;
    return Builder(
      builder: (context) => ListTile(
        key: ValueKey('sftp-phone-$id'),
        minTileHeight: 52,
        enabled: run != null,
        leading: Icon(icon, size: 20, color: danger && run != null ? AppColors.error : AppColors.textSecondary),
        title: Text(label, style: TextStyle(color: color, fontWeight: checked ? FontWeight.w600 : FontWeight.w400)),
        subtitle: note == null ? null : Text(note, style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
        trailing: checked ? Icon(LucideIcons.check, size: 18, color: AppColors.accentInk) : null,
        onTap: run == null ? null : () => Navigator.pop(context, run),
      ),
    );
  }

  /// A row's sheet: what the computer's menu of a row offers for it, and what
  /// a phone adds (Save, Share, Copy to).
  Future<void> _showPhoneItemSheet(PaneFileEntry entry) async {
    final l10n = AppLocalizations.of(context)!;
    final remote = widget.source is RemotePaneFileSource;
    final glyph = _iconForEntry(entry);
    final meta = _phoneRowMeta(entry);
    final openLabel = entry.isSymlink
        ? l10n.sftpFollowLink
        : (entry.isDirectory ? l10n.hostsHomeMenuOpen : l10n.sftpOpenInEditor);
    final openIcon = entry.isSymlink
        ? LucideIcons.externalLink
        : (entry.isDirectory ? LucideIcons.folderOpen : LucideIcons.fileEdit);
    final save = widget.onSaveToDevice;
    final share = widget.onShare;
    final copyTo = widget.onCopyTo;
    final run = await showZestSheet<VoidCallback>(
      context: context,
      child: ZestSheetFrame(
        child: Column(
          key: const ValueKey('sftp-phone-item-sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 8),
              child: Row(
                children: [
                  Icon(glyph.icon, size: 24, color: glyph.color),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(visibleCommand(entry.name),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AppColors.onSurface)),
                        if (meta.isNotEmpty)
                          Text(meta, style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  _phoneSheetTile('item-open', openIcon, openLabel, () => _onFileDoubleTap(entry)),
                  if (remote && !entry.isDirectory && !entry.isSymlink)
                    _phoneSheetTile('item-tail', LucideIcons.scrollText, l10n.sftpFollowLiveTail,
                        () => unawaited(_runLiveTail(entry))),
                  if (entry.isDirectory && widget.onOpenTerminalHere != null)
                    _phoneSheetTile('item-terminal', LucideIcons.terminal, l10n.sftpOpenTerminalHere,
                        () => widget.onOpenTerminalHere!(entry.path)),
                  if (save != null)
                    _phoneSheetTile('item-save', LucideIcons.download, l10n.sftpPhoneSaveToDevice,
                        () => unawaited(save([entry]))),
                  // Files only: a folder's row says why not.
                  if (share != null)
                    _phoneSheetTile('item-share', LucideIcons.share2, l10n.sftpPhoneShare,
                        entry.isDirectory ? null : () => unawaited(share([entry])),
                        why: entry.isDirectory ? l10n.sftpPhoneShareFilesOnly : null),
                  if (copyTo != null)
                    _phoneSheetTile('item-copy-to', LucideIcons.copy, l10n.sftpPhoneCopyTo,
                        () => unawaited(copyTo([entry]))),
                  _phoneSheetTile('item-rename', LucideIcons.pencil, l10n.sftpRenameEllipsis,
                      () => unawaited(_runRename(entry))),
                  // Windows has no Unix permissions: the dialog could change nothing.
                  if (!_windowsLocal)
                    _phoneSheetTile('item-permissions', LucideIcons.shield, l10n.sftpPermissionsEllipsis,
                        () => unawaited(_runChmod([entry]))),
                  _phoneSheetTile('item-copy-path', LucideIcons.clipboardCopy, l10n.sftpCopyPathAction,
                      () => unawaited(_copyPathToClipboard(entry.path))),
                  _phoneSheetTile('item-delete', LucideIcons.trash2, l10n.delete, () => unawaited(_runDelete([entry])),
                      danger: true),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (run == null || !mounted) return;
    run();
  }

  /// The bar at the bottom while selecting: how many, a way out, Select all,
  /// and what can be done with them.
  Widget _buildPhoneSelectionBar(List<PaneFileEntry> visible) {
    final l10n = AppLocalizations.of(context)!;
    final targets = _selectedEntries(visible);
    final allSelected = visible.every((e) => _selected.contains(e.path));
    final save = widget.onSaveToDevice;
    final share = widget.onShare;
    final copyTo = widget.onCopyTo;
    // Save and Copy to start from what is selected, which is then let go.
    VoidCallback startWith(Future<void> Function(List<PaneFileEntry>) run) => () {
          _set(_selected.clear);
          unawaited(run(targets));
        };
    Widget action(String id, IconData icon, String label, VoidCallback? onTap, {bool danger = false}) {
      final color = onTap == null ? AppColors.onSurfaceDim : (danger ? AppColors.error : AppColors.onSurface);
      return Expanded(
        child: Semantics(
          button: true,
          enabled: onTap != null,
          label: label,
          excludeSemantics: true,
          onTap: onTap,
          child: InkWell(
            key: ValueKey('sftp-phone-bar-$id'),
            borderRadius: BorderRadius.circular(10),
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 20, color: color),
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Text(label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 11.5, color: color)),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      key: const ValueKey('sftp-phone-selection-bar'),
      decoration: BoxDecoration(
        color: AppColors.v3Elevated,
        border: Border(top: BorderSide(color: AppColors.divider, width: 1)),
      ),
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              IconButton(
                key: const ValueKey('sftp-phone-select-close'),
                tooltip: l10n.bulkStopSelecting,
                icon: const Icon(LucideIcons.x, size: 20),
                onPressed: () => _set(_selected.clear),
              ),
              Expanded(
                child: Text(
                  l10n.hostBulkActionSelectedCount(targets.length),
                  key: const ValueKey('sftp-phone-select-count'),
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppColors.onSurface),
                ),
              ),
              TextButton(
                key: const ValueKey('sftp-phone-select-all'),
                onPressed: allSelected ? null : () => _set(() => _selected.addAll(visible.map((e) => e.path))),
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                child: Text(l10n.bulkSelectAllShown),
              ),
            ],
          ),
          Row(
            children: [
              if (save != null) action('save', LucideIcons.download, l10n.save, startWith(save)),
              // (The selection stays: a folder in it is refused, with why.)
              if (share != null) action('share', LucideIcons.share2, l10n.sftpPhoneShare, () => unawaited(share(targets))),
              if (copyTo != null) action('copy-to', LucideIcons.copy, l10n.sftpPhoneCopyTo, startWith(copyTo)),
              if (!_windowsLocal)
                action('permissions', LucideIcons.shield, l10n.sftpPropertyPermissions,
                    () => unawaited(_runChmod(targets))),
              action('delete', LucideIcons.trash2, l10n.delete, () => unawaited(_runDelete(targets)), danger: true),
            ],
          ),
        ],
      ),
    );
  }
}
