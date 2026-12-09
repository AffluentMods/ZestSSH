// A host's own user name (5.4) travels with the host in what personal sync
// and a backup carry: left out while a host never had one, so every older
// host travels exactly as before; a value missing from a row is no word on it
// (a version before 5.4 sends rows without it), one taken away travels as an
// empty text, and one that is no user name leaves the one here as it is.
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/sign_in_username.dart';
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

  Future<void> host(AppDatabase db, String id, {String? username, DateTime? at}) =>
      db.connectionsDao.insertConnection(ConnectionsCompanion(
        id: Value(id),
        label: Value(id),
        host: Value('$id.example.com'),
        port: const Value(22),
        protocol: const Value('ssh'),
        username: Value(username),
        createdAt: Value(DateTime.utc(2026)),
        updatedAt: Value(at ?? DateTime.utc(2026)),
      ));

  test('a host goes out with its user name and comes back as it was; one that never had one has no key', () async {
    await host(src, 'plain');
    await host(src, 'named', username: 'deploy');
    await host(src, 'taken', username: kHostUsernameTakenAway);
    final s = await settings();
    final blob = await _service(src, storage, s).gatherAll();
    // Beside the rows, never in them: an older version hashes a row whole.
    expect([for (final c in blob['connections'] as List) (c as Map).containsKey('username')], everyElement(isFalse));
    expect((blob[SyncDataService.rowExtrasKey] as Map)['connections'], {
      'named': {'username': 'deploy'},
      'taken': {'username': ''},
    });
    final sent = {for (final c in SyncDataService.withRowExtrasJoined(blob)['connections'] as List) (c as Map)['id']: c};
    expect(sent['plain']!.containsKey('username'), isFalse, reason: 'left out while null');
    expect(sent['named']!['username'], 'deploy');
    expect(sent['taken']!['username'], '', reason: 'taken away travels as such');

    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
    expect({for (final c in await dst.connectionsDao.getAll()) c.id: c.username},
        {'plain': null, 'named': 'deploy', 'taken': ''});
    // And what it reads as: only the named one names a user.
    expect({for (final c in await dst.connectionsDao.getAll()) c.id: hostUsernameOf(c)},
        {'plain': null, 'named': 'deploy', 'taken': null});
  });

  test('a host that never had a user name is, in what travels, exactly what it was before the column', () async {
    await host(src, 'plain');
    final json = SyncDataService.hostJson((await src.connectionsDao.getById('plain'))!);
    expect(json.containsKey('username'), isFalse);
    final s = await settings();
    final blob = await _service(src, storage, s).gatherAll();
    expect((blob[SyncDataService.rowExtrasKey] as Map).containsKey('connections'), isFalse,
        reason: 'no host holds anything that travels beside its row');
  });

  test('a row from a version before 5.4 (no key) keeps the user name here; an empty text takes it away; null takes '
      'it away; one that is no user name leaves it as it is', () async {
    for (final id in ['a', 'b', 'c', 'd', 'e']) {
      await host(dst, id, username: 'deploy');
    }
    final s = await settings();
    Map<String, dynamic> from(String id, {Object? username, bool withKey = false}) => {
          'id': id,
          'label': '$id renamed',
          'host': '$id.example.com',
          'port': 22,
          'protocol': 'ssh',
          if (withKey) 'username': username,
          'createdAt': DateTime.utc(2026).toIso8601String(),
          'updatedAt': DateTime.utc(2026, 2).toIso8601String(),
        };
    final blob = await _service(dst, storage, s).gatherAll();
    // As an older version pushes: the rows without the field, and no map of what travels beside them.
    blob.remove(SyncDataService.rowExtrasKey);
    blob['connections'] = [
      from('a'),
      from('b', withKey: true, username: ''),
      from('c', withKey: true, username: 'dep\nloy'),
      from('d', withKey: true, username: null),
      from('e', withKey: true, username: ' ops '),
    ];
    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
    final a = (await dst.connectionsDao.getById('a'))!;
    expect(a.label, 'a renamed', reason: 'the rest of the change is taken');
    expect(a.username, 'deploy', reason: 'a missing key is no word on it');
    expect((await dst.connectionsDao.getById('b'))!.username, '', reason: 'taken away, and kept as that');
    expect((await dst.connectionsDao.getById('c'))!.username, 'deploy',
        reason: 'no user name: the one here is kept, not taken away');
    expect((await dst.connectionsDao.getById('d'))!.username, isNull, reason: 'null takes it away');
    expect((await dst.connectionsDao.getById('e'))!.username, 'ops', reason: 'kept trimmed');
  });

  test('a new host whose user name holds a line end, or is too long, is kept without it', () async {
    await host(src, 'h1', username: 'deploy');
    await host(src, 'h2', username: 'deploy');
    final s = await settings();
    final blob = SyncDataService.withRowExtrasJoined(await _service(src, storage, s).gatherAll());
    for (final c in blob['connections'] as List) {
      (c as Map)['username'] = c['id'] == 'h1' ? 'deploy\nroot' : 'a' * 256;
    }
    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
    expect((await dst.connectionsDao.getById('h1'))!.username, isNull);
    expect((await dst.connectionsDao.getById('h2'))!.username, isNull);
  });
}
