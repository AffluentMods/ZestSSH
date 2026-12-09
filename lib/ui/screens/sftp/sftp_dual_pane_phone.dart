part of 'sftp_dual_pane_screen.dart';

// The phone's file screen (5.2): one pane, the whole height, on the same engine
// as the two panes (the same sources, transfers, held deletes, sudo, questions).
// Where the screen is narrower than 600 and is not a computer's shell nor the
// dock beside a terminal (a phone; a tablet in split view). The two sides stay
// as they were: side 0 this device, side 1 a host; one of them is shown at a
// time, and the screen opens on the session's host (side 1) every time.

/// The width under which a phone or a tablet shows its files as one pane.
const double kSftpPhoneLayoutWidth = 600;

/// Whether the file screen, given [width] across, is the phone's one pane: below
/// [kSftpPhoneLayoutWidth], not the computer's shell, not the dock.
bool sftpPhoneLayoutFor({required double width, required bool docked}) =>
    !docked && !desktopShellInUse && width < kSftpPhoneLayoutWidth;

/// Where Save puts files on this device, for tests ([downloadSaveFolder] in
/// the app: Android's Download folder, the ZestSSH folder in Files on an
/// iPhone or iPad).
@visibleForTesting
Future<Directory> Function()? debugSftpSaveFolder;

/// The most Share hands to the system's share sheet at once: the files are
/// read whole into memory first, and a share sheet is no way to move more.
/// Save takes any size.
const int kSftpShareMaxBytes = 100 * 1024 * 1024;

/// How Share hands the files to the system, for tests
/// ([ConnectionShareService.shareFiles] in the app).
@visibleForTesting
Future<void> Function(Map<String, List<int>> files)? debugSftpShareFiles;

/// One place the phone's switcher offers: this device, or an open host.
class _PhonePlace {
  const _PhonePlace({
    required this.key,
    required this.label,
    required this.icon,
    this.dot,
    required this.current,
    required this.choose,
  });

  final String key;
  final String label;
  final IconData icon;
  final Color? dot;
  final bool current;
  final VoidCallback choose;
}

extension _PhoneLayout on _SftpDualPaneScreenState {
  /// The phone's screen: the side shown, then Activity as a bar.
  Widget _buildPhoneLayout() {
    final side = _phoneSide;
    final shown = _sideOf(side);
    final pane = _buildPane(
      side: side,
      desc: shown.desc,
      fs: shown.fs,
      key: shown.key,
      onSourceChanged: side == 0 ? _onLeftSourceChanged : _onRightSourceChanged,
      onConnectRequested: () => _onConnectRequested(side),
      onClose: side == 1 ? widget.onClose : null,
      phone: true,
    );
    return Column(
      key: const ValueKey('sftp-phone-layout'),
      children: [
        Expanded(
          // A host that went away has its placeholder; the switcher stays over it,
          // so another place can still be chosen.
          child: shown.desc is DisconnectedPaneSource
              ? Column(children: [
                  Padding(padding: const EdgeInsets.fromLTRB(8, 6, 8, 6), child: _phoneSourceSwitcher()),
                  Expanded(child: pane),
                ])
              : pane,
        ),
        // Activity as one line at the bottom, clear of the system's bars.
        SafeArea(top: false, child: _phoneActivityBar()),
      ],
    );
  }

