import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/sync/item_store.dart';

/// Exercises the REAL schema v68 -> v69 upgrade path.
///
/// 5.5 (several networks in use at once) adds two nullable boolean columns:
/// - `networks.exclusive` (only this network while it is on; null = false)
/// - `networks.overlay` (keeps working beside an exclusive one; null = false)
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('zest-v69-'));
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {/* Windows may hold the file a moment */}
  });

  File dbFile() => File('${dir.path}${Platform.pathSeparator}db.sqlite');

  /// A database as schema 68 left it: one network with All rules on, then
  /// the two columns taken away with every trigger that names them, and the
  /// version set back.
  Future<AppDatabase> openAt68({required bool orchard}) async {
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
        'INSERT INTO networks (id, name, color_index, icon_code_point, '
        'triggers_json, match_all, is_fallback, sort_order, created_at, updated_at) '
        "VALUES ('net1', 'Office', 0, 57344, '[]', 1, 0, 0, 0, 0)");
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
        for (final t in raw.select(
            "SELECT name, sql FROM sqlite_master WHERE type = 'trigger' AND tbl_name = 'networks'")) {
          final sql = (t['sql'] as String?) ?? '';
          if (sql.contains('"exclusive"') || sql.contains('"overlay"')) {
            raw.execute('DROP TRIGGER "${t['name']}"');
          }
        }
        raw.execute('ALTER TABLE networks DROP COLUMN "exclusive"');
        raw.execute('ALTER TABLE networks DROP COLUMN "overlay"');
        raw.execute('PRAGMA user_version = 68');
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

  Future<void> quiet(AppDatabase db, bool orchard, Future<void> Function() body) async {
    if (orchard) {
      await db.customStatement(
          'UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
    }
    await body();
    if (orchard) {
      await db.customStatement(
          'UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
    }
  }

  test('this version is schema 69 or later', () {
    expect(AppDatabase.currentSchemaVersion, greaterThanOrEqualTo(69));
  });

  for (final orchard in [false, true]) {
    test(
        'a v68 ${orchard ? 'Orchard' : 'Tree'} database gains exclusive and overlay as null, and keeps '
        'what its networks had', () async {
      final db = await openAt68(orchard: orchard);
      expect(
        (await db.customSelect('PRAGMA user_version').getSingle())
            .read<int>('user_version'),
        db.schemaVersion,
      );
      expect(await columnsOf(db, 'networks'),
          containsAll(['exclusive', 'overlay']));

      final net1 = (await db.networksDao.getById('net1'))!;
      expect(net1.exclusive, isNull);
      expect(net1.overlay, isNull);
      expect(net1.name, 'Office');
      expect(net1.matchAll, isTrue);

      // A team's record carries the columns (only while set: item_store's
      // writtenOnlyWhenSet), and the triggers made again on open name them.
      expect(db.orchardRecordColumns('networks'),
          containsAll(['exclusive', 'overlay']));
      if (orchard) {
        final before = await OrchardItemStore(db).read('network', 'net1');
        final row = (before!['networks'] as List).single as Map;
        expect(row.containsKey('exclusive'), isFalse);
        expect(row.containsKey('overlay'), isFalse);
        final upd = (await db
                .customSelect(
                    "SELECT sql FROM sqlite_master WHERE type = 'trigger' AND name = 'trg_ob_networks_upd'")
                .getSingle())
            .read<String>('sql');
        expect(upd, contains('"exclusive"'));
        expect(upd, contains('"overlay"'));
      }

      await quiet(db, orchard, () async {
        await db.customStatement(
            "UPDATE networks SET \"exclusive\" = 1, \"overlay\" = 0 WHERE id = 'net1'");
      });
      final after = (await db.networksDao.getById('net1'))!;
      expect(after.exclusive, isTrue);
      expect(after.overlay, isFalse);
    });
  }

  test('rerunning v68 -> v69 is idempotent and preserves values set since',
      () async {
    final db = await openAt68(orchard: false);
    await db.customStatement(
        "UPDATE networks SET \"exclusive\" = 1, \"overlay\" = 1 WHERE id = 'net1'");
    await db.customStatement('PRAGMA user_version = 68');
    await db.close();

    final again = AppDatabase.forTesting(
      NativeDatabase(dbFile()),
      skipMigrationBackup: true,
    );
    addTearDown(again.close);
    final net1 = (await again.networksDao.getById('net1'))!;
    expect(net1.exclusive, isTrue);
    expect(net1.overlay, isTrue);
    expect(net1.matchAll, isTrue);
    expect(
      (await again.customSelect('PRAGMA user_version').getSingle())
          .read<int>('user_version'),
      again.schemaVersion,
    );
  });
}
