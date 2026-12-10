import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/network_repository.dart';
import '../models/network.dart';
import '../models/network_trigger.dart';
import 'cidr.dart';
import 'network_state.dart';

/// The result of network detection: the matched [network] plus the
/// [reason] - the specific trigger that caused it to match - so the UI can
/// explain WHY a network is active (Doc-3 A1 row labels + A2 banner). For
/// the Default fallback the reason is its [AlwaysTrigger].
@immutable
class NetworkMatch {
  const NetworkMatch({required this.network, this.reason});

  final Network network;

  /// The winning trigger, or null only when nothing was resolvable. For the
  /// Default fallback this is an [AlwaysTrigger].
  final NetworkTrigger? reason;
}

/// Resolves the device's current state to the networks in use: every
/// network of the user's list whose triggers match, in the list's order,
/// which is their priority ([detectActiveFromState]). A device at home with
/// Tailscale up is on both, and each host goes by the first of them that has
/// a rule for it. The Default fallback is the one in use where nothing else
/// matches (it has [AlwaysTrigger]). [detect] and [detectMatch] give the
/// first of them, the one of highest priority.
class NetworkDetector {
  NetworkDetector(this._repo);

  final NetworkRepository _repo;

  /// Returns the first matching [Network] for the current state.
  ///
  /// [useSsid] flips the cost: when true we ask the OS for the WiFi SSID
  /// (permission-gated), when false we skip it entirely. Default is false
  /// because the hot path (e.g. when the user opens the picker) doesn't
  /// always need it; only `SsidTrigger`-bearing networks justify the cost.
  Future<Network> detect({bool useSsid = false}) async {
    final state = await readCurrentNetworkState(requestSsid: useSsid);
    return detectFromState(state);
  }

  /// Like [detect] but also reports WHICH trigger matched (the winning
  /// [NetworkTrigger]). See [NetworkMatch].
  Future<NetworkMatch> detectMatch({bool useSsid = false}) async {
    final state = await readCurrentNetworkState(requestSsid: useSsid);
    return detectMatchFromState(state);
  }

  /// Same as [detect] but with the state already collected. Useful in
  /// tests and when listening to a stream of states.
  Future<Network> detectFromState(NetworkState state) async {
    return (await detectMatchFromState(state)).network;
  }

  /// Same as [detectMatch] but with the state already collected - the core
  /// walk that all detection funnels through.
  Future<NetworkMatch> detectMatchFromState(NetworkState state) async {
    return (await detectActiveFromState(state)).first;
  }

  /// Every network in use for the current state, in order of priority; never
  /// empty. See [activeMatches].
  Future<List<NetworkMatch>> detectActive({bool useSsid = false}) async {
    final state = await readCurrentNetworkState(requestSsid: useSsid);
    return detectActiveFromState(state);
  }

  /// [detectActive] with the state already collected.
  Future<List<NetworkMatch>> detectActiveFromState(NetworkState state) async {
    return activeMatches(await _repo.list(), state);
  }

  /// The networks of [networksInOrder] in use for [state], in order of
  /// priority; never empty.
  ///
  ///  * Every network that is not the Default and whose triggers match is in
  ///    use at once, in the list's order.
  ///  * Where one of them is set to be the only one while it is on
  ///    ([Network.exclusive], for a VPN that takes all traffic), the first
  ///    such is in use and the others, above it and below it, are not, but
  ///    for those set to keep working through such a VPN
  ///    ([Network.overlay], Tailscale over a work VPN), which stay in their
  ///    place in the order.
  ///  * Where none matches, the Default is in use alone, as it always was:
  ///    its rules are for where no other network is.
  @visibleForTesting
  List<NetworkMatch> activeMatches(List<Network> networksInOrder, NetworkState state) {
    final matched = <NetworkMatch>[];
    NetworkMatch? fallback;
    for (final net in networksInOrder) {
      final trigger = matchingTrigger(net, state);
      if (trigger == null) continue;
      final match = NetworkMatch(network: net, reason: trigger);
      if (net.isFallback) {
        fallback ??= match;
      } else {
        matched.add(match);
      }
    }
    for (final only in matched) {
      if (!only.network.exclusive) continue;
      return [
        for (final m in matched)
          if (identical(m, only) || m.network.overlay) m,
      ];
    }
    if (matched.isNotEmpty) return matched;
    // No Default should be unreachable: ensureDefaultExists() always seeds
    // it. If we somehow got here, synthesize an in-memory fallback so the
    // resolver doesn't crash an actual user.
    return [
      fallback ?? NetworkMatch(network: Network.systemDefault(), reason: const AlwaysTrigger()),
    ];
  }

