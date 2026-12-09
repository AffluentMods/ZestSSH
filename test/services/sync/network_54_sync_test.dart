import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/models/host_network_override.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/features/orchards/sync/item_store.dart';
import 'package:zestssh/services/auto_sync_service.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';
import 'package:zestssh/services/sync_service.dart';

import '../../helpers/memory_store_backend.dart';
import '../../helpers/older_sync_device.dart';

SyncDataService _service(
  AppDatabase db,
  FlutterSecureStorage storage,
  SettingsService s,
) =>
    SyncDataService(
      database: db,
      connectionsDao: db.connectionsDao,
      identitiesDao: db.identitiesDao,
      groupsDao: db.connectionGroupsDao,
      knownHostsDao: db.knownHostsDao,
      snippetsDao: db.snippetsDao,
      snippetCategoriesDao: db.snippetCategoriesDao,
      portForwardRulesDao: db.portForwardRulesDao,
      networksDao: db.networksDao,
      connectionTagsDao: db.connectionTagsDao,
      secureStorage: storage,
      settingsService: s,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  FlutterSecureStorage.setMockInitialValues({});
  const storage = FlutterSecureStorage();

  late AppDatabase src;
  late AppDatabase dst;
  setUp(() {
    src = AppDatabase.forTesting(NativeDatabase.memory());
    dst = AppDatabase.forTesting(NativeDatabase.memory());
  });
  tearDown(() async {
    await src.close();
    await dst.close();
  });

  Future<SettingsService> settings() async {
    SharedPreferences.setMockInitialValues(const {});
    return SettingsService(await SharedPreferences.getInstance());
  }

  Future<void> insertHost(
    AppDatabase db,
    String id, {
    bool? networksAllowOnly,
    DateTime? at,
  }) =>
      db.connectionsDao.insertConnection(ConnectionsCompanion(
        id: Value(id),
        label: Value(id),
        host: Value('$id.example.com'),
        port: const Value(22),
        protocol: const Value('ssh'),
        networksAllowOnly: Value(networksAllowOnly),
        createdAt: Value(DateTime.utc(2026)),
        updatedAt: Value(at ?? DateTime.utc(2026)),
      ));

  Future<void> insertNet(
    AppDatabase db,
    String id, {
    bool? matchAll,
    DateTime? at,
  }) =>
      db.networksDao.insertNetwork(NetworksCompanion(
        id: Value(id),
        name: Value(id),
        colorIndex: const Value(0),
        iconCodePoint: const Value(0xe000),
        triggersJson: const Value('[]'),
        matchAll: Value(matchAll),
        isFallback: const Value(false),
        sortOrder: const Value(0),
        createdAt: Value(DateTime.utc(2026)),
        updatedAt: Value(at ?? DateTime.utc(2026)),
      ));

  test(
      'networks.matchAll and connections.networksAllowOnly travel in rowExtras and round-trip including false',
      () async {
    await insertHost(src, 'h-plain');
    await insertHost(src, 'h-allow', networksAllowOnly: true);
    await insertHost(src, 'h-off', networksAllowOnly: false);

    await insertNet(src, 'n-plain');
    await insertNet(src, 'n-and', matchAll: true);
    await insertNet(src, 'n-or-again', matchAll: false);

    // Explicit allow override row (`skipHost: false`, no other fields).
    await src.networksDao.upsertOverride(HostNetworkOverridesCompanion(
      id: const Value('ov-allow'),
      connectionId: const Value('h-allow'),
      networkId: const Value('n-and'),
      skipHost: const Value(false),
      createdAt: Value(DateTime.utc(2026)),
      updatedAt: Value(DateTime.utc(2026)),
    ));

    final s = await settings();
    final blob = await _service(src, storage, s).gatherAll();

    // Never inside the rows themselves (pre-5.4 versions hash rows whole).
    expect(
      [
        for (final c in blob['connections'] as List)
          (c as Map).containsKey('networksAllowOnly')
      ],
      everyElement(isFalse),
    );
    expect(
      [
        for (final n in blob['networks'] as List)
          (n as Map).containsKey('matchAll')
      ],
      everyElement(isFalse),
    );

    final extras = blob[SyncDataService.rowExtrasKey] as Map;
    expect(extras['connections'], {
      'h-allow': {'networksAllowOnly': true},
      'h-off': {'networksAllowOnly': false},
    });
    expect(extras['networks'], {
      'n-and': {'matchAll': true},
      'n-or-again': {'matchAll': false},
    });

    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);

    expect(
      {for (final c in await dst.connectionsDao.getAll()) c.id: c.networksAllowOnly},
      {'h-plain': null, 'h-allow': true, 'h-off': false},
    );
    expect(
      {for (final n in await dst.networksDao.getAll()) n.id: n.matchAll},
      {'n-plain': null, 'n-and': true, 'n-or-again': false},
    );
    final restoredOv = await dst.networksDao
        .getOverride(hostId: 'h-allow', networkId: 'n-and');
    expect(restoredOv, isNotNull);
    expect(restoredOv!.skipHost, isFalse);
  });

  test(
      'older rows without matchAll or networksAllowOnly keys preserve local settings',
      () async {
    await insertHost(dst, 'h1', networksAllowOnly: true);
    await insertNet(dst, 'n1', matchAll: true);

    final s = await settings();
    final blob = await _service(dst, storage, s).gatherAll();
    blob.remove(SyncDataService.rowExtrasKey);
    // Simulate a newer edit from a pre-5.4 build (no row extras).
    (blob['connections'] as List).first['label'] = 'h1 renamed';
    (blob['connections'] as List).first['updatedAt'] =
        DateTime.utc(2026, 2).toIso8601String();
    (blob['networks'] as List).first['name'] = 'n1 renamed';
    (blob['networks'] as List).first['updatedAt'] =
        DateTime.utc(2026, 2).toIso8601String();

    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);

    final h1 = (await dst.connectionsDao.getById('h1'))!;
    expect(h1.label, 'h1 renamed');
    expect(h1.networksAllowOnly, isTrue);

    final n1 = (await dst.networksDao.getById('n1'))!;
    expect(n1.name, 'n1 renamed');
    expect(n1.matchAll, isTrue);
  });

  test('Orchard writtenOnlyWhenSet covers new columns and explicit allow is non-empty',
      () {
    expect(
      OrchardItemStore.writtenOnlyWhenSet['connections'],
      contains('networks_allow_only'),
    );
    expect(
      OrchardItemStore.writtenOnlyWhenSet['networks'],
      contains('match_all'),
    );

    const explicitAllow = HostNetworkOverride(
      id: 'ov1',
      hostId: 'h1',
      networkId: 'n1',
      skipHost: false,
    );
    expect(explicitAllow.isEmpty, isFalse);
    expect(explicitAllow.isExplicitAllow, isTrue);

    const empty = HostNetworkOverride(
      id: 'ov2',
      hostId: 'h1',
      networkId: 'n1',
    );
    expect(empty.isEmpty, isTrue);
    expect(empty.isExplicitAllow, isFalse);
  });

  test(
      '5.4 matchAll, networksAllowOnly, and explicit allow settle cleanly with an OlderSyncDevice without a push loop',
      () async {
    const fast = {'memory': 65536, 'iterations': 3, 'parallelism': 4};
    final salt = SyncService.generateSalt();
    final dek = SyncService.generateDek();
    final mek = await SyncService.deriveKey('test-pass', salt, params: fast);
    final verHash = await SyncService.computeVerificationHash(mek);
    final s = await settings();
    final memory = MemoryStore();
    final backend = MemoryStoreBackend(memory);

    await insertNet(src, 'n-vpn');
    await insertHost(src, 'h-corp');

    final v1 = (await backend.push(
      data: await _service(src, storage, s).gatherAll(forSync: true),
      dek: dek,
      salt: salt,
      verificationHash: verHash,
      wrappedDekPassword: await SyncService.wrapDek(dek, mek),
      createOnly: true,
      argon2Params: fast,
    ))
        .version;
    await s.setSyncServerVersion(v1);
    await s.setLastSyncTime(DateTime.now());

    final sync = AutoSyncService(
      syncDataService: _service(src, storage, s),
      settingsService: s,
      secureStorage: storage,
      resolveBackend: () => backend,
    );
    addTearDown(sync.dispose);
    await storage.write(key: 'sync_salt', value: base64Encode(salt));
    await sync.storeSyncCredentials(dek, verHash, argon2Params: fast);

    final older = OlderSyncDevice(
      backend: MemoryStoreBackend(memory),
      dek: dek,
      salt: salt,
      verificationHash: verHash,
      argon2Params: fast,
    );
    expect(await older.cycle(), isFalse);

    // 5.4 enables matchAll on the network, networksAllowOnly on the host,
    // and adds an explicit allow row (skipHost: false).
    final now = DateTime.now();
    await (src.update(src.networks)..where((n) => n.id.equals('n-vpn')))
        .write(NetworksCompanion(matchAll: const Value(true), updatedAt: Value(now)));
    await (src.update(src.connections)..where((c) => c.id.equals('h-corp')))
        .write(ConnectionsCompanion(
            networksAllowOnly: const Value(true), updatedAt: Value(now)));
    await src.networksDao.upsertOverride(HostNetworkOverridesCompanion.insert(
      id: 'ov-allow',
      connectionId: 'h-corp',
      networkId: 'n-vpn',
      skipHost: const Value(false),
      createdAt: now,
      updatedAt: now,
    ));
    await s.setSyncDirty(true);

    await sync.triggerSync();
    expect(sync.syncError.value, isNull);

    // Older device pulls and settles without pushing back; 5.4 keeps its values.
    expect(await older.cycle(), isFalse,
        reason: 'older device must not re-push on 5.4 rowExtras');
    final before = (await backend.getStatus()).version;
    await sync.triggerSync();
    expect((await backend.getStatus()).version, before);

    expect((await src.networksDao.getById('n-vpn'))!.matchAll, isTrue);
    expect((await src.connectionsDao.getById('h-corp'))!.networksAllowOnly, isTrue);
    expect(
      (await src.networksDao.getOverride(hostId: 'h-corp', networkId: 'n-vpn'))!
          .skipHost,
      isFalse,
    );
  });

  test(
      'Orchard team record round-trips match_all, networks_allow_only, and skip_host=0 allow row; member without network stays fail-closed',
      () async {
    final teamSrc = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true);
    final teamSameCrate =
        AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true);
    final teamNoNetCrate =
        AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true);
    addTearDown(teamSrc.close);
    addTearDown(teamSameCrate.close);
    addTearDown(teamNoNetCrate.close);

    final storeSrc = OrchardItemStore(teamSrc);
    final storeSame = OrchardItemStore(teamSameCrate);
    final storeNoNet = OrchardItemStore(teamNoNetCrate);

    await teamSrc.customStatement(
        'UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
    await insertNet(teamSrc, 'net-corp', matchAll: true);
    await insertHost(teamSrc, 'h-team', networksAllowOnly: true);
    await teamSrc.networksDao.upsertOverride(HostNetworkOverridesCompanion.insert(
      id: 'ov-team',
      connectionId: 'h-team',
      networkId: 'net-corp',
      skipHost: const Value(false),
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    ));
    await teamSrc.customStatement(
        'UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');

    final netRecord = await storeSrc.read('network', 'net-corp');
    final hostRecord = await storeSrc.read('host', 'h-team');

    // Member who receives BOTH the network and host Crates gets match_all,
    // networks_allow_only, and the explicit allow row for net-corp.
    await teamSameCrate.customStatement(
        'UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
    await storeSame.write('network', 'net-corp', data: netRecord, editedAt: 1);
    await storeSame.write('host', 'h-team', data: hostRecord, editedAt: 1);
    await teamSameCrate.customStatement(
        'UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');

    final gotNet = (await teamSameCrate.networksDao.getById('net-corp'))!;
    final gotHost = (await teamSameCrate.connectionsDao.getById('h-team'))!;
    final gotOv = await teamSameCrate.networksDao
        .getOverride(hostId: 'h-team', networkId: 'net-corp');
    expect(gotNet.matchAll, isTrue);
    expect(gotHost.networksAllowOnly, isTrue);
    expect(gotOv, isNotNull);
    expect(gotOv!.skipHost, isFalse);

    // Member who only receives the host Crate (not the network's Crate) has
    // networks_allow_only = true and no allow row matching Default -> denied.
    await teamNoNetCrate.customStatement(
        'UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
    await storeNoNet.write('host', 'h-team', data: hostRecord, editedAt: 1);
    await teamNoNetCrate.customStatement(
        'UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');

    final noNetHost = (await teamNoNetCrate.connectionsDao.getById('h-team'))!;
    final defaultOv = await teamNoNetCrate.networksDao
        .getOverride(hostId: 'h-team', networkId: 'default');
    expect(
      ConnectionResolver.isReachable(host: noNetHost, override: null),
      isFalse,
    );
    expect(defaultOv, isNull);
  });
}
