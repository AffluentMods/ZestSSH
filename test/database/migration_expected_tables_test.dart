import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';

/// The check after an upgrade that every table is there. Its list stopped at schema v53, so an
/// upgrade that left out a later table (scripts, button bars, highlight sets, host CAs, the
/// activity log, tombstones and others) passed it, and the first query of that table failed
/// instead, on every device that upgraded. It now checks every table the database declares.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('zest-expected-tables-'));
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {/* Windows may hold the file a moment */}
  });

  File file() => File('${dir.path}${Platform.pathSeparator}db.sqlite');

  /// A database made at this version, then [dropped] taken away and the version set one back,
  /// so the last step (which does not make [dropped]) runs on it.
  /// [from]: the version it is set back to, where the step that makes [dropped] is an earlier one.
  Future<AppDatabase> upgradedWithout(String dropped, {int? from}) async {
    final made = AppDatabase.forTesting(NativeDatabase(file()));
    await made.customStatement(
        "INSERT INTO connections (id, label, host, created_at, updated_at) VALUES ('c1', 'web', '10.50.0.10', 0, 0)");
    await made.close();
    var done = false;
    final db = AppDatabase.forTesting(NativeDatabase(file(), setup: (raw) {
      if (done) return;
      done = true;
      raw.execute('DROP TABLE "$dropped"');
      raw.execute('PRAGMA user_version = ${from ?? AppDatabase.currentSchemaVersion - 1}');
    }));
    addTearDown(db.close);
    return db;
  }

  for (final table in ['scripts', 'button_bars', 'highlight_sets', 'tombstones', 'activity_log', 'script_records']) {
    test('an upgrade that leaves out $table fails the check, naming it', () async {
      final db = await upgradedWithout(table);
      await expectLater(
        db.customSelect('SELECT 1').get(),
        throwsA(isA<MigrationIntegrityException>()
            .having((e) => e.failures, 'failures', contains('Missing table: $table'))),
      );
    });
  }

  test('an upgrade that leaves every table in place passes it, and keeps what was there', () async {
    // From 64: the step to 65 makes host_cas again. (The last step, to 66, adds a column and makes no table.)
    final db = await upgradedWithout('host_cas', from: 64);
    expect((await db.connectionsDao.getById('c1'))?.label, 'web');
    final present = {
      for (final r in await db.customSelect("SELECT name FROM sqlite_master WHERE type = 'table'").get())
        r.read<String>('name'),
    };
    expect(present, containsAll([for (final t in db.allTables) t.actualTableName]),
        reason: 'every table the database declares is made');
  });
}
