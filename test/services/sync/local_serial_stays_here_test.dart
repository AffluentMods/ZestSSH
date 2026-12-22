import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/serial/serial_config.dart';
import 'package:zestssh/features/serial/serial_texts.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

import '../../helpers/memory_store_backend.dart';

/// A host on a serial port of this computer (6.0) stays on this device: what
/// goes to the store says nothing of it, a store that does not have it is no
/// sign it was deleted, and nothing another device deletes takes it away. A
/// backup has it, in a list of its own that a version before it passes over.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const storage = FlutterSecureStorage();
  const line = SerialPortConfig(
      portName: '/dev/ttyUSB0', baudRate: 921600, dataBits: 7, parity: SerialParity.even, flowControl: SerialFlowControl.rtsCts);
  final made = DateTime.utc(2026, 12, 1, 9);

  late SettingsService settings;
  late AppDatabase db;
  late SyncDataService service;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    settings = SettingsService(await SharedPreferences.getInstance());
    db = AppDatabase.forTesting(NativeDatabase.memory());
    service = memoryDataService(db, storage, settings);
    Future<void> host(String id, String host, String protocol, int port, String? local) =>
        db.connectionsDao.insertConnection(ConnectionsCompanion(
          id: Value(id),
          label: Value(id),
          host: Value(host),
          port: Value(port),
          protocol: Value(protocol),
          localProgram: Value(local),
          createdAt: Value(made),
          updatedAt: Value(made),
        ));
    await host('web', 'web.example.com', 'ssh', 22, null);
    await host('ser', line.portName, 'local_serial', line.baudRate, line.encode());
    await db.connectionTagsDao.setTagsForConnection('web', ['prod']);
    await db.connectionTagsDao.setTagsForConnection('ser', ['bench']);
  });

  tearDown(() => db.close());

  List<String> ids(Object? list) => [for (final r in (list as List? ?? const [])) '${(r as Map)['id']}'];

  Future<AppDatabase> restored(Map<String, dynamic> data) async {
    final into = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(into.close);
    final result = await memoryDataService(into, storage, settings)
        .restoreAll(jsonDecode(jsonEncode(SyncDataService.withoutStoreCount(data))) as Map<String, dynamic>, asBackup: true);
    expect(result.success, isTrue, reason: result.error);
    return into;
  }

  test('what goes to the store says nothing of it: no host, no tags, no list', () async {
    final blob = await service.gatherAll(forSync: true);
    expect(ids(blob['connections']), ['web']);
    expect(blob.containsKey(SyncDataService.localSerialHostsKey), isFalse);
    expect((blob['connection_tags'] as Map).keys, ['web']);
    expect(jsonEncode(blob), isNot(contains('ttyUSB0')));
    expect(jsonEncode(blob), isNot(contains('"ser"')));
  });

  test('a backup has it in its own list, and gives it back with its line and its tags', () async {
    final backup = await service.gatherAll();
    expect(ids(backup['connections']), ['web'], reason: 'a version before it reads these, and would open it over SSH');
    expect(ids(backup[SyncDataService.localSerialHostsKey]), ['ser']);

    final into = await restored(backup);
    final back = (await into.connectionsDao.getById('ser'))!;
    expect((back.protocol, back.host, back.port), ('local_serial', '/dev/ttyUSB0', 921600));
    expect(serialConfigOf(back), line);
    expect(back.envVars, '');
    expect((await into.connectionTagsDao.getAllAssignments())['ser'], ['bench']);
  });

  test('a port whose path is as long as the editor takes comes back too, and a longer one does not', () async {
    final backup = await service.gatherAll();
    final row = (backup[SyncDataService.localSerialHostsKey] as List).single as Map;
    String path(int length) => '/dev/serial/by-id/'.padRight(length, 'x');
    backup[SyncDataService.localSerialHostsKey] = [
      for (final n in [253, 254, 255, 256])
        {...row, 'id': 'p$n', 'host': path(n), 'localProgram': SerialPortConfig(portName: path(n), baudRate: 921600, dataBits: 7).encode()},
    ];
    final into = await restored(backup);
    for (final n in [253, 254, 255]) {
      final back = (await into.connectionsDao.getById('p$n'))!;
      expect(serialConfigOf(back), SerialPortConfig(portName: path(n), baudRate: 921600, dataBits: 7));
    }
    expect(await into.connectionsDao.getById('p256'), isNull);
    // A host's name is held to what a name can be, as before.
    final ssh = (backup['connections'] as List).single as Map;
    backup['connections'] = [{...ssh, 'id': 'long', 'host': 'a' * 254}];
    expect(await (await restored(backup)).connectionsDao.getById('long'), isNull);
  });

  test('what a backup says of its line is checked: a speed that is none leaves it out, settings that are none are 8N1',
      () async {
    final backup = await service.gatherAll();
    final row = (backup[SyncDataService.localSerialHostsKey] as List).single as Map;
    backup[SyncDataService.localSerialHostsKey] = [
      {...row, 'id': 'odd', 'localProgram': 'rm -rf /', 'envVars': '{"LANG":"C"}'},
      {...row, 'id': 'fast', 'port': 99999999},
    ];
    final into = await restored(backup);
    final odd = (await into.connectionsDao.getById('odd'))!;
    expect(serialConfigOf(odd), const SerialPortConfig(portName: '/dev/ttyUSB0', baudRate: 921600));
    expect(odd.localProgram, isNot(contains('rm')));
    expect(odd.envVars, '');
    expect(await into.connectionsDao.getById('fast'), isNull);
  });

  test('a store without it is no sign that it was deleted: it is not asked about, and taking the store keeps it',
      () async {
    final store = await service.gatherAll(forSync: true);
    final report = await service.assessStaleReconcile(store);
    expect(report.hasLocalOnly, isFalse, reason: '${report.localOnlyIds}');
    await service.dropLocalOnly(report);
    expect((await service.restoreAll(store)).success, isTrue);
    expect(await db.connectionsDao.getById('ser'), isNotNull);
    expect((await db.connectionTagsDao.getAllAssignments())['ser'], ['bench']);
  });

  test('a store that names one brings none in, and puts no other host in the place of one here', () async {
    final backup = await service.gatherAll();
    final row = (backup[SyncDataService.localSerialHostsKey] as List).single as Map;
    final store = await service.gatherAll(forSync: true);
    final web = (store['connections'] as List).single as Map;
    final later = DateTime.now().toUtc().toIso8601String();
    store[SyncDataService.localSerialHostsKey] = [{...row, 'id': 'theirs', 'updatedAt': later}];
    store['connections'] = [
      web,
      {...row, 'id': 'theirs2', 'updatedAt': later},
      {...web, 'id': 'ser', 'host': 'other.example.com', 'updatedAt': later},
    ];
    final data = jsonDecode(jsonEncode(store)) as Map<String, dynamic>;
    expect((await service.restoreAll(data)).success, isTrue);
    expect([for (final c in await db.connectionsDao.getAll()) c.id]..sort(), ['ser', 'web']);
    expect(serialConfigOf((await db.connectionsDao.getById('ser'))!), line);
    // Another profile of this device brings it.
    expect((await service.restoreAll(data, sameDevice: true)).success, isTrue);
    expect(await db.connectionsDao.getById('theirs'), isNotNull);
  });

  test('merged with a base, and deleted on another device: it is still here', () async {
    const key = [6, 0, 1];
    final store = await service.gatherAll(forSync: true);
    final base = SyncDataService.itemHashes(store, key);
    final later = jsonDecode(jsonEncode(store)) as Map<String, dynamic>;
    later['tombstones'] = [
      {'entityType': 'connections', 'entityId': 'ser', 'deletedAt': DateTime.now().toUtc().toIso8601String()},
      {'entityType': 'connections', 'entityId': 'web', 'deletedAt': DateTime.now().toUtc().toIso8601String()},
    ];
    later['connections'] = <Object?>[];
    final result = await service.restoreAll(later, merge: SyncMergeBase(key: key, base: base));
    expect(result.success, isTrue, reason: result.error);
    expect(await db.connectionsDao.getById('web'), isNull, reason: 'a deletion that counts');
    expect(await db.connectionsDao.getById('ser'), isNotNull);
  });

  test('what 6.0.0 saved is put where it belongs as the database opens, once, and nothing else is touched', () async {
    final folder = await Directory.systemTemp.createTemp('zest-serial-');
    addTearDown(() => folder.delete(recursive: true));
    final file = File(p.join(folder.path, 'zest.db'));
    final old = AppDatabase.forTesting(NativeDatabase(file));
    Future<void> add(String id, {String envVars = '', String? note, String protocol = 'local_serial', int port = 22}) =>
        old.connectionsDao.insertConnection(ConnectionsCompanion(
          id: Value(id),
          label: Value(id),
          host: Value(protocol == 'ssh' ? 'web.example.com' : line.portName),
          port: Value(port),
          protocol: Value(protocol),
          envVars: Value(envVars),
          note: Value(note),
          createdAt: Value(made),
          updatedAt: Value(made),
        ));
    await add('sheet', envVars: line.encode());
    await add('imported', note: 'Rack 4\nSerial: ${line.shortSummary} (${line.encode()})');
    await add('bare', port: 9600);
    await add('ssh', protocol: 'ssh', envVars: '{"LANG":"C"}', note: 'Serial: (x)');
    await old.close();

    for (var i = 0; i < 2; i++) {
      final opened = AppDatabase.forTesting(NativeDatabase(file));
      Future<Connection> row(String id) async => (await opened.connectionsDao.getById(id))!;
      for (final id in ['sheet', 'imported']) {
        final c = await row(id);
        expect(SerialPortConfig.tryDecode(c.localProgram), line, reason: id);
        expect((c.port, c.envVars), (921600, ''), reason: id);
        expect(c.updatedAt.isAtSameMomentAs(made), isTrue);
      }
      expect((await row('imported')).note, 'Rack 4');
      expect(serialConfigOf(await row('bare')), SerialPortConfig(portName: line.portName));
      final ssh = await row('ssh');
      expect((ssh.envVars, ssh.note, ssh.localProgram), ('{"LANG":"C"}', 'Serial: (x)', null));
      await opened.close();
    }
  });
}
