import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/host_sign_ins.dart';

/// Exercises the REAL schema v66 -> v67 upgrade path.
///
/// A host's other sign-ins with a user of their own (5.4): a nullable `sign_ins` column on `connections`. Null
/// for every host there is. The hosts' other keys (`host_accounts`) are not touched: every row stays, in its
/// order, and each still signs in as its key's user. In an Orchard's database the triggers that carry a
/// record's columns are made again as it opens, and name the new column.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('zest-v67-'));
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {/* Windows may hold the file a moment */}
  });

  File dbFile() => File('${dir.path}${Platform.pathSeparator}db.sqlite');

  /// The other keys the hosts have at v66: several on one host, in an order that is not their ids', one on
  /// another, and a host with a user name of its own.
  const accounts = [
    ('h1', 'k-deploy', 0),
    ('h1', 'k-backup', 1),
    ('h1', 'k-admin', 2),
    ('h2', 'k-admin', 0),
  ];

  /// A database made at v66: three hosts with their keys and other keys, then the column taken away, with
  /// every trigger that names it, and the version set back.
  Future<AppDatabase> openAt66({required bool orchard}) async {
    final file = dbFile();
    final made = AppDatabase.forTesting(NativeDatabase(file), isOrchard: orchard, skipMigrationBackup: true);
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
    for (final key in ['k-root', 'k-deploy', 'k-backup', 'k-admin']) {
      await made.customStatement(
          'INSERT INTO identities (id, label, username, auth_method, created_at) '
          "VALUES ('$key', '$key', '${key.substring(2)}', 'publicKey', 0)");
    }
    await made.customStatement(
        'INSERT INTO connections (id, label, host, port, protocol, identity_id, username, created_at, updated_at) '
        "VALUES ('h1', 'web-01', '192.0.2.20', 22, 'ssh', 'k-root', NULL, 0, 0)");
    await made.customStatement(
        'INSERT INTO connections (id, label, host, port, protocol, identity_id, username, created_at, updated_at) '
        "VALUES ('h2', 'db-01', '192.0.2.21', 2222, 'ssh', 'k-root', 'postgres', 0, 0)");
    await made.customStatement(
        'INSERT INTO connections (id, label, host, port, protocol, identity_id, username, created_at, updated_at) '
        "VALUES ('h3', 'files', '192.0.2.22', 22, 'sftp', NULL, NULL, 0, 0)");
    for (final (host, key, position) in accounts) {
      await made.customStatement(
          "INSERT INTO host_accounts (connection_id, identity_id, position) VALUES ('$host', '$key', $position)");
    }
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
    await made.close();

    var done = false;
    final db = AppDatabase.forTesting(
      NativeDatabase(file, setup: (raw) {
        if (done) return;
        done = true;
        // As at v66: no sign_ins column on connections, and nothing that names it there.
        for (final t in raw.select("SELECT name, sql FROM sqlite_master WHERE type = 'trigger' AND tbl_name = 'connections'")) {
          final sql = (t['sql'] as String?) ?? '';
          if (sql.contains('sign_ins')) raw.execute('DROP TRIGGER "${t['name']}"');
        }
        raw.execute('ALTER TABLE connections DROP COLUMN sign_ins');
        raw.execute('PRAGMA user_version = 66');
      }),
      isOrchard: orchard,
      skipMigrationBackup: true,
    );
    addTearDown(db.close);
    return db;
  }

  Future<List<String>> columnsOf(AppDatabase db, String table) async =>
      [for (final r in await db.customSelect('PRAGMA table_info($table)').get()) r.read<String>('name')];

  Future<List<(String, String, int)>> accountRows(AppDatabase db) async => [
        for (final r in await db
            .customSelect('SELECT connection_id, identity_id, position FROM host_accounts '
                'ORDER BY connection_id, position')
            .get())
          (r.read<String>('connection_id'), r.read<String>('identity_id'), r.read<int>('position')),
      ];

  test('this version is schema 67 or later', () {
    expect(AppDatabase.currentSchemaVersion, greaterThanOrEqualTo(67));
  });

  for (final orchard in [false, true]) {
    test('a v66 ${orchard ? 'Orchard' : 'Tree'} database gains the column, null for every host, and every other '
        'key of every host is there as it was, in its order', () async {
      final db = await openAt66(orchard: orchard);
      expect((await db.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), db.schemaVersion);
      expect(await columnsOf(db, 'connections'), contains('sign_ins'));
      expect(await columnsOf(db, 'host_accounts'), ['connection_id', 'identity_id', 'position'],
          reason: 'the table of the other keys is what it was');

      // Every row, checked one by one.
      expect(await accountRows(db), accounts);
      final rows = await db.customSelect('SELECT id, sign_ins, username, identity_id FROM connections ORDER BY id').get();
      expect({for (final r in rows) r.read<String>('id'): r.read<String?>('sign_ins')},
          {'h1': null, 'h2': null, 'h3': null});
      expect({for (final r in rows) r.read<String>('id'): r.read<String?>('username')},
          {'h1': null, 'h2': 'postgres', 'h3': null});
      expect({for (final r in rows) r.read<String>('id'): r.read<String?>('identity_id')},
          {'h1': 'k-root', 'h2': 'k-root', 'h3': null});

      // And they read as they did: each other key as its own user, none lost or moved.
      expect(await db.hostAccountsDao.otherAccountsOf('h1'), ['k-deploy', 'k-backup', 'k-admin']);
      expect(await db.hostAccountsDao.otherSignInsOf('h1'),
          const [HostSignIn('k-deploy'), HostSignIn('k-backup'), HostSignIn('k-admin')]);
      expect(await db.hostAccountsDao.otherSignInsOf('h2'), const [HostSignIn('k-admin')]);
      expect(await db.hostAccountsDao.otherSignInsOf('h3'), isEmpty);
      expect(await db.hostAccountsDao.getAllAssignments(), {
        'h1': ['k-deploy', 'k-backup', 'k-admin'],
        'h2': ['k-admin'],
      });

      // A team's record carries the column (only while set: item_store's writtenOnlyWhenSet).
      expect(db.orchardRecordColumns('connections'), contains('sign_ins'));

      // And it is written and read (in an Orchard as a record is written: its write guard covers the new
      // column).
      if (orchard) await db.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
      await db.hostAccountsDao.setOtherSignIns('h1', const [
        HostSignIn('k-deploy'),
        HostSignIn('k-backup', 'restore'),
        HostSignIn('k-admin'),
        HostSignIn('k-root', 'www'),
      ]);
      if (orchard) await db.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
      expect(await db.hostAccountsDao.otherSignInsOf('h1'), const [
        HostSignIn('k-deploy'),
        HostSignIn('k-backup', 'restore'),
        HostSignIn('k-admin'),
        HostSignIn('k-root', 'www'),
      ]);
      expect(await db.hostAccountsDao.otherAccountsOf('h1'), ['k-deploy', 'k-backup', 'k-admin']);
      expect(await db.hostAccountsDao.otherSignInsOf('h2'), const [HostSignIn('k-admin')]);
    });
  }

  test('the step run a second time is safe: the column is there already, and what was set since is kept', () async {
    final db = await openAt66(orchard: false);
    await db.hostAccountsDao.setOtherSignIns('h1', const [
      HostSignIn('k-deploy', 'www'),
      HostSignIn('k-backup'),
      HostSignIn('k-admin'),
    ]);
    final column = (await db.connectionsDao.getById('h1'))!.signIns;
    expect(column, isNotNull);
    // Set back to 66 with the column in place: the next open runs the step again.
    await db.customStatement('PRAGMA user_version = 66');
    await db.close();
    final again = AppDatabase.forTesting(NativeDatabase(dbFile()), skipMigrationBackup: true);
    addTearDown(again.close);
    expect((await again.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), again.schemaVersion);
    expect((await columnsOf(again, 'connections')).where((c) => c == 'sign_ins'), hasLength(1));
    expect((await again.connectionsDao.getById('h1'))!.signIns, column);
    expect((await again.connectionsDao.getById('h2'))!.signIns, isNull);
    expect(await accountRows(again), accounts);
    expect(await again.hostAccountsDao.otherSignInsOf('h1'),
        const [HostSignIn('k-deploy', 'www'), HostSignIn('k-backup'), HostSignIn('k-admin')]);
  });
}
