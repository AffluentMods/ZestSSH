// A host's and a group's own session log (5.0) travel with them in what
// personal sync and a backup carry: left out while one never had any, so
// every older host and group travels exactly as before; a value missing from a
// row is no word on it (a version before 5.0 sends rows without it), one taken
// away travels as inherit, and one this version cannot read leaves the one
// here as it is. The folder is never in it: it is a path on one device.
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/session_logs/host_log_setting.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

SyncDataService _service(AppDatabase db, FlutterSecureStorage storage, SettingsService s) => SyncDataService(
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
  final daily = const HostLogSetting(
    mode: HostLogMode.on,
    template: '{host}_{date}',
    format: HostLogFormat.asReceived,
    daily: true,
    onConnect: 'hello {user}',
  ).encode();
  final off = const HostLogSetting(mode: HostLogMode.off).encode();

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

  Future<SettingsService> settings({Map<String, Object> prefs = const {}}) async {
    SharedPreferences.setMockInitialValues(prefs);
    return SettingsService(await SharedPreferences.getInstance());
  }

  Future<void> host(AppDatabase db, String id, {String? log, String? group}) =>
      db.connectionsDao.insertConnection(ConnectionsCompanion(
        id: Value(id),
        label: Value(id),
        host: Value('10.50.0.${id.length}'),
        port: const Value(22),
        protocol: const Value('ssh'),
        groupId: Value(group),
        sessionLog: Value(log),
        createdAt: Value(DateTime.utc(2026)),
        updatedAt: Value(DateTime.utc(2026)),
      ));

  Future<void> group(AppDatabase db, String id, {String? log}) =>
      db.connectionGroupsDao.insertGroup(ConnectionGroupsCompanion(
        id: Value(id),
        name: Value(id),
        createdAt: Value(DateTime.utc(2026)),
        updatedAt: Value(DateTime.utc(2026)),
        sessionLog: Value(log),
      ));

  test('hosts and groups go out with their session log and come back as they were; one that never had one has '
      'no key; the folders stay on the device', () async {
    await group(src, 'plain-group');
    await group(src, 'logged-group', log: off);
    await host(src, 'plain');
    await host(src, 'logged', log: daily, group: 'logged-group');
    await host(src, 'taken', log: HostLogSetting.inherit.encode());
    final s = await settings(prefs: {
      'session_log_folders': SessionLogFolders.encode({'host:logged': r'D:\private\logs', 'group:logged-group': '/home/me/logs'}),
    });
    final blob = await _service(src, storage, s).gatherAll();
    // Beside the rows, never in them: a version before 5.0 hashes a row whole.
    for (final list in ['connections', 'connection_groups']) {
      expect([for (final row in blob[list] as List) (row as Map).containsKey('sessionLog')], everyElement(isFalse));
    }
    expect((blob[SyncDataService.rowExtrasKey] as Map)['connection_groups'], {
      'logged-group': {'sessionLog': off},
    });
    final read = SyncDataService.withRowExtrasJoined(blob);
    final hosts = {for (final c in read['connections'] as List) (c as Map)['id']: c};
    final groups = {for (final g in read['connection_groups'] as List) (g as Map)['id']: g};
    expect(hosts['plain']!.containsKey('sessionLog'), isFalse, reason: 'left out while null');
    expect(hosts['logged']!['sessionLog'], daily);
    expect(hosts['taken']!['sessionLog'], '{"v":1,"mode":"inherit"}', reason: 'taken away travels as such');
    expect(groups['plain-group']!.containsKey('sessionLog'), isFalse);
    expect(groups['logged-group']!['sessionLog'], off);
    expect(blob.toString(), isNot(contains('private')), reason: 'a folder is never synced');
    expect(blob.toString(), isNot(contains('/home/me/logs')));

    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
    expect({for (final c in await dst.connectionsDao.getAll()) c.id: c.sessionLog},
        {'plain': null, 'logged': daily, 'taken': '{"v":1,"mode":"inherit"}'});
    expect({for (final g in await dst.connectionGroupsDao.getAll()) g.id: g.sessionLog},
        {'plain-group': null, 'logged-group': off});
  });

  test('a row from a version before 5.0 (no key) keeps the setting here; null takes it away; one this version '
      'cannot read leaves it as it is', () async {
    for (final id in ['a', 'b', 'c', 'd']) {
      await host(dst, id, log: daily);
    }
    await group(dst, 'g-old', log: daily);
    await group(dst, 'g-later', log: daily);
    final s = await settings();
    Map<String, dynamic> from(String id, {Object? log, bool withKey = false}) => {
          'id': id,
          'label': '$id renamed',
          'host': '10.50.0.1',
          'port': 22,
          'protocol': 'ssh',
          if (withKey) 'sessionLog': log,
          'createdAt': DateTime.utc(2026).toIso8601String(),
          'updatedAt': DateTime.utc(2026, 2).toIso8601String(),
        };
    Map<String, dynamic> groupFrom(String id, {Object? log, bool withKey = false}) => {
          'id': id,
          'name': '$id renamed',
          if (withKey) 'sessionLog': log,
          'createdAt': DateTime.utc(2026).toIso8601String(),
          'updatedAt': DateTime.utc(2026, 2).toIso8601String(),
        };
    final blob = await _service(dst, storage, s).gatherAll();
    blob['connections'] = [
      from('a'),
      from('b', withKey: true, log: off),
      // A later version's: a mode this one does not know.
      from('c', withKey: true, log: '{"v":2,"mode":"onError"}'),
      from('d', withKey: true, log: null),
    ];
    blob['connection_groups'] = [
      groupFrom('g-old'),
      groupFrom('g-later', withKey: true, log: '{"v":1,"mode":"on","format":"pcap"}'),
    ];
    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
    final a = (await dst.connectionsDao.getById('a'))!;
    expect(a.label, 'a renamed', reason: 'the rest of the change is taken');
    expect(a.sessionLog, daily, reason: 'a missing key is no word on it');
    expect((await dst.connectionsDao.getById('b'))!.sessionLog, off);
    expect((await dst.connectionsDao.getById('c'))!.sessionLog, daily, reason: 'unreadable here: kept as it was');
    expect((await dst.connectionsDao.getById('d'))!.sessionLog, isNull, reason: 'null takes it away');
    expect((await dst.connectionGroupsDao.getById('g-old'))!.sessionLog, daily);
    expect((await dst.connectionGroupsDao.getById('g-later'))!.sessionLog, daily);
    expect((await dst.connectionGroupsDao.getById('g-old'))!.name, 'g-old renamed');
  });

  test('a new host or group whose setting cannot be read is kept without it', () async {
    final s = await settings();
    final blob = await _service(src, storage, s).gatherAll();
    blob['connections'] = [
      {
        'id': 'n1',
        'label': 'n1',
        'host': '10.50.0.2',
        'port': 22,
        'protocol': 'ssh',
        'sessionLog': '{"v":1,"mode":"on","name":"../{secret}"}',
        'createdAt': DateTime.utc(2026).toIso8601String(),
        'updatedAt': DateTime.utc(2026).toIso8601String(),
      },
    ];
    blob['connection_groups'] = [
      {
        'id': 'g1',
        'name': 'g1',
        'sessionLog': 7,
        'createdAt': DateTime.utc(2026).toIso8601String(),
        'updatedAt': DateTime.utc(2026).toIso8601String(),
      },
    ];
    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
    expect((await dst.connectionsDao.getById('n1'))!.sessionLog, isNull);
    expect((await dst.connectionGroupsDao.getById('g1'))!.sessionLog, isNull);
  });
}
