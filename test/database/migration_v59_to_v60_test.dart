import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';

/// Exercises the REAL schema v59 -> v60 upgrade path.
///
/// Logon actions (5.0): a nullable `logon_actions` column on `connections`. Null for every host there is,
/// so each connects as it did; in an Orchard's database the triggers that carry a record's columns are made
/// again as it opens, and name the new column.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('zest-v60-'));
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {/* Windows may hold the file a moment */}
  });

  /// A database made at v59: a host, then the column taken away, with every trigger that names it, and the
  /// version set back.
  Future<AppDatabase> openAt59({required bool orchard}) async {
    final file = File('${dir.path}${Platform.pathSeparator}db.sqlite');
    final made = AppDatabase.forTesting(NativeDatabase(file), isOrchard: orchard, skipMigrationBackup: true);
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
    await made.customStatement(
        'INSERT INTO connections (id, label, host, port, protocol, connect_via_id, startup_command, created_at, '
        "updated_at) VALUES ('h1', 'console', '192.0.2.20', 23, 'telnet', NULL, 'show version', 0, 0)");
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
    await made.close();

    var done = false;
    final db = AppDatabase.forTesting(
      NativeDatabase(file, setup: (raw) {
        if (done) return;
        done = true;
        // As at v59: no logon_actions column, and nothing that names it.
        for (final t in raw.select("SELECT name, sql FROM sqlite_master WHERE type = 'trigger'")) {
          final sql = (t['sql'] as String?) ?? '';
          if (sql.contains('logon_actions')) raw.execute('DROP TRIGGER "${t['name']}"');
        }
        raw.execute('ALTER TABLE connections DROP COLUMN logon_actions');
        raw.execute('PRAGMA user_version = 59');
      }),
      isOrchard: orchard,
      skipMigrationBackup: true,
    );
    addTearDown(db.close);
    return db;
  }

  Future<List<String>> columnsOf(AppDatabase db, String table) async =>
      [for (final r in await db.customSelect('PRAGMA table_info($table)').get()) r.read<String>('name')];

  for (final orchard in [false, true]) {
    test('a v59 ${orchard ? 'Orchard' : 'Tree'} database gains the column, null for every host, and keeps what '
        'it had', () async {
      final db = await openAt59(orchard: orchard);
      expect((await db.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), db.schemaVersion);
      expect(db.schemaVersion, greaterThanOrEqualTo(60));
      expect(await columnsOf(db, 'connections'), contains('logon_actions'));

      final host = (await db.connectionsDao.getById('h1'))!;
      expect(host.logonActions, isNull);
      expect(host.host, '192.0.2.20');
      expect(host.startupCommand, 'show version');

      // A team's record carries it (only while set: item_store's writtenOnlyWhenSet).
      expect(db.orchardRecordColumns('connections'), contains('logon_actions'));

      // And it is written and read (in an Orchard as a record is written: its write guard covers the new
      // column).
      const actions = '{"v":1,"steps":[{"kind":"wait","text":"login:","timeout":30}]}';
      if (orchard) await db.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
      await db.customStatement("UPDATE connections SET logon_actions = '$actions' WHERE id = 'h1'");
      if (orchard) await db.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
      expect((await db.connectionsDao.getById('h1'))!.logonActions, actions);
    });
  }

  test('the upgrade is a no-op where the column is there already (a second open)', () async {
    final db = await openAt59(orchard: false);
    await db.customStatement('PRAGMA user_version = 59');
    await db.close();
    final again = AppDatabase.forTesting(NativeDatabase(File('${dir.path}${Platform.pathSeparator}db.sqlite')),
        skipMigrationBackup: true);
    addTearDown(again.close);
    expect((await again.connectionsDao.getById('h1'))!.logonActions, isNull);
    expect((await again.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), again.schemaVersion);
  });
}
