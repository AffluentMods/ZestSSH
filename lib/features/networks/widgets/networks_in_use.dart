import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../providers/network_providers.dart';
import '../engine/network_detector.dart';
import '../models/network.dart';
import '../models/network_trigger.dart';

/// The networks in use, in order of priority, as the screens show them:
/// the one chosen by hand alone, else every network that matches
/// ([effectiveNetworksProvider]). Empty until the first detection is in.
List<Network> networksInUse(WidgetRef ref) =>
    ref.watch(effectiveNetworksProvider).valueOrNull ?? const <Network>[];

/// The place of each network in use among them, by its id: 0 is the first,
/// the one a host goes by where it has a rule for the host.
Map<String, int> networksInUseRanks(WidgetRef ref) {
  final active = networksInUse(ref);
  return {for (var i = 0; i < active.length; i++) active[i].id: i};
}

/// Why each network in use matched (the rule that did), by its id. A network
/// chosen by hand has no entry where it does not match by itself.
Map<String, NetworkTrigger?> networksInUseReasons(WidgetRef ref) => {
      for (final m in ref.watch(activeNetworkMatchesProvider).valueOrNull ?? const <NetworkMatch>[])
        m.network.id: m.reason,
    };

/// What a network in use is marked with: "In use" where it is the only one,
/// "In use, priority 2" where several are, so their order is said in words.
/// [rank] is its place among the [count] in use, from 0.
String networkInUseLabel(AppLocalizations l10n, int rank, int count) =>
    count < 2 ? l10n.netInUse : l10n.netInUsePriority(rank + 1);

/// The names of the networks in use on one line: "Home + Tailscale"; with
/// more than [full] of them the first and how many more ("Home + 2 more"),
/// where there is no room for all.
String networkNamesShown(AppLocalizations l10n, List<String> names, {int full = 2}) {
  if (names.isEmpty) return '';
  if (names.length <= full) return names.join(' + ');
  return l10n.netNamesAndMore(names.first, names.length - 1);
}
