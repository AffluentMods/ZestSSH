import 'package:flutter/foundation.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/features/hosts/sign_in_username.dart';
import 'package:zestssh/features/orchards/sync/crate_placement.dart';
import 'package:zestssh/utils/type_name.dart';

import '../../../database/daos/connections_dao.dart';
import '../../../database/daos/identities_dao.dart';
import '../../../database/database.dart';
import '../../hosts/data/host_network_overrides_repository.dart';
import '../../hosts/models/host_network_override.dart';
import '../data/network_repository.dart';
import '../models/network.dart';
import 'network_detector.dart';

/// Effective connection config for a host on a specific network.
///
/// Built by [ConnectionResolver.resolve]. Carries the merged result of
/// the base host config + any matching per-host network override + the
/// network's own settings (e.g. VPN auto-up). The connect flow consumes
/// this and never re-reads the underlying host record itself.
@immutable
class ResolvedConnection {
  const ResolvedConnection({
    required this.hostId,
    required this.network,
    required this.address,
    required this.port,
    required this.username,
    this.ruleUsername,
    required this.identityKeyId,
    required this.jumpChain,
    required this.bringUpVpnHostId,
    this.proxy,
  });

  /// Stable id of the originating host (Connection row id).
  final String hostId;

  /// The network this resolution is scoped to: of the networks in use, the
  /// first that has a rule for the host, else the first of them
  /// ([ConnectionResolver.pickForHost]). The connect flow uses this for the
  /// "connected via Home" labels.
  final Network network;

  /// Hostname or IP to connect to. Override wins, else base host.
  final String address;

  final int port;

  /// The user the host signs in as on this network, as far as the route
  /// knows it: the network rule's, else the host's own (5.4), else its
  /// key's ([signInUsername]); empty where there is none of them. What a
  /// preview shows. A sign-in takes [ruleUsername] and its own reading of
  /// the key, which knows of an account chosen for the session too.
  final String username;

  /// The user name the host's rule for this network sets, or null where it
  /// sets none: the one name of a sign-in only the route knows.
  final String? ruleUsername;

  /// Identity (key/credential) row id, or null if the host has no
  /// identity attached. Override wins.
  final String? identityKeyId;

  /// Ordered jump-host chain. Empty list = direct connection. Never null.
  /// If the override sets an explicit empty list, that wins over the
  /// base host's `connectViaId` - the user is saying "skip the jump on
  /// this network."
  final List<String> jumpChain;

  /// If the matching network has a VPN host configured, the connect flow
  /// should bring that host up before attempting the target connection.
  /// Null = no VPN auto-up.
  final String? bringUpVpnHostId;

  /// The proxy the first connection goes through on this network (5.0): the
  /// network rule's where it sets one (none included), else the host's own.
  /// Null: none.
  final ProxySetting? proxy;
}

/// Per-network resolution status for a host - the 3 states Doc-3 A1 wants
/// on each network row.
enum HostNetworkStatus {
  /// No override (or an empty one): the network uses the base host config.
  inherits,

  /// An override supplies at least one field that differs from the base.
  overrides,

  /// The override marks the host as skipped/unreachable on this network.
  unreachable,
}

/// A host's computed resolution against ONE network - its [status] and, for
/// reachable networks, the effective [preview] connection. Feeds the A1
/// per-network rows (collapsed rows show the resolved address/port/route,
/// not "use base") without touching the live connect flow.
@immutable
class HostNetworkResolution {
  const HostNetworkResolution({
    required this.network,
    required this.status,
    this.preview,
  });

  final Network network;
  final HostNetworkStatus status;

  /// The effective connection for this network. Null only when [status] is
  /// [HostNetworkStatus.unreachable].
  final ResolvedConnection? preview;
}

/// Thrown by [ConnectionResolver.resolve] when the matching override has
/// `skipHost: true`. The connect flow should catch this and surface a
/// localized toast - not a crash.
class HostUnreachableException implements Exception, HasTypeName {
  HostUnreachableException(this.hostName, this.networkName, {this.notChosen = false});

  final String hostName;
  final String networkName;

  /// Whether it is refused because the host is reached on chosen networks
  /// only (5.4) and this network is not one of them, and not because it is
  /// set to skip on this network: what is said of it differs.
  final bool notChosen;

  @override
  String toString() =>
      'HostUnreachableException: "$hostName" is marked unreachable on '
      'network "$networkName"';

  @override
  String get typeName => 'HostUnreachableException';
}

