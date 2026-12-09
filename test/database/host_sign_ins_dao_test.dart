import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/bulk/host_bulk_edit.dart';
import 'package:zestssh/features/hosts/connect_as.dart';
import 'package:zestssh/features/hosts/host_sign_ins.dart';
import 'package:zestssh/features/keys/replace_key.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/core_providers.dart';

/// A host's other sign-ins as they are kept (5.4): the user each names
/// stored, loaded and cleared, the same key more than once, and the host's
/// other keys (`host_accounts`) staying what versions before 5.4 read. And
/// what goes through them: a key deleted, a key replaced, a host copied, a
/// bulk edit and its Undo.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase db;
  final at = DateTime.utc(2026, 12, 7);

  Future<void> host(String id, {String? key, String? username}) =>
      db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: id,
            label: id,
            host: '$id.example.com',
            identityId: Value(key),
            username: Value(username),
            createdAt: at,
            updatedAt: at,
          ));

  Future<Connection> row(String id) async => (await db.connectionsDao.getById(id))!;

  Future<List<String>> signIns(String id) async => [
        for (final s in await db.hostAccountsDao.otherSignInsOf(id))
          s.username.isEmpty ? s.identityId : '${s.identityId} as ${s.username}',
      ];

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    for (final (id, user) in [('ops', 'root'), ('build', 'ci'), ('backup', 'backup'), ('new', 'root')]) {
      await db.into(db.identities).insert(IdentitiesCompanion.insert(
            id: id,
            label: '$id key',
            username: user,
            authMethod: 'publicKey',
            createdAt: at,
          ));
    }
  });

  tearDown(() => db.close());

  test('a user of a sign-in is stored, loaded, changed and cleared', () async {
    await host('db', key: 'ops');
    await db.hostAccountsDao.setOtherSignIns('db', const [HostSignIn('build', 'release')]);
    expect(await signIns('db'), ['build as release']);
    expect((await row('db')).signIns, '[{"key":"build","user":"release"}]');
    expect(await db.hostAccountsDao.otherAccountsOf('db'), ['build'], reason: 'its other keys, as before 5.4');

    await db.hostAccountsDao.setOtherSignIns('db', const [HostSignIn('build', 'nightly')]);
    expect(await signIns('db'), ['build as nightly']);

    await db.hostAccountsDao.setOtherSignIns('db', const [HostSignIn('build')]);
    expect(await signIns('db'), ['build']);
    expect((await row('db')).signIns, '[{"key":"build"}]',
        reason: 'kept as a list once the host had one, so that clearing the user travels');
    expect(await db.hostAccountsDao.otherAccountsOf('db'), ['build']);

    await db.hostAccountsDao.setOtherSignIns('db', const []);
    expect(await signIns('db'), isEmpty);
    expect((await row('db')).signIns, '[]');
    expect(await db.hostAccountsDao.otherAccountsOf('db'), isEmpty);
  });

  test('a host whose other keys each sign in as their own user has no column: it is what it was', () async {
    await host('web', key: 'ops');
    await db.hostAccountsDao.setOtherSignIns('web', const [HostSignIn('build'), HostSignIn('backup')]);
    expect((await row('web')).signIns, isNull);
    expect(await db.hostAccountsDao.otherAccountsOf('web'), ['build', 'backup']);
    expect(await signIns('web'), ['build', 'backup']);
    // And through the older call.
    await db.hostAccountsDao.setOtherAccounts('web', ['backup']);
    expect((await row('web')).signIns, isNull);
    expect(await signIns('web'), ['backup']);
  });

  test('the same key more than once with different users, the default key among them; the same pair is one',
      () async {
    await host('db', key: 'ops', username: 'deploy');
    await db.hostAccountsDao.setOtherSignIns('db', const [
      HostSignIn('ops', 'postgres'),
      HostSignIn('build'),
      HostSignIn('build', 'release'),
      HostSignIn('ops', 'postgres'),
      HostSignIn('build', ' release '),
      HostSignIn('ops'),
    ]);
    expect(await signIns('db'), ['ops as postgres', 'build', 'build as release', 'ops'],
        reason: 'the default signs in as deploy, so the key as its own user (root) is another sign-in');
    expect(await db.hostAccountsDao.otherAccountsOf('db'), ['build'],
        reason: 'each other key once, and never the default: what a version before 5.4 reads');
  });

  test('the default sign-in itself is never among the others', () async {
    await host('db', key: 'ops');
    await db.hostAccountsDao.setOtherSignIns('db', const [HostSignIn('ops'), HostSignIn('ops', 'postgres')]);
    expect(await signIns('db'), ['ops as postgres']);
  });

  test('a list of keys from outside keeps the users of the keys that stay, and drops those of the keys that leave',
      () async {
    await host('db', key: 'ops');
    await db.hostAccountsDao.setOtherSignIns('db', const [
      HostSignIn('ops', 'postgres'),
      HostSignIn('build', 'release'),
      HostSignIn('backup'),
    ]);
    // As a sync from a version before 5.4 writes them: build taken off.
    await db.hostAccountsDao.setOtherAccounts('db', ['backup']);
    expect(await signIns('db'), ['ops as postgres', 'backup']);
    expect((await row('db')).signIns, '[{"key":"ops","user":"postgres"},{"key":"backup"}]',
        reason: 'the user of the key that left is gone with it: put back, the key signs in as its own');
    await db.hostAccountsDao.setOtherAccounts('db', ['backup', 'build']);
    expect(await signIns('db'), ['ops as postgres', 'backup', 'build']);
  });

  group('a key deleted', () {
    test('that a host has twice among its sign-ins leaves with both', () async {
      await host('db', key: 'ops');
      await db.hostAccountsDao.setOtherSignIns('db', const [
        HostSignIn('build', 'release'),
        HostSignIn('backup'),
        HostSignIn('build'),
      ]);
      await db.hostAccountsDao.removeIdentity('build');
      expect(await signIns('db'), ['backup']);
      expect((await row('db')).signIns, '[{"key":"backup"}]');
      expect((await row('db')).identityId, 'ops');
    });

    test('that was the default, and on the host again as another user: the next sign-in takes its place, user '
        'and key', () async {
      await host('db', key: 'ops', username: 'deploy');
      await db.hostAccountsDao.setOtherSignIns('db', const [
        HostSignIn('ops', 'postgres'),
        HostSignIn('build', 'release'),
        HostSignIn('backup'),
      ]);
      await db.hostAccountsDao.removeIdentity('ops');
      final after = await row('db');
      expect(after.identityId, 'build');
      expect(after.username, 'release', reason: 'the sign-in that takes its place signs in as the user it named');
      expect(await signIns('db'), ['backup']);
      expect(await db.hostAccountsDao.otherAccountsOf('db'), ['backup']);
    });

    test('that was the default of a host with a user name: the key that takes its place signs in as its own',
        () async {
      await host('web', key: 'ops', username: 'deploy');
      await db.hostAccountsDao.setOtherAccounts('web', ['build']);
      await db.hostAccountsDao.removeIdentity('ops');
      final after = await row('web');
      expect(after.identityId, 'build');
      expect(after.username, '', reason: 'deploy went with its key; taken away, so that travels');
      expect(await signIns('web'), isEmpty);
    });

    test('that was a host\'s only sign-in leaves the host with none, its user name as it was', () async {
      await host('web', key: 'ops', username: 'deploy');
      await db.hostAccountsDao.removeIdentity('ops');
      final after = await row('web');
      expect(after.identityId, isNull);
      expect(after.username, 'deploy');
    });
  });

  test('a key replaced that a host has twice: each sign-in uses the new key, as the user it named', () async {
    await host('db', key: 'ops', username: 'deploy');
    await db.hostAccountsDao.setOtherSignIns('db', const [
      HostSignIn('ops', 'postgres'),
      HostSignIn('build'),
      HostSignIn('new', 'postgres'),
      HostSignIn('ops'),
    ]);
    await pointHostAtNewKey(db, await row('db'), oldId: 'ops', newId: 'new');
    final after = await row('db');
    expect(after.identityId, 'new');
    expect(after.username, 'deploy');
    expect(await signIns('db'), ['new as postgres', 'build', 'new'],
        reason: 'the sign-in the new key had already with that user is the same one, kept once');
    expect(await db.hostAccountsDao.otherAccountsOf('db'), ['build']);
  });

  test('a key replaced among the other keys of a host with no users: as before', () async {
    await host('web', key: 'backup');
    await db.hostAccountsDao.setOtherAccounts('web', ['build', 'ops']);
    await pointHostAtNewKey(db, await row('web'), oldId: 'ops', newId: 'new');
    expect(await db.hostAccountsDao.otherAccountsOf('web'), ['build', 'new']);
    expect((await row('web')).signIns, isNull);
  });

  test('a copy of a host signs in as the original does', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await host('db', key: 'ops', username: 'deploy');
    await db.hostAccountsDao.setOtherSignIns('db', const [HostSignIn('ops', 'postgres'), HostSignIn('build')]);
    final c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      sharedPreferencesProvider.overrideWithValue(await SharedPreferences.getInstance()),
    ]);
    addTearDown(c.dispose);
    final copy = await c.read(connectionCrudProvider).duplicate(await row('db'), label: 'db copy');
    expect((await row(copy)).username, 'deploy');
    expect(await signIns(copy), ['ops as postgres', 'build']);
  });

  test('a bulk edit of the key keeps the users of the keys that stay, and Undo puts every sign-in back', () async {
    await host('db', key: 'ops');
    await db.hostAccountsDao.setOtherSignIns('db', const [
      HostSignIn('ops', 'postgres'),
      HostSignIn('build', 'release'),
      HostSignIn('backup'),
    ]);
    final before = (await row('db')).signIns;
    final out = await applyHostBulkEdit(db, ['db'], const HostBulkEdit(identity: BulkSet('build')));
    expect((await row('db')).identityId, 'build');
    expect(await signIns('db'), ['build as release', 'backup'],
        reason: 'ops left the host with the user it named; build, now the default, keeps its other user');
    await undoHostBulkEdit(db, out.undo);
    expect((await row('db')).identityId, 'ops');
    expect((await row('db')).signIns, before);
    expect(await signIns('db'), ['ops as postgres', 'build as release', 'backup']);
  });

  // Found in review: a sign-in equal to the default stood twice under Connect as.
  test('a sign-in that is the default over again is not another one: the same key as the user the host names, or '
      'coming to the same user through the key\'s own', () async {
    Future<void> column(String id, String json) =>
        (db.update(db.connections)..where((c) => c.id.equals(id))).write(ConnectionsCompanion(signIns: Value(json)));
    Future<List<String>> offered(String id) async =>
        [for (final c in await hostAccountChoicesIn(db, id)) '${c.username} with ${c.label}'];

    // As a blob or a record may bring it: the default (ops as deploy) listed among the others.
    await host('db', key: 'ops', username: 'deploy');
    await column('db', '[{"key":"ops","user":"deploy"},{"key":"ops","user":"postgres"}]');
    expect(await signIns('db'), ['ops as postgres']);
    expect(await offered('db'), ['postgres with ops key']);

    // The host names the key's own user (root): the key with no user comes to the same.
    await host('web', key: 'ops', username: 'root');
    await column('web', '[{"key":"ops"},{"key":"ops","user":"www"}]');
    expect(await signIns('web'), ['ops as www']);

    // The host names none: the key as its own user, written out, comes to the same.
    await host('app', key: 'ops');
    await column('app', '[{"key":"ops","user":"root"},{"key":"ops","user":"www"}]');
    expect(await signIns('app'), ['ops as www']);
    expect(await offered('app'), ['www with ops key']);

    // Written through the DAO, none of the three is kept.
    await db.hostAccountsDao
        .setOtherSignIns('db', const [HostSignIn('ops', 'deploy'), HostSignIn('ops', 'postgres')]);
    expect((await row('db')).signIns, '[{"key":"ops","user":"postgres"}]');
    await db.hostAccountsDao.setOtherSignIns('web', const [HostSignIn('ops'), HostSignIn('ops', 'www')]);
    expect((await row('web')).signIns, '[{"key":"ops","user":"www"}]');
    await db.hostAccountsDao.setOtherSignIns('app', const [HostSignIn('ops', 'root'), HostSignIn('ops', 'www')]);
    expect((await row('app')).signIns, '[{"key":"ops","user":"www"}]');

    // A key of another user is another sign-in still.
    await host('ci', key: 'build', username: 'root');
    await db.hostAccountsDao.setOtherSignIns('ci', const [HostSignIn('build'), HostSignIn('ops')]);
    expect(await signIns('ci'), ['build', 'ops'], reason: 'build as ci beside build as root, and ops as root');
  });

  // Found in review: the row for the new key stayed, though it had become the host's own.
  test('a key replaced that was the host\'s own, where the new key is among its other keys already: the new key is '
      'its own and no other key of it', () async {
    await host('web', key: 'ops');
    await db.hostAccountsDao.setOtherAccounts('web', ['new', 'build']);
    await pointHostAtNewKey(db, await row('web'), oldId: 'ops', newId: 'new');
    expect((await row('web')).identityId, 'new');
    expect(await db.hostAccountsDao.otherAccountsOf('web'), ['build'], reason: 'never the host\'s default');
    expect(await signIns('web'), ['build']);
    expect([for (final c in await hostAccountChoicesIn(db, 'web')) c.label], ['build key']);
    expect((await row('web')).signIns, isNull, reason: 'and the host is one with no users still');

    // With users: the new key as another user stays, the new key with none is the default.
    await host('db', key: 'ops', username: 'deploy');
    await db.hostAccountsDao
        .setOtherSignIns('db', const [HostSignIn('new', 'deploy'), HostSignIn('new', 'postgres'), HostSignIn('build')]);
    await pointHostAtNewKey(db, await row('db'), oldId: 'ops', newId: 'new');
    expect(await signIns('db'), ['new as postgres', 'build']);
    expect(await db.hostAccountsDao.otherAccountsOf('db'), ['build']);
  });
}
