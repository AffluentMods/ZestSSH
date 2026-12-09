import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';

/// Exercises the REAL schema v66/v67 -> v68 upgrade path.
///
/// 5.4 (schema 68; schema 67 is reserved for sign-in cards) adds two nullable
/// boolean columns:
/// - `networks.match_all` (AND vs OR network trigger matching; null = OR)
/// - `connections.networks_allow_only` (host allow-list mode; null = any network)
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('zest-v68-'));
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {/* Windows may hold the file a moment */}
  });

  File dbFile() => File('${dir.path}${Platform.pathSeparator}db.sqlite');

  Future<AppDatabase> openAt(int version, {required bool orchard}) async {
    final file = dbFile();
    final made = AppDatabase.forTesting(
      NativeDatabase(file),
      isOrchard: orchard,
      skipMigrationBackup: true,
    );
    if (orchard) {
      await made.customStatement(
          'UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
    }
    await made.customStatement(
        'INSERT INTO connections (id, label, host, port, protocol, created_at, '
        "updated_at) VALUES ('h1', 'web-01', '192.0.2.20', 22, 'ssh', 0, 0)");
    await made.customStatement(
        'INSERT INTO networks (id, name, color_index, icon_code_point, '
        'triggers_json, is_fallback, sort_order, created_at, updated_at) '
        "VALUES ('net1', 'Office', 0, 57344, '[]', 0, 0, 0, 0)");
    if (orchard) {
      await made.customStatement(
          'UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
    }
    await made.close();

    var done = false;
    final db = AppDatabase.forTesting(
      NativeDatabase(file, setup: (raw) {
        if (done) return;
        done = true;
        for (final table in ['connections', 'networks']) {
          for (final t in raw.select(
              "SELECT name, sql FROM sqlite_master WHERE type = 'trigger' AND tbl_name = '$table'")) {
            final sql = (t['sql'] as String?) ?? '';
            if (sql.contains('networks_allow_only') ||
                sql.contains('match_all')) {
              raw.execute('DROP TRIGGER "${t['name']}"');
            }
          }
        }
        raw.execute('ALTER TABLE connections DROP COLUMN networks_allow_only');
        raw.execute('ALTER TABLE networks DROP COLUMN match_all');
        raw.execute('PRAGMA user_version = $version');
      }),
      isOrchard: orchard,
      skipMigrationBackup: true,
    );
    addTearDown(db.close);
    return db;
  }

  Future<List<String>> columnsOf(AppDatabase db, String table) async => [
        for (final r in await db.customSelect('PRAGMA table_info($table)').get())
          r.read<String>('name')
      ];

  test('this version is schema 68 or later', () {
    expect(AppDatabase.currentSchemaVersion, greaterThanOrEqualTo(68));
  });

  for (final fromVersion in [66, 67]) {
    for (final orchard in [false, true]) {
      test(
          'a v$fromVersion ${orchard ? 'Orchard' : 'Tree'} database gains match_all and networks_allow_only as null',
          () async {
        final db = await openAt(fromVersion, orchard: orchard);
        expect(
          (await db.customSelect('PRAGMA user_version').getSingle())
              .read<int>('user_version'),
          db.schemaVersion,
        );
        expect(await columnsOf(db, 'connections'),
            contains('networks_allow_only'));
        expect(await columnsOf(db, 'networks'), contains('match_all'));

        final h1 = (await db.connectionsDao.getById('h1'))!;
        expect(h1.networksAllowOnly, isNull);
        expect(h1.host, '192.0.2.20');

        final net1 = (await db.networksDao.getById('net1'))!;
        expect(net1.matchAll, isNull);
        expect(net1.name, 'Office');

        expect(db.orchardRecordColumns('connections'),
            contains('networks_allow_only'));
        expect(db.orchardRecordColumns('networks'), contains('match_all'));

        if (orchard) {
          await db.customStatement(
              'UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
        }
        await db.customStatement(
            "UPDATE connections SET networks_allow_only = 1 WHERE id = 'h1'");
        await db.customStatement(
            "UPDATE networks SET match_all = 1 WHERE id = 'net1'");
        if (orchard) {
          await db.customStatement(
              'UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
        }
        expect(
            (await db.connectionsDao.getById('h1'))!.networksAllowOnly, isTrue);
        expect((await db.networksDao.getById('net1'))!.matchAll, isTrue);
      });
    }
  }

  test('rerunning v67 -> v68 is idempotent and preserves values set since',
      () async {
    final db = await openAt(67, orchard: false);
    await db.customStatement(
        "UPDATE connections SET networks_allow_only = 1 WHERE id = 'h1'");
    await db.customStatement(
        "UPDATE networks SET match_all = 1 WHERE id = 'net1'");
    await db.customStatement('PRAGMA user_version = 67');
    await db.close();

    final again = AppDatabase.forTesting(
      NativeDatabase(dbFile()),
      skipMigrationBackup: true,
    );
    addTearDown(again.close);
    expect((await again.connectionsDao.getById('h1'))!.networksAllowOnly,
        isTrue);
    expect((await again.networksDao.getById('net1'))!.matchAll, isTrue);
    expect(
      (await again.customSelect('PRAGMA user_version').getSingle())
          .read<int>('user_version'),
      again.schemaVersion,
    );
  });
}