/// Resolves a host id + the networks the device is on into a single
/// [ResolvedConnection]. Pure pipeline:
///
///   1. Determine the networks in use, in order of priority: the manual
///      override (if set) alone; otherwise what the detector says (several
///      can match at once, 5.5).
///   2. Look up the host's rule for each of them and take the first network
///      that has one ([pickForHost]); with none, the first network.
///   3. Where no network gives the host a way and one denies it, or the host
///      is on chosen networks only, throw [HostUnreachableException].
///   4. Merge base host fields with the override fields.
///   5. Look up the identity for the username when not overridden.
///   6. Compute the jump chain with the explicit-empty-list semantics
///      (see [ResolvedConnection.jumpChain]).
///
/// This class doesn't cache. Each call hits the DAOs. Connection flows
/// already happen sub-second-rare, and caching would complicate the
/// network-change rebind story for negligible win.
class ConnectionResolver {
  ConnectionResolver({
    required ConnectionsDao connections,
    required IdentitiesDao identities,
    required HostNetworkOverridesRepository overrides,
    required NetworkRepository networks,
    required NetworkDetector detector,
    required ValueListenable<String?> manualOverride,
    AppDatabase? database,
  })  : _connections = connections,
        _database = database,
        _identities = identities,
        _overrides = overrides,
        _networks = networks,
        _detector = detector,
        _manualOverride = manualOverride;

  final ConnectionsDao _connections;

  /// The database the hosts are in: in a team's, a network's "Reach via"
  /// host carries only hosts of the network's own vault. Null reads as
  /// your Tree's.
  final AppDatabase? _database;
  final IdentitiesDao _identities;
  final HostNetworkOverridesRepository _overrides;
  final NetworkRepository _networks;
  final NetworkDetector _detector;

  /// Reactive value driven by the manual override picker (Section 8).
  /// Null means "use auto-detection." When non-null and the referenced
  /// network still exists, it beats the detector. If the id no longer
  /// resolves to a network (e.g. the user deleted it after setting the
  /// override) we silently fall back to detection.
  final ValueListenable<String?> _manualOverride;

  /// Resolve the connection config for [hostId] right now.
  ///
  /// Throws [StateError] if [hostId] is unknown - caller violated the
  /// contract by passing a deleted host id.
  ///
  /// Throws [HostUnreachableException] if the matching override marks
  /// this host as unreachable on the current network.
  Future<ResolvedConnection> resolve(String hostId) => _resolve(hostId, null);

  /// [resolve] on one [network] alone, whatever the device is on: what the
  /// host would do there.
  Future<ResolvedConnection> resolveOn(Network network, String hostId) => _resolve(hostId, [network]);

  /// [resolve] among [networks] that were looked up already
  /// ([currentNetworks]), for whoever resolves several hosts in one go:
  /// finding the networks asks the system (its interfaces, the name of its
  /// Wi-Fi), once is enough.
  Future<ResolvedConnection> resolveAmong(List<Network> networks, String hostId) => _resolve(hostId, networks);

  Future<ResolvedConnection> _resolve(String hostId, List<Network>? known) async {
    final host = await _connections.getById(hostId);
    if (host == null) {
      throw StateError('No connection found with id "$hostId"');
    }

    final active = known ?? await currentNetworks();
    final rules = <String, HostNetworkOverride?>{
      for (final n in active) n.id: await _overrides.getForHostAndNetwork(hostId: hostId, networkId: n.id),
    };
    final picked = pickForHost(host: host, active: active, rules: rules);
    var network = picked.network;
    // A "Reach via" host that was deleted is none, as its field shows it:
    // the hosts connect as they would without it.
    final via = network.bringUpVpn;
    if (via != null && via != hostId && (await _connections.getById(via) == null || !await _reachViaHolds(network.id, hostId, via))) {
      network = network.copyWith(bringUpVpn: null);
    }

    final override = picked.rule;

    return mergeFromInputs(
      host: host,
      identity: await _resolveIdentity(host, override),
      override: override,
      network: network,
    );
  }

  /// Whether the network [networkId]'s "Reach via" host [via] carries the
  /// host [hostId]: always in your Tree; in a team's space only where the
  /// network, the host and [via] are in one vault. A team's pins and
  /// certificate authorities count only in their own vault; so does a way
  /// to its hosts, or whoever may add a network in one vault would route
  /// the hosts of every other vault through a server of theirs.
  Future<bool> _reachViaHolds(String networkId, String hostId, String via) async {
    final db = _database;
    if (db == null || !db.isOrchard) return true;
    final placement = CratePlacement(db);
    final vault = await placement.placedIn('network', networkId);
    return vault != null &&
        vault == await placement.placedIn('host', hostId) &&
        vault == await placement.placedIn('host', via);
  }

  /// The network of highest priority among those in use ([currentNetworks]).
  Future<Network> currentNetwork() async => (await currentNetworks()).first;

