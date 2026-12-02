import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';

/// Exercises the REAL schema v62 -> v63 upgrade path.
///
/// Session logs per host and group (5.0): a `session_log` column on `connections` and on
/// `connection_groups`, null for every host and group there is. Everything there was stays as it was, in
/// the Tree's database and in an Orchard's; neither column travels in a team's record (a member's own
/// choice, kept on the device).

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('zest-v63-'));
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {/* Windows may hold the file a moment */}
  });

  File file() => File('${dir.path}${Platform.pathSeparator}db.sqlite');

  /// A database made at v62: a group and a host in it, then the two columns taken away, and the
  /// version set back.
  Future<AppDatabase> openAt62({required bool orchard}) async {
    final made = AppDatabase.forTesting(NativeDatabase(file()), isOrchard: orchard, skipMigrationBackup: true);
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
    await made.customStatement(
        "INSERT INTO connection_groups (id, name, sort_order, is_expanded, created_at) VALUES ('g1', 'Web', 0, 1, 0)");
    await made.customStatement(
        'INSERT INTO connections (id, label, host, port, group_id, protocol, created_at, updated_at) '
        "VALUES ('h1', 'web-01', '10.50.0.12', 22, 'g1', 'ssh', 0, 0)");
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
    await made.close();

    var done = false;
    final db = AppDatabase.forTesting(
      NativeDatabase(file(), setup: (raw) {
        if (done) return;
        done = true;
        // As at v62: neither table has the column.
        raw.execute('ALTER TABLE connections DROP COLUMN session_log');
        raw.execute('ALTER TABLE connection_groups DROP COLUMN session_log');
        raw.execute('PRAGMA user_version = 62');
      }),
      isOrchard: orchard,
      skipMigrationBackup: true,
    );
    addTearDown(db.close);
    return db;
  }

  for (final orchard in [false, true]) {
    test('a v62 ${orchard ? 'Orchard' : 'Tree'} database gains the columns, null, and keeps its rows', () async {
      final db = await openAt62(orchard: orchard);
      expect((await db.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), db.schemaVersion);
      expect(db.schemaVersion, greaterThanOrEqualTo(63));
      final host = (await db.connectionsDao.getById('h1'))!;
      expect(host.label, 'web-01');
      expect(host.groupId, 'g1');
      expect(host.sessionLog, isNull);
      final group = (await db.connectionGroupsDao.getById('g1'))!;
      expect(group.name, 'Web');
      expect(group.sessionLog, isNull);
      // No team record carries a member's own session log.
      expect(db.orchardRecordColumns('connections'), isNot(contains('session_log')));
      expect(db.orchardRecordColumns('connection_groups'), isNot(contains('session_log')));
      expect(db.orchardRecordColumns('connections'), contains('logon_actions'));
    });
  }

  test('in a team space, setting a session log on a host queues no change for the team', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true, skipMigrationBackup: true);
    addTearDown(db.close);
    await db.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
    await db.customStatement(
        'INSERT INTO connections (id, label, host, port, protocol, created_at, updated_at) '
        "VALUES ('h1', 'web-01', '10.50.0.12', 22, 'ssh', 0, 0)");
    await db.customStatement(
        "INSERT INTO connection_groups (id, name, sort_order, is_expanded, created_at) VALUES ('g1', 'Web', 0, 1, 0)");
    await db.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
    Future<int> queued() async =>
        (await db.customSelect('SELECT COUNT(*) AS n FROM crate_outbox').getSingle()).read<int>('n');
    final before = await queued();
    await db.customStatement(
        """UPDATE connections SET session_log = '{"v":1,"mode":"on"}' WHERE id = 'h1'""");
    await db.customStatement(
        """UPDATE connection_groups SET session_log = '{"v":1,"mode":"off"}' WHERE id = 'g1'""");
    expect(await queued(), before);
  });
}
