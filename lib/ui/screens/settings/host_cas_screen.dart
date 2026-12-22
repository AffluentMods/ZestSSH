import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/host_cas/host_ca_patterns.dart';
import 'package:zestssh/features/host_cas/host_cas.dart';
import 'package:zestssh/features/orchards/record/orchard_record.dart' show CrateSwitches, FixedRoles;
import 'package:zestssh/features/orchards/sync/crate_placement.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/redactable.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/widgets/redacted_text.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/ui/widgets/zest_empty_state.dart';
import 'package:zestssh/ui/widgets/zest_select.dart';
import 'package:zestssh/utils/platform_utils.dart';

/// Settings > Host certificate authorities (5.0): the trusted OpenSSH host
/// certificate authorities of the space on screen ([HostCas]). In a team
/// each is in a vault, and only owners and admins add or change them.
class HostCasScreen extends ConsumerStatefulWidget {
  const HostCasScreen({super.key});

  @override
  ConsumerState<HostCasScreen> createState() => _HostCasScreenState();
}

class _HostCasScreenState extends ConsumerState<HostCasScreen> {
  // Read once for each database (the space on screen), not at every build.
  AppDatabase? _db;
  late Future<_TeamAccess> _access;
  late Stream<List<HostCaRow>> _rows;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final db = ref.watch(databaseProvider);
    if (!identical(db, _db)) {
      _db = db;
      _access = _TeamAccess.of(db);
      _rows = HostCas(db).watchAll();
    }
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text(l10n.hostCasTitle),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: FutureBuilder<_TeamAccess>(
        future: _access,
        builder: (context, access) {
          final team = access.data;
          if (team == null) return const Center(child: CircularProgressIndicator());
          return StreamBuilder<List<HostCaRow>>(
            stream: _rows,
            builder: (context, snapshot) {
              final rows = snapshot.data;
              if (rows == null) return const Center(child: CircularProgressIndicator());
              final mayChange = team.mayChange;
              return ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                children: [
                  ZestCallout(
                    db.isOrchard ? l10n.hostCasIntroTeam : l10n.hostCasIntro,
                    icon: LucideIcons.badgeCheck,
                  ),
                  if (db.isOrchard && !team.ownerOrAdmin) ...[
                    const SizedBox(height: 8),
                    Text(l10n.hostCasOwnersOnly,
                        key: const ValueKey('host-cas-owners-only'),
                        style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
                  ],
                  const SizedBox(height: 12),
                  if (mayChange)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: FilledButton.icon(
                        key: const ValueKey('host-cas-add'),
                        onPressed: () => HostCaForm.show(context, db: db, vaults: team.vaults),
                        icon: const Icon(LucideIcons.plus, size: 16),
                        label: Text(l10n.hostCasAdd),
                      ),
                    ),
                  if (rows.isEmpty)
                    ZestEmptyState(
                      icon: LucideIcons.badgeCheck,
                      title: l10n.hostCasEmptyTitle,
                      message: l10n.hostCasEmptyBody,
                    )
                  else
                    for (final row in rows)
                      _HostCaTile(
                        row: row,
                        db: db,
                        vaultNames: team.names,
                        mayChange: mayChange && (!db.isOrchard || team.vaults.isNotEmpty),
                      ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

/// What this account may do with a space's authorities: in the Tree
/// anything; in a team, an owner or an admin adds and changes them in the
/// vaults they may edit.
class _TeamAccess {
  const _TeamAccess({required this.ownerOrAdmin, required this.vaults, required this.names});

  final bool ownerOrAdmin;

  /// The vaults this account may write an authority in, by id.
  final List<String> vaults;

  /// Every vault's name, by id.
  final Map<String, String> names;

  bool get mayChange => ownerOrAdmin;

  static Future<_TeamAccess> of(AppDatabase db) async {
    if (!db.isOrchard) return const _TeamAccess(ownerOrAdmin: true, vaults: [], names: {});
    final info = await db.customSelect('SELECT role FROM orchard_info WHERE id = 1').getSingleOrNull();
    final role = info?.read<String>('role');
    final ownerOrAdmin = role == FixedRoles.owner || role == FixedRoles.admin;
    final rows = await db.customSelect('SELECT crate_id, name FROM orchard_crates ORDER BY crate_id').get();
    final names = {for (final r in rows) r.read<String>('crate_id'): r.read<String?>('name') ?? ''};
    final placement = CratePlacement(db);
    final vaults = <String>[
      if (ownerOrAdmin)
        for (final id in names.keys)
          if ((await placement.switchesOf(id)).contains(CrateSwitches.edit)) id,
    ];
    return _TeamAccess(ownerOrAdmin: ownerOrAdmin, vaults: vaults, names: names);
  }
}

class _HostCaTile extends ConsumerWidget {
  const _HostCaTile({required this.row, required this.db, required this.vaultNames, required this.mayChange});

  final HostCaRow row;
  final AppDatabase db;
  final Map<String, String> vaultNames;
  final bool mayChange;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final key = HostCaKey.tryParse(row.publicKey);
    final fingerprint = key == null ? row.publicKey : Redactable.fingerprint(key.fingerprint).displayIn(ref);
    final patterns = [
      for (final p in splitHostCaPatterns(row.patterns)) Redactable.address(p).displayIn(ref),
    ].join(', ');
    final cas = HostCas(db);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: ListTile(
        key: ValueKey('host-ca-${row.id}'),
        contentPadding: EdgeInsets.zero,
        leading: Icon(row.removed ? LucideIcons.badgeX : LucideIcons.badgeCheck,
            color: row.removed ? AppColors.textSecondary : AppColors.accentInk),
        title: Row(
          children: [
            Flexible(child: Text(Redactable.keyName(row.name).displayIn(ref), overflow: TextOverflow.ellipsis)),
            if (row.removed) ...[
              const SizedBox(width: 8),
              Text(l10n.hostCasRemovedBadge,
                  key: ValueKey('host-ca-removed-${row.id}'),
                  style: TextStyle(fontSize: 11, color: AppColors.sftpWarn, fontWeight: FontWeight.w600)),
            ],
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(patterns, style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12)),
            Text(fingerprint,
                style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11, color: AppColors.textSecondary)),
            if (db.isOrchard)
              FutureBuilder<String?>(
                future: cas.crateOf(row.id),
                builder: (context, crate) => crate.data == null
                    ? const SizedBox.shrink()
                    : Text(l10n.hostCasInVault(Redactable.host(vaultNames[crate.data] ?? '').displayIn(ref)),
                        style: TextStyle(fontSize: 11, color: AppColors.textSecondary)),
              ),
          ],
        ),
        isThreeLine: true,
        trailing: !mayChange
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    key: ValueKey('host-ca-edit-${row.id}'),
                    tooltip: l10n.edit,
                    icon: const Icon(LucideIcons.pencil, size: 18),
                    onPressed: () => HostCaForm.show(context, db: db, vaults: const [], editing: row),
                  ),
                  if (!row.removed)
                    IconButton(
                      key: ValueKey('host-ca-remove-${row.id}'),
                      tooltip: l10n.commonRemove,
                      icon: Icon(LucideIcons.ban, size: 18, color: AppColors.error),
                      onPressed: () async {
                        final yes = await ZestConfirmDialog.show(
                          context,
                          tone: ZestDialogTone.destructive,
                          title: l10n.hostCasRemoveTitle,
                          body: l10n.hostCasRemoveBody,
                          confirmLabel: l10n.commonRemove,
                        );
                        if (yes == true && context.mounted) await _run(context, () => cas.setRemoved(row.id, true));
                      },
                    )
                  else ...[
                    IconButton(
                      key: ValueKey('host-ca-trust-again-${row.id}'),
                      tooltip: l10n.hostCasTrustAgain,
                      icon: const Icon(LucideIcons.rotateCcw, size: 18),
                      onPressed: () => _run(context, () => cas.setRemoved(row.id, false)),
                    ),
                    IconButton(
                      key: ValueKey('host-ca-delete-${row.id}'),
                      tooltip: l10n.delete,
                      icon: Icon(LucideIcons.trash2, size: 18, color: AppColors.error),
                      onPressed: () async {
                        final yes = await ZestConfirmDialog.show(
                          context,
                          tone: ZestDialogTone.destructive,
                          title: l10n.hostCasDeleteTitle,
                          body: l10n.hostCasDeleteBody,
                          confirmLabel: l10n.delete,
                        );
                        if (yes == true && context.mounted) await _run(context, () => cas.delete(row.id));
                      },
                    ),
                  ],
                ],
              ),
      ),
    );
  }

