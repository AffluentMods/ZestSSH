// Several networks in use at once (5.5). A device at home with Tailscale up
// is on both: every network whose rules match is in use, the list's order is
// their priority, and each host goes by the first of them that has a rule
// for it. A network set to be the only one while it is on (a VPN that takes
// all traffic) turns the others off, but for those set to keep working
// through such a VPN (Tailscale over a work VPN). Up to 5.4 the first network
// that matched was the one in use. Made-up hosts and addresses.

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/core/theme/group_color.dart';
import 'package:zestssh/database/daos/connections_dao.dart';
import 'package:zestssh/database/daos/identities_dao.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/database/tables/port_forward_network_overrides.dart';
import 'package:zestssh/features/hosts/data/host_network_overrides_repository.dart';
import 'package:zestssh/features/hosts/models/host_network_override.dart';
import 'package:zestssh/features/networks/data/network_repository.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/features/networks/engine/network_detector.dart';
import 'package:zestssh/features/networks/engine/network_state.dart';
import 'package:zestssh/features/networks/models/network.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart';

Network _net(
  String id, {
  required List<NetworkTrigger> triggers,
  bool exclusive = false,
  bool overlay = false,
  String? reachVia,
}) =>
    Network(
      id: id,
      name: id,
      color: GroupColor.blue,
      icon: LucideIcons.globe,
      triggers: triggers,
      isFallback: false,
      exclusive: exclusive,
      overlay: overlay,
      bringUpVpn: reachVia,
    );

// The list the examples use: Home > Tailscale > Work VPN, then Default.
final _home = _net('Home', triggers: const [SubnetTrigger('192.168.10.0/24')]);
final _tailscale = _net('Tailscale', triggers: const [SubnetTrigger('100.64.0.0/10')]);
final _tailscaleKept = _net('Tailscale', triggers: const [SubnetTrigger('100.64.0.0/10')], overlay: true);
final _work = _net('Work VPN', triggers: const [SubnetTrigger('10.50.0.0/16')], exclusive: true);
final _default = Network.systemDefault();

const _atHome = NetworkState(localAddresses: ['192.168.10.40'], connectivityKind: ConnectivityKind.wifi);
const _atHomeWithTailscale =
    NetworkState(localAddresses: ['192.168.10.40', '100.64.0.7'], connectivityKind: ConnectivityKind.wifi);
const _onTheRoad = NetworkState(localAddresses: ['203.0.113.9', '100.64.0.7'], connectivityKind: ConnectivityKind.cellular);
const _nowhere = NetworkState(localAddresses: ['203.0.113.9'], connectivityKind: ConnectivityKind.cellular);
const _workVpnAtHome =
    NetworkState(localAddresses: ['192.168.10.40', '10.50.0.33'], connectivityKind: ConnectivityKind.wifi);
const _workVpnAndTailscaleAtHome = NetworkState(
  localAddresses: ['192.168.10.40', '100.64.0.7', '10.50.0.33'],
  connectivityKind: ConnectivityKind.wifi,
);

Connection _host(String id, {String address = 'saved.example.com', bool? chosenOnly, String? connectVia}) {
  final now = DateTime.utc(2026);
  return Connection(
    id: id,
    label: id,
    host: address,
    port: 22,
    connectViaId: connectVia,
    networksAllowOnly: chosenOnly,
    colorIndex: 0,
    protocol: 'ssh',
    zlibCompression: false,
    keepAliveSeconds: 0,
    envVars: '',
    forwardAgent: false,
    compatibilityMode: false,
    sortOrder: 0,
    sizeTier: 1,
    pinned: false,
    monitored: false,
    createdAt: now,
    updatedAt: now,
  );
}

HostNetworkOverride _rule(String host, Network network, {String? address, bool? skip}) => HostNetworkOverride(
      id: '$host-${network.id}',
      hostId: host,
      networkId: network.id,
      address: address,
      skipHost: skip,
    );

