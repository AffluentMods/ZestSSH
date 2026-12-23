import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/database/daos/connections_dao.dart' show ConnectionWithDetails;
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/cloud_import/cloud_import_writer.dart' show CloudImportOutcome;
import 'package:zestssh/features/cloud_import/putty_sessions.dart';
import 'package:zestssh/features/cloud_import/ui/import_hosts_entry.dart' show showCloudImportOutcome;
import 'package:zestssh/features/cloud_import/ui/import_pick_list.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/copy_details_button.dart';
import 'package:zestssh/ui/widgets/redacted_text.dart';
import 'package:zestssh/ui/widgets/responsive_scaffold.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_select.dart';
import 'package:zestssh/ui/widgets/zest_status.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/host_address.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/ui/widgets/zest_tick.dart';

/// Whether PuTTY's saved sessions can be imported here, as on Windows. Null
/// in the app (the system it runs on decides).
@visibleForTesting
bool? debugPuttyImportHere;

/// Whether this device can import PuTTY's saved sessions: they are kept in
/// Windows' registry. Elsewhere nothing offers it (a computer's palette did,
/// and its page said it was for Windows alone).
bool get puttyImportHere => debugPuttyImportHere ?? Platform.isWindows;

/// Opens the import of PuTTY's saved sessions as a dialog, and says what it
/// did once it closes.
Future<void> showPuttyImport(BuildContext context, {List<PuttySession>? debugSessions}) async {
  final result = await showZestModal<PuttyImported>(
    context: context,
    size: ZestModalSize.standard,
    barrierDismissible: false,
    child: PuttyImportDialog(debugSessions: debugSessions),
  );
  if (result == null || !context.mounted) return;
  _sayImported(context, result);
}

/// What an import of PuTTY's sessions did: how many hosts were made, and
/// each that failed with the kind of error that stopped it.
typedef PuttyImported = ({int added, List<({String name, String error})> failures});

void _sayImported(BuildContext context, PuttyImported result) {
  final l10n = AppLocalizations.of(context)!;
  if (result.failures.isEmpty) {
    showTopSnackBar(context, l10n.puttyImportImportedSessions(result.added), isSuccess: result.added > 0);
    return;
  }
  // Which failed and why, with the details to copy.
  showCloudImportOutcome(
    context,
    'PuTTY',
    CloudImportOutcome()
      ..added = result.added
      ..failures.addAll(result.failures),
  );
}

/// The route's page for PuTTY's import (`/import/putty`): the same dialog,
/// over the page. Elsewhere than Windows it says the import is for Windows.
class PuttyImportScreen extends StatelessWidget {
  const PuttyImportScreen({super.key, this.debugSessions});

  /// Stands in for the registry in tests.
  @visibleForTesting
  final List<PuttySession>? debugSessions;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    if (!Platform.isWindows && debugSessions == null) {
      return ResponsiveScaffold(
        title: l10n.settingsImportPuttySessions,
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(LucideIcons.info, size: 48, color: AppColors.textSecondary),
                const SizedBox(height: 16),
                Text(
                  l10n.puttyImportWindowsOnly,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 16),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Scaffold(
      backgroundColor: AppColors.background,
      body: Center(
        child: PuttyImportDialog(
          debugSessions: debugSessions,
          onDone: (result) {
            Navigator.of(context).maybePop();
            _sayImported(context, result);
          },
        ),
      ),
    );
  }
}

/// Where the hosts go: no group, the group named for PuTTY (made on import
/// where it is not there yet), or a group already here.
const _kNoGroup = '';
const _kNewGroup = '+new';

/// PuTTY's saved sessions to import: each with how it signs in, the ones here
/// already (the same address, port and user) marked and left unticked, and
/// Compatibility mode ticked for the ones whose settings call for old
/// algorithms; then the group they go into.
class PuttyImportDialog extends ConsumerStatefulWidget {
  const PuttyImportDialog({super.key, this.debugSessions, this.onDone});

  /// Stands in for the registry in tests.
  @visibleForTesting
  final List<PuttySession>? debugSessions;

  /// Told what was imported; null: the dialog closes with it.
  final void Function(PuttyImported result)? onDone;

