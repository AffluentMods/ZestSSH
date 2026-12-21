import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/sync/item_store.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

import '../../helpers/memory_store_backend.dart';

/// Wake through (5.5) between devices, in a backup and in a team: the host
/// that sends a host's Wake-on-LAN packet travels as its id beside the host's
/// row (never in it), and only once one was ever chosen, so every other host
/// is in the blob exactly as before the column; taken away (or its host
/// deleted), it travels as an empty text; a blob that says nothing of it
/// leaves what a device holds. A team's record carries it only while set.
class _Device {
  _Device(this.db, FlutterSecureStorage storage, SettingsService settings)
      : service = memoryDataService(db, storage, settings);

  final AppDatabase db;
  final SyncDataService service;
  static const key = [7, 0, 7];
  Map<String, String>? base;

  Future<Map<String, dynamic>> push() async {
    final blob = await service.gatherAll();
    base = SyncDataService.itemHashes(blob, key);
    return blob;
  }

  Future<void> pull(Map<String, dynamic> blob) async {
    final result = await service.restoreAll(blob, merge: SyncMergeBase(key: key, base: base));
    expect(result.success, isTrue, reason: result.error);
    if (result.keptHere == 0) base = SyncDataService.itemHashes(blob, key);
  }

  Future<Map<String, String?>> vias() async =>
      {for (final c in await db.connectionsDao.getAll()) c.id: c.wolViaHostId};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const storage = FlutterSecureStorage();
  final made = DateTime.utc(2026, 12, 1, 9);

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

  Future<void> host(AppDatabase db, String id, {String protocol = 'ssh', String? via, DateTime? at}) =>
      db.connectionsDao.insertConnection(ConnectionsCompanion(
        id: Value(id),
        label: Value(id),
        host: Value(id == 'pi' ? '192.168.10.2' : '192.168.10.40'),
        protocol: Value(protocol),
        wolMacAddress: Value(id == 'pi' ? null : 'AA:BB:CC:0D:0E:0F'),
        wolViaHostId: Value(via),
        createdAt: Value(made),
        updatedAt: Value(at ?? made),
      ));

  Future<void> setVia(AppDatabase db, String id, String? via) =>
      (db.update(db.connections)..where((c) => c.id.equals(id)))
          .write(ConnectionsCompanion(wolViaHostId: Value(via), updatedAt: Value(DateTime.now().toUtc())));

  List<Map> rows(Map<String, dynamic> blob) => [for (final c in blob['connections'] as List) c as Map];

  test('it travels beside the host, never in its row, and only once one was ever chosen', () async {
    await host(pc.db, 'pi');
    await host(pc.db, 'pc', protocol: 'rdp', via: 'pi');
    await host(pc.db, 'nas', via: '');
    await host(pc.db, 'web');
    final blob = await pc.push();
    for (final row in rows(blob)) {
      expect(row.containsKey('wolViaHostId'), isFalse, reason: '${row['id']}: never in the row');
    }
    // (The RDP host travels in its own list; its extras sit beside it all the same.)
    final extras = (blob[SyncDataService.rowExtrasKey] as Map)['connections'] as Map;
    expect(extras['pc'], {'wolViaHostId': 'pi'});
    expect(extras['nas'], {'wolViaHostId': ''});
    expect(extras.containsKey('pi'), isFalse);
    expect(extras.containsKey('web'), isFalse);
    // A host that never had one: its JSON as before the column.
    final web = (await pc.db.connectionsDao.getById('web'))!;
    expect(SyncDataService.hostJson(web).containsKey('wolViaHostId'), isFalse);
  });

  test('chosen on one device, the other gets it; taken away, the other loses it', () async {
    await host(pc.db, 'pi');
    await host(pc.db, 'pc', via: 'pi');
    await phone.pull(await pc.push());
    expect((await phone.vias())['pc'], 'pi');

    // Taken away in the editor: an empty text, which travels.
    await setVia(pc.db, 'pc', '');
    await phone.pull(await pc.push());
    expect((await phone.vias())['pc'], '');

    // Chosen again.
    await setVia(pc.db, 'pc', 'pi');
    await phone.pull(await pc.push());
    expect((await phone.vias())['pc'], 'pi');
  });

  test('a blob that says nothing of it (a version before it) leaves what this device holds', () async {
    await host(pc.db, 'pi');
    await host(pc.db, 'pc', via: 'pi');
    final blob = await pc.push();
    await phone.pull(blob);
    final older = jsonDecode(jsonEncode(blob)) as Map<String, dynamic>..remove(SyncDataService.rowExtrasKey);
    ((older['connections'] as List).firstWhere((c) => (c as Map)['id'] == 'pc') as Map)['label'] = 'pc 2';
    await phone.pull(older);
    final pcThere = (await phone.db.connectionsDao.getById('pc'))!;
    expect(pcThere.label, 'pc 2');
    expect(pcThere.wolViaHostId, 'pi');
  });

