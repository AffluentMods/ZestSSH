import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/sign_in_username.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/services/connection_share_service.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/widgets/file_saved_dialog.dart';
import 'package:zestssh/ui/widgets/recording_reveal_gate.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';

/// Output format for an exported Ansible inventory file.
enum AnsibleInventoryFormat { yaml, ini }

/// Default file names offered when saving or sharing an Ansible inventory.
const ansibleYamlFileName = 'zestssh_inventory.yml';
const ansibleIniFileName = 'zestssh_inventory.ini';

class _ExportHost {
  const _ExportHost({
    required this.alias,
    required this.host,
    required this.port,
    this.user,
    this.group,
  });

  final String alias;
  final String host;
  final int port;
  final String? user;
  final String? group;
}

/// Sanitizes an inventory host alias or group name so it is valid in both
/// Ansible INI and YAML inventories without whitespace or control characters.
String _sanitizeInventoryName(String raw, {required String fallback}) {
  final buf = StringBuffer();
  for (var i = 0; i < raw.length; i++) {
    final c = raw.codeUnitAt(i);
    final safe = (c >= 0x41 && c <= 0x5A) || // A-Z
        (c >= 0x61 && c <= 0x7A) || // a-z
        (c >= 0x30 && c <= 0x39) || // 0-9
        c == 0x5F || // _
        c == 0x2D || // -
        c == 0x2E; // .
    if (safe) {
      buf.writeCharCode(c);
    } else if (c == 0x20 || c == 0x2F || c == 0x5C) {
      buf.write('_');
    }
  }
  var out = buf.toString().replaceAll(RegExp(r'_+'), '_');
  out = out.replaceAll(RegExp(r'^_+|_+$'), '');
  if (out.isEmpty || out.startsWith('-')) {
    final fb = fallback.trim().replaceAll(RegExp(r'[\s\[\]:=#]+'), '_');
    return fb.isEmpty ? 'host' : fb;
  }
  return out;
}

String _sanitizeGroupName(String raw) {
  final name = _sanitizeInventoryName(raw, fallback: 'group');
  final lower = name.toLowerCase();
  if (lower == 'all' || lower == 'ungrouped') return '${name}_group';
  return name;
}

/// Prepares [connections] for export using only non-secret fields
/// (`ansible_host`, `ansible_port`, `ansible_user`). Never reads secrets.
List<_ExportHost> _prepareHosts(
  List<Connection> connections,
  List<ConnectionGroup> groups,
  List<Identity> identities,
) {
  final groupById = <String, String>{
    for (final g in groups) g.id: _sanitizeGroupName(g.name),
  };
  final userByIdentityId = <String, String>{
    for (final i in identities)
      if (i.username.trim().isNotEmpty) i.id: i.username.trim(),
  };

  final usedAliases = <String>{};
  final out = <_ExportHost>[];

  for (final conn in connections) {
    final host = conn.host.trim();
    if (host.isEmpty || conn.protocol == 'local') continue;
    final baseAlias = _sanitizeInventoryName(conn.label, fallback: host);
    var alias = baseAlias;
    var suffix = 2;
    while (!usedAliases.add(alias.toLowerCase())) {
      alias = '${baseAlias}_$suffix';
      suffix++;
    }
    // The user the host signs in as: its own user name (5.4) where it has
    // one, else its key's.
    final user = hostUsernameOf(conn) ?? (conn.identityId == null ? null : userByIdentityId[conn.identityId!]);
    final group = conn.groupId == null ? null : groupById[conn.groupId!];
    out.add(_ExportHost(
      alias: alias,
      host: host,
      port: conn.port,
      user: user,
      group: group,
    ));
  }
  return out;
}

final _yamlPlainSafe = RegExp(r'^[A-Za-z0-9._/@+\-]+$');
const _yamlReservedWords = {'true', 'false', 'yes', 'no', 'on', 'off', 'null', '~'};

String _yamlScalar(String value) {
  final clean = value.replaceAll(RegExp(r'[\r\n\u0000-\u001f]'), '');
  final lower = clean.toLowerCase();
  final safe = clean.isNotEmpty &&
      _yamlPlainSafe.hasMatch(clean) &&
      !_yamlReservedWords.contains(lower) &&
      !clean.startsWith('-') &&
      int.tryParse(clean) == null;
  if (safe) return clean;
  return "'${clean.replaceAll("'", "''")}'";
}

String _iniValue(String value) {
  final clean = value.replaceAll(RegExp(r'[\r\n\u0000-\u001f]'), '');
  if (clean.isNotEmpty && !RegExp(r'''[\s#;='"]''').hasMatch(clean)) return clean;
  return "'${clean.replaceAll("'", r"\'")}'";
}