  static Future<void> _run(BuildContext context, Future<void> Function() change) async {
    final l10n = AppLocalizations.of(context)!;
    try {
      await change();
    } catch (e) {
      if (context.mounted) showTopSnackBar(context, l10n.hostCasNotSaved, isError: true, details: '$e');
    }
  }
}

/// The form that adds a trusted host certificate authority, or changes the
/// name and hosts of one ([editing]).
class HostCaForm extends StatefulWidget {
  const HostCaForm({super.key, required this.db, required this.vaults, this.editing});

  final AppDatabase db;

  /// In a team, the vaults this account may put an authority in.
  final List<String> vaults;
  final HostCaRow? editing;

  static Future<void> show(BuildContext context,
          {required AppDatabase db, required List<String> vaults, HostCaRow? editing}) =>
      showZestModal<void>(
        context: context,
        size: ZestModalSize.standard,
        child: HostCaForm(db: db, vaults: vaults, editing: editing),
      );

  @override
  State<HostCaForm> createState() => _HostCaFormState();
}

class _HostCaFormState extends State<HostCaForm> {
  final _name = TextEditingController();
  final _key = TextEditingController();
  final _patterns = TextEditingController();
  String? _vault;
  String? _keyError;
  String? _patternsError;
  String? _formError;
  bool _busy = false;
  Map<String, String> _vaultNames = const {};

