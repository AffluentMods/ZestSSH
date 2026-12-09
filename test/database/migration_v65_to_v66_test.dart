import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';

/// Exercises the REAL schema v65 -> v66 upgrade path.
///
/// A host's own user name (5.4): a nullable `username` column on `connections`. Null for every host there is,
/// so each signs in as its key's user, as it did; in an Orchard's database the triggers that carry a record's
/// columns are made again as it opens, and name the new column.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('zest-v66-'));
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {/* Windows may hold the file a moment */}
  });

  File dbFile() => File('${dir.path}${Platform.pathSeparator}db.sqlite');

  /// A database made at v65: two hosts, then the column taken away, with every trigger that names it, and the
  /// version set back.
  Future<AppDatabase> openAt65({required bool orchard}) async {
    final file = dbFile();
    final made = AppDatabase.forTesting(NativeDatabase(file), isOrchard: orchard, skipMigrationBackup: true);
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
    await made.customStatement(
        'INSERT INTO connections (id, label, host, port, protocol, connect_via_id, startup_command, created_at, '
        "updated_at) VALUES ('h1', 'web-01', '192.0.2.20', 22, 'ssh', NULL, 'uptime', 0, 0)");
    await made.customStatement(
        'INSERT INTO connections (id, label, host, port, protocol, connect_via_id, startup_command, created_at, '
        "updated_at) VALUES ('h2', 'db-01', '192.0.2.21', 2222, 'sftp', 'h1', NULL, 0, 0)");
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
    await made.close();

    var done = false;
    final db = AppDatabase.forTesting(
      NativeDatabase(file, setup: (raw) {
        if (done) return;
        done = true;
        // As at v65: no username column on connections, and nothing that names it there.
        for (final t in raw.select("SELECT name, sql FROM sqlite_master WHERE type = 'trigger' AND tbl_name = 'connections'")) {
          final sql = (t['sql'] as String?) ?? '';
          if (sql.contains('username')) raw.execute('DROP TRIGGER "${t['name']}"');
        }
        raw.execute('ALTER TABLE connections DROP COLUMN username');
        raw.execute('PRAGMA user_version = 65');
      }),
      isOrchard: orchard,
      skipMigrationBackup: true,
    );
    addTearDown(db.close);
    return db;
  }

  Future<List<String>> columnsOf(AppDatabase db, String table) async =>
      [for (final r in await db.customSelect('PRAGMA table_info($table)').get()) r.read<String>('name')];

  test('this version is schema 66 or later', () {
    expect(AppDatabase.currentSchemaVersion, greaterThanOrEqualTo(66));
  });

  for (final orchard in [false, true]) {
    test('a v65 ${orchard ? 'Orchard' : 'Tree'} database gains the column, null for every host, and keeps what '
        'it had', () async {
      final db = await openAt65(orchard: orchard);
      expect((await db.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), db.schemaVersion);
      expect(await columnsOf(db, 'connections'), contains('username'));

      final rows = await db.customSelect('SELECT id, username FROM connections ORDER BY id').get();
      expect({for (final r in rows) r.read<String>('id'): r.read<String?>('username')}, {'h1': null, 'h2': null});
      final h1 = (await db.connectionsDao.getById('h1'))!;
      expect(h1.username, isNull);
      expect(h1.host, '192.0.2.20');
      expect(h1.startupCommand, 'uptime');
      final h2 = (await db.connectionsDao.getById('h2'))!;
      expect(h2.port, 2222);
      expect(h2.protocol, 'sftp');
      expect(h2.connectViaId, 'h1');

      // A team's record carries it (only while set: item_store's writtenOnlyWhenSet).
      expect(db.orchardRecordColumns('connections'), contains('username'));

      // And it is written and read (in an Orchard as a record is written: its write guard covers the new
      // column).
      if (orchard) await db.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
      await db.customStatement("UPDATE connections SET username = 'deploy' WHERE id = 'h1'");
      if (orchard) await db.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
      expect((await db.connectionsDao.getById('h1'))!.username, 'deploy');
      expect((await db.connectionsDao.getById('h2'))!.username, isNull);
    });
  }

  test('the step run a second time is safe: the column is there already, and a name set since is kept', () async {
    final db = await openAt65(orchard: false);
    expect(await columnsOf(db, 'connections'), contains('username'));
    await db.customStatement("UPDATE connections SET username = 'deploy' WHERE id = 'h1'");
    // Set back to 65 with the column in place: the next open runs the step again.
    await db.customStatement('PRAGMA user_version = 65');
    await db.close();
    final again = AppDatabase.forTesting(NativeDatabase(dbFile()), skipMigrationBackup: true);
    addTearDown(again.close);
    expect((await again.connectionsDao.getById('h1'))!.username, 'deploy');
    expect((await again.connectionsDao.getById('h2'))!.username, isNull);
    expect((await again.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), again.schemaVersion);
    expect((await columnsOf(again, 'connections')).where((c) => c == 'username'), hasLength(1));
  });
}
