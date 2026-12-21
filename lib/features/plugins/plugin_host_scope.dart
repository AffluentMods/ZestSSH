import 'package:zestssh/features/plugins/plugin_schema.dart';

/// Returns true when [declared] contains at least one permission that gates a
/// host-scoped Plugin API v2 call (`hosts.read`, `hosts.write`, `commands.run`,
/// `terminal.read`, `sftp.write`, `ports.manage`, `keys.manage`).
bool pluginDeclaresHostScopedPermission(Set<PluginPermission> declared) {
  for (final call in kPluginApiV2Calls) {
    final perm = call.requiredPermission;
    if (call.requiresHostScope && perm != null && declared.contains(perm)) {
      return true;
    }
  }
  return false;
}

/// A saved host candidate shown in the plugin host-scope picker.
class PluginScopeHost {
  const PluginScopeHost({
    required this.id,
    required this.label,
    required this.address,
    this.groupId,
    this.isTeamSpace = false,
  });

  final String id;
  final String label;
  final String address;
  final String? groupId;

  /// True if this host belongs to a team (Orchard) space. Plugins in 6.0 are
  /// strictly personal-space only, so team hosts are never selectable or resolved.
  final bool isTeamSpace;
}

/// A saved host group candidate shown in the plugin host-scope picker.
class PluginScopeGroup {
  const PluginScopeGroup({
    required this.id,
    required this.name,
  });

  final String id;
  final String name;
}

/// Snapshot of hosts and groups available for plugin host-scope selection.
class PluginHostScopeCatalog {
  const PluginHostScopeCatalog({
    this.hosts = const [],
    this.groups = const [],
  });

  final List<PluginScopeHost> hosts;
  final List<PluginScopeGroup> groups;

  /// Personal-space hosts only (team-space hosts are always excluded).
  List<PluginScopeHost> get personalHosts => [
        for (final h in hosts)
          if (!h.isTeamSpace) h,
      ];

  /// Map of group ID to group name for quick subtitle lookup.
  Map<String, String> get groupNamesById => {
        for (final g in groups) g.id: g.name,
      };
}

/// Returns all personal-space host IDs that belong to [groupId].
Set<String> hostIdsInGroup(String groupId, PluginHostScopeCatalog catalog) => {
      for (final h in catalog.hosts)
        if (!h.isTeamSpace && h.groupId == groupId) h.id,
    };

/// Filters [candidateIds] strictly to personal-space hosts present in [catalog],
/// refusing any team-space host ID.
Set<String> personalOnlyHostIds(Iterable<String> candidateIds, PluginHostScopeCatalog catalog) {
  final allowedPersonalIds = {
    for (final h in catalog.hosts)
      if (!h.isTeamSpace) h.id,
  };
  return {
    for (final id in candidateIds)
      if (allowedPersonalIds.contains(id)) id,
  };
}

/// Resolves a combination of individually selected host IDs and selected group IDs
/// into a flat set of personal-space host IDs (refusing any team-space hosts).
Set<String> resolvePluginHostScope({
  required Iterable<String> selectedHostIds,
  required Iterable<String> selectedGroupIds,
  required PluginHostScopeCatalog catalog,
}) {
  final combined = <String>{...selectedHostIds};
  for (final gid in selectedGroupIds) {
    combined.addAll(hostIdsInGroup(gid, catalog));
  }
  return personalOnlyHostIds(combined, catalog);
}