  /// The networks to evaluate against, in order of priority; never empty.
  /// The manual override alone when it points at a network that still
  /// exists; otherwise every network the detector finds the device on. The
  /// detector is also the safety net when the manual override's referenced
  /// network has been deleted.
  Future<List<Network>> currentNetworks() async {
    final manual = _manualOverride.value;
    if (manual != null) {
      final picked = await _networks.get(manual);
      if (picked != null) return [picked];
      // Manual id stale (network was deleted). Fall through to detection.
    }
    return [for (final m in await _detector.detectActive(useSsid: true)) m.network];
  }

  /// Which of the networks in use ([active], in order of priority, not
  /// empty) the host goes by, with its rule there ([rules], by network id).
  ///
  ///  * The first network that gives the host a way wins: a rule that
  ///    changes something, or, for a host on chosen networks only, an Allow.
  ///  * A network that denies the host is not a way: the next one is asked.
  ///    At home with Tailscale up, a host denied at home and set up for
  ///    Tailscale goes through Tailscale.
  ///  * With no way on any of them, the host is refused where one of them
  ///    denies it, or where it is on chosen networks only; else it connects
  ///    by its own settings, on the first network (whose "Reach via" host
  ///    then carries it, as with one network).
  ///
  /// With one network this is what [isReachable] says of it.
  static ({Network network, HostNetworkOverride? rule}) pickForHost({
    required Connection host,
    required List<Network> active,
    required Map<String, HostNetworkOverride?> rules,
  }) {
    Network? denied;
    for (final network in active) {
      final rule = rules[network.id];
      if (rule == null || rule.isEmpty) continue;
      if (rule.skipHost == true) {
        denied ??= network;
        continue;
      }
      // An Allow with nothing else on a host that is on any network changes
      // nothing: not a way of its own.
      if (rule.isExplicitAllow && host.networksAllowOnly != true) continue;
      return (network: network, rule: rule);
    }
    if (denied != null) throw HostUnreachableException(host.label, denied.name);
    final first = active.first;
    if (host.networksAllowOnly == true) {
      throw HostUnreachableException(host.label, first.name, notChosen: true);
    }
    return (network: first, rule: rules[first.id]);
  }

  /// Look up only the identity we actually need to read the username from.
  /// Skipped entirely when the override sets a username (no read needed).
  Future<Identity?> _resolveIdentity(
    Connection host,
    HostNetworkOverride? override,
  ) async {
    if (override?.username != null) return null;
    final id = override?.identityKeyId ?? host.identityId;
    if (id == null) return null;
    return _identities.getById(id);
  }

  /// Whether [host] may be reached on a network given its per-network
  /// [override]. An explicit `skipHost == true` always denies; when
  /// `host.networksAllowOnly == true` (allow-list mode), any network without
  /// an explicit allow (`skipHost == false`) or override row is denied.
  static bool isReachable({
    required Connection host,
    required HostNetworkOverride? override,
  }) {
    if (override?.skipHost == true) return false;
    if (host.networksAllowOnly == true) {
      return override != null && !override.isEmpty;
    }
    return true;
  }

  /// Effective per-network status for [host] given its [override].
  static HostNetworkStatus statusFor({
    required Connection host,
    required HostNetworkOverride? override,
  }) {
    if (!isReachable(host: host, override: override)) {
      return HostNetworkStatus.unreachable;
    }
    if (override == null || override.isEmpty || override.isExplicitAllow) {
      return HostNetworkStatus.inherits;
    }
    return HostNetworkStatus.overrides;
  }

  /// Pure merge over already-fetched inputs. Public because two production
  /// paths use it: [resolve] (the live connect flow) and the per-network
  /// resolution preview (`hostNetworkResolutionsProvider`), plus unit tests
  /// that exercise every merge branch without a database.
  static ResolvedConnection mergeFromInputs({
    required Connection host,
    required Identity? identity,
    required HostNetworkOverride? override,
    required Network network,
  }) {
    if (!isReachable(host: host, override: override)) {
      throw HostUnreachableException(host.label, network.name, notChosen: override?.skipHost != true);
    }

    final username = signInUsername(
      networkRule: override?.username,
      host: host.username,
      key: identity?.username,
    );
    final identityKeyId = override?.identityKeyId ?? host.identityId;
    final jumpChain = _resolveJumpChain(override: override, host: host, reachVia: network.bringUpVpn);

    return ResolvedConnection(
      hostId: host.id,
      network: network,
      address: override?.address ?? host.host,
      port: override?.port ?? host.port,
      username: username,
      ruleUsername: override?.username,
      identityKeyId: identityKeyId,
      jumpChain: jumpChain,
      bringUpVpnHostId: network.bringUpVpn,
      proxy: effectiveProxy(host.proxy, override?.proxy),
    );
  }

