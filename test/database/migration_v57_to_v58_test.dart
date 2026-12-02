import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';

/// Exercises the REAL schema v57 -> v58 upgrade path.
///
/// Scripts (5.0, step 3): two new tables, `scripts` (what a person keeps, synced in the Tree) and
/// `script_records` (the records of their last runs on this device), with the records' index.
/// Empty after the upgrade; everything there was stays as it was, in the Tree's database and in an
/// Orchard's (which has the same schema; neither table is in a team's record).

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('zest-v58-'));
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {/* Windows may hold the file a moment */}
  });

  /// A database made at v57: a host and a snippet, then the tables of 5.0 and their indexes taken away,
  /// and the version set back.
  Future<AppDatabase> openAt57({required bool orchard}) async {
    final file = File('${dir.path}${Platform.pathSeparator}db.sqlite');
    final made = AppDatabase.forTesting(NativeDatabase(file), isOrchard: orchard, skipMigrationBackup: true);
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
    await made.customStatement(
        "INSERT INTO connections (id, label, host, port, protocol, created_at, updated_at) VALUES ('h1', 'web', '192.0.2.10', 22, 'ssh', 0, 0)");
    await made.customStatement(
        "INSERT INTO snippets (id, label, command, created_at, updated_at) VALUES ('s1', 'Disk', 'df -h', 0, 0)");
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
    await made.close();

    var done = false;
    final db = AppDatabase.forTesting(
      NativeDatabase(file, setup: (raw) {
        if (done) return;
        done = true;
        // As at v57: no tables of scripts, and nothing that names them.
        raw.execute('DROP INDEX IF EXISTS idx_script_records_script');
        raw.execute('DROP TABLE script_records');
        raw.execute('DROP TABLE scripts');
        raw.execute('DROP TABLE script_drafts');
        // Nor the one activity log (step 5.7).
        raw.execute('DROP INDEX IF EXISTS idx_activity_log_at');
        raw.execute('DROP TABLE activity_log');
        raw.execute('PRAGMA user_version = 57');
      }),
      isOrchard: orchard,
      skipMigrationBackup: true,
    );
    addTearDown(db.close);
    return db;
  }

  Future<Set<String>> names(AppDatabase db, String type) async => {
        for (final r in await db.customSelect("SELECT name FROM sqlite_master WHERE type = '$type'").get())
          r.read<String>('name'),
      };

  for (final orchard in [false, true]) {
    test('a v57 ${orchard ? 'Orchard' : 'Tree'} database gains the two tables and the index, empty, '
        'and keeps what it had', () async {
      final db = await openAt57(orchard: orchard);

      expect((await db.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), db.schemaVersion);
      expect(await names(db, 'table'), containsAll(['scripts', 'script_records', 'script_drafts']));
      expect(await db.scriptsDao.getDrafts(), isEmpty, reason: "AI apps' drafts (step 5), on this device only");
      expect(await names(db, 'index'), contains('idx_script_records_script'));
      // The one activity log (step 5.7), and its index by time.
      expect(await names(db, 'table'), contains('activity_log'));
      expect(await names(db, 'index'), contains('idx_activity_log_at'));
      expect(await db.activityLogDao.getAll(), isEmpty);
      expect(await db.scriptsDao.getAll(), isEmpty);
      expect([for (final c in await db.connectionsDao.getAll()) c.id], ['h1']);
      expect([for (final s in await db.snippetsDao.getAll()) s.command], ['df -h']);

      // And they work: a script, a record of its run, its last outcome.
      final now = DateTime.utc(2026, 11, 23, 12);
      await db.scriptsDao.insertScript(ScriptsCompanion.insert(
          id: 'sc1', name: 'Disk report', source: 'zest.log("x")', createdAt: now, updatedAt: now));
      await db.scriptsDao.keepRecord(ScriptRecordsCompanion.insert(
          id: 'r1', scriptId: 'sc1', startedAt: now, endedAs: 'ok', durationMs: 120, startedBy: 'person', record: '{}'));
      await db.scriptsDao.noteLastRun('sc1', endedAs: 'ok', at: now, ms: 120);
      final kept = (await db.scriptsDao.getById('sc1'))!;
      expect((kept.lastEndedAs, kept.lastRunMs, kept.updatedAt.toUtc()), ('ok', 120, now),
          reason: 'noting a run is not a change of the script');
      expect([for (final r in await db.scriptsDao.getRecords('sc1')) r.id], ['r1']);
    });
  }

  // A security review: the drafts (step 5), the events (5.5) and the activity log (5.7) came into
  // 58 after builds had made it; a database at 58 from before them never got them (no step runs).
  for (final orchard in [false, true]) {
    test('a ${orchard ? 'Orchard' : 'Tree'} database at 58 from before the drafts, the events and the activity log '
        'gets them when it opens, keeping what it had', () async {
      final file = File('${dir.path}${Platform.pathSeparator}at58.sqlite');
      final made = AppDatabase.forTesting(NativeDatabase(file), isOrchard: orchard, skipMigrationBackup: true);
      if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
      await made.customStatement(
          "INSERT INTO connections (id, label, host, port, protocol, created_at, updated_at) VALUES ('h1', 'web', '192.0.2.10', 22, 'ssh', 0, 0)");
      if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
      await made.close();
      var done = false;
      final db = AppDatabase.forTesting(
        NativeDatabase(file, setup: (raw) {
          if (done) return;
          done = true;
          // As a build of 58 before them made it.
          raw.execute('DROP TABLE script_drafts');
          raw.execute('DROP INDEX IF EXISTS idx_activity_log_at');
          raw.execute('DROP TABLE activity_log');
          for (final trigger in raw.select("SELECT name FROM sqlite_master WHERE type = 'trigger' AND tbl_name = 'workflows'")) {
            raw.execute('DROP TRIGGER "${trigger['name']}"');
          }
          raw.execute('ALTER TABLE workflows DROP COLUMN events_json');
        }),
        isOrchard: orchard,
        skipMigrationBackup: true,
      );
      addTearDown(db.close);
      expect((await db.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), db.schemaVersion);
      expect(await names(db, 'table'), containsAll(['script_drafts', 'activity_log']));
      expect(await names(db, 'index'), contains('idx_activity_log_at'));
      final columns = [for (final r in await db.customSelect('PRAGMA table_info(workflows)').get()) r.read<String>('name')];
      expect(columns, contains('events_json'));
      expect(await db.scriptsDao.getDrafts(), isEmpty);
      expect(await db.activityLogDao.getAll(), isEmpty);
      expect([for (final c in await db.connectionsDao.getAll()) c.id], ['h1']);
    });
  }

  test('the upgrade is a no-op where the tables are there already (a second open)', () async {
    final db = await openAt57(orchard: false);
    await db.customStatement('PRAGMA user_version = 57');
    await db.close();
    final again = AppDatabase.forTesting(
        NativeDatabase(File('${dir.path}${Platform.pathSeparator}db.sqlite')),
        skipMigrationBackup: true);
    addTearDown(again.close);
    expect(await again.scriptsDao.getAll(), isEmpty);
    expect((await again.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), again.schemaVersion);
  });
}
