import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';

/// Exercises the REAL schema v62 -> v65 upgrade path.
///
/// OpenSSH host certificates (5.0): a new table, `host_cas` (the trusted host
/// certificate authorities), empty. Everything there was stays as it was, in
/// the Tree's database and in an Orchard's. In an Orchard's it is an item
/// table (kind hostca) with its write guard, whose triggers are made when the
/// database opens; in the Tree it is in no team record.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('zest-v65-'));
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {/* Windows may hold the file a moment */}
  });

  File file() => File('${dir.path}${Platform.pathSeparator}db.sqlite');

  /// A database made at v62: a host, then the new table taken away, and the
  /// version set back.
  Future<AppDatabase> openAt62({required bool orchard}) async {
    final made = AppDatabase.forTesting(NativeDatabase(file()), isOrchard: orchard, skipMigrationBackup: true);
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 1 WHERE id = 1');
    await made.customStatement(
        "INSERT INTO connections (id, label, host, created_at, updated_at) VALUES ('c1', 'web', '10.50.0.10', 0, 0)");
    if (orchard) await made.customStatement('UPDATE orchard_sync_control SET applying = 0 WHERE id = 1');
    await made.close();

    var done = false;
    final db = AppDatabase.forTesting(
      NativeDatabase(file(), setup: (raw) {
        if (done) return;
        done = true;
        raw.execute('DROP TABLE host_cas');
        raw.execute('PRAGMA user_version = 62');
      }),
      isOrchard: orchard,
      skipMigrationBackup: true,
    );
    addTearDown(db.close);
    return db;
  }

  Future<Set<String>> names(AppDatabase db, String type) async => {
        for (final r in await db.customSelect('SELECT name FROM sqlite_master WHERE type = ?',
                variables: [Variable(type)]).get())
          r.read<String>('name'),
      };

  for (final orchard in [false, true]) {
    test('a v62 ${orchard ? 'Orchard' : 'Tree'} database gains the table, empty, and keeps its hosts', () async {
      final db = await openAt62(orchard: orchard);
      expect((await db.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), db.schemaVersion);
      expect(db.schemaVersion, greaterThanOrEqualTo(65));
      expect(await names(db, 'table'), contains('host_cas'));
      expect(await db.select(db.hostCas).get(), isEmpty);
      expect((await db.connectionsDao.getById('c1'))?.label, 'web');
      expect(AppDatabase.orchardItemTables['host_cas']?.$1, kHostCaKind);
      expect(db.orchardRecordColumns('host_cas'), isNot(contains('updated_at')),
          reason: 'when it was last changed stays on each device');
      if (orchard) {
        await db.createOrchardTriggers();
        expect(await names(db, 'trigger'), containsAll(['trg_gd_host_cas_ins', 'trg_ob_host_cas_ins']));
      }
    });
  }
}
