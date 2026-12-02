import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';

/// Exercises the REAL schema v58 -> v59 upgrade path.
///
/// Outbound proxies (5.0): a nullable `proxy` column on `connections` and on `host_network_overrides`. Null
/// for every host and network rule there is, so each connects as it did; in an Orchard's database the
/// triggers that carry a record's columns are made again as it opens, and name the new columns.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('zest-v59-'));
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {/* Windows may hold the file a moment */}
  });

  /// A database made at v58: a host with a network rule, then the two columns taken away, with every
  /// trigger that names them, and the version set back.
  Future<AppDatabase> openAt58({required bool orchard}) async {
    final file = File('${dir.path}${Platform.pathSeparator}db.sqlite');
    final made = AppDatabase.forTesting(NativeDatabase(file), isOrchard: orchard, skipMigrationBackup: true);
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
    await made.customStatement(
        'INSERT INTO connections (id, label, host, port, protocol, connect_via_id, created_at, updated_at) VALUES '
        "('h1', 'web', '192.0.2.10', 22, 'ssh', NULL, 0, 0)");
    await made.customStatement(
        'INSERT INTO host_network_overrides (id, connection_id, network_id, address, created_at, updated_at) VALUES '
        "('o1', 'h1', 'office', '10.0.0.10', 0, 0)");
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
    await made.close();

    var done = false;
    final db = AppDatabase.forTesting(
      NativeDatabase(file, setup: (raw) {
        if (done) return;
        done = true;
        // As at v58: no proxy columns, and nothing that names them.
        for (final t in raw.select("SELECT name, sql FROM sqlite_master WHERE type = 'trigger'")) {
          final sql = (t['sql'] as String?) ?? '';
          if (sql.contains('"proxy"') || sql.contains('.proxy') || sql.contains(' proxy')) {
            raw.execute('DROP TRIGGER "${t['name']}"');
          }
        }
        raw.execute('ALTER TABLE connections DROP COLUMN proxy');
        raw.execute('ALTER TABLE host_network_overrides DROP COLUMN proxy');
        raw.execute('PRAGMA user_version = 58');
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
    test('a v58 ${orchard ? 'Orchard' : 'Tree'} database gains the two columns, null for every row, and keeps '
        'what it had', () async {
      final db = await openAt58(orchard: orchard);
      expect((await db.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), db.schemaVersion);
      expect(db.schemaVersion, greaterThanOrEqualTo(59));
      expect(await columnsOf(db, 'connections'), contains('proxy'));
      expect(await columnsOf(db, 'host_network_overrides'), contains('proxy'));

      final host = (await db.connectionsDao.getById('h1'))!;
      expect(host.proxy, isNull);
      expect(host.host, '192.0.2.10');
      final rule = (await db.networksDao.getOverridesForHost('h1')).single;
      expect(rule.proxy, isNull);
      expect(rule.address, '10.0.0.10');

      // A team's record carries it (only while set: item_store's writtenOnlyWhenSet).
      expect(db.orchardRecordColumns('connections'), contains('proxy'));
      expect(db.orchardRecordColumns('host_network_overrides'), contains('proxy'));

      // And it is written and read (in an Orchard as a record is written: its write guard covers the new
      // column, and refuses this device's own change of a host it may not edit).
      if (orchard) await db.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
      await db.customStatement(
          'UPDATE connections SET proxy = \'{"type":"socks5","host":"proxy.example"}\' WHERE id = \'h1\'');
      if (orchard) await db.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
      expect((await db.connectionsDao.getById('h1'))!.proxy, '{"type":"socks5","host":"proxy.example"}');
    });
  }

  test('the upgrade is a no-op where the columns are there already (a second open)', () async {
    final db = await openAt58(orchard: false);
    await db.customStatement('PRAGMA user_version = 58');
    await db.close();
    final again = AppDatabase.forTesting(NativeDatabase(File('${dir.path}${Platform.pathSeparator}db.sqlite')),
        skipMigrationBackup: true);
    addTearDown(again.close);
    expect((await again.connectionsDao.getById('h1'))!.proxy, isNull);
    expect((await again.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), again.schemaVersion);
  });
}