  /// The phone's Activity: one bar, what runs and how far it is, which opens
  /// the whole queue in a sheet. Watches the transfers itself, so a progress
  /// tick rebuilds the bar alone.
  Widget _phoneActivityBar() {
    return Consumer(builder: (context, ref, _) {
      final l10n = AppLocalizations.of(context)!;
      final status = transferActivityStatus(l10n, ref.watch(sftpTransfersProvider));
      final running = status.total > 0 && !status.allDone;
      return Semantics(
        button: true,
        label: '${l10n.sftpActivityTitle}, ${status.line}',
        excludeSemantics: true,
        onTap: _openPhoneActivity,
        child: Material(
          color: AppColors.surfaceDark,
          child: InkWell(
            key: const ValueKey('sftp-phone-activity'),
            onTap: _openPhoneActivity,
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
              decoration: BoxDecoration(border: Border(top: BorderSide(color: AppColors.divider, width: 1))),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    children: [
                      Icon(LucideIcons.activity,
                          size: 16, color: running ? AppColors.brandOrange : AppColors.textSecondary),
                      const SizedBox(width: 8),
                      Text(l10n.sftpActivityTitle,
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.onSurface)),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          status.line,
                          key: const ValueKey('sftp-phone-activity-line'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
                        ),
                      ),
                      Icon(LucideIcons.chevronUp, size: 16, color: AppColors.textSecondary),
                    ],
                  ),
                  if (running) ...[
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        key: const ValueKey('sftp-phone-activity-progress'),
                        value: status.progress,
                        minHeight: 3,
                        color: AppColors.brandOrange,
                        backgroundColor: AppColors.surfaceLight,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    });
  }

  /// The whole Activity queue in a sheet, its list open: cancel, retry, Undo
  /// a held delete, clear, as the computer's panel.
  void _openPhoneActivity() {
    unawaited(showZestSheet<void>(
      context: context,
      child: ZestSheetFrame(
        child: _buildActivityPanel(key: const ValueKey('sftp-phone-activity-sheet'), initiallyExpanded: true),
      ),
    ));
  }

  /// The label, icon and status dot of what [desc] shows, as the rail's header
  /// draws it: green while its session is connected.
  ({String label, IconData icon, Color? dot}) _phonePlaceLook(SftpPaneSource desc) {
    final l10n = AppLocalizations.of(context)!;
    switch (desc) {
      case LocalPaneSource():
        return (label: thisComputerName(l10n), icon: LucideIcons.smartphone, dot: null);
      case RemotePaneSource(:final sessionId, :final hostLabel):
        return (label: Redactable.host(hostLabel).displayIn(ref), icon: _kPhoneHostFallback, dot: _phoneDot(sessionId));
      case FtpsPaneSource(:final sessionId, :final hostLabel):
        return (label: Redactable.host(hostLabel).displayIn(ref), icon: _kPhoneHostFallback, dot: _phoneDot(sessionId));
      case DisconnectedPaneSource():
        return (label: _disconnectedLabel(desc), icon: LucideIcons.serverOff, dot: AppColors.v3Error);
    }
  }

  /// A host's status dot: green while its session is connected (or its host is
  /// seen online), red when its host is seen offline, grey otherwise.
  Color _phoneDot(String sessionId) {
    final session = ref.watch(activeSessionsProvider)[sessionId];
    final connId = session?.connectionId;
    final health = connId == null ? null : ref.watch(connectionHealthProvider)[connId];
    if (session?.status == SessionStatus.connected || health?.status == ConnectionHealth.online) {
      return AppColors.v3Success;
    }
    return health?.status == ConnectionHealth.offline ? AppColors.v3Error : AppColors.v3TextTertiary;
  }

  /// The switcher at the head of the phone's pane: where the files shown are
  /// (the host with its status dot, or this device); a tap offers the others.
  Widget _phoneSourceSwitcher() {
    final look = _phonePlaceLook(_sideOf(_phoneSide).desc);
    final l10n = AppLocalizations.of(context)!;
    return Semantics(
      button: true,
      label: look.label,
      hint: l10n.sftpPhoneFilesOn,
      excludeSemantics: true,
      child: InkWell(
        key: const ValueKey('sftp-phone-source'),
        borderRadius: BorderRadius.circular(10),
        onTap: () => unawaited(_openPhoneSourceSheet()),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                _PhonePlaceIcon(icon: look.icon, dot: look.dot, sessionId: _phoneSessionOf(_sideOf(_phoneSide).desc)),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    look.label,
                    key: const ValueKey('sftp-phone-source-label'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AppColors.onSurface),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(LucideIcons.chevronDown, size: 16, color: AppColors.textSecondary),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The session ids the phone's two sides show (a host's), so a host is
  /// offered once.
  String? _phoneSessionOf(SftpPaneSource desc) => switch (desc) {
        RemotePaneSource(:final sessionId) => sessionId,
        FtpsPaneSource(:final sessionId) => sessionId,
        _ => null,
      };

  /// The places the switcher offers, in its order: the host of side 1, this
  /// device, the host of side 0 where it is one (a screen opened on two
  /// hosts), and every other open host.
  List<_PhonePlace> _phonePlaces() {
    final places = <_PhonePlace>[];
    final right = _rightSource;
    final left = _leftSource;
    final seen = <String>{};
    if (right is! LocalPaneSource) {
      final look = _phonePlaceLook(right);
      final sid = _phoneSessionOf(right);
      if (sid != null) seen.add(sid);
      places.add(_PhonePlace(
        key: sid ?? 'right',
        label: look.label,
        icon: look.icon,
        dot: look.dot,
        current: _phoneSide == 1,
        choose: () => _phoneShowSide(1),
      ));
    }
    final device = _phonePlaceLook(const LocalPaneSource());
    places.add(_PhonePlace(
      key: 'local',
      label: device.label,
      icon: device.icon,
      current: _phoneSide == 0 && left is LocalPaneSource || _phoneSide == 1 && right is LocalPaneSource,
      choose: _phoneShowLocal,
    ));
    final leftSid = _phoneSessionOf(left);
    if (leftSid != null && seen.add(leftSid)) {
      final look = _phonePlaceLook(left);
      places.add(_PhonePlace(
        key: leftSid,
        label: look.label,
        icon: look.icon,
        dot: look.dot,
        current: _phoneSide == 0,
        choose: () => _phoneShowSide(0),
      ));
    }
    for (final e in ref.read(activeSftpSessionEntriesProvider)) {
      if (!seen.add(e.sessionId)) continue;
      places.add(_PhonePlace(
        key: e.sessionId,
        label: Redactable.host(e.label).displayIn(ref),
        icon: _kPhoneHostFallback,
        dot: _phoneDot(e.sessionId),
        current: false,
        choose: () => _phoneShowHost(e),
      ));
    }
    return places;
  }

  /// The sheet of places: a tap shows that place, at the folder it was last at.
  Future<void> _openPhoneSourceSheet() async {
    final l10n = AppLocalizations.of(context)!;
    final places = _phonePlaces();
    final chosen = await showZestSheet<VoidCallback>(
      context: context,
      child: ZestSheetFrame(
        child: Column(
          key: const ValueKey('sftp-phone-source-sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _PhoneSheetTitle(l10n.sftpPhoneFilesOn),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final place in places)
                    Builder(
                      builder: (context) => ListTile(
                        key: ValueKey('sftp-phone-place-${place.key}'),
                        minTileHeight: 52,
                        leading: _PhonePlaceIcon(icon: place.icon, dot: place.dot, sessionId: place.key == 'local' ? null : place.key),
                        title: Text(place.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: AppColors.onSurface, fontWeight: place.current ? FontWeight.w600 : null)),
                        trailing: place.current ? Icon(LucideIcons.check, size: 18, color: AppColors.accentInk) : null,
                        selected: place.current,
                        onTap: () => Navigator.pop(context, place.choose),
                      ),
                    ),
                  Builder(
                    builder: (context) => ListTile(
                      key: const ValueKey('sftp-phone-place-connect'),
                      minTileHeight: 52,
                      leading: Icon(LucideIcons.plugZap, color: AppColors.textSecondary),
                      title: Text(l10n.sftpConnectToHost, style: TextStyle(color: AppColors.onSurface)),
                      onTap: () => Navigator.pop(context, () {
                        _setPhoneSide(1);
                        unawaited(_onConnectRequested(1));
                      }),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    chosen();
  }

  /// Shows [side] as it is.
  void _phoneShowSide(int side) {
    if (_phoneSide == side) return;
    _setPhoneSide(side);
  }

  /// Shows this device: side 0, made this device first where it was a host.
  void _phoneShowLocal() {
    if (_phoneSide == 1 && _rightSource is LocalPaneSource) return;
    if (_leftSource is! LocalPaneSource) _onLeftSourceChanged(const LocalPaneSource());
    _setPhoneSide(0);
  }

  /// What a message calls [folder], where Save put files: Downloads for
  /// Android's, the ZestSSH folder in Files on an iPhone or iPad (which shows
  /// no paths), else the folder itself.
  String _savePlaceName(AppLocalizations l10n, String folder) {
    if (folder == androidDownloadFolder) return l10n.sftpPlaceDownloads;
    if (defaultTargetPlatform == TargetPlatform.iOS) return l10n.sftpPlaceIosFiles;
    return Redactable.path(folder).displayIn(ref);
  }

  /// Save (the phone's): [entries] of [side], files and folders, go into this
  /// device's downloads ([downloadSaveFolder]) as a drop of them there would,
  /// with the same questions about files already there, the same Activity and
  /// sudo; then where they went is said. Not the system's folder picker, which
  /// Android's scoped storage and the iOS sandbox make unreliable.
  Future<void> _saveToDevice(int side, List<PaneFileEntry> entries) async {
    if (entries.isEmpty) return;
    final l10n = AppLocalizations.of(context)!;
    final Directory folder;
    try {
      folder = await (debugSftpSaveFolder ?? downloadSaveFolder)();
    } catch (e) {
      if (mounted) showTopSnackBar(context, sftpErrorMessage(e, op: SftpOp.download), isError: true, details: '$e');
      return;
    }
    if (!mounted) return;
    final operationId = await _onInterPaneDrop(
      PaneDragPayload(paneSide: side, entries: entries),
      side == 0 ? 1 : 0,
      folder.path,
      to: _thisDevice(),
    );
    if (operationId == null || !mounted) return;
    final saved = ref
        .read(sftpTransfersProvider)
        .where((t) => t.operationId == operationId && t.status == TransferStatus.completed)
        .length;
    if (saved == 0) return;
    showTopSnackBar(context, l10n.sftpPhoneSavedTo(saved, _savePlaceName(l10n, folder.path)), isSuccess: true);
  }

  /// Share (the phone's): [entries] of [side], files only and at most
  /// [kSftpShareMaxBytes] together, are read and handed to the system's share
  /// sheet ([ConnectionShareService.shareFiles], which deletes its copies once
  /// the sheet has closed). A folder, or too much, is refused with why.
  Future<void> _shareEntries(int side, List<PaneFileEntry> entries) async {
    if (entries.isEmpty) return;
    final l10n = AppLocalizations.of(context)!;
    if (entries.any((e) => e.isDirectory)) {
      showTopSnackBar(context, l10n.sftpPhoneShareFilesOnly, isWarning: true);
      return;
    }
    final total = entries.fold<int>(0, (sum, e) => sum + e.size);
    if (total > kSftpShareMaxBytes) {
      showTopSnackBar(context, l10n.sftpPhoneShareTooBig(formatByteSize(total), formatByteSize(kSftpShareMaxBytes)),
          isWarning: true);
      return;
    }
    final fs = _sideOf(side).fs;
    final files = <String, List<int>>{};
    final close = showZestBusy(context, label: l10n.sftpPhonePreparingShare);
    try {
      for (final e in entries) {
        files[_safeChild(e.name)] = await fs.readBytes(e.path, maxBytes: kSftpShareMaxBytes);
      }
    } catch (e) {
      close();
      if (mounted) {
        showTopSnackBar(context, sftpErrorMessage(e, op: SftpOp.download), isError: true, details: '$e');
      }
      return;
    }
    close();
    if (!mounted) return;
    try {
      await (debugSftpShareFiles ?? (files) => ConnectionShareService.shareFiles(files))(files);
    } catch (e) {
      if (mounted) showTopSnackBar(context, sftpErrorMessage(e), isError: true, details: '$e');
    }
  }

  /// Copy to... (the phone's): [entries] of [side] go to another place, this
  /// device or another open host (never the one they are on), picked in a
  /// sheet; a question then names that place and has its folder to copy into,
  /// filled in with the folder last open there (or its home), which can be
  /// changed. The copy is a drop's (_onInterPaneDrop with both ends given), so
  /// its questions, Activity and sudo are the same. No folder browser: the
  /// system's pickers are not reliable on Android and iOS for a host's folders.
  Future<void> _copyToPicked(int side, List<PaneFileEntry> entries) async {
    if (entries.isEmpty) return;
    final l10n = AppLocalizations.of(context)!;
    final from = _sideOf(side);
    final other = _sideOf(side == 0 ? 1 : 0);
    final seen = <String>{?_phoneSessionOf(from.desc)};
    final places = <({String key, String label, IconData icon, Color? dot, SftpPaneSource desc})>[];
    if (from.desc is! LocalPaneSource) {
      final look = _phonePlaceLook(const LocalPaneSource());
      places.add((key: 'local', label: look.label, icon: look.icon, dot: null, desc: const LocalPaneSource()));
    }
    for (final desc in [
      other.desc,
      for (final e in ref.read(activeSftpSessionEntriesProvider))
        RemotePaneSource(sessionId: e.sessionId, hostLabel: e.label, service: e.service),
    ]) {
      final sid = _phoneSessionOf(desc);
      if (sid == null || !seen.add(sid)) continue;
      final look = _phonePlaceLook(desc);
      places.add((key: sid, label: look.label, icon: look.icon, dot: look.dot, desc: desc));
    }
    if (places.isEmpty) {
      showTopSnackBar(context, l10n.sftpPhoneCopyToNowhere, isWarning: true);
      return;
    }
    final chosen = await showZestSheet<({String key, String label, IconData icon, Color? dot, SftpPaneSource desc})>(
      context: context,
      child: ZestSheetFrame(
        child: Column(
          key: const ValueKey('sftp-phone-copy-sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _PhoneSheetTitle(l10n.sftpPhoneCopyTo),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final place in places)
                    Builder(
                      builder: (context) => ListTile(
                        key: ValueKey('sftp-phone-copy-dest-${place.key}'),
                        minTileHeight: 52,
                        leading: _PhonePlaceIcon(icon: place.icon, dot: place.dot, sessionId: place.key == 'local' ? null : place.key),
                        title: Text(place.label,
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: AppColors.onSurface)),
                        onTap: () => Navigator.pop(context, place),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    // Its files as the change of a pane's source makes them.
    final destFs = _fileSourceFor(chosen.desc);
    var folder = _phoneFolders[destFs.sourceId];
    if (folder == null) {
      try {
        folder = await destFs.homeDirectory();
      } catch (_) {
        folder = '';
      }
    }
    if (!mounted) return;
    final into = await showZestInputDialog(
      context: context,
      title: l10n.sftpCopyItems(entries.length),
      subtitle: l10n.sftpPhoneCopyToHost(chosen.label),
      icon: LucideIcons.copy,
      fieldLabel: l10n.sftpPhoneCopyToFolder,
      initialValue: folder,
      confirmLabel: l10n.copy,
      selectOnFocus: ZestFieldSelect.end,
      validator: (v) => v.trim().isEmpty ? l10n.sftpPhoneCopyToFolder : null,
    );
    final destPath = into?.trim() ?? '';
    if (destPath.isEmpty || !mounted) return;
    // The pane showing that place, if one does, is refreshed when it lands.
    final GlobalKey<SftpPaneState> key = _phoneSessionOf(other.desc) == chosen.key ||
            (chosen.desc is LocalPaneSource && other.desc is LocalPaneSource)
        ? other.key
        : GlobalKey<SftpPaneState>();
    await _onInterPaneDrop(
      PaneDragPayload(paneSide: side, entries: entries),
      side == 0 ? 1 : 0,
      destPath,
      from: from,
      to: (desc: chosen.desc, fs: destFs, key: key),
    );
  }

  /// Shows another open host on side 1, through the change of source every
  /// pane uses (held deletes of the host left are made first).
  void _phoneShowHost(SftpSessionEntry entry) {
    _onRightSourceChanged(RemotePaneSource(
      sessionId: entry.sessionId,
      hostLabel: entry.label,
      service: entry.service,
    ));
    _setPhoneSide(1);
  }
}

/// A host's icon where its session has no saved host to draw (a quick connect).
const _kPhoneHostFallback = LucideIcons.server;

/// A place's icon, with its status dot where it is a host: the host's own icon
/// (as on its card) where the session is of a saved host.
class _PhonePlaceIcon extends ConsumerWidget {
  const _PhonePlaceIcon({required this.icon, this.dot, this.sessionId});

  final IconData icon;
  final Color? dot;

  /// The session of a host place, for its saved host's own icon.
  final String? sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hostId = sessionId == null ? null : ref.watch(activeSessionsProvider)[sessionId]?.connectionId;
    final host = hostId == null ? null : ref.watch(hostsByIdProvider)[hostId];
    return SizedBox(
      width: 24,
      height: 24,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Center(
            child: host != null
                ? HostGlyph(host: host.connection, group: host.group, size: 20)
                : Icon(icon, size: 20, color: AppColors.textSecondary),
          ),
          if (dot != null)
            Positioned(
              right: -1,
              bottom: -1,
              child: Container(
                key: const ValueKey('sftp-phone-place-dot'),
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: dot,
                  shape: BoxShape.circle,
                  border: Border.all(color: AppColors.v3Elevated, width: 1.5),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The title of one of the phone's sheets.
class _PhoneSheetTitle extends StatelessWidget {
  const _PhoneSheetTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 6),
      child: Text(text, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: AppColors.onSurface)),
    );
  }
}
