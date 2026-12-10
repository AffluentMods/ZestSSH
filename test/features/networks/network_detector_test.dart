import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/core/theme/group_color.dart';
import 'package:zestssh/features/networks/data/network_repository.dart';
import 'package:zestssh/features/networks/engine/network_detector.dart';
import 'package:zestssh/features/networks/engine/network_state.dart';
import 'package:zestssh/features/networks/models/network.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart';

/// Fake repository: holds an in-memory list and answers queries
/// synchronously. Lets us test the detector's logic without booting
/// SQLite or a Flutter binding.
class _FakeRepo implements NetworkRepository {
  _FakeRepo(this._networks);
  final List<Network> _networks;

  @override
  Future<List<Network>> list() async => _networks;

  // The detector only uses `list()` - the rest of the API can throw.
  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnsupportedError(
        'Method ${invocation.memberName} not used by NetworkDetector tests');
  }
}

Network _net({
  required String id,
  required String name,
  required List<NetworkTrigger> triggers,
  bool matchAll = false,
  bool isFallback = false,
  bool exclusive = false,
  bool overlay = false,
}) {
  return Network(
    id: id,
    name: name,
    color: GroupColor.blue,
    icon: LucideIcons.globe,
    triggers: triggers,
    matchAll: matchAll,
    exclusive: exclusive,
    overlay: overlay,
    isFallback: isFallback,
  );
}

