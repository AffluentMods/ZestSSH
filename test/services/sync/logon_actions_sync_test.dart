// A host's logon actions (5.0) travel with the host in what personal sync and
// a backup carry: left out while a host never had any, so every older host
// travels exactly as before; a value missing from a row is no word on them (a
// version before 5.0 sends rows without it), one taken away travels as an
// empty list, and one this version cannot read leaves those here as they are.
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/logon_actions/logon_actions.dart';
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
  final login = const LogonActions(steps: [
    LogonStep.wait('login:'),
    LogonStep.send('admin'),
    LogonStep.wait('Password:', timeoutSeconds: 12),
    LogonStep.password('console admin'),
  ], passwordsOverTelnet: true)
      .encode();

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

  Future<void> host(AppDatabase db, String id, {String? actions, DateTime? at}) =>
      db.connectionsDao.insertConnection(ConnectionsCompanion(
        id: Value(id),
        label: Value(id),
        host: Value('$id.example.com'),
        port: const Value(23),
        protocol: const Value('telnet'),
        logonActions: Value(actions),
        createdAt: Value(DateTime.utc(2026)),
        updatedAt: Value(at ?? DateTime.utc(2026)),
      ));

  test('a host goes out with its logon actions and comes back as it was; one that never had any has no key',
      () async {
    await host(src, 'plain');
    await host(src, 'console', actions: login);
    await host(src, 'taken', actions: LogonActions.empty.encode());
    final s = await settings();
    final blob = await _service(src, storage, s).gatherAll();
    // Beside the rows, never in them: a version before 5.0 hashes a row whole.
    expect([for (final c in blob['connections'] as List) (c as Map).containsKey('logonActions')], everyElement(isFalse));
    expect((blob[SyncDataService.rowExtrasKey] as Map)['connections'], {
      'console': {'logonActions': login},
      'taken': {'logonActions': '{"v":1,"steps":[]}'},
    });
    final sent = {for (final c in SyncDataService.withRowExtrasJoined(blob)['connections'] as List) (c as Map)['id']: c};
    expect(sent['plain']!.containsKey('logonActions'), isFalse, reason: 'left out while null');
    expect(sent['console']!['logonActions'], login);
    expect(sent['taken']!['logonActions'], '{"v":1,"steps":[]}', reason: 'taken away travels as such');

    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
    expect({for (final c in await dst.connectionsDao.getAll()) c.id: c.logonActions},
        {'plain': null, 'console': login, 'taken': '{"v":1,"steps":[]}'});
  });

  test('a row from a version before 5.0 (no key) keeps the actions here; an empty list takes them away; one this '
      'version cannot read leaves them as they are', () async {
    await host(dst, 'a', actions: login);
    await host(dst, 'b', actions: login);
    await host(dst, 'c', actions: login);
    await host(dst, 'd', actions: login);
    final s = await settings();
    Map<String, dynamic> from(String id, {Object? actions, bool withKey = false}) => {
          'id': id,
          'label': '$id renamed',
          'host': '$id.example.com',
          'port': 23,
          'protocol': 'telnet',
          if (withKey) 'logonActions': actions,
          'createdAt': DateTime.utc(2026).toIso8601String(),
          'updatedAt': DateTime.utc(2026, 2).toIso8601String(),
        };
    final blob = await _service(dst, storage, s).gatherAll();
    blob['connections'] = [
      from('a'),
      from('b', withKey: true, actions: '{"v":1,"steps":[]}'),
      // A later version's: a step kind this one does not know.
      from('c', withKey: true, actions: '{"v":1,"steps":[{"kind":"wait","text":"x"},{"kind":"script","id":"s1"}]}'),
      from('d', withKey: true, actions: null),
    ];
    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
    final a = (await dst.connectionsDao.getById('a'))!;
    expect(a.label, 'a renamed', reason: 'the rest of the change is taken');
    expect(a.logonActions, login, reason: 'a missing key is no word on them');
    expect((await dst.connectionsDao.getById('b'))!.logonActions, '{"v":1,"steps":[]}');
    expect((await dst.connectionsDao.getById('c'))!.logonActions, login,
        reason: 'unreadable here: kept as they were, not taken away');
    expect((await dst.connectionsDao.getById('d'))!.logonActions, isNull, reason: 'null takes them away');
  });

  test('a new host whose actions hold a hidden character or a line end in a send is kept without them', () async {
    await host(src, 'h1', actions: login);
    final s = await settings();
    final blob = await _service(src, storage, s).gatherAll();
    for (final c in blob['connections'] as List) {
      (c as Map)['logonActions'] = '{"v":1,"steps":[{"kind":"send","text":"enable\\nreload","enter":true}]}';
    }
    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
    expect((await dst.connectionsDao.getById('h1'))!.logonActions, isNull);
  });

  test("the saved password is named, never in the host's JSON", () async {
    await host(src, 'console', actions: login);
    final row = (await src.connectionsDao.getById('console'))!;
    final json = SyncDataService.hostJson(row);
    expect(json['logonActions'], contains('"name":"console admin"'));
    expect(json.toString(), isNot(contains('password":"')));
  });
}
