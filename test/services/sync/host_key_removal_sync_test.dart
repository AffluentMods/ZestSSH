import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/daos/known_hosts_dao.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

import '../../helpers/memory_store_backend.dart';

/// A trusted host key the person removes on one device, so that its server is asked about again at
/// the next connect ("You'll need to re-verify this server on next connect"), between devices that
/// sync. (Nothing marked the removal: the key came back from the next push of a device that still had
/// it, as one recorded on this very device, and the server was trusted again with nothing asked.)
class _Device {
  _Device(this.db, FlutterSecureStorage storage, SettingsService settings)
      : service = memoryDataService(db, storage, settings);

  final AppDatabase db;
  final SyncDataService service;
  static const key = [4, 2, 4, 2];
  Map<String, String>? base;

  Future<Map<String, dynamic>> push() async {
    final blob = await service.gatherAll();
    base = SyncDataService.itemHashes(blob, key);
    return blob;
  }

  Future<void> pull(Map<String, dynamic> blob) async {
    final result = await service.restoreAll(blob, merge: SyncMergeBase(key: key, base: base));
    expect(result.success, isTrue, reason: result.error);
    expect(result.knownHostConflicts, isEmpty);
    if (result.keptHere == 0) base = SyncDataService.itemHashes(blob, key);
  }

  Future<KnownHost?> trusted(String host) => db.knownHostsDao.findHost(host, 22, 'ssh-ed25519');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const storage = FlutterSecureStorage();
  final firstSeen = DateTime.utc(2026, 10, 1, 9);

  late _Device pc;
  late _Device phone;

  Future<void> trust(AppDatabase db, String id, String host, {required DateTime at, String fingerprint = 'SHA256:server1'}) =>
      db.into(db.knownHosts).insert(KnownHostsCompanion.insert(
            id: id,
            host: host,
            port: 22,
            keyType: 'ssh-ed25519',
            fingerprint: fingerprint,
            publicKeyBase64: 'AAAAC3NzaC1lZDI1NTE5AAAAIDemo',
            firstSeen: at,
            lastSeen: at,
            recordedDevice: const Value('PC'),
            locallyVerified: const Value(true),
          ));

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    final settings = SettingsService(await SharedPreferences.getInstance());
    pc = _Device(AppDatabase.forTesting(NativeDatabase.memory()), storage, settings);
    phone = _Device(AppDatabase.forTesting(NativeDatabase.memory()), storage, settings);
    // The PC trusted the server's key at a first connect, and the phone took it by sync.
    await trust(pc.db, 'k1', '192.168.10.20', at: firstSeen);
    await trust(pc.db, 'k2', '192.168.10.21', at: firstSeen, fingerprint: 'SHA256:server2');
    await phone.pull(await pc.push());
    await pc.pull(await phone.push());
    expect(await phone.trusted('192.168.10.20'), isNotNull);
  });

  tearDown(() async {
    await pc.db.close();
    await phone.db.close();
  });

  test('a key removed on one device does not come back from a device that still has it, and goes there too',
      () async {
    final row = (await pc.trusted('192.168.10.20'))!;
    // A push of the phone made before it heard of the removal (or by a version that drops the mark).
    final stillHasIt = await phone.push();
    await pc.db.knownHostsDao.deleteHost(row.id);

    await pc.pull(stillHasIt);
    expect(await pc.trusted('192.168.10.20'), isNull,
        reason: 'taken back, the server would be trusted at the next connect with nothing asked');
    expect(await pc.trusted('192.168.10.21'), isNotNull, reason: 'the other server is not touched');

    // The removal travels: the phone forgets the key too, and asks at its next connect.
    await phone.pull(await pc.push());
    expect(await phone.trusted('192.168.10.20'), isNull);
    expect(await phone.trusted('192.168.10.21'), isNotNull);

    // And from then on neither takes it back from the other.
    await pc.pull(await phone.push());
    expect(await pc.trusted('192.168.10.20'), isNull);

    // A store written by a version that drops the mark, with the key still in it.
    final older = await phone.push();
    final fromOlder = <String, dynamic>{
      ...older,
      'tombstones': [
        for (final t in older['tombstones'] as List)
          if ((t as Map)['entityType'] != KnownHostsDao.removedKind) t,
      ],
      'known_hosts': stillHasIt['known_hosts'],
    };
    await pc.pull(fromOlder);
    expect(await pc.trusted('192.168.10.20'), isNull);
    // Nor does a restore preview count it among the keys it would trust.
    expect((await pc.service.previewRestore(fromOlder)).hostKeys, isEmpty);
  });

  test('a key trusted again after the removal is a new record: it is kept, and travels', () async {
    final row = (await pc.trusted('192.168.10.20'))!;
    await pc.db.knownHostsDao.deleteHost(row.id);
    await phone.pull(await pc.push());
    expect(await phone.trusted('192.168.10.20'), isNull);
    // (The removal an hour ago, the new trust ten minutes ago: in the past, as a key a merge adopts
    // must be.)
    final name = KnownHostsDao.removedNameOf(row);
    final removedAt = DateTime.now().subtract(const Duration(hours: 1));
    await pc.db.tombstonesDao.mark(KnownHostsDao.removedKind, name, at: removedAt);
    await phone.db.tombstonesDao.mark(KnownHostsDao.removedKind, name, at: removedAt);

    // The person connects again on the PC and trusts the same key.
    await trust(pc.db, 'k1-again', '192.168.10.20', at: DateTime.now().subtract(const Duration(minutes: 10)));
    await phone.pull(await pc.push());
    expect((await phone.trusted('192.168.10.20'))?.fingerprint, 'SHA256:server1');
    await pc.pull(await phone.push());
    expect((await pc.trusted('192.168.10.20'))?.id, 'k1-again', reason: 'the removal does not take it away again');
  });

  test('"clear all trusted keys" marks every key, and a wipe of this device marks none', () async {
    await pc.db.knownHostsDao.forgetAll();
    expect(await pc.db.knownHostsDao.getAll(), isEmpty);
    final marked = {
      for (final t in await pc.db.tombstonesDao.getAll())
        if (t.entityType == KnownHostsDao.removedKind) t.entityId,
    };
    expect(marked, hasLength(2));
    await pc.pull(await phone.push());
    expect(await pc.db.knownHostsDao.getAll(), isEmpty);

    await phone.db.knownHostsDao.deleteAll();
    expect([for (final t in await phone.db.tombstonesDao.getAll()) t.entityType], isNot(contains(KnownHostsDao.removedKind)));
  });
}