  @override
  ConsumerState<PuttyImportDialog> createState() => _PuttyImportDialogState();
}

class _PuttyImportDialogState extends ConsumerState<PuttyImportDialog> {
  var _loading = true;
  var _importing = false;

  /// Why the sessions could not be read, with its details to copy.
  String? _error;
  String? _errorDetail;

  var _sessions = const <PuttySession>[];

  /// The saved host each session is already, by index (null: new).
  var _here = const <ConnectionWithDetails?>[];
  final _ticked = <int>{};

  /// Compatibility mode for each session, by index.
  final _compat = <int, bool>{};

  var _showNew = true;
  var _showHere = true;

  var _groups = const <ConnectionGroup>[];
  String _group = _kNewGroup;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final sessions = widget.debugSessions ?? await readPuttyRegistrySessions();
      final saved = await ref.read(connectionsDaoProvider).watchAllWithDetails().first;
      final groups = await ref.read(connectionGroupsDaoProvider).watchAll().first;
      if (!mounted) return;
      final l10n = AppLocalizations.of(context)!;
      final here = [for (final s in sessions) puttySessionHere(s, saved)];
      // Into the group named for PuTTY: the one made by an earlier import
      // where there is one.
      final named = groups.where((g) => g.name == l10n.puttyImpGroupName).firstOrNull;
      setState(() {
        _sessions = sessions;
        _here = here;
        _groups = groups;
        _group = named?.id ?? _kNewGroup;
        _ticked
          ..clear()
          ..addAll([for (var i = 0; i < sessions.length; i++) if (here[i] == null) i]);
        _compat
          ..clear()
          ..addAll({for (var i = 0; i < sessions.length; i++) i: sessions[i].oldServer});
        _loading = false;
      });
    } catch (e) {
      AppLogger.error('PuTTY sessions could not be read: ${errorKind(e)}');
      if (!mounted) return;
      setState(() {
        _error = AppLocalizations.of(context)!.puttyImportScanFailed;
        _errorDetail = errorKind(e);
        _loading = false;
      });
    }
  }

  List<int> get _fresh => [for (var i = 0; i < _sessions.length; i++) if (_here[i] == null) i];

  Future<void> _import() async {
    if (_importing || _ticked.isEmpty) return;
    final l10n = AppLocalizations.of(context)!;
    setState(() => _importing = true);
    try {
      String? groupId = _group == _kNoGroup ? null : _group;
      if (_group == _kNewGroup) groupId = await ref.read(groupCrudProvider).create(name: l10n.puttyImpGroupName);
      final result = await importPuttySessions(
        connections: ref.read(connectionCrudProvider),
        identities: ref.read(identityCrudProvider),
        chosen: [
          for (final i in _ticked.toList()..sort()) (session: _sessions[i], compatibility: _compat[i] ?? false),
        ],
        identityLabel: l10n.sshConfigImportImportedIdentityLabel,
        groupId: groupId,
      );
      if (!mounted) return;
      final done = widget.onDone;
      if (done != null) {
        done(result);
      } else {
        Navigator.of(context).pop(result);
      }
    } catch (e) {
      AppLogger.error('PuTTY import failed: ${errorKind(e)}');
      if (!mounted) return;
      setState(() {
        _importing = false;
        _error = l10n.puttyImportScanFailed;
        _errorDetail = errorKind(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final ready = !_loading && _error == null && _sessions.isNotEmpty;
    return PopScope(
      canPop: !_importing,
      child: ZestDialogShell(
        maxWidth: 760,
        tone: ZestDialogTone.info,
        icon: LucideIcons.download,
        title: l10n.puttyImpTitle,
        subtitle: _loading || _sessions.isEmpty ? null : l10n.puttyImpFound(_sessions.length),
        canClose: !_importing,
        onClose: widget.onDone == null ? null : () => Navigator.of(context).maybePop(),
        body: _body(l10n),
        footerLeading: ready
            ? Text(l10n.puttyImpFooter,
                key: const ValueKey('putty-footer'),
                style: TextStyle(fontSize: 12.5, height: 1.45, color: ZestTokens.textTertiary))
            : null,
        secondaryAction: (
          label: l10n.cancel,
          onPressed: _importing ? null : () => Navigator.of(context).maybePop(),
        ),
        primaryAction: ready
            ? (
                label: l10n.cloudImpImportN(_ticked.length),
                icon: LucideIcons.download,
                onPressed: _ticked.isEmpty || _importing ? null : _import,
              )
            : null,
        primaryKey: const ValueKey('putty-import'),
      ),
    );
  }

  Widget _body(AppLocalizations l10n) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 40),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_error case final error?) {
      return Column(
        key: const ValueKey('putty-error'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ZestCallout(error, icon: LucideIcons.alertCircle),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (_errorDetail case final detail?) CopyDetailsButton(detail: detail, label: l10n.desktopShellCopyDetails),
              TextButton(onPressed: _load, child: Text(l10n.retry)),
            ],
          ),
        ],
      );
    }
    if (_sessions.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Text(l10n.puttyImportNoSessionsFound,
            key: const ValueKey('putty-none'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13.5, color: ZestTokens.textSecondary)),
      );
    }
    final fresh = _fresh;
    final hereCount = _sessions.length - fresh.length;
    final shown = [
      for (var i = 0; i < _sessions.length; i++)
        if (_here[i] == null ? _showNew : _showHere) i,
    ];
    // New hosts first, then the ones here already, each in the order PuTTY
    // keeps them.
    shown.sort((a, b) {
      final ha = _here[a] == null ? 0 : 1, hb = _here[b] == null ? 0 : 1;
      return ha != hb ? ha - hb : a - b;
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ImportSelectAllBar(
          ticked: _ticked.length,
          tickable: fresh.length,
          label: l10n.puttyImpSelected(_ticked.length),
          onAll: _importing
              ? null
              : (on) => setState(() {
                    if (on) {
                      _ticked.addAll(fresh);
                    } else {
                      _ticked.clear();
                    }
                  }),
          chips: [
            ImportFilterChip(
              key: const ValueKey('putty-chip-new'),
              label: l10n.importPickNewCount(fresh.length),
              selected: _showNew,
              onTap: () => setState(() => _showNew = !_showNew),
            ),
            if (hereCount > 0)
              ImportFilterChip(
                key: const ValueKey('putty-chip-here'),
                label: l10n.importPickHereCount(hereCount),
                selected: _showHere,
                onTap: () => setState(() => _showHere = !_showHere),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Container(
          decoration: BoxDecoration(border: Border(top: BorderSide(color: ZestTokens.borderSubtle, width: 0.5))),
          constraints: const BoxConstraints(maxHeight: 360),
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: shown.length,
            itemBuilder: (context, n) => _row(l10n, shown[n], last: n == shown.length - 1),
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Text(l10n.puttyImpInto, style: TextStyle(fontSize: 13, color: ZestTokens.textSecondary)),
            const SizedBox(width: 10),
            ZestSelect<String>(
              key: const ValueKey('putty-group'),
              width: 320,
              value: _group,
              onChanged: _importing ? null : (v) => setState(() => _group = v),
              items: [
                if (!_groups.any((g) => g.name == l10n.puttyImpGroupName))
                  ZestSelectItem(_kNewGroup, l10n.puttyImpGroupNew(l10n.puttyImpGroupName), icon: LucideIcons.folderPlus),
                for (final g in _groups)
                  ZestSelectItem(g.id, l10n.puttyImpGroupNamed(Redactable.group(g.name).displayIn(ref)), icon: LucideIcons.folder),
                ZestSelectItem(_kNoGroup, l10n.puttyImpNoGroup, icon: LucideIcons.folderMinus),
              ],
            ),
          ],
        ),
      ],
    );
  }

  Widget _row(AppLocalizations l10n, int i, {required bool last}) {
    final s = _sessions[i];
    final here = _here[i];
    final address = s.port == (s.protocol == 'telnet' ? 23 : 22) ? s.host : hostWithPort(s.host, s.port);
    final userAt = s.user.isEmpty ? '' : '${Redactable.username(s.user).displayIn(ref)}@';
    final subtitle = Text(
      '$userAt${Redactable.address(address).displayIn(ref)}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: ZestTokens.textTertiary),
    );
    final title = RedactedText(
      Redactable.host(s.name),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: ZestTokens.textPrimary),
    );
    final leading = Icon(LucideIcons.terminal, size: 16, color: ZestTokens.textTertiary);
    if (here != null) {
      return ImportPickRow(
        key: ValueKey('putty-row-$i'),
        ticked: false,
        onChanged: null,
        divider: !last,
        leading: leading,
        title: title,
        subtitle: subtitle,
        trailing: [
          Text(
            l10n.puttyImpHereAs(Redactable.host(here.connection.label).displayIn(ref)),
            key: ValueKey('putty-here-$i'),
            style: TextStyle(fontSize: 12.5, color: ZestTokens.textTertiary),
          ),
        ],
      );
    }
    final file = Redactable.path(s.keyFileName ?? '').displayIn(ref);
    final (tag, warn, tip) = switch (s.signIn) {
      PuttySignIn.password => (l10n.puttyImpPassword, false, null),
      PuttySignIn.keyFound => (l10n.puttyImpKeyFound(file), false, null),
      PuttySignIn.keyLocked => (l10n.puttyImpKeyLocked(file), true, l10n.puttyImpKeyLockedTip),
      // The path it was looked for at, its middle left out where it is long
      // (all of it in the tooltip), so that "not found" is always seen.
      PuttySignIn.keyMissing => (
          l10n.puttyImpKeyMissing(Redactable.path(shortKeyPath(s.keyFile ?? '')).displayIn(ref)),
          true,
          Redactable.path(s.keyFile ?? '').displayIn(ref),
        ),
      PuttySignIn.keyAway => (l10n.puttyImpKeyAway(file), true, l10n.puttyImpKeyAwayTip),
    };
    final ticked = _ticked.contains(i);
    return ImportPickRow(
      key: ValueKey('putty-row-$i'),
      ticked: ticked,
      divider: !last,
      onChanged: _importing ? null : (on) => setState(() => on ? _ticked.add(i) : _ticked.remove(i)),
      leading: leading,
      title: title,
      subtitle: s.oldServer
          ? Row(
              children: [
                Flexible(child: subtitle),
                const SizedBox(width: 10),
                _CompatToggle(
                  key: ValueKey('putty-compat-$i'),
                  on: _compat[i] ?? false,
                  label: l10n.puttyImpCompat,
                  onChanged: _importing ? null : (v) => setState(() => _compat[i] = v),
                ),
              ],
            )
          : subtitle,
      trailing: [
        ImportPickTag(tag, key: ValueKey('putty-signin-$i'), warn: warn, tooltip: tip),
        if (s.oldServer)
          Tooltip(
            message: l10n.puttyImpOldServerTip,
            child: ZestStatusPill(
              key: ValueKey('putty-old-$i'),
              kind: ZestStatusKind.warning,
              label: l10n.puttyImpOldServer,
            ),
          )
        else
          ZestStatusPill(kind: ZestStatusKind.healthy, label: l10n.cloudImpStNew),
      ],
    );
  }
}

