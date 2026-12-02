import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/database/tables/port_forward_network_overrides.dart';
import 'package:zestssh/features/hosts/data/host_network_overrides_repository.dart';
import 'package:zestssh/features/hosts/models/host_network_override.dart';
import 'package:zestssh/features/networks/data/network_repository.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

import '../../helpers/memory_store_backend.dart';

/// What a host has set for one network (another address, a jump host, "skip this host here"), and a
/// forward's switch for one network, between two devices that sync: taken off on one, it goes on
/// the other too and does not come back. (A removal made no mark: the other device kept its row and
/// sent it with its next push, and the first took it for a new one. The host went to the address
/// that had been taken off it again; the forward was On for the network again, and started by
/// itself there.) And what was set for a host, a network or a forward that is deleted elsewhere goes
/// with it, also where the device that deleted it marked none of those rows.
class _Device {
  _Device(this.db, FlutterSecureStorage storage, SettingsService settings)
      : service = memoryDataService(db, storage, settings);

  final AppDatabase db;
  final SyncDataService service;
  static const key = [7, 7, 7];
  Map<String, String>? base;

  /// What it sends: what it holds, which is then what it last synced.
  Future<Map<String, dynamic>> push() async {
    final blob = await service.gatherAll();
    base = SyncDataService.itemHashes(blob, key);
    return blob;
  }

  /// A pull of [blob], merged with what it last synced, as the app's cycle does.
  Future<SyncRestoreResult> pull(Map<String, dynamic> blob) async {
    final result = await service.restoreAll(blob, merge: SyncMergeBase(key: key, base: base));
    expect(result.success, isTrue, reason: result.error);
    if (result.keptHere == 0) base = SyncDataService.itemHashes(blob, key);
    return result;
  }

  /// What its hosts have set for a network (a row that sets nothing is none: the host's own).
  Future<List<String>> settings() async => [
        for (final id in ['web', 'db', 'not-read-here'])
          for (final o in await HostNetworkOverridesRepository(db.networksDao).listForHost(id))
            '${o.hostId}|${o.networkId}|${o.address}',
      ];

  /// Its forwards' switches for a network (one on "follow the rule" is none).
  Future<List<String>> states() async => [
        for (final o in await db.portForwardRulesDao.getAllNetworkOverrides())
          if (o.state != 'inherit') '${o.ruleId}|${o.networkId}|${o.state}',
      ];

  Future<Set<String>> marks(String kind) async =>
      {for (final t in await db.tombstonesDao.getAll()) if (t.entityType == kind) t.entityId};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const storage = FlutterSecureStorage();
  final made = DateTime.utc(2026, 10, 1, 9);

  late _Device pc;
  late _Device phone;

