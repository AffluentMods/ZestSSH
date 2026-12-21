import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/sync/item_store.dart';

/// Exercises the REAL schema v69 -> v70 upgrade path.
///
/// 5.5 (Wake through) adds one nullable text column:
/// - `connections.wol_via_host_id` (the saved SSH host that sends a host's
///   Wake-on-LAN packet; null = this device sends it, as before)
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('zest-v70-'));
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {/* Windows may hold the file a moment */}
  });

  File dbFile() => File('${dir.path}${Platform.pathSeparator}db.sqlite');

  /// A database as schema 69 left it: a host with an address to wake, then
  /// the column taken away with every trigger that names it, and the version
  /// set back.
  Future<AppDatabase> openAt69({required bool orchard}) async {
    final file = dbFile();
    final made = AppDatabase.forTesting(
      NativeDatabase(file),
      isOrchard: orchard,
      skipMigrationBackup: true,
    );
    if (orchard) {
      await made.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
    }
    await made.customStatement(
        'INSERT INTO connections (id, label, host, port, protocol, wol_mac_address, wol_broadcast_address, '
        "wol_port, created_at, updated_at) VALUES ('pc', 'gaming-pc', '192.168.10.40', 3389, 'rdp', "
        "'AA:BB:CC:0D:0E:0F', '192.168.10.255', 9, 0, 0)");
    if (orchard) {
      await made.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
    }
    await made.close();

    var done = false;
    final db = AppDatabase.forTesting(
      NativeDatabase(file, setup: (raw) {
        if (done) return;
        done = true;
        for (final t in raw.select(
            "SELECT name, sql FROM sqlite_master WHERE type = 'trigger' AND tbl_name = 'connections'")) {
          final sql = (t['sql'] as String?) ?? '';
          if (sql.contains('wol_via_host_id')) raw.execute('DROP TRIGGER "${t['name']}"');
        }
        raw.execute('ALTER TABLE connections DROP COLUMN wol_via_host_id');
        raw.execute('PRAGMA user_version = 69');
      }),
      isOrchard: orchard,
      skipMigrationBackup: true,
    );
    addTearDown(db.close);
    return db;
  }

  Future<List<String>> columnsOf(AppDatabase db, String table) async => [
        for (final r in await db.customSelect('PRAGMA table_info($table)').get()) r.read<String>('name')
      ];

  Future<void> quiet(AppDatabase db, bool orchard, Future<void> Function() body) async {
    if (orchard) await db.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
    await body();
    if (orchard) await db.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
  }

  test('this version is schema 70 or later', () {
    expect(AppDatabase.currentSchemaVersion, greaterThanOrEqualTo(70));
  });

  for (final orchard in [false, true]) {
    test(
        'a v69 ${orchard ? 'Orchard' : 'Tree'} database gains wol_via_host_id as null, and keeps what its hosts '
        'had for waking', () async {
      final db = await openAt69(orchard: orchard);
      expect((await db.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), db.schemaVersion);
      expect(await columnsOf(db, 'connections'), contains('wol_via_host_id'));

      final pc = (await db.connectionsDao.getById('pc'))!;
      expect(pc.wolViaHostId, isNull, reason: 'sent from this device, as before');
      expect(pc.wolMacAddress, 'AA:BB:CC:0D:0E:0F');
      expect(pc.wolBroadcastAddress, '192.168.10.255');
      expect(pc.wolPort, 9);

      // A team's record carries the column (only while set: item_store's
      // writtenOnlyWhenSet), and the triggers made again on open name it.
      expect(db.orchardRecordColumns('connections'), contains('wol_via_host_id'));
      if (orchard) {
        final before = await OrchardItemStore(db).read('host', 'pc');
        final row = (before!['connections'] as List).single as Map;
        expect(row.containsKey('wol_via_host_id'), isFalse);
        final upd = (await db
                .customSelect(
                    "SELECT sql FROM sqlite_master WHERE type = 'trigger' AND name = 'trg_ob_connections_upd'")
                .getSingle())
            .read<String>('sql');
        expect(upd, contains('"wol_via_host_id"'));
      }

      await quiet(db, orchard, () async {
        await db.customStatement("UPDATE connections SET wol_via_host_id = 'pi' WHERE id = 'pc'");
      });
      expect((await db.connectionsDao.getById('pc'))!.wolViaHostId, 'pi');
      if (orchard) {
        final after = await OrchardItemStore(db).read('host', 'pc');
        expect(((after!['connections'] as List).single as Map)['wol_via_host_id'], 'pi');
      }
    });
  }

  test('rerunning v69 -> v70 is idempotent and preserves values set since', () async {
    final db = await openAt69(orchard: false);
    await db.customStatement("UPDATE connections SET wol_via_host_id = 'pi' WHERE id = 'pc'");
    await db.customStatement('PRAGMA user_version = 69');
    await db.close();

    final again = AppDatabase.forTesting(NativeDatabase(dbFile()), skipMigrationBackup: true);
    addTearDown(again.close);
    final pc = (await again.connectionsDao.getById('pc'))!;
    expect(pc.wolViaHostId, 'pi');
    expect(pc.wolMacAddress, 'AA:BB:CC:0D:0E:0F');
    expect((await again.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'),
        again.schemaVersion);
  });
}
