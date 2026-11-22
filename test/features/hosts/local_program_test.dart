// What a local session runs (4.2): a host of the kind Local shell names a
// program, its arguments, the folder it starts in and the systems it is for,
// kept as JSON with the host and synced with it. It always opened the
// system's own shell, with whatever else was wanted typed into that shell as
// a startup command (a suggestion from a user, 21 November 2026).
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/local_program.dart';
import 'package:zestssh/features/orchards/sync/item_store.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

SyncDataService _service(AppDatabase db, FlutterSecureStorage storage, SettingsService s) => SyncDataService(
      database: db,
      connectionsDao: db.connectionsDao,
      identitiesDao: db.identitiesDao,
      groupsDao: db.connectionGroupsDao,
      knownHostsDao: db.knownHostsDao,
      snippetsDao: db.snippetsDao,
      snippetCategoriesDao: db.snippetCategoriesDao,
      portForwardRulesDao: db.portForwardRulesDao,
      networksDao: db.networksDao,
      connectionTagsDao: db.connectionTagsDao,
      secureStorage: storage,
      settingsService: s,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('the value', () {
    test('nothing set keeps no JSON, and what is set reads back as it was', () {
      expect(const LocalProgram().encode(), isNull);
      expect(const LocalProgram(program: '  ', arguments: ' ').encode(), isNull);
      const python = LocalProgram(
        program: r'C:\venvs\tool\Scripts\python.exe',
        arguments: 'app.py --port 8080',
        startIn: r'C:\work\tool',
        runsOn: {'windows'},
      );
      expect(LocalProgram.decode(python.encode()), python);
      expect(python.hasProgram, isTrue);
      expect(python.commandLine, r'C:\venvs\tool\Scripts\python.exe app.py --port 8080');
      expect(LocalProgram.decode(const LocalProgram(arguments: '-NoProfile').encode()).hasProgram, isFalse,
          reason: "arguments alone are the system shell's");
    });

    test('a value that is no such JSON reads as the defaults: the host opens the system shell', () {
      for (final bad in [null, '', 'cmd', '[]', '42', '{"program": 7}', '{"program": "a\\nb"}', '{']) {
        expect(LocalProgram.decode(bad), const LocalProgram(), reason: '$bad');
      }
      expect(LocalProgram.decode('{"program":"bash","runsOn":["linux","beos",3]}').runsOn, {'linux'});
      expect(LocalProgram.decode('{"program":"${'x' * (LocalProgram.maxProgram + 1)}"}').program, isEmpty);
    });

    test('from outside it is kept only as what is read from it: nothing unknown, nothing over its bounds', () {
      expect(LocalProgram.sanitize(null), isNull);
      expect(LocalProgram.sanitize(42), isNull);
      expect(LocalProgram.sanitize('{"other":"thing"}'), isNull);
      expect(LocalProgram.sanitize('{"program":"bash","other":"thing","arguments":"-l"}'),
          '{"program":"bash","arguments":"-l"}');
    });

    test('the arguments are split as a command line splits them', () {
      List<String> split(String s) => LocalProgram.splitArguments(s);
      expect(split(''), isEmpty);
      expect(split('  -l   -i  '), ['-l', '-i']);
      expect(split(r'-File "C:\My Scripts\run.ps1" -Name "two words"'), ['-File', r'C:\My Scripts\run.ps1', '-Name', 'two words']);
      expect(split("-c 'echo hi there'"), ['-c', 'echo hi there']);
      expect(split(r'--say "a \"quoted\" word"'), ['--say', 'a "quoted" word']);
      expect(split(r'C:\dir\file.txt'), [r'C:\dir\file.txt'], reason: 'a backslash is a backslash');
      expect(split('""'), [''], reason: 'an empty argument is one');
      expect(split('a"b c"d'), ['ab cd']);
    });

    test('the systems: none named is any; this device is asked by its own name', () {
      addTearDown(() => debugLocalProgramSystem = null);
      const any = LocalProgram(program: 'bash');
      const windows = LocalProgram(program: 'cmd', runsOn: {'windows'});
      debugLocalProgramSystem = 'linux';
      expect(any.runsOnSystem(), isTrue);
      expect(windows.runsOnSystem(), isFalse);
      debugLocalProgramSystem = 'windows';
      expect(windows.runsOnSystem(), isTrue);
      expect(LocalProgram.systems, isNot(contains('ios')), reason: 'an iPhone and an iPad run no program');
    });

    test("the shells offered under Program are each system's own: Android's cmd is no shell", () {
      expect(localShellNamesFor('android'), ['sh']);
      expect(localShellNamesFor('windows'), containsAll(['pwsh', 'powershell', 'cmd', 'wsl']));
      expect(localShellNamesFor('linux'), containsAll(['bash', 'zsh', 'sh']));
      expect(localShellNamesFor('linux'), isNot(contains('cmd')));
      expect(localShellNamesFor('ios'), isEmpty);
    });

    test('the fingerprint changes with the program, the arguments, the folder and the variables, not the systems', () {
      const a = LocalProgram(program: 'python', arguments: 'app.py', startIn: '/srv');
      final same = a.fingerprint('{"A":"1"}');
      expect(a.copyWith(runsOn: {'linux'}).fingerprint('{"A":"1"}'), same);
      expect(a.copyWith(program: 'python3').fingerprint('{"A":"1"}'), isNot(same));
      expect(a.copyWith(arguments: 'other.py').fingerprint('{"A":"1"}'), isNot(same));
      expect(a.copyWith(startIn: '/tmp').fingerprint('{"A":"1"}'), isNot(same));
      expect(a.fingerprint('{"A":"2"}'), isNot(same));
    });
  });

  group('the database', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('zest-v57-'));
    tearDown(() async {
      try {
        await dir.delete(recursive: true);
      } catch (_) {/* Windows may hold the file a moment */}
    });

    test('a v56 database gains the column, null for every host, and is the newest version', () async {
      final file = File('${dir.path}${Platform.pathSeparator}db.sqlite');
      final made = AppDatabase.forTesting(NativeDatabase(file), skipMigrationBackup: true);
      await made.customStatement(
          'INSERT INTO connections (id, label, host, port, protocol, created_at, updated_at) VALUES '
          "('h1', 'web', '10.0.0.1', 22, 'ssh', 0, 0), ('h2', 'here', 'localhost', 0, 'localShell', 0, 0)");
      await made.close();

      var done = false;
      final db = AppDatabase.forTesting(
        NativeDatabase(file, setup: (raw) {
          if (done) return;
          done = true;
          // As at v56: no column, and nothing that names it.
          final triggers = raw.select("SELECT name, sql FROM sqlite_master WHERE type = 'trigger'");
          for (final t in triggers) {
            if (((t['sql'] as String?) ?? '').contains('local_program')) raw.execute('DROP TRIGGER "${t['name']}"');
          }
          raw.execute('ALTER TABLE connections DROP COLUMN local_program');
          raw.execute('PRAGMA user_version = 56');
        }),
        skipMigrationBackup: true,
      );
      addTearDown(db.close);
      final rows = await db.customSelect('SELECT id, local_program FROM connections ORDER BY id').get();
      expect([for (final r in rows) r.read<String?>('local_program')], [null, null]);
      final version = await db.customSelect('PRAGMA user_version').getSingle();
      expect(version.read<int>('user_version'), db.schemaVersion);
      expect(db.schemaVersion, greaterThanOrEqualTo(57));
    });
  });

  group('sync', () {
    FlutterSecureStorage.setMockInitialValues({});
    const storage = FlutterSecureStorage();
    final program = const LocalProgram(program: 'pwsh', arguments: '-NoLogo', startIn: r'C:\work', runsOn: {'windows'}).encode();

    late AppDatabase src;
    late AppDatabase dst;
    setUp(() {
      src = AppDatabase.forTesting(NativeDatabase.memory());
      dst = AppDatabase.forTesting(NativeDatabase.memory());
    });
    tearDown(() async {
      await src.close();
      await dst.close();
    });

    Future<SettingsService> settings() async {
      SharedPreferences.setMockInitialValues(const {});
      return SettingsService(await SharedPreferences.getInstance());
    }

    Future<void> host(AppDatabase db, String id, String protocol, {String? localProgram}) =>
        db.connectionsDao.insertConnection(ConnectionsCompanion(
          id: Value(id),
          label: Value(id),
          host: Value(protocol == 'localShell' ? 'localhost' : '192.0.2.30'),
          // As the host form saves a local shell: no address of its own.
          port: const Value(22),
          protocol: Value(protocol),
          localProgram: Value(localProgram),
          createdAt: Value(DateTime.utc(2026)),
          updatedAt: Value(DateTime.utc(2026)),
        ));

    test('a local host goes out with its program and comes back as it was; every other host as before the column',
        () async {
      await host(src, 'web', 'ssh');
      await host(src, 'here', 'localShell');
      await host(src, 'tool', 'localShell', localProgram: program);
      final s = await settings();
      final blob = await _service(src, storage, s).gatherAll();
      final sent = {for (final c in blob['connections'] as List) (c as Map)['id']: c};
      expect(sent['tool']!['localProgram'], program);
      expect(sent['web']!.containsKey('localProgram'), isFalse, reason: 'left out while null');
      expect(sent['here']!.containsKey('localProgram'), isFalse);

      expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
      final rows = {for (final c in await dst.connectionsDao.getAll()) c.id: c.localProgram};
      expect(rows, {'web': null, 'here': null, 'tool': program});
    });

    test('a program on a host that is no local shell, or one that reads as nothing, is not restored', () async {
      await host(src, 'web', 'ssh');
      await host(src, 'tool', 'localShell', localProgram: program);
      final s = await settings();
      final blob = await _service(src, storage, s).gatherAll();
      for (final c in blob['connections'] as List) {
        final row = c as Map;
        // A made-up blob: a program hung on an SSH host, and one that is no
        // such JSON on the local host.
        if (row['id'] == 'web') row['localProgram'] = program;
        if (row['id'] == 'tool') row['localProgram'] = '{"program":"x","arguments":["rm","-rf"]}';
      }
      expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
      final rows = {for (final c in await dst.connectionsDao.getAll()) c.id: c.localProgram};
      expect(rows['web'], isNull, reason: 'only a local shell has one');
      expect(rows['tool'], '{"program":"x"}', reason: 'only what reads as one is kept');
    });
  });

  test("a team's record carries a host's program only while set, and one that arrives is dropped", () {
    expect(OrchardItemStore.writtenOnlyWhenSet['connections'], contains('local_program'),
        reason: 'null on every team host, so every record stays what it was');
  });
}
