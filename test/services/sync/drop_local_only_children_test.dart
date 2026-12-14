import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

/// A stale device that adopts the cloud drops the rows only it has
/// ([SyncDataService.dropLocalOnly]). What hangs off a dropped row went with
/// it only in part: a dropped host left its tags, its other accounts and the
/// per-network states of its forwards; a dropped forward left its
/// per-network states; a dropped network left every host's and forward's
/// setting for it. None of those tables has a foreign key, so nothing took
/// them, and the ones a later restore does not sweep travelled in every push
/// from then on. What belongs to a row that stays is kept.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});
  final at = DateTime.utc(2026, 11, 20, 9);
  late AppDatabase db;
  late SyncDataService data;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    SharedPreferences.setMockInitialValues(const {});
    data = SyncDataService(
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
      secureStorage: const FlutterSecureStorage(),
      settingsService: SettingsService(await SharedPreferences.getInstance()),
    );
  });
  tearDown(() => db.close());

  Future<void> host(String id) => db.into(db.connections).insert(ConnectionsCompanion.insert(
      id: id, label: id, host: '$id.example.com', createdAt: at, updatedAt: at));
  Future<void> key(String id) => db.into(db.identities).insert(IdentitiesCompanion.insert(
      id: id, label: id, username: 'deploy', authMethod: 'publicKey', createdAt: at, updatedAt: Value(at)));
  Future<void> network(String id) => db.into(db.networks).insert(
      NetworksCompanion.insert(id: id, name: id, iconCodePoint: 0xe318, createdAt: at));
  Future<void> forward(String id, String hostId) => db.into(db.portForwardRules).insert(PortForwardRulesCompanion.insert(
      id: id, connectionId: hostId, type: 'local', bindPort: 8080, remoteHost: 'localhost', remotePort: 80, createdAt: at));
  Future<void> forwardOn(String id, String ruleId, String networkId) =>
      db.into(db.portForwardNetworkOverrides).insert(PortForwardNetworkOverridesCompanion.insert(
          id: id, ruleId: ruleId, networkId: networkId, state: const Value('on'), createdAt: at, updatedAt: at));
  Future<void> hostOn(String id, String hostId, String networkId) =>
      db.into(db.hostNetworkOverrides).insert(HostNetworkOverridesCompanion.insert(
          id: id, connectionId: hostId, networkId: networkId, address: const Value('192.168.10.21'),
          createdAt: at, updatedAt: at));

  test('a dropped host takes its tags, other accounts and forward states with it', () async {
    await key('k1');
    await network('n-kept');
    await host('h-local');
    await host('h-kept');
    await db.connectionTagsDao.addTag('h-local', 'lab');
    await db.connectionTagsDao.addTag('h-kept', 'prod');
    await db.into(db.hostAccounts).insert(HostAccountsCompanion.insert(connectionId: 'h-local', identityId: 'k1', position: 0));
    await db.into(db.hostAccounts).insert(HostAccountsCompanion.insert(connectionId: 'h-kept', identityId: 'k1', position: 0));
    await forward('f-local', 'h-local');
    await forward('f-kept', 'h-kept');
    await forwardOn('o-local', 'f-local', 'n-kept');
    await forwardOn('o-kept', 'f-kept', 'n-kept');

    await data.dropLocalOnly(const StaleReconcileReport({'connections': ['h-local']}));

    expect(await db.connectionsDao.getById('h-local'), isNull);
    expect(await db.connectionTagsDao.getTagsForConnection('h-local'), isEmpty);
    expect(await db.connectionTagsDao.getTagsForConnection('h-kept'), ['prod']);
    expect([for (final a in await db.select(db.hostAccounts).get()) a.connectionId], ['h-kept']);
    expect([for (final r in await db.select(db.portForwardRules).get()) r.id], ['f-kept']);
    expect([for (final o in await db.select(db.portForwardNetworkOverrides).get()) o.id], ['o-kept']);
  });

  test('a dropped forward takes its per-network states with it', () async {
    await network('n-kept');
    await host('h-kept');
    await forward('f-local', 'h-kept');
    await forward('f-kept', 'h-kept');
    await forwardOn('o-local', 'f-local', 'n-kept');
    await forwardOn('o-kept', 'f-kept', 'n-kept');

    await data.dropLocalOnly(const StaleReconcileReport({'port_forward_rules': ['f-local']}));

    expect([for (final r in await db.select(db.portForwardRules).get()) r.id], ['f-kept']);
    expect([for (final o in await db.select(db.portForwardNetworkOverrides).get()) o.id], ['o-kept']);
  });

  test('a dropped network takes every host and forward setting for it', () async {
    await network('n-local');
    await network('n-kept');
    await host('h-kept');
    await forward('f-kept', 'h-kept');
    await hostOn('hn-local', 'h-kept', 'n-local');
    await hostOn('hn-kept', 'h-kept', 'n-kept');
    await forwardOn('o-local', 'f-kept', 'n-local');
    await forwardOn('o-kept', 'f-kept', 'n-kept');

    await data.dropLocalOnly(const StaleReconcileReport({'networks': ['n-local']}));

    expect([for (final n in await db.select(db.networks).get()) n.id], ['n-kept']);
    expect([for (final o in await db.select(db.hostNetworkOverrides).get()) o.id], ['hn-kept']);
    expect([for (final o in await db.select(db.portForwardNetworkOverrides).get()) o.id], ['o-kept']);
  });

  test('the drop writes no tombstone for what it takes', () async {
    await network('n-local');
    await host('h-local');
    await db.connectionTagsDao.addTag('h-local', 'lab');
    await forward('f-local', 'h-local');
    await forwardOn('o-local', 'f-local', 'n-local');
    await hostOn('hn-local', 'h-local', 'n-local');

    await data.dropLocalOnly(const StaleReconcileReport({
      'connections': ['h-local'],
      'networks': ['n-local'],
    }));

    expect(await db.select(db.tombstones).get(), isEmpty);
    expect(await db.select(db.portForwardNetworkOverrides).get(), isEmpty);
    expect(await db.select(db.hostNetworkOverrides).get(), isEmpty);
  });
}
