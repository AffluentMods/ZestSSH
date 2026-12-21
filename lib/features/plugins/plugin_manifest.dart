import 'dart:convert';

import 'package:zestssh/features/plugins/plugin_schema.dart';

/// Trust tier assigned to an installed or marketplace plugin package (B1, B2).
enum PluginTrustTier {
  official('official', 'Official'),
  verified('verified', 'Verified'),
  unverified('unverified', 'Unverified'),
  sideload('sideload', 'Local File');

  const PluginTrustTier(this.id, this.label);
  final String id;
  final String label;

  static PluginTrustTier? byId(String? raw) {
    for (final t in PluginTrustTier.values) {
      if (t.id == raw?.toLowerCase()) return t;
    }
    return null;
  }
}

/// One declared permission entry in `manifest.json` with its mandatory plain-English reason.
class ManifestPermission {
  const ManifestPermission({
    required this.permission,
    required this.reason,
  });

  final PluginPermission permission;
  final String reason;
}

/// Panel slot declared by a plugin manifest.
class ManifestPanel {
  const ManifestPanel({
    required this.id,
    required this.title,
    this.placement = 'tab',
  });

  final String id;
  final String title;

  /// 'tab', 'sidebar', or 'dock'
  final String placement;
}

/// Command palette entry declared by a plugin manifest.
class ManifestCommand {
  const ManifestCommand({
    required this.id,
    required this.title,
  });

  final String id;
  final String title;
}

/// Validated plugin manifest (`manifest.json`).
class PluginManifest {
  const PluginManifest({
    required this.id,
    required this.name,
    required this.version,
    required this.apiVersion,
    required this.entry,
    required this.description,
    required this.author,
    this.permissions = const [],
    this.domains = const [],
    this.panels = const [],
    this.commands = const [],
  });

  final String id;
  final String name;
  final String version;
  final int apiVersion;
  final String entry;
  final String description;
  final String author;
  final List<ManifestPermission> permissions;
  final List<String> domains;
  final List<ManifestPanel> panels;
  final List<ManifestCommand> commands;

  Set<PluginPermission> get permissionSet => {for (final p in permissions) p.permission};

  bool get usesOfficialNamespace => id.startsWith(kOfficialPluginNamespacePrefix);

  static final _idPattern = RegExp(r'^[a-z0-9-]+(\.[a-z0-9-]+){2,}$');
  static final _semverPattern = RegExp(r'^\d+\.\d+\.\d+$');
  static final _domainPattern = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$');