List<String> _names(List<NetworkMatch> matches) => [for (final m in matches) m.network.name];

void main() {
  group('the networks in use', () {
    final detector = NetworkDetector(_Networks(const []));
    List<String> inUse(List<Network> list, NetworkState state) => _names(detector.activeMatches(list, state));

    test('every network that matches is in use, in the order of the list', () {
      final list = [_home, _tailscale, _default];
      expect(inUse(list, _atHomeWithTailscale), ['Home', 'Tailscale']);
      expect(inUse([_tailscale, _home, _default], _atHomeWithTailscale), ['Tailscale', 'Home']);
      expect(inUse(list, _atHome), ['Home']);
      expect(inUse(list, _onTheRoad), ['Tailscale']);
    });

    test('the Default is in use only where nothing else matches, as it always was', () {
      expect(inUse([_home, _tailscale, _default], _nowhere), ['Default']);
      expect(inUse([_home, _tailscale, _default], _atHome), isNot(contains('Default')));
    });

    test('each network in use says why it matched', () {
      final matches = detector.activeMatches([_home, _tailscale, _default], _atHomeWithTailscale);
      expect(matches[0].reason, isA<SubnetTrigger>().having((t) => t.cidr, 'cidr', '192.168.10.0/24'));
      expect(matches[1].reason, isA<SubnetTrigger>().having((t) => t.cidr, 'cidr', '100.64.0.0/10'));
    });

    test('a VPN that takes all traffic is the only network in use: the home address is still there, home is not', () {
      final list = [_home, _tailscale, _work, _default];
      expect(inUse(list, _workVpnAtHome), ['Work VPN']);
      // With no network that keeps working through it, it stands alone
      // wherever it is in the list.
      expect(inUse(list, _workVpnAndTailscaleAtHome), ['Work VPN']);
      expect(inUse([_work, _home, _tailscale, _default], _workVpnAndTailscaleAtHome), ['Work VPN']);
    });

    test('Tailscale set to keep working stays in use beside the work VPN, in its place in the order', () {
      final list = [_home, _tailscaleKept, _work, _default];
      expect(inUse(list, _atHomeWithTailscale), ['Home', 'Tailscale']);
      expect(inUse(list, _onTheRoad), ['Tailscale']);
      expect(inUse(list, _workVpnAndTailscaleAtHome), ['Tailscale', 'Work VPN']);
      expect(inUse([_home, _work, _tailscaleKept, _default], _workVpnAndTailscaleAtHome), ['Work VPN', 'Tailscale']);
      expect(inUse(list, _workVpnAtHome), ['Work VPN']);
    });

    test('of two networks each set to be the only one, the first in the list is', () {
      final lab = _net('Lab VPN', triggers: const [SubnetTrigger('192.168.20.0/24')], exclusive: true);
      const both = NetworkState(localAddresses: ['10.50.0.33', '192.168.20.8'], connectivityKind: ConnectivityKind.wifi);
      expect(inUse([_work, lab, _default], both), ['Work VPN']);
      expect(inUse([lab, _work, _default], both), ['Lab VPN']);
    });

    test('the first of them is what detect and detectMatch give', () async {
      final d = NetworkDetector(_Networks([_home, _tailscale, _default]));
      expect((await d.detectFromState(_atHomeWithTailscale)).name, 'Home');
      expect((await d.detectMatchFromState(_onTheRoad)).network.name, 'Tailscale');
      expect(_names(await d.detectActiveFromState(_atHomeWithTailscale)), ['Home', 'Tailscale']);
    });
  });

  group('the network a host goes by', () {
    ({String network, String? address}) pick(Connection host, List<Network> active, List<HostNetworkOverride> rules) {
      final picked = ConnectionResolver.pickForHost(
        host: host,
        active: active,
        rules: {for (final r in rules) r.networkId: r},
      );
      return (network: picked.network.name, address: picked.rule?.address);
    }

    final both = [_home, _tailscale];

    test('the first network in use that has a rule for it', () {
      final nas = _host('nas');
      expect(pick(nas, both, [_rule('nas', _tailscale, address: '100.64.0.20')]), (network: 'Tailscale', address: '100.64.0.20'));
      expect(
        pick(nas, both, [
          _rule('nas', _home, address: '192.168.10.20'),
          _rule('nas', _tailscale, address: '100.64.0.20'),
        ]),
        (network: 'Home', address: '192.168.10.20'),
      );
      expect(
        pick(nas, [_tailscale, _home], [
          _rule('nas', _home, address: '192.168.10.20'),
          _rule('nas', _tailscale, address: '100.64.0.20'),
        ]),
        (network: 'Tailscale', address: '100.64.0.20'),
      );
    });

    test('with no rule on any of them it connects by its own settings, on the first network', () {
      expect(pick(_host('vps'), both, const []), (network: 'Home', address: null));
      // A rule for a network that is not in use is not asked.
      expect(pick(_host('vps'), both, [_rule('vps', _work, address: '10.50.0.9')]), (network: 'Home', address: null));
    });

    test('a network that denies it is not a way: the next one is asked', () {
      final db = _host('db');
      expect(
        pick(db, both, [_rule('db', _home, skip: true), _rule('db', _tailscale, address: '100.64.0.30')]),
        (network: 'Tailscale', address: '100.64.0.30'),
      );
      // Denied on one and no way on another: refused, and the one that denies is named.
      expect(
        () => pick(db, both, [_rule('db', _tailscale, skip: true)]),
        throwsA(isA<HostUnreachableException>()
            .having((e) => e.networkName, 'network', 'Tailscale')
            .having((e) => e.notChosen, 'not chosen', isFalse)),
      );
    });

    test('a host on chosen networks only goes by the first in use that allows it, and is refused with none', () {
      final vault = _host('vault', chosenOnly: true);
      expect(pick(vault, both, [_rule('vault', _tailscale, skip: false)]), (network: 'Tailscale', address: null));
      expect(
        () => pick(vault, both, const []),
        throwsA(isA<HostUnreachableException>().having((e) => e.notChosen, 'not chosen', isTrue)),
      );
      expect(
        () => pick(vault, both, [_rule('vault', _home, skip: true)]),
        throwsA(isA<HostUnreachableException>().having((e) => e.notChosen, 'not chosen', isFalse)),
      );
    });

    test('an Allow with nothing else on a host that is on any network is not a way of its own', () {
      expect(
        pick(_host('web'), both, [_rule('web', _home, skip: false), _rule('web', _tailscale, address: '100.64.0.40')]),
        (network: 'Tailscale', address: '100.64.0.40'),
      );
    });

    test('with one network in use it is what 5.4 did', () {
      for (final chosenOnly in [null, false, true]) {
        final host = _host('h', chosenOnly: chosenOnly);
        for (final rule in <HostNetworkOverride?>[
          null,
          _rule('h', _home, address: '192.168.10.50'),
          _rule('h', _home, skip: true),
          _rule('h', _home, skip: false),
        ]) {
          final was = ConnectionResolver.isReachable(host: host, override: rule);
          Object? got;
          try {
            got = ConnectionResolver.pickForHost(host: host, active: [_home], rules: {_home.id: rule});
          } on HostUnreachableException catch (e) {
            got = e;
          }
          final why = 'chosen only: $chosenOnly, rule: ${rule?.address ?? rule?.skipHost}';
          if (was) {
            final picked = got as ({Network network, HostNetworkOverride? rule});
            expect(picked.network.name, 'Home', reason: why);
            expect(picked.rule, same(rule), reason: why);
          } else {
            expect(got, isA<HostUnreachableException>(), reason: why);
            expect((got as HostUnreachableException).notChosen, rule?.skipHost != true, reason: why);
          }
        }
      }
    });
  });

  group('a connection, from the device\'s state to the address dialled', () {
    final hosts = {
      'nas': _host('nas', address: 'nas.example.com'),
      'vps': _host('vps', address: 'vps.example.com'),
      'bastion': _host('bastion', address: 'bastion.example.com'),
    };
    final rules = [
      _rule('nas', _home, address: '192.168.10.20'),
      _rule('nas', _tailscaleKept, address: '100.64.0.20'),
      _rule('vps', _tailscaleKept, address: '100.64.0.21'),
    ];

    ConnectionResolver resolver(List<Network> list, NetworkState state, {String? byHand}) => ConnectionResolver(
          connections: _Hosts(hosts),
          identities: _NoKeys(),
          overrides: _Rules(rules),
          networks: _Networks(list),
          detector: _DetectorAt(_Networks(list), state),
          manualOverride: ValueNotifier<String?>(byHand),
        );

    final list = [_home, _tailscaleKept, _work, _default];

    test('at home with Tailscale up: the homelab direct, the VPS over Tailscale', () async {
      final r = resolver(list, _atHomeWithTailscale);
      final nas = await r.resolve('nas');
      expect((nas.address, nas.network.name), ('192.168.10.20', 'Home'));
      final vps = await r.resolve('vps');
      expect((vps.address, vps.network.name), ('100.64.0.21', 'Tailscale'));
    });

    test('on the road: everything over Tailscale', () async {
      final r = resolver(list, _onTheRoad);
      expect((await r.resolve('nas')).address, '100.64.0.20');
      expect((await r.resolve('vps')).address, '100.64.0.21');
    });

    test('on the work VPN at home, Tailscale up: home is off though its address is there', () async {
      final r = resolver(list, _workVpnAndTailscaleAtHome);
      final nas = await r.resolve('nas');
      expect((nas.address, nas.network.name), ('100.64.0.20', 'Tailscale'));
      // Without Tailscale the work VPN is alone and the host is as saved.
      final alone = await resolver(list, _workVpnAtHome).resolve('nas');
      expect((alone.address, alone.network.name), ('nas.example.com', 'Work VPN'));
    });

    test('a network chosen by hand is the only one in use', () async {
      final r = resolver(list, _atHomeWithTailscale, byHand: 'Tailscale');
      expect((await r.currentNetworks()).map((n) => n.name), ['Tailscale']);
      expect((await r.resolve('nas')).address, '100.64.0.20');
    });

    test('a network\'s Reach via host carries a host only where the host goes by that network', () async {
      final tailscaleVia = _net('Tailscale', triggers: const [SubnetTrigger('100.64.0.0/10')], reachVia: 'bastion');
      final r = resolver([_home, tailscaleVia, _default], _atHomeWithTailscale);
      // nas goes by Home (its rule there): no jump. vps goes by Tailscale: through its Reach via host.
      expect((await r.resolve('nas')).jumpChain, isEmpty);
      expect((await r.resolve('vps')).jumpChain, ['bastion']);
      expect((await r.resolve('vps')).bringUpVpnHostId, 'bastion');
    });

    test('resolveAmong takes networks looked up once; resolveOn one network alone', () async {
      final r = resolver(list, _atHomeWithTailscale);
      final active = await r.currentNetworks();
      expect(active.map((n) => n.name), ['Home', 'Tailscale']);
      expect((await r.resolveAmong(active, 'vps')).address, '100.64.0.21');
      expect((await r.resolveOn(_home, 'vps')).address, 'vps.example.com');
    });
  });

  group('the forwards a session starts by itself', () {
    late AppDatabase db;
    final at = DateTime.utc(2026, 12, 9);

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      await db.connectionsDao.insertConnection(ConnectionsCompanion(
        id: const Value('h1'),
        label: const Value('web-01'),
        host: const Value('web-01.example.com'),
        port: const Value(22),
        protocol: const Value('ssh'),
        createdAt: Value(at),
        updatedAt: Value(at),
      ));
      Future<void> rule(String id, {bool autoStart = true, String? networkId}) =>
          db.portForwardRulesDao.insertRule(PortForwardRulesCompanion.insert(
            id: id,
            connectionId: 'h1',
            type: 'local',
            bindPort: 8000 + id.length,
            remoteHost: 'localhost',
            remotePort: 80,
            autoStart: Value(autoStart),
            networkId: Value(networkId),
            createdAt: at,
          ));
      await rule('always');
      await rule('byHand', autoStart: false);
      await rule('homeOnly', networkId: 'home');
      await rule('tailscaleOnly', networkId: 'tailscale');
    });
    tearDown(() => db.close());

    Future<Set<String>> starting(List<String> networks) async =>
        (await db.portForwardRulesDao.getAutoStartRulesForNetworks('h1', networks)).map((r) => r.id).toSet();
    Future<void> set(String rule, String network, PortForwardNetworkState state) =>
        db.portForwardRulesDao.setNetworkOverrideState(ruleId: rule, networkId: network, state: state);

    test('a forward pinned to a network starts where that network is one of those in use', () async {
      expect(await starting(['home', 'tailscale']), {'always', 'homeOnly', 'tailscaleOnly'});
      expect(await starting(['tailscale']), {'always', 'tailscaleOnly'});
      expect(await starting(const []), {'always'});
    });

    test('a choice for a forward goes by the first network in use that has one', () async {
      await set('always', 'home', PortForwardNetworkState.off);
      await set('always', 'tailscale', PortForwardNetworkState.on);
      await set('byHand', 'tailscale', PortForwardNetworkState.on);
      expect(await starting(['home', 'tailscale']), {'homeOnly', 'tailscaleOnly', 'byHand'});
      expect(await starting(['tailscale', 'home']), {'always', 'homeOnly', 'tailscaleOnly', 'byHand'});
      // Inherit on the first network leaves the choice to the next.
      await set('always', 'home', PortForwardNetworkState.inherit);
      expect(await starting(['home', 'tailscale']), {'always', 'homeOnly', 'tailscaleOnly', 'byHand'});
    });

    test('with one network it is what it was', () async {
      await set('always', 'home', PortForwardNetworkState.off);
      await set('byHand', 'home', PortForwardNetworkState.on);
      for (final network in ['home', 'tailscale', 'office']) {
        expect(
          await starting([network]),
          (await db.portForwardRulesDao.getAutoStartRulesForNetwork('h1', network)).map((r) => r.id).toSet(),
          reason: network,
        );
      }
      expect(await starting(['home']), {'byHand', 'homeOnly'});
    });
  });
}