  @override
  void initState() {
    super.initState();
    final editing = widget.editing;
    if (editing != null) {
      _name.text = editing.name;
      _key.text = editing.publicKey;
      _patterns.text = splitHostCaPatterns(editing.patterns).join(', ');
    }
    if (widget.vaults.isNotEmpty) {
      _vault = widget.vaults.first;
      _loadVaultNames();
    }
  }

  Future<void> _loadVaultNames() async {
    final rows = await widget.db.customSelect('SELECT crate_id, name FROM orchard_crates').get();
    final picked = await CratePlacement(widget.db).defaultCrate();
    if (!mounted) return;
    setState(() {
      _vaultNames = {for (final r in rows) r.read<String>('crate_id'): r.read<String?>('name') ?? ''};
      if (picked != null && widget.vaults.contains(picked)) _vault = picked;
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _key.dispose();
    _patterns.dispose();
    super.dispose();
  }

  String? _patternsProblem(AppLocalizations l10n) => switch (hostCaPatternsProblem(_patterns.text)) {
        null => null,
        HostCaPatternsProblem.empty => l10n.hostCasPatternsEmpty,
        HostCaPatternsProblem.blank => l10n.hostCasPatternsBlank,
        HostCaPatternsProblem.onlyNegated => l10n.hostCasPatternsOnlyNegated,
      };

  /// Reads the key field; a known_hosts line fills the hosts where they are
  /// empty.
  HostCaKey? _readKey(AppLocalizations l10n) {
    try {
      final key = HostCaKey.parse(_key.text);
      _keyError = null;
      final patterns = key.patterns;
      if (patterns != null && _patterns.text.trim().isEmpty) {
        _patterns.text = splitHostCaPatterns(patterns).join(', ');
      }
      return key;
    } on HostCaKeyRefused catch (e) {
      _keyError = e.problem == HostCaKeyProblem.notTaken ? l10n.hostCasKeyNotTaken : l10n.hostCasKeyNotAKey;
      return null;
    }
  }

  Future<void> _pickFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.any,
      withData: true,
      allowMultiple: false,
      initialDirectory: defaultSshPickerDirectory(),
    );
    final bytes = result?.files.firstOrNull?.bytes;
    if (bytes == null || !mounted) return;
    setState(() {
      _key.text = utf8.decode(bytes, allowMalformed: true).trim();
      _readKey(AppLocalizations.of(context)!);
    });
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context)!;
    final editing = widget.editing;
    final key = editing == null ? _readKey(l10n) : null;
    final patternsProblem = _patternsProblem(l10n);
    setState(() {
      _patternsError = patternsProblem;
      _formError = null;
    });
    if ((editing == null && key == null) || patternsProblem != null) return;
    if (editing == null && widget.db.isOrchard && _vault == null) {
      setState(() => _formError = l10n.hostCasNoVault);
      return;
    }
    final name = _name.text.trim().isEmpty ? (key?.fingerprint ?? editing!.name) : _name.text.trim();
    setState(() => _busy = true);
    try {
      final cas = HostCas(widget.db);
      if (editing == null) {
        await cas.add(name: name, key: key!, patterns: _patterns.text, crateId: _vault);
      } else {
        await cas.edit(editing.id, name: name, patterns: _patterns.text);
      }
      if (mounted) Navigator.of(context).pop();
    } on HostCaAlreadyListed catch (e) {
      if (mounted) setState(() => _formError = l10n.hostCasAlreadyListed(e.name));
    } catch (e) {
      if (mounted) showTopSnackBar(context, l10n.hostCasNotSaved, isError: true, details: '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final editing = widget.editing;
    return ZestDialogShell(
      tone: ZestDialogTone.info,
      icon: LucideIcons.badgeCheck,
      title: editing == null ? l10n.hostCasAddTitle : l10n.hostCasEditTitle,
      maxWidth: 600,
      tertiaryAction: editing == null ? (label: l10n.hostCasOpenFile, onPressed: _busy ? null : _pickFile) : null,
      secondaryAction: (label: l10n.cancel, onPressed: _busy ? null : () => Navigator.of(context).pop()),
      primaryAction: (label: l10n.save, icon: LucideIcons.check, onPressed: _busy ? null : _save),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ZestTextField(
            key: const ValueKey('host-ca-name'),
            controller: _name,
            label: l10n.hostCasNameLabel,
            hintText: l10n.hostCasNameHint,
            maxLength: 100,
          ),
          const SizedBox(height: 12),
          ZestTextField(
            key: const ValueKey('host-ca-key'),
            controller: _key,
            label: l10n.hostCasKeyLabel,
            hintText: l10n.hostCasKeyHint,
            autofocus: false,
            literal: true,
            readOnly: editing != null,
            minLines: editing == null ? 3 : 2,
            maxLines: editing == null ? 5 : 2,
            errorText: _keyError,
            inputFormatters: [LengthLimitingTextInputFormatter(16 * 1024)],
            onChanged: editing == null ? (_) => setState(() => _keyError = null) : null,
          ),
          const SizedBox(height: 12),
          ZestTextField(
            key: const ValueKey('host-ca-patterns'),
            controller: _patterns,
            label: l10n.hostCasPatternsLabel,
            hintText: l10n.hostCasPatternsHint,
            helperText: l10n.hostCasPatternsHelp,
            autofocus: false,
            literal: true,
            errorText: _patternsError,
            onChanged: (_) => setState(() => _patternsError = null),
          ),
          if (editing == null && widget.db.isOrchard) ...[
            const SizedBox(height: 12),
            if (widget.vaults.isEmpty)
              Text(l10n.hostCasNoVault, style: TextStyle(color: AppColors.error, fontSize: 12))
            else
              ZestSelect<String>(
                key: const ValueKey('host-ca-vault'),
                semanticLabel: l10n.hostCasVaultLabel,
                value: _vault,
                items: [for (final id in widget.vaults) ZestSelectItem(id, _vaultNames[id] ?? '')],
                onChanged: (v) => setState(() => _vault = v),
              ),
          ],
          if (_formError != null) ...[
            const SizedBox(height: 12),
            Text(_formError!, key: const ValueKey('host-ca-form-error'), style: TextStyle(color: AppColors.error, fontSize: 12)),
          ],
        ],
      ),
    );
  }
}
