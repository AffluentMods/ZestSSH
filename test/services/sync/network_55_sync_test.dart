import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/core/theme/group_color.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/networks/data/network_repository.dart';
import 'package:zestssh/features/networks/models/network.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart';
import 'package:zestssh/features/orchards/sync/item_store.dart';
import 'package:zestssh/services/auto_sync_service.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';
import 'package:zestssh/services/sync_service.dart';

import '../../helpers/memory_store_backend.dart';
import '../../helpers/older_sync_device.dart';

/// The two flags a network has from 5.5 (only this network while it is on,
/// `exclusive`; keeps working through such a network, `overlay`) between
/// devices: in personal sync they travel beside the rows, never in them, and
/// only once ever set, so a network nobody touched is in the blob exactly as
/// 5.4 wrote it; a blob that says nothing of them changes nothing here; a
/// flag switched back off travels as false. In a team's record the columns
/// are there only while they hold a value.
class _Device {
  _Device(this.db, FlutterSecureStorage storage, SettingsService settings)
      : service = memoryDataService(db, storage, settings);

  final AppDatabase db;
  final SyncDataService service;
  static const key = [5, 5, 5];
  Map<String, String>? base;

  NetworkRepository get repo => NetworkRepository(db.networksDao);

  /// What it sends: what it holds, which is then what it last synced.
  Future<Map<String, dynamic>> push() async {
    final blob = await service.gatherAll();
    base = SyncDataService.itemHashes(blob, key);
    return blob;
  }

  /// A pull of [blob], merged with what it last synced, as the app's cycle does.
  Future<void> pull(Map<String, dynamic> blob) async {
    final result = await service.restoreAll(blob, merge: SyncMergeBase(key: key, base: base));
    expect(result.success, isTrue, reason: result.error);
    if (result.keptHere == 0) base = SyncDataService.itemHashes(blob, key);
  }

  /// Each network's two columns as its row holds them.
  Future<Map<String, (bool?, bool?)>> flags() async =>
      {for (final n in await db.networksDao.getAll()) n.id: (n.exclusive, n.overlay)};
}

