import 'dart:convert';

import 'package:zestssh/features/scripting/script_host.dart';

/// Which of the person's hosts an AI app or a script may reach (5.0, step 5.4): every host of their
/// Tree, the hosts of chosen groups, chosen hosts, or none. ZestSSH holds every call to it before any
/// question is asked: a host outside it is never offered in a list, and is refused (code out_of_scope)
/// where it is named. Nothing an AI app or a script says changes it; the person sets it.
enum HostScopeKind { none, all, groups, hosts }

class HostScope {
  const HostScope._(this.kind, this.ids);

  const HostScope.none() : this._(HostScopeKind.none, const {});
  const HostScope.all() : this._(HostScopeKind.all, const {});
  HostScope.groups(Iterable<String> ids) : this._(HostScopeKind.groups, Set.unmodifiable(ids));
  HostScope.hosts(Iterable<String> ids) : this._(HostScopeKind.hosts, Set.unmodifiable(ids));

  final HostScopeKind kind;

  /// The groups' or the hosts' ids, as [kind] says.
  final Set<String> ids;

  /// Whether the host [hostId], in the group [groupId] where it is in one, is in it.
  bool allows(String hostId, String? groupId) => switch (kind) {
        HostScopeKind.none => false,
        HostScopeKind.all => true,
        HostScopeKind.groups => groupId != null && ids.contains(groupId),
        HostScopeKind.hosts => ids.contains(hostId),
      };

  Map<String, Object?> toJson() => {'kind': kind.name, if (ids.isNotEmpty) 'ids': ids.toList()..sort()};

  String encode() => jsonEncode(toJson());

  /// What [raw] (JSON, or its decoded map) says; none where it is not a scope (never more than it says).
  static HostScope decode(Object? raw) {
    Object? json = raw;
    if (raw is String) {
      try {
        json = jsonDecode(raw);
      } catch (_) {
        return const HostScope.none();
      }
    }
    if (json is! Map) return const HostScope.none();
    final ids = [for (final i in (json['ids'] is List ? json['ids'] as List : const [])) if (i is String && i.isNotEmpty) i];
    return switch (json['kind']) {
      'all' => const HostScope.all(),
      'groups' => HostScope.groups(ids),
      'hosts' => HostScope.hosts(ids),
      _ => const HostScope.none(),
    };
  }

  @override
  bool operator ==(Object other) =>
      other is HostScope && other.kind == kind && other.ids.length == ids.length && other.ids.containsAll(ids);

  @override
  int get hashCode => Object.hash(kind, Object.hashAllUnordered(ids));
}

/// The hosts of [inner] that [scope] lets in, the scope read again at every call (a change is the next
/// call's, a call already waiting included).
class ScopedHostDirectory implements ScriptHostDirectory {
  ScopedHostDirectory(this.inner, this.scope);

  final ScriptHostDirectory inner;
  final HostScope Function() scope;

  @override
  Future<List<ScriptHostInfo>> list() async {
    final now = scope();
    return [for (final h in await inner.list()) if (now.allows(h.id, h.groupId)) h];
  }

  /// The hosts there are that this scope (or one around it) keeps out.
  Future<List<ScriptHostInfo>> keptOut() async {
    final now = scope();
    final under = inner;
    return [
      if (under is ScopedHostDirectory) ...await under.keptOut(),
      for (final h in await under.list()) if (!now.allows(h.id, h.groupId)) h,
    ];
  }

  /// Whether [hostId] is a host there is, that this scope (or one around it) keeps out: refused as
  /// out_of_scope, where a host there is not is unknown_host.
  Future<bool> outOfScope(String hostId) async {
    final under = inner;
    if (under is ScopedHostDirectory && await under.outOfScope(hostId)) return true;
    final host = (await under.list()).where((h) => h.id == hostId).firstOrNull;
    return host != null && !scope().allows(host.id, host.groupId);
  }
}

/// Whether [hosts] keeps [hostId] out by a scope ([ScopedHostDirectory]).
Future<bool> hostOutOfScope(ScriptHostDirectory hosts, String hostId) async =>
    hosts is ScopedHostDirectory && await hosts.outOfScope(hostId);