  /// The proxy a host goes through ([hostProxy], its column) where its
  /// network rule says [ruleProxy]: the rule's where it sets one (none
  /// included), else the host's. Null where neither sets a proxy.
  ///
  /// A value that is there and cannot be read (damaged, or of a kind a later
  /// version made) is [ProxySetting.unreadableValue]: a connection told it
  /// refuses to connect (ProxyFailureKind.unreadable), as a proxy that was
  /// meant to be used is never gone past without a word. (It was read as no
  /// proxy, and the host was dialled directly.)
  static ProxySetting? effectiveProxy(String? hostProxy, String? ruleProxy) {
    bool set(String? v) => v != null && v.trim().isNotEmpty;
    final rule = ProxySetting.decode(ruleProxy);
    if (rule == null && set(ruleProxy)) return ProxySetting.unreadableValue;
    if (rule != null && rule.kind != ProxyKind.inherit) return rule.isProxy ? rule : null;
    final own = ProxySetting.decode(hostProxy);
    if (own == null && set(hostProxy)) return ProxySetting.unreadableValue;
    return own != null && own.isProxy ? own : null;
  }

  /// Jump-chain resolution with the spec's explicit-empty-list semantics:
  ///
  /// 1. `override.jumpHostChain` takes precedence when present, even if
  ///    it's an empty list. That's the "no jump on this network" override.
  /// 2. Otherwise `override.jumpHostId` (single-hop override) is wrapped.
  /// 3. Otherwise the base host's `connectViaId` is wrapped (legacy
  ///    pre-Networks single-jump model).
  /// 4. Otherwise the network's "Reach via" host ([reachVia], the network's
  ///    `bringUpVpn`): the host is connected to through it, as through a jump
  ///    host (before, it was saved and read into the route, and
  ///    nothing used it). Not for the "Reach via" host itself, and not for a
  ///    host that has a way of its own (an override, or Connect via): that
  ///    way stands.
  /// 5. Otherwise an empty list (direct connection).
  static List<String> _resolveJumpChain({
    required HostNetworkOverride? override,
    required Connection host,
    String? reachVia,
  }) {
    if (override?.jumpHostChain != null) {
      // Defensive copy so callers can't mutate the override's storage list.
      return List<String>.unmodifiable(override!.jumpHostChain!);
    }
    if (override?.jumpHostId != null) {
      return List<String>.unmodifiable([override!.jumpHostId!]);
    }
    if (host.connectViaId != null) {
      return List<String>.unmodifiable([host.connectViaId!]);
    }
    if (reachVia != null && reachVia.isNotEmpty && reachVia != host.id) {
      return List<String>.unmodifiable([reachVia]);
    }
    return const [];
  }

  /// The Free-tier jump gate, as a pure decision the connect path applies at
  /// the one place a chain is dialed.
  ///
  /// Jump-host routing is a Squeezed feature, for the base host's Connect Via
  /// chain and for a per-network override chain alike (the plans page, the
  /// Upgrade screen and the base field's editor lock all say so). Before this
  /// gate only the editor was locked, so an override chain, or a connectViaId
  /// that arrived by sync or import, still routed for a free user.
  ///
  /// Returns null when the chain may be dialed: the user is Squeezed, or no
  /// chain would apply. [overrideChangedJump] is the connect path's "the
  /// override changed the jump routing" test and [overrideChain] the override's
  /// chain; an override that explicitly CLEARED the jump (empty chain) is a
  /// direct connection and is never gated. Otherwise returns why the chain is
  /// skipped, for the one-time notice.
  static JumpGateSkip? jumpGateSkip({
    required bool isPro,
    required bool baseHasConnectVia,
    required bool overrideChangedJump,
    required List<String> overrideChain,
    String? networkName,
  }) {
    if (isPro) return null;
    if (overrideChangedJump) {
      if (overrideChain.isEmpty) return null;
      return JumpGateSkip(fromOverride: true, networkName: networkName);
    }
    if (baseHasConnectVia) return const JumpGateSkip(fromOverride: false);
    return null;
  }
}

/// Why a jump chain was not dialed for a Free-tier user. See
/// [ConnectionResolver.jumpGateSkip].
class JumpGateSkip {
  const JumpGateSkip({required this.fromOverride, this.networkName});

  /// True when the chain came from a per-network override; false when it was
  /// the base host's Connect Via.
  final bool fromOverride;

  /// The network whose override set the chain; null for the base chain.
  final String? networkName;
}