  test('what is not an id is not taken from a blob', () async {
    await host(phone.db, 'pc', via: 'pi');
    // The last is an id, which is taken: the others were refused, not missed.
    for (final bad in <Object>['x' * 129, 42, true, const {'id': 'pi'}, 'nas']) {
      final blob = await pc.push();
      final row = {
        ...SyncDataService.hostJson((await phone.db.connectionsDao.getById('pc'))!),
        'label': 'pc',
        'wolViaHostId': bad,
        'updatedAt': DateTime.now().toUtc().add(const Duration(days: 1)).toIso8601String(),
      };
      blob['connections'] = [row];
      final result = await phone.service.restoreAll(blob, merge: SyncMergeBase.noBase);
      expect(result.success, isTrue, reason: result.error);
      expect((await phone.db.connectionsDao.getById('pc'))!.wolViaHostId, bad == 'nas' ? 'nas' : 'pi', reason: '$bad');
    }
  });

  test('a backup keeps it, and an empty one, and none where none was', () async {
    await host(pc.db, 'pi');
    await host(pc.db, 'pc', via: 'pi');
    await host(pc.db, 'nas', via: '');
    await host(pc.db, 'web');
    final backup = jsonDecode(jsonEncode(SyncDataService.withoutStoreCount(await pc.service.gatherAll())))
        as Map<String, dynamic>;
    final restored = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(restored.close);
    final into = memoryDataService(restored, storage, settings);
    final result = await into.restoreAll(SyncDataService.withoutStoreCount(backup), asBackup: true);
    expect(result.success, isTrue, reason: result.error);
    final got = {for (final c in await restored.connectionsDao.getAll()) c.id: c.wolViaHostId};
    expect(got, {'pi': null, 'pc': 'pi', 'nas': '', 'web': null});
  });

  test('deleting the host that sends takes it away from the hosts it sent for, as an empty text that travels',
      () async {
    await host(pc.db, 'pi');
    await host(pc.db, 'pc', via: 'pi');
    await host(pc.db, 'web', via: 'other');
    await phone.pull(await pc.push());
    final crud = ConnectionCrudNotifier(pc.db.connectionsDao, pc.db.portForwardRulesDao, pc.db.connectionTagsDao);
    await crud.delete('pi');
    expect(await pc.vias(), {'pc': '', 'web': 'other'});
    await phone.pull(await pc.push());
    expect((await phone.vias())['pc'], '');
  });

  test('a copy of a host keeps the host that sends its packet', () async {
    await host(pc.db, 'pi');
    await host(pc.db, 'pc', via: 'pi');
    final crud = ConnectionCrudNotifier(pc.db.connectionsDao, pc.db.portForwardRulesDao, pc.db.connectionTagsDao);
    final copy = await crud.duplicate((await pc.db.connectionsDao.getById('pc'))!, label: 'pc copy');
    expect((await pc.db.connectionsDao.getById(copy))!.wolViaHostId, 'pi');
  });

  test("a team's record carries it only while it holds a value, and gives it to the other members", () async {
    final team = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true);
    final member = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true);
    addTearDown(team.close);
    addTearDown(member.close);
    final store = OrchardItemStore(team);
    final theirs = OrchardItemStore(member);

    expect(OrchardItemStore.writtenOnlyWhenSet['connections'], contains('wol_via_host_id'));
    expect(team.orchardRecordColumns('connections'), contains('wol_via_host_id'));

    Future<void> quietly(AppDatabase db, Future<void> Function() body) async {
      await db.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
      await body();
      await db.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
    }

    Future<Map> record(String id) async => ((await store.read('host', id))!['connections'] as List).single as Map;
    Future<void> give(String id) async {
      final data = await store.read('host', id);
      await quietly(member, () => theirs.write('host', id, data: data, editedAt: 1));
    }

    await quietly(team, () async {
      await host(team, 'pi');
      await host(team, 'pc', via: 'pi');
      await host(team, 'web');
    });

    expect((await record('web')).containsKey('wol_via_host_id'), isFalse, reason: 'as before the column');
    expect((await record('pi')).containsKey('wol_via_host_id'), isFalse);
    expect((await record('pc'))['wol_via_host_id'], 'pi');

    for (final id in ['pi', 'pc', 'web']) {
      await give(id);
    }
    expect({for (final c in await member.connectionsDao.getAll()) c.id: c.wolViaHostId},
        {'pi': null, 'pc': 'pi', 'web': null});
    for (final id in ['pi', 'pc', 'web']) {
      expect(jsonEncode(await theirs.read('host', id)), jsonEncode(await store.read('host', id)), reason: id);
    }

    // Set later on a host that had none: its record carries it from then on.
    await quietly(team, () => setVia(team, 'web', 'pi'));
    expect((await record('web'))['wol_via_host_id'], 'pi');
    await give('web');
    expect((await member.connectionsDao.getById('web'))!.wolViaHostId, 'pi');
  });
}