/// The keys of a network's row in a blob of 5.4, in its order (`toJson` of
/// its row class, All rules left out while never set and moved beside the
/// rows otherwise).
const _keysOf54 = [
  'id', 'name', 'colorIndex', 'colorValue', 'iconCodePoint', 'iconFontFamily', 'iconFontPackage', 'triggersJson', //
  'isFallback', 'bringUpVpn', 'sortOrder', 'createdAt', 'updatedAt',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const storage = FlutterSecureStorage();
  final made = DateTime.utc(2026, 10, 1, 9);

  late SettingsService settings;
  late _Device pc;
  late _Device phone;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    settings = SettingsService(await SharedPreferences.getInstance());
    pc = _Device(AppDatabase.forTesting(NativeDatabase.memory()), storage, settings);
    phone = _Device(AppDatabase.forTesting(NativeDatabase.memory()), storage, settings);
  });

  tearDown(() async {
    await pc.db.close();
    await phone.db.close();
  });

  Future<void> insertNet(
    AppDatabase db,
    String id, {
    bool? matchAll,
    bool? exclusive,
    bool? overlay,
    bool isFallback = false,
  }) =>
      db.networksDao.insertNetwork(NetworksCompanion(
        id: Value(id),
        name: Value(id),
        colorIndex: const Value(0),
        iconCodePoint: const Value(0xe000),
        triggersJson: const Value('[]'),
        matchAll: Value(matchAll),
        exclusive: Value(exclusive),
        overlay: Value(overlay),
        isFallback: Value(isFallback),
        sortOrder: const Value(0),
        createdAt: Value(made),
        updatedAt: Value(made),
      ));

  Network net(String id, {bool exclusive = false, bool overlay = false}) => Network(
        id: id,
        name: id,
        color: GroupColor.blue,
        icon: LucideIcons.building,
        triggers: const [SsidTrigger('office-wifi')],
        isFallback: false,
        exclusive: exclusive,
        overlay: overlay,
      );

  test('both flags travel beside the rows, never in them, and round-trip with false', () async {
    await insertNet(pc.db, 'n-plain');
    await insertNet(pc.db, 'n-vpn', exclusive: true);
    await insertNet(pc.db, 'n-tailnet', overlay: true);
    await insertNet(pc.db, 'n-both', exclusive: true, overlay: true);
    await insertNet(pc.db, 'n-off-again', exclusive: false, overlay: false);
    await insertNet(pc.db, 'n-and', matchAll: true, overlay: false);

    final blob = await pc.push();

    // Never inside the rows themselves (versions before hash rows whole).
    for (final n in blob['networks'] as List) {
      expect((n as Map).keys.toList(), _keysOf54, reason: '${n['id']}');
    }
    final extras = blob[SyncDataService.rowExtrasKey] as Map;
    expect(extras['networks'], {
      'n-and': {'matchAll': true, 'overlay': false},
      'n-both': {'exclusive': true, 'overlay': true},
      'n-off-again': {'exclusive': false, 'overlay': false},
      'n-tailnet': {'overlay': true},
      'n-vpn': {'exclusive': true},
    });

    await phone.pull(blob);
    expect(await phone.flags(), {
      'n-plain': (null, null),
      'n-vpn': (true, null),
      'n-tailnet': (null, true),
      'n-both': (true, true),
      'n-off-again': (false, false),
      'n-and': (null, false),
    });
    expect((await phone.db.networksDao.getById('n-and'))!.matchAll, isTrue);
    final read = {for (final n in await phone.repo.list()) n.id: (n.exclusive, n.overlay)};
    expect(read['n-vpn'], (true, false));
    expect(read['n-tailnet'], (false, true));
    expect(read['n-plain'], (false, false));

    // The phone holds what the PC does: it has nothing to send back, and what
    // it would send is the same text.
    final back = await phone.service.gatherAll();
    // (Apart from when each row was made, which a device new to a network
    // sets itself.)
    String rows(Map<String, dynamic> of) =>
        jsonEncode([for (final n in of['networks'] as List) Map.of(n as Map)..remove('createdAt')]);
    expect(rows(back), rows(blob));
    expect(jsonEncode((back[SyncDataService.rowExtrasKey] as Map)['networks']), jsonEncode(extras['networks']));
  });

  test('networks that never had either flag are in the blob byte for byte as 5.4 wrote them', () async {
    await insertNet(pc.db, 'n-plain');
    await insertNet(pc.db, 'n-and', matchAll: true);
    await insertNet(pc.db, 'n-or-again', matchAll: false);

    final blob = await pc.service.gatherAll();

    // The rows, as text: the thirteen keys of 5.4 in its order and nothing
    // of 5.5.
    final at = made.millisecondsSinceEpoch;
    String row54(String id) => '{"id":"$id","name":"$id","colorIndex":0,"colorValue":null,"iconCodePoint":57344,'
        '"iconFontFamily":null,"iconFontPackage":null,"triggersJson":"[]","isFallback":false,"bringUpVpn":null,'
        '"sortOrder":0,"createdAt":$at,"updatedAt":$at}';
    expect(
      {for (final n in blob['networks'] as List) (n as Map)['id']: jsonEncode(n)},
      {for (final id in ['n-plain', 'n-and', 'n-or-again']) id: row54(id)},
    );
    // And beside them, what 5.4 listed: All rules alone.
    expect(
      jsonEncode((blob[SyncDataService.rowExtrasKey] as Map)['networks']),
      '{"n-and":{"matchAll":true},"n-or-again":{"matchAll":false}}',
    );
    expect(jsonEncode(blob), isNot(anyOf(contains('exclusive'), contains('overlay'))));
  });

  test('a blob of 5.4 (no word of either flag) reads as false on a device new to it, and leaves what this device '
      'holds as it is', () async {
    // What 5.4 sends: rows with its keys, All rules beside them.
    await insertNet(pc.db, 'n-vpn', matchAll: true);
    await insertNet(pc.db, 'n-home');
    final from54 = await pc.service.gatherAll();
    expect(jsonEncode(from54), isNot(anyOf(contains('exclusive'), contains('overlay'))));

    // A device new to it.
    await phone.pull(from54);
    expect(await phone.flags(), {'n-vpn': (null, null), 'n-home': (null, null)});
    for (final n in await phone.repo.list()) {
      expect((n.exclusive, n.overlay), (false, false), reason: n.id);
    }

    // A device on 5.5 that has since set them: a later change from 5.4 (a
    // new name) is taken, and the flags stay.
    final tablet = _Device(AppDatabase.forTesting(NativeDatabase.memory()), storage, settings);
    addTearDown(tablet.db.close);
    await tablet.pull(from54);
    await (tablet.db.update(tablet.db.networks)..where((n) => n.id.equals('n-vpn')))
        .write(const NetworksCompanion(exclusive: Value(true), overlay: Value(false)));
    await tablet.push();

    final later = jsonDecode(jsonEncode(from54)) as Map<String, dynamic>;
    final row = (later['networks'] as List).firstWhere((n) => (n as Map)['id'] == 'n-vpn') as Map;
    row['name'] = 'Work VPN';
    row['updatedAt'] = made.add(const Duration(days: 1)).millisecondsSinceEpoch;
    await tablet.pull(later);

    final held = (await tablet.db.networksDao.getById('n-vpn'))!;
    expect(held.name, 'Work VPN');
    expect(held.matchAll, isTrue);
    expect((held.exclusive, held.overlay), (true, false));

    // The same with the whole map left out, as a version before 5.0 sends it.
    final older = jsonDecode(jsonEncode(later)) as Map<String, dynamic>..remove(SyncDataService.rowExtrasKey);
    ((older['networks'] as List).firstWhere((n) => (n as Map)['id'] == 'n-vpn') as Map)['name'] = 'Work VPN 2';
    await tablet.pull(older);
    final after = (await tablet.db.networksDao.getById('n-vpn'))!;
    expect(after.name, 'Work VPN 2');
    expect((after.exclusive, after.overlay), (true, false));
  });

  test('a flag switched on and back off in the app travels as true, then as false', () async {
    await pc.repo.create(net('n-vpn'));
    await pc.repo.create(net('n-tailnet'));
    await phone.pull(await pc.push());
    expect(await phone.flags(), {'n-vpn': (null, null), 'n-tailnet': (null, null)});

    await pc.repo.update(net('n-vpn', exclusive: true));
    await pc.repo.update(net('n-tailnet', overlay: true));
    var blob = await pc.push();
    expect((blob[SyncDataService.rowExtrasKey] as Map)['networks'], {
      'n-tailnet': {'overlay': true},
      'n-vpn': {'exclusive': true},
    });
    await phone.pull(blob);
    expect(await phone.flags(), {'n-vpn': (true, null), 'n-tailnet': (null, true)});

    // Off again on the PC: an explicit false, which the phone takes.
    await pc.repo.update(net('n-vpn'));
    await pc.repo.update(net('n-tailnet'));
    blob = await pc.push();
    expect((blob[SyncDataService.rowExtrasKey] as Map)['networks'], {
      'n-tailnet': {'overlay': false},
      'n-vpn': {'exclusive': false},
    });
    await phone.pull(blob);
    expect(await phone.flags(), {'n-vpn': (false, null), 'n-tailnet': (null, false)});
    for (final n in await phone.repo.list()) {
      expect((n.exclusive, n.overlay), (false, false), reason: n.id);
    }

    // And the other way: switched on from the phone.
    await phone.repo.update(net('n-vpn', exclusive: true, overlay: true));
    await pc.pull(await phone.push());
    expect((await pc.flags())['n-vpn'], (true, true));
  });

  test('the two flags settle with a device on an older version without either side pushing again', () async {
    const fast = {'memory': 65536, 'iterations': 3, 'parallelism': 4};
    final salt = SyncService.generateSalt();
    final dek = SyncService.generateDek();
    final mek = await SyncService.deriveKey('test-pass', salt, params: fast);
    final verHash = await SyncService.computeVerificationHash(mek);
    final memory = MemoryStore();
    final backend = MemoryStoreBackend(memory);
    final src = pc.db;

    await insertNet(src, 'n-vpn');
    await insertNet(src, 'n-tailnet');

    final v1 = (await backend.push(
      data: await pc.service.gatherAll(forSync: true),
      dek: dek,
      salt: salt,
      verificationHash: verHash,
      wrappedDekPassword: await SyncService.wrapDek(dek, mek),
      createOnly: true,
      argon2Params: fast,
    ))
        .version;
    await settings.setSyncServerVersion(v1);
    await settings.setLastSyncTime(DateTime.now());

    final sync = AutoSyncService(
      syncDataService: pc.service,
      settingsService: settings,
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

    final now = DateTime.now();
    await (src.update(src.networks)..where((n) => n.id.equals('n-vpn')))
        .write(NetworksCompanion(exclusive: const Value(true), updatedAt: Value(now)));
    await (src.update(src.networks)..where((n) => n.id.equals('n-tailnet')))
        .write(NetworksCompanion(overlay: const Value(true), updatedAt: Value(now)));
    await settings.setSyncDirty(true);

    await sync.triggerSync();
    expect(sync.syncError.value, isNull);

    // The older device pulls and settles without pushing back, and this one
    // keeps its values.
    expect(await older.cycle(), isFalse, reason: 'an older device must not push again over the two flags');
    final before = (await backend.getStatus()).version;
    await sync.triggerSync();
    expect((await backend.getStatus()).version, before);

    // What the older device holds of the network has no word of the flags.
    final held = older.rows['networks']!.firstWhere((n) => n['id'] == 'n-vpn');
    expect(held.containsKey('exclusive'), isFalse);
    expect(held.containsKey('overlay'), isFalse);

    expect((await pc.flags())['n-vpn'], (true, null));
    expect((await pc.flags())['n-tailnet'], (null, true));
  });

  test("a team's record carries each column only while it holds a value, and gives it to the other members",
      () async {
    final team = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true);
    final member = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true);
    addTearDown(team.close);
    addTearDown(member.close);
    final store = OrchardItemStore(team);
    final theirs = OrchardItemStore(member);

    expect(OrchardItemStore.writtenOnlyWhenSet['networks'], containsAll(['match_all', 'exclusive', 'overlay']));
    expect(team.orchardRecordColumns('networks'), containsAll(['exclusive', 'overlay']));

    Future<void> quietly(AppDatabase db, Future<void> Function() body) async {
      await db.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
      await body();
      await db.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
    }

    Future<Map> record(String id) async => ((await store.read('network', id))!['networks'] as List).single as Map;
    Future<void> give(String id) async {
      final data = await store.read('network', id);
      await quietly(member, () => theirs.write('network', id, data: data, editedAt: 1));
    }

    await quietly(team, () async {
      await insertNet(team, 'net-plain');
      await insertNet(team, 'net-vpn', exclusive: true);
      await insertNet(team, 'net-tailnet', overlay: true, exclusive: false);
    });

    // Absent while null: the record of a network nobody set them on is what
    // 5.4 wrote.
    final plain = await record('net-plain');
    expect(plain.containsKey('exclusive'), isFalse);
    expect(plain.containsKey('overlay'), isFalse);
    expect(plain.containsKey('match_all'), isFalse);
    expect(plain.keys, containsAll(['id', 'name', 'triggers_json', 'is_fallback', 'bring_up_vpn']));

    // Present once set, each by itself, a false as well.
    final vpn = await record('net-vpn');
    expect(vpn['exclusive'], anyOf(1, true));
    expect(vpn.containsKey('overlay'), isFalse);
    final tailnet = await record('net-tailnet');
    expect(tailnet['overlay'], anyOf(1, true));
    expect(tailnet['exclusive'], anyOf(0, false));

    for (final id in ['net-plain', 'net-vpn', 'net-tailnet']) {
      await give(id);
    }
    final got = {for (final n in await member.networksDao.getAll()) n.id: (n.exclusive, n.overlay)};
    expect(got, {'net-plain': (null, null), 'net-vpn': (true, null), 'net-tailnet': (false, true)});
    // What the member would write of each is the same record.
    for (final id in ['net-plain', 'net-vpn', 'net-tailnet']) {
      expect(jsonEncode(await theirs.read('network', id)), jsonEncode(await store.read('network', id)), reason: id);
    }

    // Set later on a network that had neither: its record carries it from
    // then on, and the member gets it.
    await quietly(team, () async {
      await (team.update(team.networks)..where((n) => n.id.equals('net-plain')))
          .write(const NetworksCompanion(overlay: Value(true)));
    });
    expect((await record('net-plain'))['overlay'], anyOf(1, true));
    await give('net-plain');
    expect((await member.networksDao.getById('net-plain'))!.overlay, isTrue);
  });
}