  /// Parses and validates `manifest.json`, returning `(manifest, errors)`.
  static (PluginManifest?, List<String>) parse(String jsonText) {
    final errors = <String>[];
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonText);
    } on FormatException {
      return (null, ['manifest.json is not valid JSON.']);
    }
    if (decoded is! Map<String, Object?>) {
      return (null, ['manifest.json root must be a JSON object.']);
    }

    final id = (decoded['id'] as String?)?.trim() ?? '';
    if (!_idPattern.hasMatch(id)) {
      errors.add('manifest.json "id" must be lowercase reverse-DNS (e.g. com.example.my-plugin).');
    }
    final name = (decoded['name'] as String?)?.trim() ?? '';
    if (name.isEmpty || name.length > 80) {
      errors.add('manifest.json "name" must be 1 to 80 characters.');
    }
    final version = (decoded['version'] as String?)?.trim() ?? '';
    if (!_semverPattern.hasMatch(version)) {
      errors.add('manifest.json "version" must be SemVer (MAJOR.MINOR.PATCH).');
    }
    final apiVersion = (decoded['apiVersion'] as num?)?.toInt();
    if (apiVersion != kPluginApiVersion) {
      errors.add('manifest.json "apiVersion" must be $kPluginApiVersion.');
    }
    final entry = (decoded['entry'] as String?)?.trim() ?? '';
    if (entry != 'main.js' && entry != 'main.ts') {
      errors.add('manifest.json "entry" must be "main.js" or "main.ts".');
    }
    final description = (decoded['description'] as String?)?.trim() ?? '';
    if (description.isEmpty || description.length > 500) {
      errors.add('manifest.json "description" must be 1 to 500 characters.');
    }
    final author = (decoded['author'] as String?)?.trim() ?? '';
    if (author.isEmpty || author.length > 100) {
      errors.add('manifest.json "author" must be 1 to 100 characters.');
    }

    final perms = <ManifestPermission>[];
    final seenPerms = <PluginPermission>{};
    final rawPerms = decoded['permissions'];
    if (rawPerms != null) {
      if (rawPerms is! List) {
        errors.add('manifest.json "permissions" must be a list.');
      } else {
        for (final item in rawPerms) {
          if (item is! Map<String, Object?>) {
            errors.add('Each permission entry must be an object with "name" and "reason".');
            continue;
          }
          final pName = (item['name'] as String?)?.trim() ?? '';
          final reason = (item['reason'] as String?)?.trim() ?? '';
          final perm = PluginPermission.byId(pName);
          if (perm == null) {
            errors.add('Unknown permission "$pName".');
            continue;
          }
          if (reason.length < 10) {
            errors.add('Permission "$pName" requires a clear plain-word reason (at least 10 characters).');
            continue;
          }
          if (seenPerms.add(perm)) {
            perms.add(ManifestPermission(permission: perm, reason: reason));
          }
        }
      }
    }

    final domains = <String>[];
    final rawDomains = decoded['domains'];
    if (rawDomains != null) {
      if (rawDomains is! List) {
        errors.add('manifest.json "domains" must be a list of exact hostnames.');
      } else {
        for (final d in rawDomains) {
          final host = '$d'.trim().toLowerCase();
          if (host.contains('*') || host.contains('/') || host.contains(':') || !_domainPattern.hasMatch(host)) {
            errors.add('Invalid domain "$d": must be an exact public hostname with no wildcards, schemes, or ports.');
            continue;
          }
          if (host == 'localhost' || host.endsWith('.local') || host.endsWith('.internal')) {
            errors.add('Domain "$d" is not allowed; local/private hostnames are blocked.');
            continue;
          }
          domains.add(host);
        }
      }
    }
    if (seenPerms.contains(PluginPermission.network) && domains.isEmpty) {
      errors.add('Permission "network" requires at least one exact hostname in "domains".');
    }

    final panels = <ManifestPanel>[];
    if (decoded['panels'] is List) {
      for (final pItem in decoded['panels'] as List) {
        if (pItem is Map<String, Object?>) {
          final pid = (pItem['id'] as String?)?.trim() ?? '';
          final title = (pItem['title'] as String?)?.trim() ?? '';
          final placement = (pItem['placement'] as String?)?.trim() ?? 'tab';
          if (pid.isNotEmpty && title.isNotEmpty) {
            panels.add(ManifestPanel(id: pid, title: title, placement: placement));
          }
        }
      }
    }

    final commands = <ManifestCommand>[];
    if (decoded['commands'] is List) {
      for (final cItem in decoded['commands'] as List) {
        if (cItem is Map<String, Object?>) {
          final cid = (cItem['id'] as String?)?.trim() ?? '';
          final title = (cItem['title'] as String?)?.trim() ?? '';
          if (cid.isNotEmpty && title.isNotEmpty) {
            commands.add(ManifestCommand(id: cid, title: title));
          }
        }
      }
    }

    if (errors.isNotEmpty) return (null, errors);
    return (
      PluginManifest(
        id: id,
        name: name,
        version: version,
        apiVersion: apiVersion!,
        entry: entry,
        description: description,
        author: author,
        permissions: perms,
        domains: domains,
        panels: panels,
        commands: commands,
      ),
      const [],
    );
  }
}

/// Stable publisher-bound identity lineage for grants, HostScope, and KV storage (B1).
///
/// Two different publishers NEVER share a [PluginLineageKey] even when both are Unverified on
/// the marketplace. Sideloads use a unique `unsigned-local:<installId>` lineage so reinstalling
/// a sideload starts fresh with zero inherited grants or KV data.
class PluginLineageKey {
  const PluginLineageKey({
    required this.pluginId,
    required this.publisherId,
  });

  final String pluginId;
  final String publisherId;

  String get storageKey => '$pluginId::$publisherId';

  @override
  bool operator ==(Object other) =>
      other is PluginLineageKey && other.pluginId == pluginId && other.publisherId == publisherId;

  @override
  int get hashCode => Object.hash(pluginId, publisherId);

  @override
  String toString() => storageKey;
}