void main() {
  group('NetworkDetector.detectFromState', () {
    test('matches by subnet trigger', () async {
      final detector = NetworkDetector(_FakeRepo([
        _net(
          id: 'home',
          name: 'Home',
          triggers: const [SubnetTrigger('10.50.0.0/16')],
        ),
        Network.systemDefault(),
      ]));
      final state = const NetworkState(
        localAddresses: ['10.50.5.7'],
        connectivityKind: ConnectivityKind.wifi,
      );
      final match = await detector.detectFromState(state);
      expect(match.id, 'home');
    });

    test('matches by SSID trigger', () async {
      final detector = NetworkDetector(_FakeRepo([
        _net(
          id: 'home',
          name: 'Home',
          triggers: const [SsidTrigger('home-net')],
        ),
        Network.systemDefault(),
      ]));
      final state = const NetworkState(
        localAddresses: ['192.0.2.5'],
        connectivityKind: ConnectivityKind.wifi,
        ssid: 'home-net',
      );
      final match = await detector.detectFromState(state);
      expect(match.id, 'home');
    });

    test('matches by cellular trigger', () async {
      final detector = NetworkDetector(_FakeRepo([
        _net(
          id: 'cell',
          name: 'Cellular',
          triggers: const [CellularTrigger()],
        ),
        Network.systemDefault(),
      ]));
      final state = const NetworkState(
        localAddresses: [],
        connectivityKind: ConnectivityKind.cellular,
      );
      final match = await detector.detectFromState(state);
      expect(match.id, 'cell');
    });

    test('matches by connectivity trigger (ethernet)', () async {
      final detector = NetworkDetector(_FakeRepo([
        _net(
          id: 'wired',
          name: 'Wired',
          triggers: const [ConnectivityTrigger(ConnectivityKind.ethernet)],
        ),
        Network.systemDefault(),
      ]));
      final state = const NetworkState(
        localAddresses: [],
        connectivityKind: ConnectivityKind.ethernet,
      );
      final match = await detector.detectFromState(state);
      expect(match.id, 'wired');
    });

    test('falls through to Default when nothing else matches', () async {
      final detector = NetworkDetector(_FakeRepo([
        _net(
          id: 'home',
          name: 'Home',
          triggers: const [SubnetTrigger('10.50.0.0/16')],
        ),
        _net(
          id: 'cell',
          name: 'Cellular',
          triggers: const [CellularTrigger()],
        ),
        Network.systemDefault(),
      ]));
      final state = const NetworkState(
        localAddresses: ['172.16.0.5'],
        connectivityKind: ConnectivityKind.wifi,
      );
      final match = await detector.detectFromState(state);
      expect(match.id, kDefaultNetworkId);
    });

    test('respects evaluation order (first match wins)', () async {
      // Same CIDR matches both - first one in the list should win.
      final detector = NetworkDetector(_FakeRepo([
        _net(
          id: 'first',
          name: 'First',
          triggers: const [SubnetTrigger('192.168.0.0/16')],
        ),
        _net(
          id: 'second',
          name: 'Second',
          triggers: const [SubnetTrigger('192.168.0.0/16')],
        ),
        Network.systemDefault(),
      ]));
      final state = const NetworkState(
        localAddresses: ['192.168.1.5'],
        connectivityKind: ConnectivityKind.wifi,
      );
      final match = await detector.detectFromState(state);
      expect(match.id, 'first');
    });

    test('synthesises a default if repository returns empty list', () async {
      final detector = NetworkDetector(_FakeRepo(const []));
      final state = const NetworkState(
        localAddresses: ['10.0.0.5'],
        connectivityKind: ConnectivityKind.wifi,
      );
      final match = await detector.detectFromState(state);
      expect(match.isFallback, isTrue);
      expect(match.id, kDefaultNetworkId);
    });

    test('OR-combines multiple triggers on a single network', () async {
      // Network matches if EITHER subnet OR ssid matches.
      final detector = NetworkDetector(_FakeRepo([
        _net(
          id: 'home',
          name: 'Home',
          triggers: const [
            SubnetTrigger('10.50.0.0/16'),
            SsidTrigger('home-wifi'),
          ],
        ),
        Network.systemDefault(),
      ]));
      // SSID matches, subnet doesn't.
      final state = const NetworkState(
        localAddresses: ['192.0.2.1'],
        connectivityKind: ConnectivityKind.wifi,
        ssid: 'home-wifi',
      );
      final match = await detector.detectFromState(state);
      expect(match.id, 'home');
    });

    test('skips invalid CIDR triggers gracefully', () async {
      final detector = NetworkDetector(_FakeRepo([
        _net(
          id: 'broken',
          name: 'Broken',
          triggers: const [SubnetTrigger('not-a-cidr')],
        ),
        Network.systemDefault(),
      ]));
      final state = const NetworkState(
        localAddresses: ['10.0.0.5'],
        connectivityKind: ConnectivityKind.wifi,
      );
      final match = await detector.detectFromState(state);
      expect(match.id, kDefaultNetworkId);
    });

    test('AND-combines triggers when matchAll is true', () async {
      final detector = NetworkDetector(_FakeRepo([
        _net(
          id: 'corp-vpn',
          name: 'Corp VPN',
          matchAll: true,
          triggers: const [
            ConnectivityTrigger(ConnectivityKind.vpn),
            SubnetTrigger('10.90.0.0/16'),
          ],
        ),
        Network.systemDefault(),
      ]));

      // Only VPN is up, wrong subnet -> falls through to Default.
      expect(
        (await detector.detectFromState(const NetworkState(
          localAddresses: ['192.168.1.5'],
          connectivityKind: ConnectivityKind.wifi,
          vpnUp: true,
        )))
            .id,
        kDefaultNetworkId,
      );

      // Only subnet matches (e.g. stale IP), VPN is down -> falls through.
      expect(
        (await detector.detectFromState(const NetworkState(
          localAddresses: ['10.90.0.12'],
          connectivityKind: ConnectivityKind.wifi,
          vpnUp: false,
        )))
            .id,
        kDefaultNetworkId,
      );

      // Both VPN up AND subnet matches -> matches Corp VPN.
      final matched = await detector.detectFromState(const NetworkState(
        localAddresses: ['192.168.1.5', '10.90.0.12'],
        connectivityKind: ConnectivityKind.wifi,
        vpnUp: true,
      ));
      expect(matched.id, 'corp-vpn');
    });

    test('matchAll network with empty triggers never matches', () async {
      final detector = NetworkDetector(_FakeRepo([
        _net(id: 'empty-and', name: 'Empty', matchAll: true, triggers: const []),
        Network.systemDefault(),
      ]));
      final match = await detector.detectFromState(const NetworkState(
        localAddresses: ['10.0.0.5'],
        connectivityKind: ConnectivityKind.wifi,
        vpnUp: true,
      ));
      expect(match.id, kDefaultNetworkId);
    });
  });

  group('NetworkDetector.shadowedNetworkIds with matchAll', () {
    // From 5.5 every network that matches is in use at once, so a broader
    // network takes a narrower one's place only where it is set to be the
    // only one while it is on.
    test('an OR network before an AND network does not shadow it: both are in use', () {
      final shadowed = shadowedNetworkIds([
        _net(id: 'any-vpn', name: 'Any VPN', triggers: const [ConnectivityTrigger(ConnectivityKind.vpn)]),
        _net(
          id: 'corp-vpn',
          name: 'Corp VPN',
          matchAll: true,
          triggers: const [ConnectivityTrigger(ConnectivityKind.vpn), SubnetTrigger('10.90.0.0/16')],
        ),
        Network.systemDefault(),
      ]);
      expect(shadowed, isEmpty);
    });

    test('a network that keeps working through a full-tunnel VPN is never shadowed by one', () {
      final shadowed = shadowedNetworkIds([
        _net(
          id: 'tailnet',
          name: 'Tailnet',
          overlay: true,
          matchAll: true,
          triggers: const [ConnectivityTrigger(ConnectivityKind.vpn), SubnetTrigger('10.90.0.0/16')],
        ),
        _net(id: 'any-vpn', name: 'Any VPN', exclusive: true, triggers: const [ConnectivityTrigger(ConnectivityKind.vpn)]),
        Network.systemDefault(),
      ]);
      expect(shadowed, isEmpty);
    });

    test('an only-this network shadows a narrower one, below it or above it', () {
      Network narrow() => _net(
            id: 'corp-vpn',
            name: 'Corp VPN',
            matchAll: true,
            triggers: const [ConnectivityTrigger(ConnectivityKind.vpn), SubnetTrigger('10.90.0.0/16')],
          );
      Network only() =>
          _net(id: 'any-vpn', name: 'Any VPN', exclusive: true, triggers: const [ConnectivityTrigger(ConnectivityKind.vpn)]);
      expect(shadowedNetworkIds([only(), narrow(), Network.systemDefault()]), {'corp-vpn'});
      expect(shadowedNetworkIds([narrow(), only(), Network.systemDefault()]), {'corp-vpn'});
    });

    test('OR network before AND network shadows the narrower AND network', () {
      final shadowed = shadowedNetworkIds([
        _net(
          id: 'any-vpn',
          name: 'Any VPN',
          exclusive: true,
          triggers: const [ConnectivityTrigger(ConnectivityKind.vpn)],
        ),
        _net(
          id: 'corp-vpn',
          name: 'Corp VPN',
          matchAll: true,
          triggers: const [
            ConnectivityTrigger(ConnectivityKind.vpn),
            SubnetTrigger('10.90.0.0/16'),
          ],
        ),
        Network.systemDefault(),
      ]);
      expect(shadowed, contains('corp-vpn'));
      expect(shadowed, isNot(contains('any-vpn')));
    });

    test('AND network before broader OR network does NOT shadow the OR network',
        () {
      final shadowed = shadowedNetworkIds([
        _net(
          id: 'corp-vpn',
          name: 'Corp VPN',
          matchAll: true,
          triggers: const [
            ConnectivityTrigger(ConnectivityKind.vpn),
            SubnetTrigger('10.90.0.0/16'),
          ],
        ),
        _net(
          id: 'any-vpn',
          name: 'Any VPN',
          triggers: const [ConnectivityTrigger(ConnectivityKind.vpn)],
        ),
        Network.systemDefault(),
      ]);
      expect(shadowed, isEmpty);
    });

    test('broader AND shadows narrower AND; disjoint ANDs do not shadow', () {
      final shadowed = shadowedNetworkIds([
        _net(
          id: 'vpn-10',
          name: 'VPN 10/8',
          exclusive: true,
          matchAll: true,
          triggers: const [
            ConnectivityTrigger(ConnectivityKind.vpn),
            SubnetTrigger('10.0.0.0/8'),
          ],
        ),
        _net(
          id: 'vpn-10-99',
          name: 'VPN 10.99/16',
          matchAll: true,
          triggers: const [
            ConnectivityTrigger(ConnectivityKind.vpn),
            SubnetTrigger('10.90.0.0/16'),
          ],
        ),
        _net(
          id: 'vpn-172',
          name: 'VPN 172.16/12',
          matchAll: true,
          triggers: const [
            ConnectivityTrigger(ConnectivityKind.vpn),
            SubnetTrigger('172.16.0.0/12'),
          ],
        ),
        Network.systemDefault(),
      ]);
      expect(shadowed, {'vpn-10-99'});
    });
  });
}
