import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/rules/route_authors.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/services/clear_all_data.dart';
import 'package:zestssh/services/device_keys/device_key_sign_in.dart';
import 'package:zestssh/services/device_keys/device_keys.dart';
import 'package:zestssh/services/identity_secret_store.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

import '../../helpers/soft_device_keys.dart';

/// A key in this device's secure chip (5.3) stays on this device: its
/// identity is in no sync blob, no backup and no profile's copy (they are
/// all made by gatherAll); adopting the cloud's copy never drops it, and a
/// blob never writes over it; it cannot become another kind of key or be
/// duplicated; and deleting it, or Clear all data, erases the chip's key.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const storage = FlutterSecureStorage();
  late AppDatabase db;
  late SoftDeviceKeys chip;
  late SettingsService settings;

  SyncDataService service() => SyncDataService(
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
        settingsService: settings,
      );

  IdentityCrudNotifier crud() =>
      IdentityCrudNotifier(db.identitiesDao, IdentitySecretStore.forDatabase(db, storage), db.connectionsDao);

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    settings = SettingsService(await SharedPreferences.getInstance());
    chip = SoftDeviceKeys();
    debugDeviceKeyPlatform = chip;
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final line = deviceKeyPublicLine((await chip.create('dk-1')).publicPoint, 'Phone key');
    final at = DateTime.utc(2026, 12, 5);
    await db.into(db.identities).insert(IdentitiesCompanion.insert(
        id: 'dk-1',
        label: 'Phone key',
        username: 'deploy',
        authMethod: 'deviceKey',
        keyType: const Value(kDeviceKeyType),
        publicKeyData: Value(line),
        createdAt: at));
    await db.into(db.identities).insert(IdentitiesCompanion.insert(
        id: 'pk-1', label: 'Laptop key', username: 'deploy', authMethod: 'publicKey', createdAt: at));
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
        id: 'h-1', label: 'web-01', host: '192.0.2.10', identityId: const Value('dk-1'), createdAt: at, updatedAt: at));
  });

  tearDown(() async {
    debugDeviceKeyPlatform = null;
    await db.close();
  });

  List<String> idsOf(Map<String, dynamic> blob) => [for (final i in blob['identities'] as List) (i as Map)['id'] as String];

  test('no sync blob, backup or profile copy holds it (gatherAll, both ways); its host still goes', () async {
    for (final forSync in [false, true]) {
      final blob = await service().gatherAll(forSync: forSync);
      expect(idsOf(blob), ['pk-1'], reason: 'forSync: $forSync');
      expect(blob.toString(), isNot(contains('Phone key')));
      expect([for (final c in blob['connections'] as List) (c as Map)['id']], contains('h-1'));
    }
  });

  test("adopting the cloud's copy never counts it as this device's alone to drop", () async {
    // The store as another device pushed it: no device key of this one in it.
    final cloud = await service().gatherAll(forSync: true);
    cloud['identities'] = [for (final i in cloud['identities'] as List) if ((i as Map)['id'] != 'dk-1') i];
    final report = await service().assessStaleReconcile(cloud);
    expect(report.localOnlyIds['identities'] ?? const <String>[], isNot(contains('dk-1')));
    await service().dropLocalOnly(report);
    expect((await db.identitiesDao.getById('dk-1'))?.authMethod, 'deviceKey');
  });

  test('a copy into another profile on this device carries it, still a device key; from anywhere else a blob cannot '
      'make one', () async {
    final copy = await service().gatherAll(withDeviceKeys: true);
    expect(idsOf(copy), containsAll(['dk-1', 'pk-1']));
    final line = (await db.identitiesDao.getById('dk-1'))!.publicKeyData;
    final other = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(other.close);
    SyncDataService into() => SyncDataService(
          database: other,
          connectionsDao: other.connectionsDao,
          identitiesDao: other.identitiesDao,
          groupsDao: other.connectionGroupsDao,
          knownHostsDao: other.knownHostsDao,
          snippetsDao: other.snippetsDao,
          snippetCategoriesDao: other.snippetCategoriesDao,
          portForwardRulesDao: other.portForwardRulesDao,
          networksDao: other.networksDao,
          connectionTagsDao: other.connectionTagsDao,
          secureStorage: storage,
          settingsService: settings,
        );
    // A blob from elsewhere naming a device key: taken as no device key.
    expect((await into().restoreAll(copy)).success, isTrue);
    expect((await other.identitiesDao.getById('dk-1'))!.authMethod, isNot('deviceKey'));
    await other.delete(other.identities).go();
    // The same device's other profile: it stays the chip's key, its public key as it was.
    expect((await into().restoreAll(copy, withDeviceKeys: true)).success, isTrue);
    final carried = (await other.identitiesDao.getById('dk-1'))!;
    expect((carried.authMethod, carried.publicKeyData), ('deviceKey', line));
    expect(chip.deleted, isEmpty, reason: 'the chip keeps its key');
  });

  test("another device's deletion naming its id never removes it", () async {
    final blob = await service().gatherAll();
    blob['identities'] = [];
    blob['tombstones'] = [
      for (final id in ['dk-1', 'pk-1'])
        {'entityType': 'identities', 'entityId': id, 'deletedAt': DateTime.utc(2030).toIso8601String()},
    ];
    expect((await service().restoreAll(blob)).success, isTrue);
    expect((await db.identitiesDao.getById('dk-1'))?.authMethod, 'deviceKey');
    expect((await db.connectionsDao.getById('h-1'))?.identityId, 'dk-1', reason: 'its host still signs in with it');
    expect(await db.identitiesDao.getById('pk-1'), isNull, reason: 'a deletion still takes any other key');
    expect(chip.deleted, isEmpty);
  });

  test('a blob naming its id never writes over it', () async {
    final blob = await service().gatherAll();
    (blob['identities'] as List).add({
      'id': 'dk-1',
      'label': 'not mine',
      'username': 'root',
      'authMethod': 'password',
      'updatedAt': DateTime.utc(2030).toIso8601String(),
    });
    expect((await service().restoreAll(blob)).success, isTrue);
    final kept = (await db.identitiesDao.getById('dk-1'))!;
    expect((kept.authMethod, kept.label, kept.username), ('deviceKey', 'Phone key', 'deploy'));
  });

  test('it cannot become another kind of key, nor be duplicated; its name changes as any key\'s', () async {
    await expectLater(crud().update(id: 'dk-1', authMethod: 'publicKey', privateKeyPem: 'PEM'), throwsStateError);
    await expectLater(crud().update(id: 'dk-1', authMethod: 'password', password: 'x'), throwsStateError);
    await crud().update(id: 'dk-1', label: 'My phone', authMethod: 'deviceKey');
    final now = (await db.identitiesDao.getById('dk-1'))!;
    expect((now.label, now.authMethod), ('My phone', 'deviceKey'));
    expect(IdentityCrudNotifier.canDuplicate(now), isFalse);
  });

  test("deleting it erases the chip's key; deleting another key does not touch the chip", () async {
    await crud().delete('pk-1');
    expect(chip.deleted, isEmpty);
    await crud().delete('dk-1');
    expect(chip.deleted, ['dk-1']);
    expect(chip.keys, isEmpty);
    expect(await db.identitiesDao.getById('dk-1'), isNull);
  });

  test('a chip that does not erase still leaves the key deleted', () async {
    debugDeviceKeyPlatform = _Stuck();
    await crud().delete('dk-1');
    expect(await db.identitiesDao.getById('dk-1'), isNull);
  });

  test("Clear all data erases the chip's keys", () async {
    await clearAllDataOnThisDevice(
        tree: db,
        secureStorage: storage,
        preferences: await SharedPreferences.getInstance(),
        forgetOrchards: () async {});
    expect(chip.deleted, ['dk-1']);
    expect(await db.identitiesDao.getAll(), isEmpty);
  });

  test("it signs in by itself as a key does: a team's route rules ask before it signs along a way someone chose",
      () {
    expect(kKeySignIns, contains('deviceKey'));
  });
}

class _Stuck extends SoftDeviceKeys {
  @override
  Future<void> delete(String id) async => throw const DeviceKeyFailure(DeviceKeyFailureKind.failed, 'stuck');
}