class _Networks implements NetworkRepository {
  _Networks(this._all);
  final List<Network> _all;

  @override
  Future<List<Network>> list() async => List.unmodifiable(_all);

  @override
  Future<Network?> get(String id) async {
    for (final n in _all) {
      if (n.id == id) return n;
    }
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('${invocation.memberName}');
}

/// The detector on a device in a state the test gives.
class _DetectorAt extends NetworkDetector {
  _DetectorAt(super.repo, this.state);
  final NetworkState state;

  @override
  Future<List<NetworkMatch>> detectActive({bool useSsid = false}) => detectActiveFromState(state);

  @override
  Future<Network> detect({bool useSsid = false}) => detectFromState(state);
}

class _Hosts implements ConnectionsDao {
  _Hosts(this._byId);
  final Map<String, Connection> _byId;

  @override
  Future<Connection?> getById(String id) async => _byId[id];

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('${invocation.memberName}');
}

class _NoKeys implements IdentitiesDao {
  @override
  Future<Identity?> getById(String id) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('${invocation.memberName}');
}

class _Rules implements HostNetworkOverridesRepository {
  _Rules(this._all);
  final List<HostNetworkOverride> _all;

  @override
  Future<HostNetworkOverride?> getForHostAndNetwork({required String hostId, required String networkId}) async {
    for (final o in _all) {
      if (o.hostId == hostId && o.networkId == networkId) return o;
    }
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('${invocation.memberName}');
}
