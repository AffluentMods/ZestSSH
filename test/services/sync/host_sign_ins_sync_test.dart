// A host's other sign-ins with the users they name (5.4) travel with the
// host in what personal sync and a backup carry: its other keys in
// `host_accounts`, exactly as before, and what is new beside the rows
// (`row_extras`), left out while a host never had such a sign-in, so every
// older host travels exactly as before. A value missing from a row is no
// word on it (a version before 5.4 sends rows without it), an empty list
// takes them away, and one that is no list leaves the ones here as they are.
import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/host_sign_ins.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

import '../../helpers/older_sync_device.dart';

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
  final made = DateTime.utc(2026);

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

  Future<void> keys(AppDatabase db) async {
    for (final (id, user) in [('ops', 'root'), ('build', 'ci'), ('backup', 'backup')]) {
      await db.into(db.identities).insert(IdentitiesCompanion.insert(
          id: id, label: '$id key', username: user, authMethod: 'publicKey', createdAt: made));
    }
  }

  Future<void> host(AppDatabase db, String id, {String? key = 'ops', String? username, String? signIns}) =>
      db.connectionsDao.insertConnection(ConnectionsCompanion(
        id: Value(id),
        label: Value(id),
        host: Value('$id.example.com'),
        port: const Value(22),
        protocol: const Value('ssh'),
        identityId: Value(key),
        username: Value(username),
        signIns: Value(signIns),
        createdAt: Value(made),
        updatedAt: Value(made),
      ));

  Future<List<HostSignIn>> signIns(AppDatabase db, String id) => db.hostAccountsDao.otherSignInsOf(id);

  const three = [HostSignIn('ops', 'postgres'), HostSignIn('build'), HostSignIn('build', 'release')];

  test('a host goes out with its sign-ins and comes back as it was; its other keys travel as they always did',
      () async {
    await keys(src);
    await host(src, 'plain');
    await src.hostAccountsDao.setOtherAccounts('plain', ['build', 'backup']);
    await host(src, 'db', username: 'deploy');
    await src.hostAccountsDao.setOtherSignIns('db', three);
    await host(src, 'taken');
    await src.hostAccountsDao.setOtherSignIns('taken', const [HostSignIn('build', 'release')]);
    await src.hostAccountsDao.setOtherSignIns('taken', const []);

    final s = await settings();
    final blob = await _service(src, storage, s).gatherAll();
    // Beside the rows, never in them: an older version hashes a row whole.
    expect([for (final c in blob['connections'] as List) (c as Map).containsKey('signIns')], everyElement(isFalse));
    expect((blob[SyncDataService.rowExtrasKey] as Map)['connections'], {
      'db': {'username': 'deploy', 'signIns': encodeHostSignIns(three)},
      'taken': {'signIns': '[]'},
    });
    // What every version reads: each other key once, never the default.
    expect(blob['host_accounts'], {
      'db': ['build'],
      'plain': ['build', 'backup'],
    });

    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
    expect(await signIns(dst, 'db'), three);
    expect((await dst.connectionsDao.getById('db'))!.username, 'deploy');
    expect(await signIns(dst, 'plain'), const [HostSignIn('build'), HostSignIn('backup')]);
    expect((await dst.connectionsDao.getById('plain'))!.signIns, isNull);
    expect((await dst.connectionsDao.getById('taken'))!.signIns, '[]', reason: 'taken away travels as such');
    expect(await signIns(dst, 'taken'), isEmpty);

    // And what the device that took it sends is what it was sent: no push for nothing.
    final back = await _service(dst, storage, s).gatherAll();
    expect(back[SyncDataService.rowExtrasKey], blob[SyncDataService.rowExtrasKey]);
    expect(back['host_accounts'], blob['host_accounts']);
  });

  test('a host with no sign-in that names a user is, in what travels, exactly what it was before the column',
      () async {
    await keys(src);
    await host(src, 'plain');
    await src.hostAccountsDao.setOtherSignIns('plain', const [HostSignIn('build'), HostSignIn('backup')]);
    final row = (await src.connectionsDao.getById('plain'))!;
    final json = SyncDataService.hostJson(row);
    expect(json.containsKey('signIns'), isFalse);
    // Its row holds the keys a version before 5.4 writes, and no other.
    expect(json.keys.toSet().difference(OlderSyncDevice.columns['connections']!), isEmpty);
    final s = await settings();
    final blob = await _service(src, storage, s).gatherAll();
    expect((blob[SyncDataService.rowExtrasKey] as Map).containsKey('connections'), isFalse,
        reason: 'no host holds anything that travels beside its row');
    expect(blob['host_accounts'], {
      'plain': ['build', 'backup'],
    });
    expect(jsonEncode(blob).contains('signIns'), isFalse);
    // The same text as the host written with the call versions before 5.4 had (byte for byte).
    await keys(dst);
    await host(dst, 'plain');
    await dst.hostAccountsDao.setOtherAccounts('plain', ['build', 'backup']);
    final before = await _service(dst, storage, s).gatherAll();
    String text(Map<String, dynamic> b) => jsonEncode({
          'connections': b['connections'],
          'host_accounts': b['host_accounts'],
          SyncDataService.rowExtrasKey: b[SyncDataService.rowExtrasKey],
        });
    expect(text(blob), text(before));
  });

  test('a row from a version before 5.4 (no key) keeps the sign-ins here, and its list of keys decides which of '
      'them stand; an empty list takes them away; null takes them away; what is no list leaves them', () async {
    await keys(dst);
    final column = encodeHostSignIns(three);
    for (final id in ['a', 'b', 'c', 'd', 'e']) {
      await host(dst, id, username: 'deploy', signIns: column);
      await dst.hostAccountsDao.setOtherAccounts(id, ['build']);
    }
    final s = await settings();
    Map<String, dynamic> from(String id, {Object? signIns, bool withKey = false}) => {
          'id': id,
          'label': '$id renamed',
          'host': '$id.example.com',
          'port': 22,
          'protocol': 'ssh',
          'identityId': 'ops',
          if (withKey) 'signIns': signIns,
          'createdAt': made.toIso8601String(),
          'updatedAt': DateTime.utc(2026, 2).toIso8601String(),
        };
    final blob = await _service(dst, storage, s).gatherAll();
    // As an older version pushes: the rows without the field, and no map of what travels beside them.
    blob.remove(SyncDataService.rowExtrasKey);
    blob['connections'] = [
      from('a'),
      from('b', withKey: true, signIns: '[]'),
      from('c', withKey: true, signIns: 'not a list'),
      from('d', withKey: true, signIns: null),
      from('e'),
    ];
    // The older device added a key to a, and took build off e.
    blob['host_accounts'] = {
      'a': ['build', 'backup'],
      'b': ['build'],
      'c': ['build'],
      'd': ['build'],
    };
    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
    expect((await dst.connectionsDao.getById('a'))!.label, 'a renamed', reason: 'the rest of the change is taken');
    expect(await signIns(dst, 'a'), [...three, const HostSignIn('backup')],
        reason: 'a missing key is no word on them, and the key added there is one more');
    expect(await signIns(dst, 'b'), const [HostSignIn('build')], reason: 'taken away: its keys as their own users');
    expect((await dst.connectionsDao.getById('b'))!.signIns, '[{"key":"build"}]');
    expect(await signIns(dst, 'c'), three, reason: 'no list: the ones here are kept');
    expect((await dst.connectionsDao.getById('d'))!.signIns, isNull, reason: 'null takes the column away');
    expect(await signIns(dst, 'd'), const [HostSignIn('build')]);
    expect(await signIns(dst, 'e'), const [HostSignIn('ops', 'postgres')],
        reason: 'build was taken off the host there: its sign-ins go, the default key\'s other user stays');
  });

  test('a new host whose list cannot be read is kept without it, its other keys as their own users', () async {
    await keys(src);
    await host(src, 'h1', signIns: encodeHostSignIns(three));
    await src.hostAccountsDao.setOtherAccounts('h1', ['build']);
    final s = await settings();
    final blob = SyncDataService.withRowExtrasJoined(await _service(src, storage, s).gatherAll());
    for (final c in blob['connections'] as List) {
      (c as Map)['signIns'] = '[{"key":7}]';
    }
    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
    expect((await dst.connectionsDao.getById('h1'))!.signIns, isNull);
    expect(await signIns(dst, 'h1'), const [HostSignIn('build')]);
  });

  test('a list that names a key the host does not have gives the host no key', () async {
    await keys(src);
    await host(src, 'h1');
    await src.hostAccountsDao.setOtherAccounts('h1', ['build']);
    final s = await settings();
    final blob = SyncDataService.withRowExtrasJoined(await _service(src, storage, s).gatherAll());
    for (final c in blob['connections'] as List) {
      (c as Map)['signIns'] = encodeHostSignIns(const [HostSignIn('backup', 'root'), HostSignIn('build', 'x')]);
    }
    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
    expect(await signIns(dst, 'h1'), const [HostSignIn('build', 'x')]);
    expect(await dst.hostAccountsDao.otherAccountsOf('h1'), ['build']);
  });
}
