import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';

/// Exercises the REAL schema v60 -> v61 upgrade path.
///
/// Button bars (5.0): a new table, `button_bars` (the default bar and the bars of hosts and groups, synced in
/// the Tree as snippets are). Empty after the upgrade; everything there was stays as it was, in the Tree's
/// database and in an Orchard's (which has the same schema; the table is in no team's record).

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('zest-v61-'));
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {/* Windows may hold the file a moment */}
  });

  File file() => File('${dir.path}${Platform.pathSeparator}db.sqlite');

  /// A database made at v60: a host and a snippet, then the table of button bars taken away, and the
  /// version set back.
  Future<AppDatabase> openAt60({required bool orchard}) async {
    final made = AppDatabase.forTesting(NativeDatabase(file()), isOrchard: orchard, skipMigrationBackup: true);
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
    await made.customStatement(
        "INSERT INTO connections (id, label, host, port, protocol, created_at, updated_at) VALUES ('h1', 'web', '10.50.0.10', 22, 'ssh', 0, 0)");
    await made.customStatement(
        "INSERT INTO snippets (id, label, command, created_at, updated_at) VALUES ('s1', 'Disk', 'df -h', 0, 0)");
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
    await made.close();

    var done = false;
    final db = AppDatabase.forTesting(
      NativeDatabase(file(), setup: (raw) {
        if (done) return;
        done = true;
        // As at v60: no table of button bars.
        raw.execute('DROP TABLE button_bars');
        raw.execute('PRAGMA user_version = 60');
      }),
      isOrchard: orchard,
      skipMigrationBackup: true,
    );
    addTearDown(db.close);
    return db;
  }

  Future<Set<String>> tables(AppDatabase db) async => {
        for (final r in await db.customSelect("SELECT name FROM sqlite_master WHERE type = 'table'").get())
          r.read<String>('name'),
      };

  for (final orchard in [false, true]) {
    test('a v60 ${orchard ? 'Orchard' : 'Tree'} database gains the table, empty, and keeps what it had', () async {
      final db = await openAt60(orchard: orchard);
      expect((await db.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), db.schemaVersion);
      expect(db.schemaVersion, greaterThanOrEqualTo(61));
      expect(await tables(db), contains('button_bars'));
      expect(await db.buttonBarsDao.getAll(), isEmpty);
      expect((await db.connectionsDao.getById('h1'))!.host, '10.50.0.10');
      expect((await db.snippetsDao.getById('s1'))!.command, 'df -h');
      // No team record carries a bar.
      expect(AppDatabase.orchardItemTables.keys, isNot(contains('button_bars')));

      // And a bar is written and read.
      await db.buttonBarsDao.put('default', '{"v":1,"buttons":[]}');
      expect((await db.buttonBarsDao.getById('default'))!.buttons, '{"v":1,"buttons":[]}');
    });
  }

  test('the upgrade is a no-op where the table is there already (a second open)', () async {
    final db = await openAt60(orchard: false);
    await db.buttonBarsDao.put('host:h1', '{"v":1,"buttons":[]}');
    await db.customStatement('PRAGMA user_version = 60');
    await db.close();
    final again = AppDatabase.forTesting(NativeDatabase(file()), skipMigrationBackup: true);
    addTearDown(again.close);
    expect((await again.buttonBarsDao.getById('host:h1'))!.buttons, '{"v":1,"buttons":[]}');
    expect((await again.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), again.schemaVersion);
  });

  test('a deleted bar leaves a tombstone, and making it again takes the tombstone away', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.buttonBarsDao.put('group:g1', '{"v":1,"buttons":[]}');
    await db.buttonBarsDao.deleteBar('group:g1');
    expect(await db.buttonBarsDao.getById('group:g1'), isNull);
    expect([for (final t in await db.tombstonesDao.getAll()) '${t.entityType}/${t.entityId}'], ['button_bars/group:g1']);
    await db.buttonBarsDao.put('group:g1', '{"v":1,"buttons":[]}');
    expect(await db.tombstonesDao.getAll(), isEmpty);
  });
}
