import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart' show IsolateSetup;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:zestssh/database/background_database.dart';

/// A database on an isolate of its own (lib/database/background_database.dart):
/// its close waits until the isolate has ended, so that nothing of SQLite's
/// close (sqlite3_close_v2 and the Dart callbacks it calls) can still run when
/// the app asks the system to end it; and every database still open closes
/// at once as the app quits.
///
/// These run on the system's SQLite (package:sqlite3's own loader), as the
/// app's SQLCipher library is not in the test's build.
class _Db extends GeneratedDatabase {
  _Db(super.e);

  @override
  Iterable<TableInfo<Table, dynamic>> get allTables => const [];

  @override
  int get schemaVersion => 1;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory dir;
  final opened = <_Db>[];

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zest_background_db_');
  });

  tearDown(() async {
    for (final db in opened) {
      try {
        await db.close();
      } catch (_) {/* already closed */}
    }
    opened.clear();
    await BackgroundDatabases.closeAll(limit: const Duration(seconds: 5));
    try {
      await dir.delete(recursive: true);
    } catch (_) {/* a file still held on Windows: the temp folder keeps it */}
  });

  (BackgroundDatabase, _Db) open(String name, {bool closeWhenAppIsolateEnds = false, IsolateSetup? isolateSetup}) {
    final background = openBackgroundDatabase(
      File('${dir.path}${Platform.pathSeparator}$name'),
      closeWhenAppIsolateEnds: closeWhenAppIsolateEnds,
      isolateSetup: isolateSetup,
      setup: _wal,
    );
    final db = _Db(background.executor);
    background.closeWith(db.close);
    opened.add(db);
    return (background, db);
  }

  int rowsIn(String name) {
    final raw = sqlite3.open('${dir.path}${Platform.pathSeparator}$name');
    try {
      return raw.select('SELECT count(*) AS n FROM t').first['n'] as int;
    } finally {
      raw.dispose();
    }
  }

  test('a close returns only once the isolate the database ran on has ended', () async {
    final (background, db) = open('tree.db');
    await db.customStatement('CREATE TABLE t (x INTEGER)');
    await db.customStatement('INSERT INTO t VALUES (1)');
    expect(BackgroundDatabases.openCount, 1);
    expect(background.hasEnded, isFalse);

    await db.close();

    expect(background.hasEnded, isTrue, reason: 'the connection is closed for certain when close returns');
    expect(BackgroundDatabases.openCount, 0);
    expect(rowsIn('tree.db'), 1);
  });

  test('closeAll closes every database still open (the Tree and each team) and waits for each isolate', () async {
    final all = [for (final name in ['tree.db', 'team-a.db', 'team-b.db']) open(name)];
    for (final (_, db) in all) {
      await db.customStatement('CREATE TABLE t (x INTEGER)');
      await db.transaction(() async {
        for (var i = 0; i < 25; i++) {
          await db.customStatement('INSERT INTO t VALUES (?)', [i]);
        }
      });
    }
    expect(BackgroundDatabases.openCount, 3);

    final allEnded = await BackgroundDatabases.closeAll(limit: const Duration(seconds: 5));

    expect(allEnded, isTrue);
    expect([for (final (background, _) in all) background.hasEnded], [true, true, true]);
    expect(BackgroundDatabases.openCount, 0);
    expect([for (final name in ['tree.db', 'team-a.db', 'team-b.db']) rowsIn(name)], [25, 25, 25]);
    // The database itself was closed (its own close, through closeWith): no query runs on it.
    await expectLater(all.first.$2.customSelect('SELECT 1').get(), throwsA(anything));
  });

  test('closeAll with nothing open returns at once', () async {
    expect(BackgroundDatabases.openCount, 0);
    expect(await BackgroundDatabases.closeAll(limit: const Duration(milliseconds: 1)), isTrue);
  });

  test('a second close, and a close during closeAll, wait for the same close', () async {
    final (background, db) = open('tree.db');
    await db.customStatement('CREATE TABLE t (x INTEGER)');
    final first = db.close();
    final all = BackgroundDatabases.closeAll(limit: const Duration(seconds: 5));
    final second = db.close();
    await Future.wait([first, second]);
    expect(await all, isTrue);
    expect(background.hasEnded, isTrue);
  });

  test("an exclusive or a transaction's own executor closing leaves the database open", () async {
    final (background, db) = open('tree.db');
    await db.customStatement('CREATE TABLE t (x INTEGER)');
    await db.exclusively(() => db.customStatement('INSERT INTO t VALUES (1)'));
    await db.transaction(() => db.customStatement('INSERT INTO t VALUES (2)'));
    expect(background.hasEnded, isFalse);
    expect((await db.customSelect('SELECT count(*) AS n FROM t').getSingle()).read<int>('n'), 2);
    await db.close();
    expect(background.hasEnded, isTrue);
  });

  test('closeAll gives up after its limit where a close does not end, and says so', () async {
    final (background, db) = open('tree.db');
    await db.customStatement('CREATE TABLE t (x INTEGER)');
    final never = Completer<void>();
    background.closeWith(() => never.future);

    final watch = Stopwatch()..start();
    expect(await BackgroundDatabases.closeAll(limit: const Duration(milliseconds: 200)), isFalse);
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    expect(background.hasEnded, isFalse);

    await db.close();
    expect(background.hasEnded, isTrue);
  });

  test('an isolate that fails before it serves the database fails the first query and is not waited for', () async {
    final (background, db) = open('tree.db', isolateSetup: _failingSetup);
    await expectLater(db.customSelect('SELECT 1').get(), throwsA(isA<StateError>()));
    await background.ended.timeout(const Duration(seconds: 5));
    expect(BackgroundDatabases.openCount, 0);
    // Closing it afterwards neither hangs nor fails.
    await db.close().timeout(const Duration(seconds: 5));
  });

  test('the app database opens through it, closing by itself only in a debug build', () {
    // AppDatabase's opens run SQLCipher, which the test build has not: what
    // they open through is pinned here instead.
    final source = File('lib/database/database.dart').readAsStringSync();
    expect(source, isNot(contains('NativeDatabase.createInBackground')));
    expect(RegExp(r'openBackgroundDatabase\(').allMatches(source), hasLength(2));
    expect(RegExp(r'closeWhenAppIsolateEnds: kDebugMode').allMatches(source), hasLength(2));
    expect(RegExp(r'background\.closeWith\(db\.close\)').allMatches(source), hasLength(2));
  });
}

// Top-level: what is sent to the database's isolate must carry nothing of
// the test's own state.
Future<void> _failingSetup() async => throw StateError('no SQLite here');

void _wal(Database raw) => raw.execute('PRAGMA journal_mode = WAL');