/// [path] short enough for a row: its drive or first folder and its last two
/// parts, the folders between them left out (`C:\…\keys\nas.ppk`).
@visibleForTesting
String shortKeyPath(String path) {
  if (path.length <= 24) return path;
  final sep = path.contains(r'\') ? r'\' : '/';
  final parts = path.split(sep);
  if (parts.length <= 3) return path;
  return [parts.first, '\u2026', ...parts.sublist(parts.length - 2)].join(sep);
}

/// Compatibility mode for one host of the import: a small box and its name,
/// ticked where the host's PuTTY settings call for older algorithms.
class _CompatToggle extends StatelessWidget {
  const _CompatToggle({super.key, required this.on, required this.label, required this.onChanged});

  final bool on;
  final String label;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final color = on ? ZestTokens.statusWarning : ZestTokens.textTertiary;
    return Semantics(
      checked: on,
      label: label,
      excludeSemantics: true,
      onTap: onChanged == null ? null : () => onChanged!(!on),
      child: InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: onChanged == null ? null : () => onChanged!(!on),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ZestTick(on: on, size: 14, fill: ZestTokens.statusWarning),
              const SizedBox(width: 4),
              Text(label, style: TextStyle(fontSize: 11.5, color: color)),
            ],
          ),
        ),
      ),
    );
  }
}