  /// True if any of [net]'s triggers matches [state].
  ///
  /// `@visibleForTesting` to keep tests honest (they exercise the same
  /// matching logic that production uses).
  @visibleForTesting
  bool matches(Network net, NetworkState state) =>
      matchingTrigger(net, state) != null;

  /// The winning trigger of [net] for [state], or null if [net] does not match.
  /// When [net.matchAll] is true (and not a fallback), every trigger must match
  /// and the first trigger is returned as the representative reason. Otherwise
  /// the first matching trigger wins (OR).
  @visibleForTesting
  NetworkTrigger? matchingTrigger(Network net, NetworkState state) {
    if (net.triggers.isEmpty) return null;
    if (net.matchAll && !net.isFallback) {
      for (final t in net.triggers) {
        if (!_triggerMatches(t, state)) return null;
      }
      return net.triggers.first;
    }
    for (final t in net.triggers) {
      if (_triggerMatches(t, state)) return t;
    }
    return null;
  }

  bool _triggerMatches(NetworkTrigger trigger, NetworkState state) {
    return switch (trigger) {
      AlwaysTrigger() => true,
      SubnetTrigger(:final cidr) => _matchesSubnet(cidr, state),
      SsidTrigger(:final ssid) =>
        state.ssid != null && state.ssid == ssid,
      CellularTrigger() =>
        state.connectivityKind == ConnectivityKind.cellular,
      // A VPN is up whatever the connection under it is.
      ConnectivityTrigger(:final kind) =>
        state.connectivityKind == kind || (kind == ConnectivityKind.vpn && state.vpnUp),
      // The internal _UnknownTrigger never matches by design (we hit it
      // when reading a network created by a newer build).
      _ => false,
    };
  }

  bool _matchesSubnet(String cidr, NetworkState state) {
    final parsed = Cidr.tryParse(cidr);
    if (parsed == null) return false;
    return state.localAddresses.any(parsed.contains);
  }

  /// Stream that fires whenever the detected network changes. Internally
  /// listens to connectivity changes and re-detects, debouncing to avoid
  /// spam during interface flapping.
  ///
  /// Caller is responsible for cancelling the subscription.
  Stream<Network> watch({bool useSsid = false}) async* {
    // Emit current value immediately so subscribers don't see a gap.
    yield await detect(useSsid: useSsid);
    await for (final _ in watchConnectivityChanges(vpnCounts: true)) {
      try {
        yield await detect(useSsid: useSsid);
      } catch (_) {
        // Don't kill the stream on a transient detection error; just
        // skip this tick.
      }
    }
  }

  /// Like [watchMatch] for every network in use ([detectActive]).
  Stream<List<NetworkMatch>> watchActive({bool useSsid = false}) async* {
    yield await detectActive(useSsid: useSsid);
    await for (final _ in watchConnectivityChanges(vpnCounts: true)) {
      try {
        yield await detectActive(useSsid: useSsid);
      } catch (_) {
        // Transient detection error - skip this tick, keep the stream alive.
      }
    }
  }

  /// Like [watch] but emits the full [NetworkMatch] (network + why-matched).
  /// Used by the current-network banner so it can explain the match.
  Stream<NetworkMatch> watchMatch({bool useSsid = false}) async* {
    yield await detectMatch(useSsid: useSsid);
    await for (final _ in watchConnectivityChanges(vpnCounts: true)) {
      try {
        yield await detectMatch(useSsid: useSsid);
      } catch (_) {
        // Transient detection error - skip this tick, keep the stream alive.
      }
    }
  }
}

