import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart' show McpCaller, kInAppAiName;
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/providers/core_providers.dart' show sharedPreferencesProvider;

/// Which of the person's hosts each AI app may reach (5.0, step 5.4), by the app's token (5.0, a token
/// per app: [mcpTokenScopeKey]; the in-app AI under its own name). Kept under [kMcpScopesKey] with the
/// person's own settings (their profile's on a computer, as the tokens are their profile's keychain's):
/// another person on the same computer has their own, none until they choose. An app not set yet
/// reaches no host: the person chooses in Settings > AI > MCP server.
///
/// (Until 5.0 a scope went by the name an app gave itself, which is its own word: a program with the one
/// token all apps shared could give another's name and take its hosts. [McpScopesNotifier.adoptNameScopes]
/// moves what was kept that way.)
const kMcpScopesKey = 'mcp_host_scopes';

final mcpScopesProvider = NotifierProvider<McpScopesNotifier, Map<String, HostScope>>(McpScopesNotifier.new);

/// What the scope of the AI app with the token [tokenId] is kept under.
String mcpTokenScopeKey(String tokenId) => 'token:$tokenId';

/// What [caller]'s scope is kept under: its token, or the in-app AI's own name. Null for a caller with
/// neither (none comes through the server): it reaches no host, whatever it calls itself.
String? mcpScopeKey(McpCaller caller) =>
    caller.inApp ? kInAppAiName : (caller.tokenId == null ? null : mcpTokenScopeKey(caller.tokenId!));

/// The widest of [scopes]: what an app that could use any of them could reach. All where one is all;
/// else the groups of all of them, or the hosts of all of them. Where some name groups and some hosts
/// (a scope is one or the other), the hosts named with the hosts [hostsInGroups] says are in those
/// groups now; without it, the named hosts alone (never more than was chosen).
Future<HostScope> mcpWidestScope(
  Iterable<HostScope> scopes, {
  Future<Set<String>> Function(Set<String> groupIds)? hostsInGroups,
}) async {
  final groups = <String>{}, hosts = <String>{};
  for (final s in scopes) {
    switch (s.kind) {
      case HostScopeKind.all:
        return const HostScope.all();
      case HostScopeKind.groups:
        groups.addAll(s.ids);
      case HostScopeKind.hosts:
        hosts.addAll(s.ids);
      case HostScopeKind.none:
    }
  }
  if (groups.isEmpty) return hosts.isEmpty ? const HostScope.none() : HostScope.hosts(hosts);
  if (hosts.isEmpty) return HostScope.groups(groups);
  if (hostsInGroups == null) return HostScope.hosts(hosts);
  return HostScope.hosts({...hosts, ...await hostsInGroups(groups)});
}

class McpScopesNotifier extends Notifier<Map<String, HostScope>> {
  @override
  Map<String, HostScope> build() {
    final raw = ref.read(sharedPreferencesProvider).getString(kMcpScopesKey);
    if (raw == null) return const {};
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return const {};
      return {for (final e in json.entries) if (e.key is String) e.key as String: HostScope.decode(e.value)};
    } catch (_) {
      return const {};
    }
  }

  /// The scope kept under [key]: none until the person chose one.
  HostScope of(String key) => state[key] ?? const HostScope.none();

  /// [caller]'s scope: none until the person chose one for its token, and none for a caller with no
  /// token.
  HostScope ofCaller(McpCaller caller) {
    final key = mcpScopeKey(caller);
    return key == null ? const HostScope.none() : of(key);
  }

  Future<void> _keep(Map<String, HostScope> scopes) async {
    state = scopes;
    await ref
        .read(sharedPreferencesProvider)
        .setString(kMcpScopesKey, jsonEncode({for (final e in scopes.entries) e.key: e.value.toJson()}));
  }

  Future<void> set(String key, HostScope scope) => _keep({...state, key: scope});

  /// What is kept under [key] goes (a token the person removed).
  Future<void> forget(String key) async {
    if (!state.containsKey(key)) return;
    await _keep({...state}..remove(key));
  }

  /// Every scope goes, the in-app AI's too (Clear all data): nobody reaches a host until the person
  /// chooses again.
  Future<void> clear() async {
    if (state.isEmpty) return;
    await _keep(const {});
  }

  /// The move to a token per app: every scope kept by an app's name (all but the in-app AI's; there is
  /// no token's yet) becomes one scope, the widest of them ([mcpWidestScope]), for the token [tokenId],
  /// the one every app shared until now: any of those names could be given with it, so all of those
  /// hosts were within its reach already. With no [tokenId] (nobody had a token) they only go. A second
  /// time it changes nothing.
  Future<void> adoptNameScopes(
    String? tokenId, {
    Future<Set<String>> Function(Set<String> groupIds)? hostsInGroups,
  }) async {
    final byName = [for (final e in state.entries) if (e.key != kInAppAiName) e.value];
    if (byName.isEmpty) return;
    final widest = await mcpWidestScope(byName, hostsInGroups: hostsInGroups);
    await _keep({
      kInAppAiName: ?state[kInAppAiName],
      if (tokenId != null && widest.kind != HostScopeKind.none) mcpTokenScopeKey(tokenId): widest,
    });
  }
}
