import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';

/// Exercises the REAL schema v61 -> v62 upgrade path.
///
/// Triggers that act and richer highlighting (5.0): two columns on `terminal_triggers`
/// (`trigger_action`, `highlight_style`), null for every alert there is, and a new table,
/// `highlight_sets`, empty. Everything there was stays as it was, in the Tree's database and in an
/// Orchard's; neither column travels in a team's record, and the table is in none.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('zest-v62-'));
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {/* Windows may hold the file a moment */}
  });

  File file() => File('${dir.path}${Platform.pathSeparator}db.sqlite');

  /// A database made at v61: an alert, then the new columns and table taken away, and the version set
  /// back.
  Future<AppDatabase> openAt61({required bool orchard}) async {
    final made = AppDatabase.forTesting(NativeDatabase(file()), isOrchard: orchard, skipMigrationBackup: true);
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
    await made.customStatement(
        "INSERT INTO terminal_triggers (id, name, pattern, highlight, highlight_color, created_at) VALUES ('t1', 'Errors', 'error', 1, 4293541444, 0)");
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
    await made.close();

    var done = false;
    final db = AppDatabase.forTesting(
      NativeDatabase(file(), setup: (raw) {
        if (done) return;
        done = true;
        // As at v61: no table of highlight sets, and the alerts without the two columns.
        raw.execute('DROP TABLE highlight_sets');
        raw.execute('ALTER TABLE terminal_triggers DROP COLUMN trigger_action');
        raw.execute('ALTER TABLE terminal_triggers DROP COLUMN highlight_style');
        raw.execute('PRAGMA user_version = 61');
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
    test('a v61 ${orchard ? 'Orchard' : 'Tree'} database gains the columns, null, and the table, empty', () async {
      final db = await openAt61(orchard: orchard);
      expect((await db.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), db.schemaVersion);
      expect(db.schemaVersion, greaterThanOrEqualTo(62));
      expect(await tables(db), contains('highlight_sets'));
      expect(await db.highlightSetsDao.getAll(), isEmpty);
      final alert = (await db.terminalTriggersDao.getById('t1'))!;
      expect(alert.name, 'Errors');
      expect(alert.highlightColor, 4293541444);
      expect(alert.triggerAction, isNull);
      expect(alert.highlightStyle, isNull);
      // No team record carries what an alert does, how it draws, or a set.
      final recorded = db.orchardRecordColumns('terminal_triggers');
      expect(recorded, isNot(contains('trigger_action')));
      expect(recorded, isNot(contains('highlight_style')));
      expect(recorded, contains('pattern'));
      expect(AppDatabase.orchardItemTables.keys, isNot(contains('highlight_sets')));
    });
  }

  test('a deleted set leaves a tombstone, and making it again takes the tombstone away', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.highlightSetsDao.put('s1', name: 'Network gear', rules: '{"v":1,"rules":[]}', scopes: '[]');
    await db.highlightSetsDao.deleteSet('s1');
    expect(await db.highlightSetsDao.getById('s1'), isNull);
    expect([for (final t in await db.tombstonesDao.getAll()) '${t.entityType}/${t.entityId}'], ['highlight_sets/s1']);
    await db.highlightSetsDao.put('s1', name: 'Network gear', rules: '{"v":1,"rules":[]}', scopes: '[]');
    expect(await db.tombstonesDao.getAll(), isEmpty);
  });
}