/// Builds an Ansible YAML inventory from [connections], [groups], and
/// [identities], exporting only `ansible_host`, `ansible_port`, and
/// `ansible_user` (never passwords, keys, or other secrets).
String buildAnsibleYaml(
  List<Connection> connections,
  List<ConnectionGroup> groups,
  List<Identity> identities,
  DateTime at,
) {
  final prepared = _prepareHosts(connections, groups, identities);
  final ungrouped = <_ExportHost>[];
  final byGroup = <String, List<_ExportHost>>{};
  for (final h in prepared) {
    if (h.group == null) {
      ungrouped.add(h);
    } else {
      byGroup.putIfAbsent(h.group!, () => []).add(h);
    }
  }

  final buf = StringBuffer()
    ..writeln('# Exported from ZestSSH')
    ..writeln('# ${at.toIso8601String()}')
    ..writeln('all:');

  void writeHost(_ExportHost h, String indent) {
    buf.writeln('$indent${h.alias}:');
    buf.writeln('$indent  ansible_host: ${_yamlScalar(h.host)}');
    if (h.port != 22) {
      buf.writeln('$indent  ansible_port: ${h.port}');
    }
    if (h.user != null && h.user!.isNotEmpty) {
      buf.writeln('$indent  ansible_user: ${_yamlScalar(h.user!)}');
    }
  }

  if (ungrouped.isNotEmpty) {
    buf.writeln('  hosts:');
    for (final h in ungrouped) {
      writeHost(h, '    ');
    }
  }
  if (byGroup.isNotEmpty) {
    buf.writeln('  children:');
    for (final entry in byGroup.entries) {
      buf.writeln('    ${entry.key}:');
      buf.writeln('      hosts:');
      for (final h in entry.value) {
        writeHost(h, '        ');
      }
    }
  }
  return buf.toString();
}

/// Builds an Ansible INI inventory from [connections], [groups], and
/// [identities], exporting only `ansible_host`, `ansible_port`, and
/// `ansible_user` (never passwords, keys, or other secrets).
String buildAnsibleIni(
  List<Connection> connections,
  List<ConnectionGroup> groups,
  List<Identity> identities,
  DateTime at,
) {
  final prepared = _prepareHosts(connections, groups, identities);
  final ungrouped = <_ExportHost>[];
  final byGroup = <String, List<_ExportHost>>{};
  for (final h in prepared) {
    if (h.group == null) {
      ungrouped.add(h);
    } else {
      byGroup.putIfAbsent(h.group!, () => []).add(h);
    }
  }

  final buf = StringBuffer()
    ..writeln('# Exported from ZestSSH')
    ..writeln('# ${at.toIso8601String()}')
    ..writeln();

  String hostLine(_ExportHost h) {
    final parts = <String>[
      h.alias,
      'ansible_host=${_iniValue(h.host)}',
      if (h.port != 22) 'ansible_port=${h.port}',
      if (h.user != null && h.user!.isNotEmpty) 'ansible_user=${_iniValue(h.user!)}',
    ];
    return parts.join(' ');
  }

  for (final h in ungrouped) {
    buf.writeln(hostLine(h));
  }
  if (ungrouped.isNotEmpty && byGroup.isNotEmpty) buf.writeln();

  var firstGroup = true;
  for (final entry in byGroup.entries) {
    if (!firstGroup) buf.writeln();
    firstGroup = false;
    buf.writeln('[${entry.key}]');
    for (final h in entry.value) {
      buf.writeln(hostLine(h));
    }
  }
  return buf.toString();
}

/// Builds an Ansible inventory in the chosen [format].
String buildAnsibleInventory(
  List<Connection> connections,
  List<ConnectionGroup> groups,
  List<Identity> identities,
  DateTime at, {
  AnsibleInventoryFormat format = AnsibleInventoryFormat.yaml,
}) =>
    switch (format) {
      AnsibleInventoryFormat.yaml => buildAnsibleYaml(connections, groups, identities, at),
      AnsibleInventoryFormat.ini => buildAnsibleIni(connections, groups, identities, at),
    };

/// Asks whether to export YAML (default) or INI.
Future<AnsibleInventoryFormat?> showAnsibleFormatPicker(BuildContext context) {
  return ZestDialogShell.showModal<AnsibleInventoryFormat>(
    context,
    size: ZestModalSize.compact,
    tone: ZestDialogTone.info,
    icon: LucideIcons.fileCode,
    title: AppLocalizations.of(context)!.ansibleExportDialogTitle,
    body: const _AnsibleFormatPickerBody(),
  );
}

class _AnsibleFormatPickerBody extends StatefulWidget {
  const _AnsibleFormatPickerBody();

  @override
  State<_AnsibleFormatPickerBody> createState() => _AnsibleFormatPickerBodyState();
}