  Future<void> seed(AppDatabase db) async {
    for (final id in ['web', 'db']) {
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: id, label: id, host: '192.168.10.${id.length}', createdAt: made, updatedAt: made));
    }
    for (final id in ['office', 'home']) {
      await db.into(db.networks).insert(NetworksCompanion.insert(
          id: id, name: id, iconCodePoint: 0xe318, createdAt: made, updatedAt: Value(made)));
    }
    await db.portForwardRulesDao.upsertRule(PortForwardRulesCompanion(
      id: const Value('fwd'),
      connectionId: const Value('web'),
      type: const Value('local'),
      bindAddress: const Value('127.0.0.1'),
      bindPort: const Value(8080),
      remoteHost: const Value('localhost'),
      remotePort: const Value(80),
      createdAt: Value(made),
      updatedAt: Value(made),
    ));
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    final settings = SettingsService(await SharedPreferences.getInstance());
    pc = _Device(AppDatabase.forTesting(NativeDatabase.memory()), storage, settings);
    phone = _Device(AppDatabase.forTesting(NativeDatabase.memory()), storage, settings);
    await seed(pc.db);
    // The PC sets the host up for Office and turns the forward on there, and the phone takes it.
    await HostNetworkOverridesRepository(pc.db.networksDao).replaceForHost('web', [
      const HostNetworkOverride(id: '', hostId: 'web', networkId: 'office', address: '192.168.20.7'),
      const HostNetworkOverride(id: '', hostId: 'web', networkId: 'home', address: '10.50.0.7'),
    ]);
    await pc.db.portForwardRulesDao
        .setNetworkOverrideState(ruleId: 'fwd', networkId: 'office', state: PortForwardNetworkState.on);
    await phone.pull(await pc.push());
    await pc.pull(await phone.push());
    expect(await phone.settings(), unorderedEquals(['web|office|192.168.20.7', 'web|home|10.50.0.7']));
    expect(await phone.states(), ['fwd|office|on']);
  });

  tearDown(() async {
    await pc.db.close();
    await phone.db.close();
  });

  test("a host's setting for a network put back to the host's own goes on the other device too, and does not "
      'come back', () async {
    // Office is set back to "Use base" in the host's editor: only Home is left.
    await HostNetworkOverridesRepository(pc.db.networksDao).replaceForHost('web', [
      (await HostNetworkOverridesRepository(pc.db.networksDao).getForHostAndNetwork(hostId: 'web', networkId: 'home'))!,
    ]);
    expect(await pc.settings(), ['web|home|10.50.0.7']);
    expect((await HostNetworkOverridesRepository(pc.db.networksDao).getForHostAndNetwork(hostId: 'web', networkId: 'office'))
        ?.isEmpty, isNot(false), reason: 'on Office the host is on its own settings again');

    await phone.pull(await pc.push());
    expect(await phone.settings(), ['web|home|10.50.0.7'], reason: 'the removal travels');
    expect((await phone.db.networksDao.getOverride(hostId: 'web', networkId: 'office'))?.address, isNull);

    // The phone pushes for any reason; the PC pulls.
    await pc.pull(await phone.push());
    expect(await pc.settings(), ['web|home|10.50.0.7'], reason: 'it does not come back');
    await phone.pull(await pc.push());
    expect(await phone.settings(), ['web|home|10.50.0.7']);
  });

  test("a forward's switch for a network put back to follow the rule goes on the other device too, and does not "
      'come back', () async {
    await pc.db.portForwardRulesDao
        .setNetworkOverrideState(ruleId: 'fwd', networkId: 'office', state: PortForwardNetworkState.inherit);
    expect(await pc.states(), isEmpty);
    expect(await pc.db.portForwardRulesDao.effectiveStateForNetwork('fwd', 'office'), PortForwardNetworkState.inherit);

    await phone.pull(await pc.push());
    expect(await phone.states(), isEmpty, reason: 'the forward no longer starts by itself on Office there');
    expect(await phone.db.portForwardRulesDao.effectiveStateForNetwork('fwd', 'office'), PortForwardNetworkState.inherit);
    await pc.pull(await phone.push());
    expect(await pc.states(), isEmpty, reason: 'it does not come back');
  });

  test('a setting made again for the same host and network after it was put back travels, at once or later; and a '
      'row deleted here that was changed elsewhere after that stays', () async {
    final repo = HostNetworkOverridesRepository(pc.db.networksDao);
    await repo.replaceForHost('web', const []);
    await phone.pull(await pc.push());
    expect(await phone.settings(), isEmpty);

    await repo.replaceForHost('web', [
      const HostNetworkOverride(id: '', hostId: 'web', networkId: 'office', address: '192.168.20.99'),
    ]);
    await pc.db.portForwardRulesDao
        .setNetworkOverrideState(ruleId: 'fwd', networkId: 'office', state: PortForwardNetworkState.inherit);
    await pc.db.portForwardRulesDao
        .setNetworkOverrideState(ruleId: 'fwd', networkId: 'office', state: PortForwardNetworkState.off);
    await phone.pull(await pc.push());
    expect(await phone.settings(), ['web|office|192.168.20.99']);
    expect(await phone.states(), ['fwd|office|off']);
    await pc.pull(await phone.push());
    expect(await pc.settings(), ['web|office|192.168.20.99']);
    expect(await pc.states(), ['fwd|office|off']);

    // Deleted on the PC (as with its host or network), and changed on the phone after that: the
    // later change stands.
    final row = (await pc.db.networksDao.getOverride(hostId: 'web', networkId: 'office'))!;
    await pc.db.networksDao.deleteOverride(row.id);
    await (phone.db.update(phone.db.hostNetworkOverrides)..where((t) => t.id.equals(row.id))).write(
        HostNetworkOverridesCompanion(
            address: const Value('192.168.20.100'), updatedAt: Value(DateTime.now().add(const Duration(minutes: 1)))));
    final sent = await pc.push();
    await phone.pull(sent);
    expect(await phone.settings(), ['web|office|192.168.20.100']);
    await pc.pull(await phone.push());
    expect(await pc.settings(), ['web|office|192.168.20.100']);
  });

  test('a host deleted on a device that marked none of its rows takes what was set for it with it here, and those '
      'rows are not taken back from a device that still holds them', () async {
    // The store as a device left it that deleted the host and its forward, and marked only those
    // two (as a version before the rows' own marks does).
    final now = DateTime.now().toIso8601String();
    final holdsAll = await phone.push();
    final older = <String, dynamic>{
      ...holdsAll,
      'connections': [for (final c in holdsAll['connections'] as List) if ((c as Map)['id'] != 'web') c],
      'port_forward_rules': <dynamic>[],
      'host_network_overrides': <dynamic>[],
      'port_forward_network_overrides': <dynamic>[],
      'tombstones': [
        {'entityType': 'connections', 'entityId': 'web', 'deletedAt': now},
        {'entityType': 'port_forward_rules', 'entityId': 'fwd', 'deletedAt': now},
      ],
    };
    final ids = {for (final o in await pc.db.networksDao.getAllOverrides()) o.id};
    final stateIds = {for (final o in await pc.db.portForwardRulesDao.getAllNetworkOverrides()) o.id};
    expect(ids, hasLength(2));

    await pc.pull(older);
    expect(await pc.db.connectionsDao.getById('web'), isNull);
    expect(await pc.settings(), isEmpty, reason: "the deleted host's settings for its networks go with it");
    expect(await pc.states(), isEmpty, reason: "and its forward's switch");
    expect(await pc.marks('host_network_overrides'), ids, reason: 'each with a mark, for the devices that hold them');
    expect(await pc.marks('port_forward_network_overrides'), stateIds);

    // A device that still holds those rows (it removed the host, and sweeps nothing) pushes them.
    final holdsOrphans = <String, dynamic>{
      ...older,
      'host_network_overrides': holdsAll['host_network_overrides'],
      'port_forward_network_overrides': holdsAll['port_forward_network_overrides'],
    };
    await pc.pull(holdsOrphans);
    expect(await pc.settings(), isEmpty, reason: 'not taken back');
    expect(await pc.states(), isEmpty);
  });

  test('a network deleted elsewhere takes what hosts and forwards had set for it with it; deleted here, its rows '
      'go with their marks', () async {
    await NetworkRepository(pc.db.networksDao).delete('office');
    expect(await pc.settings(), ['web|home|10.50.0.7']);
    expect(await pc.states(), isEmpty);
    expect(await pc.marks('host_network_overrides'), hasLength(1));
    expect(await pc.marks('port_forward_network_overrides'), hasLength(1));

    await phone.pull(await pc.push());
    expect(await phone.db.networksDao.getById('office'), isNull);
    expect(await phone.settings(), ['web|home|10.50.0.7']);
    expect(await phone.states(), isEmpty);
    await pc.pull(await phone.push());
    expect(await pc.settings(), ['web|home|10.50.0.7']);

    // And where the device that deleted a network marked none of its rows.
    final held = await pc.push();
    final older = <String, dynamic>{
      ...held,
      'networks': [for (final n in held['networks'] as List) if ((n as Map)['id'] != 'home') n],
      'host_network_overrides': <dynamic>[],
      'tombstones': [
        ...held['tombstones'] as List,
        {'entityType': 'networks', 'entityId': 'home', 'deletedAt': DateTime.now().toIso8601String()},
      ],
    };
    await phone.pull(older);
    expect(await phone.settings(), isEmpty);
  });

  test('what is set for a host that is not here, and was not deleted, is kept', () async {
    // A row for a host this device does not hold (one of a kind it does not read, say).
    final held = await pc.push();
    final blob = <String, dynamic>{
      ...held,
      'host_network_overrides': [
        ...held['host_network_overrides'] as List,
        {
          'id': 'o-elsewhere',
          'connectionId': 'not-read-here',
          'networkId': 'office',
          'address': '192.168.20.50',
          'createdAt': made.toIso8601String(),
          'updatedAt': made.toIso8601String(),
        },
      ],
    };
    await phone.pull(blob);
    expect(await phone.settings(), contains('not-read-here|office|192.168.20.50'));
    expect(await phone.marks('host_network_overrides'), isEmpty);
  });
}