/// Ids of user networks that can NEVER be in use, computed purely from the
/// configuration (no device state, no match history). A network is dead when
/// either:
///
///  * it has no triggers at all (the editor blocks this, but a corrupt row
///    could carry it), or
///  * whenever it matches, a network set to be the only one while it is on
///    ([Network.exclusive]) matches too and takes its place: any such network
///    for one that is not exclusive itself, an earlier one for one that is
///    (of two exclusive networks the first in the list is the one in use).
///    A network set to keep working through such a VPN ([Network.overlay])
///    is never taken the place of.
///
/// A network behind a broader one that is not exclusive is NOT dead: both are
/// in use at once, and a host goes by the first that has a rule for it. (Up to
/// 5.4 the first match alone was in use, and every network behind a broader
/// one was dead.)
///
/// The system Default (an [AlwaysTrigger] pinned last) is never reported.
/// Drives the "Never matches" dead-config badge (Doc-3 §3.5). Pure so it is
/// directly unit-testable.
Set<String> shadowedNetworkIds(List<Network> networksInOrder) {
  final dead = <String>{};
  for (var i = 0; i < networksInOrder.length; i++) {
    final net = networksInOrder[i];
    if (net.isFallback) continue;
    if (net.triggers.isEmpty) {
      dead.add(net.id);
      continue;
    }
    if (net.overlay) continue;
    // The networks that take this one's place whenever they match.
    final over = <Network>[
      for (var j = 0; j < networksInOrder.length; j++)
        if (j != i &&
            networksInOrder[j].exclusive &&
            !networksInOrder[j].isFallback &&
            (j < i || !net.exclusive))
          networksInOrder[j],
    ];
    if (over.isEmpty) continue;
    if (net.matchAll) {
      // Every trigger of [net] holds simultaneously whenever [net] matches.
      // Any single network of [over] guaranteed to match under that
      // conjunction shadows [net].
      if (_coveredByAnyAll(net.triggers, over)) dead.add(net.id);
    } else {
      final everyTriggerCovered = net.triggers.every((t) => _triggerCoveredBy(t, over));
      if (everyTriggerCovered) dead.add(net.id);
    }
  }
  return dead;
}

/// True if some network of [over] always matches whenever all
/// [targetTriggers] match simultaneously.
bool _coveredByAnyAll(List<NetworkTrigger> targetTriggers, List<Network> over) {
  for (final other in over) {
    if (other.triggers.isEmpty) continue;
    if (other.matchAll && !other.isFallback) {
      // An AND network matches whenever each of its own triggers is implied
      // by at least one trigger in [targetTriggers].
      final allImplied = other.triggers.every(
        (e) => targetTriggers.any((t) => _triggerCovers(e, t)),
      );
      if (allImplied) return true;
    } else {
      // An OR network matches whenever any of its triggers is implied by any
      // trigger in [targetTriggers].
      final anyImplied = other.triggers.any(
        (e) => targetTriggers.any((t) => _triggerCovers(e, t)),
      );
      if (anyImplied) return true;
    }
  }
  return false;
}

/// True if [t] is covered by any network of [over].
bool _triggerCoveredBy(NetworkTrigger t, List<Network> over) {
  for (final other in over) {
    if (other.triggers.isEmpty) continue;
    if (other.matchAll && !other.isFallback) {
      if (other.triggers.every((e) => _triggerCovers(e, t))) return true;
    } else {
      for (final e in other.triggers) {
        if (_triggerCovers(e, t)) return true;
      }
    }
  }
  return false;
}

/// Whether [broader] always fires for any state that would match [t] - i.e.
/// [t] is redundant behind [broader].
bool _triggerCovers(NetworkTrigger broader, NetworkTrigger t) {
  if (broader is AlwaysTrigger) return true;
  return switch (t) {
    SubnetTrigger(:final cidr) =>
      broader is SubnetTrigger && _cidrCovers(broader.cidr, cidr),
    SsidTrigger(:final ssid) => broader is SsidTrigger && broader.ssid == ssid,
    CellularTrigger() => broader is CellularTrigger ||
        (broader is ConnectivityTrigger &&
            broader.kind == ConnectivityKind.cellular),
    ConnectivityTrigger(:final kind) =>
      (broader is ConnectivityTrigger && broader.kind == kind) ||
          (kind == ConnectivityKind.cellular && broader is CellularTrigger),
    _ => false,
  };
}

/// True if the [broader] CIDR fully contains [inner]. Unparseable CIDRs never
/// cover (a malformed rule can't shadow anything).
bool _cidrCovers(String broader, String inner) {
  final b = Cidr.tryParse(broader);
  final i = Cidr.tryParse(inner);
  if (b == null || i == null) return false;
  return b.containsCidr(i);
}