class _AnsibleFormatPickerBodyState extends State<_AnsibleFormatPickerBody> {
  AnsibleInventoryFormat _format = AnsibleInventoryFormat.yaml;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          l10n.ansibleExportDialogNote,
          style: TextStyle(fontSize: 12.5, height: 1.45, color: ZestTokens.textSecondary),
        ),
        const SizedBox(height: 12),
        RadioGroup<AnsibleInventoryFormat>(
          groupValue: _format,
          onChanged: (v) {
            if (v != null) setState(() => _format = v);
          },
          child: Column(
            children: [
              RadioListTile<AnsibleInventoryFormat>(
                key: const ValueKey('ansible-export-format-yaml'),
                value: AnsibleInventoryFormat.yaml,
                title: Text(l10n.ansibleExportFormatYaml, style: const TextStyle(fontSize: 13.5)),
                contentPadding: EdgeInsets.zero,
                dense: true,
              ),
              RadioListTile<AnsibleInventoryFormat>(
                key: const ValueKey('ansible-export-format-ini'),
                value: AnsibleInventoryFormat.ini,
                title: Text(l10n.ansibleExportFormatIni, style: const TextStyle(fontSize: 13.5)),
                contentPadding: EdgeInsets.zero,
                dense: true,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10n.cancel),
            ),
            const SizedBox(width: 8),
            FilledButton(
              key: const ValueKey('ansible-export-confirm'),
              onPressed: () => Navigator.of(context).pop(_format),
              child: Text(l10n.accountExportAction),
            ),
          ],
        ),
      ],
    );
  }
}

/// Exports the Tree's saved hosts and groups as an Ansible inventory (YAML or
/// INI) with `ansible_host`, `ansible_port`, and `ansible_user` only (never
/// secrets). An Orchard's hosts never leave it in an export file.
Future<void> exportAnsibleInventory(
  BuildContext context,
  WidgetRef ref, {
  AnsibleInventoryFormat? format,
}) async {
  final l10n = AppLocalizations.of(context)!;
  if (!await confirmRevealWhileRecording(context, ref)) return;
  if (!context.mounted) return;

  final db = ref.read(treeDatabaseProvider);
  final connections = await db.connectionsDao.getAll();
  final groups = await db.connectionGroupsDao.getAll();
  final identities = await db.identitiesDao.getAll();
  if (!context.mounted) return;

  final exportable = connections.where((c) => c.host.trim().isNotEmpty && c.protocol != 'local').toList();
  if (exportable.isEmpty) {
    showTopSnackBar(context, l10n.settingsNoConnectionsToExport);
    return;
  }

  final chosen = format ?? await showAnsibleFormatPicker(context);
  if (chosen == null || !context.mounted) return;

  final text = buildAnsibleInventory(exportable, groups, identities, DateTime.now(), format: chosen);
  final fileName = chosen == AnsibleInventoryFormat.yaml ? ansibleYamlFileName : ansibleIniFileName;

  if (Platform.isAndroid || Platform.isIOS) {
    String? path;
    try {
      final temp = await getTemporaryDirectory();
      final folder = await Directory(temp.path).createTemp(ConnectionShareService.shareFolderPrefix);
      path = '${folder.path}${Platform.pathSeparator}$fileName';
      await File(path).writeAsString(text, flush: true);
    } catch (e) {
      if (path != null) await ConnectionShareService.removeShareFile(path);
      if (context.mounted) showTopSnackBar(context, l10n.ansibleExportNotSaved, isError: true, details: '$e');
      return;
    }
    try {
      if (!context.mounted) return;
      showTopSnackBar(
        context,
        l10n.settingsMobExportedConnections(exportable.length),
        isSuccess: true,
        duration: const Duration(seconds: 4),
      );
      await Share.shareXFiles([XFile(path)], text: l10n.ansibleExportDialogTitle);
    } finally {
      await ConnectionShareService.removeAfterShare(path);
    }
    return;
  }

  try {
    final start = await _startFolder();
    if (!context.mounted) return;
    final path = await FilePicker.platform.saveFile(
      dialogTitle: l10n.ansibleExportDialogTitle,
      fileName: fileName,
      initialDirectory: start,
      lockParentWindow: true,
    );
    if (path == null) return;
    final file = File(path);
    await file.writeAsString(text, flush: true);
    if (!context.mounted) return;
    await showFileSavedDialog(
      context,
      title: l10n.sshConfigSavedTitle(exportable.length),
      message: l10n.ansibleExportSavedBody,
      path: file.path,
    );
  } catch (e) {
    if (context.mounted) showTopSnackBar(context, l10n.ansibleExportNotSaved, isError: true, details: '$e');
  }
}

Future<String?> _startFolder() async {
  try {
    final downloads = await getDownloadsDirectory();
    if (downloads != null) return downloads.path;
  } catch (_) {}
  try {
    return (await getApplicationDocumentsDirectory()).path;
  } catch (_) {
    return null;
  }
}
