import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/scripting/saved_scripts.dart';
import 'package:zestssh/features/scripting/script_language.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

/// Scripts (5.0, step 3) ride the Tree's sync in a list of their own, `scripts`, which a version
/// before them never reads: it ignores them, and its push, without the list, deletes none (only a
/// tombstone does) and asks nothing. A script's delete travels as a tombstone; how its last run
/// went, and the records of its runs, never leave the device. A person with no script keeps the
/// fingerprint they had. A blob carries 4 MB of scripts at most, the most recently changed; a
/// script the engine would refuse, or a malformed one, is skipped and the rest restored.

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
  FlutterSecureStorage.setMockInitialValues({});
  const storage = FlutterSecureStorage();
  final key = List<int>.filled(32, 7);
  const scripts = SyncDataService.scriptsKey;

  late AppDatabase a;
  late AppDatabase b;
  late SettingsService s;

  setUp(() async {
    a = AppDatabase.forTesting(NativeDatabase.memory());
    b = AppDatabase.forTesting(NativeDatabase.memory());
    SharedPreferences.setMockInitialValues(const {});
    s = SettingsService(await SharedPreferences.getInstance());
  });
  tearDown(() async {
    await a.close();
    await b.close();
  });

  Future<void> script(AppDatabase db, String id,
      {String? name, String source = "zest.log('hello')", DateTime? changed, String? targets}) async {
    final at = changed ?? DateTime.utc(2026, 11, 20);
    await db.scriptsDao.insertScript(ScriptsCompanion.insert(
      id: id,
      name: name ?? id,
      source: source,
      description: const Value('Checks the disks'),
      targets: Value(targets),
      createdAt: at,
      updatedAt: at,
    ));
  }

  Set<Object?> ids(Map<String, dynamic> blob) => {for (final c in blob[scripts] as List) (c as Map)['id']};

  test('scripts go out in their own list, without how their last runs went here, and come back as they were',
      () async {
    await script(a, 'disk-report', targets: '{"hosts":["h1"]}');
    await a.scriptsDao.noteLastRun('disk-report', endedAs: 'error', at: DateTime.utc(2026, 11, 21), ms: 900);
    await a.scriptsDao.keepRecord(ScriptRecordsCompanion.insert(
        id: 'r1', scriptId: 'disk-report', startedAt: DateTime.utc(2026, 11, 21), endedAs: 'error',
        durationMs: 900, startedBy: 'person', record: '{"calls":[]}'));
    final blob = await _service(a, storage, s).gatherAll();
    expect(scripts, 'scripts');
    final sent = (blob[scripts] as List).single as Map;
    expect(sent['source'], "zest.log('hello')");
    expect(sent['targets'], '{"hosts":["h1"]}');
    for (final local in ['lastEndedAs', 'lastRunAt', 'lastRunMs']) {
      expect(sent.containsKey(local), isFalse, reason: '$local stays on the device');
    }
    expect('$blob', isNot(contains('script_records')), reason: 'the records never leave the device');

    expect((await _service(b, storage, s).restoreAll(blob)).success, isTrue);
    final got = (await b.scriptsDao.getById('disk-report'))!;
    expect((got.name, got.source, got.description, got.targets), ('disk-report', "zest.log('hello')", 'Checks the disks', '{"hosts":["h1"]}'));
    expect(got.updatedAt.toUtc(), DateTime.utc(2026, 11, 20), reason: 'its time of change, for newest-wins');
    expect(got.lastEndedAs, isNull);
    expect(await b.scriptsDao.getRecords('disk-report'), isEmpty);

    final again = await _service(b, storage, s).gatherAll();
    expect(SyncDataService.contentFingerprint(again, key), SyncDataService.contentFingerprint(blob, key),
        reason: 'a pull, restore and gather round trip pushes nothing');
    expect(SyncDataService.itemHashes(again, key).keys, contains('scripts/disk-report'));
  });

  // TypeScript (5.0): a script's language is its "// zest-language:" line, so it travels as the text
  // does, byte for byte: no field of its own, nothing an older version could drop.
  test("a TypeScript script's language goes and comes back with its text, as an older version keeps it", () async {
    const ts = '// zest-language: typescript\r\n// zest-api: 1\r\nlet n: number = 1;\r\nzest.log(`n=\${n as number}`);';
    await script(a, 'typed', source: ts);
    final blob = await _service(a, storage, s).gatherAll();
    final sent = (blob[scripts] as List).single as Map;
    expect(sent['source'], ts);
    expect(sent.keys, isNot(contains('language')), reason: 'no field of its own: the text carries it');
    expect((await _service(b, storage, s).restoreAll(blob)).success, isTrue);
    expect((await b.scriptsDao.getById('typed'))!.source, ts);
    expect(scriptLanguageOf((await b.scriptsDao.getById('typed'))!.source), ScriptLanguage.typescript);
    // An older version reads the list as it is and sends it back as it got it.
    final back = await _service(b, storage, s).gatherAll();
    expect(((back[scripts] as List).single as Map)['source'], ts);
  });

  test('both ways: an edit on each device reaches the other, newest wins, and its last run stays its own',
      () async {
    await script(a, 'one', changed: DateTime.utc(2026, 11, 20));
    await script(b, 'two', changed: DateTime.utc(2026, 11, 20));
    await b.scriptsDao.noteLastRun('two', endedAs: 'ok', at: DateTime.utc(2026, 11, 22), ms: 10);
    expect((await _service(b, storage, s).restoreAll(await _service(a, storage, s).gatherAll())).success, isTrue);
    expect((await _service(a, storage, s).restoreAll(await _service(b, storage, s).gatherAll())).success, isTrue);
    expect({for (final x in await a.scriptsDao.getAll()) x.id}, {'one', 'two'});
    expect({for (final x in await b.scriptsDao.getAll()) x.id}, {'one', 'two'});

    // A changes "two" later; B's older copy is replaced, B's own last run of it is not.
    await a.scriptsDao.updateScript(ScriptsCompanion(
        id: const Value('two'), source: const Value("zest.log('v2')"), updatedAt: Value(DateTime.utc(2026, 11, 23))));
    expect((await _service(b, storage, s).restoreAll(await _service(a, storage, s).gatherAll())).success, isTrue);
    final two = (await b.scriptsDao.getById('two'))!;
    expect(two.source, "zest.log('v2')");
    expect(two.lastEndedAs, 'ok');
  });

  test('a push from a version before scripts (no list) deletes none here, and the reconcile asks about none',
      () async {
    await script(b, 'kept');
    final service = _service(b, storage, s);
    final older = await service.gatherAll()
      ..remove(scripts);
    expect((await service.assessStaleReconcile(older)).hasLocalOnly, isFalse,
        reason: 'not in the store by its doing, not because it was deleted');
    expect((await service.restoreAll(older)).success, isTrue);
    expect([for (final x in await b.scriptsDao.getAll()) x.id], ['kept']);

    // A store a version with scripts wrote, without this one: it is asked about.
    final fromOther = await service.gatherAll()
      ..[scripts] = <Object?>[];
    expect((await service.assessStaleReconcile(fromOther)).localOnlyIds, {
      scripts: ['kept'],
    });
    // Adopting the store's copy drops it here, and its records, with no tombstone.
    await b.scriptsDao.keepRecord(ScriptRecordsCompanion.insert(
        id: 'r1', scriptId: 'kept', startedAt: DateTime.utc(2026), endedAs: 'ok', durationMs: 1, startedBy: 'person', record: '{}'));
    await service.dropLocalOnly(await service.assessStaleReconcile(fromOther));
    expect(await b.scriptsDao.getAll(), isEmpty);
    expect(await b.scriptsDao.getRecords('kept'), isEmpty);
    expect(await b.tombstonesDao.getAll(), isEmpty);
  });

  test('an older payload (from before scripts, its version 22, no list and no tombstone kind) restores whole',
      () async {
    final older = {
      'schema_version': 22,
      'connections': [
        {'id': 'h1', 'label': 'web', 'host': '192.0.2.10', 'port': 22, 'protocol': 'ssh',
         'createdAt': DateTime.utc(2026).toIso8601String(), 'updatedAt': DateTime.utc(2026).toIso8601String()},
      ],
      'tombstones': <Object?>[],
    };
    expect((await _service(b, storage, s).restoreAll(older)).success, isTrue);
    expect((await b.connectionsDao.getById('h1'))!.label, 'web');
    expect(await b.scriptsDao.getAll(), isEmpty);
  });

  test('a delete travels as a tombstone: the other device deletes the script and its records; '
      'an edit made after the delete keeps it', () async {
    await script(a, 'gone');
    await script(a, 'edited');
    expect((await _service(b, storage, s).restoreAll(await _service(a, storage, s).gatherAll())).success, isTrue);
    await b.scriptsDao.keepRecord(ScriptRecordsCompanion.insert(
        id: 'r-gone', scriptId: 'gone', startedAt: DateTime.utc(2026), endedAs: 'ok', durationMs: 1, startedBy: 'person', record: '{}'));
    await a.scriptsDao.deleteScript('gone');
    await a.scriptsDao.deleteScript('edited');
    // B edits "edited" after A's delete: newest wins.
    await b.scriptsDao.updateScript(ScriptsCompanion(
        id: const Value('edited'), source: const Value('1'), updatedAt: Value(DateTime.now().add(const Duration(minutes: 1)))));
    final blob = await _service(a, storage, s).gatherAll();
    expect([for (final t in blob['tombstones'] as List) ((t as Map)['entityType'], t['entityId'])],
        containsAll([('scripts', 'gone'), ('scripts', 'edited')]));
    expect((await _service(b, storage, s).restoreAll(blob)).success, isTrue);
    expect({for (final x in await b.scriptsDao.getAll()) x.id}, {'edited'});
    expect(await b.scriptsDao.getRecords('gone'), isEmpty, reason: 'its records go with it');
  });

  test('the fingerprint: unchanged for a person with no script, and a change of a script counts', () async {
    final service = _service(a, storage, s);
    final none = await service.gatherAll();
    expect(none[scripts], isEmpty);
    final asBefore = {...none}..remove(scripts);
    expect(SyncDataService.contentFingerprint(none, key), SyncDataService.contentFingerprint(asBefore, key),
        reason: 'the update alone pushes nothing');
    await script(a, 'one');
    final withOne = SyncDataService.contentFingerprint(await service.gatherAll(), key);
    expect(withOne, isNot(SyncDataService.contentFingerprint(none, key)));
    await a.scriptsDao.updateScript(ScriptsCompanion(
        id: const Value('one'), source: const Value("zest.log('changed')"), updatedAt: Value(DateTime.utc(2026, 11, 22))));
    expect(SyncDataService.contentFingerprint(await service.gatherAll(), key), isNot(withOne));
    // Noting a run is no change to push.
    final before = SyncDataService.contentFingerprint(await service.gatherAll(), key);
    await a.scriptsDao.noteLastRun('one', endedAs: 'ok', at: DateTime.utc(2026, 11, 23), ms: 5);
    expect(SyncDataService.contentFingerprint(await service.gatherAll(), key), before);
  });

  test('a blob carries 4 MB of scripts at most, the most recently changed; the others stay where they are',
      () async {
    final big = 'x' * (1 << 20);
    for (var i = 0; i < 6; i++) {
      await script(a, 'big$i', source: big, changed: DateTime.utc(2026, 11, 10 + i));
    }
    await script(a, 'small', changed: DateTime.utc(2026, 11, 1));
    final service = _service(a, storage, s);
    final blob = await service.gatherAll(forSync: true);
    final carried = ids(blob);
    final size = (blob[scripts] as List).fold<int>(0, (n, e) => n + '${(e as Map)['source']}'.length);
    expect(size, lessThanOrEqualTo(SyncDataService.kScriptsSyncedMax));
    expect(carried, containsAll(['big5', 'big4', 'big3']), reason: 'the newest first');
    expect(carried, isNot(contains('big0')));
    expect(carried, contains('small'), reason: 'what still fits after them');
    // The ids left out are named in the blob, and their names kept for the person.
    expect(blob[SyncDataService.scriptsLeftOutKey], ['big0', 'big1', 'big2']);
    expect(service.scriptsLeftOut, ['big0', 'big1', 'big2']);
    // B, which has big0 already, keeps it: a script left out of a push is not deleted.
    await script(b, 'big0', source: big, changed: DateTime.utc(2026, 11, 10));
    expect((await _service(b, storage, s).restoreAll(blob)).success, isTrue);
    expect((await b.scriptsDao.getAll()).map((x) => x.id), contains('big0'));
  });

  // A design decision: only the store's blob has the share. A backup and a profile's copy carry
  // every script, else the oldest past 4 MB were lost from them.
  test('a backup and a profile copy carry every script; only a gather for the store has the share', () async {
    final big = 'x' * (1 << 20);
    for (var i = 0; i < 6; i++) {
      await script(a, 'big$i', source: big, changed: DateTime.utc(2026, 11, 10 + i));
    }
    final service = _service(a, storage, s);
    final whole = await service.gatherAll();
    expect(ids(whole), {for (var i = 0; i < 6; i++) 'big$i'});
    expect(whole.containsKey(SyncDataService.scriptsLeftOutKey), isFalse);
    expect(service.scriptsLeftOut, isEmpty, reason: 'nothing was left out of a push');
    final restored = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(restored.close);
    expect((await _service(restored, storage, s).restoreAll(SyncDataService.withoutStoreCount(whole), asBackup: true)).success,
        isTrue);
    expect((await restored.scriptsDao.getAll()).length, 6);
  });

  // A design decision: a script left out for size never becomes a tombstone and never vanishes
  // on another device.
  test('a script left out for size: no tombstone, kept where it is, never offered to drop', () async {
    final big = 'x' * (1 << 20);
    for (var i = 0; i < 6; i++) {
      await script(a, 'big$i', source: big, changed: DateTime.utc(2026, 11, 10 + i));
    }
    final blob = await _service(a, storage, s).gatherAll(forSync: true);
    expect([for (final t in blob['tombstones'] as List) (t as Map)['entityId']], isNot(contains('big0')));
    // B has big0 already.
    await script(b, 'big0', source: big, changed: DateTime.utc(2026, 11, 10));
    final there = _service(b, storage, s);
    expect((await there.assessStaleReconcile(blob)).hasLocalOnly, isFalse,
        reason: 'not in the store for its size: adopting the store must not drop it');
    final result = await there.restoreAll(blob, merge: SyncMergeBase(key: key));
    expect(result.success, isTrue);
    expect(result.keptHere, 0, reason: "B's own push, with the same scripts, has the same share and leaves it out too");
    expect((await b.scriptsDao.getAll()).map((x) => x.id), contains('big0'));
    expect(await b.tombstonesDao.getAll(), isEmpty);
  });

  // A security review: only the store's own list of scripts left out was excluded, so a
  // script this device's push leaves out for size counted as only here, and "Adopt cloud" dropped it.
  test("the reconcile never counts what this device's own push leaves out for size", () async {
    final big = 'x' * (1 << 20);
    for (var i = 0; i < 6; i++) {
      await script(b, 'big$i', source: big, changed: DateTime.utc(2026, 11, 10 + i));
    }
    final there = _service(b, storage, s);
    final own = await there.gatherAll(forSync: true);
    final leftOutHere = {for (final e in own[SyncDataService.scriptsLeftOutKey] as List) '$e'};
    expect(leftOutHere, isNotEmpty);
    // A store another device wrote: a list of scripts, none of these.
    await script(a, 'theirs');
    final blob = await _service(a, storage, s).gatherAll(forSync: true);
    final report = await there.assessStaleReconcile(blob);
    final counted = {...?report.localOnlyIds[scripts]};
    expect(counted, isNotEmpty, reason: 'what this device would push and the store lacks');
    expect(counted.intersection(leftOutHere), isEmpty);
    expect(counted, {for (var i = 0; i < 6; i++) 'big$i'}.difference(leftOutHere));
  });

  // A security review: sync's setup gathered its first push, and the join its fingerprint,
  // without the store's share, so a large set of scripts made a blob past what the store takes.
  test("sync's setup and join gather for the store, with its share, as every push does", () {
    final screen = File('lib/ui/screens/profile/profile_screen.dart').readAsStringSync();
    expect(RegExp(r'\.gatherAll\(\)').allMatches(screen), isEmpty, reason: 'no gather there without the share');
    expect(RegExp(r'\.gatherAll\(forSync: true\)').allMatches(screen), hasLength(2));
    expect(screen, contains('scriptsNotSynced.value'), reason: 'the person told which did not fit');
  });

  // A design decision: a push from an older version (no list at all) is a version that does not
  // know scripts, never "all deleted": a pull keeps them here and sends them back at once.
  test('a pull of an older version\'s push keeps every script here and sends them back', () async {
    await script(b, 'one');
    await script(b, 'two');
    final older = await _service(b, storage, s).gatherAll(forSync: true)
      ..remove(scripts)
      ..remove(SyncDataService.scriptsLeftOutKey);
    final result = await _service(b, storage, s).restoreAll(older, merge: SyncMergeBase(key: key));
    expect(result.success, isTrue);
    expect({for (final x in await b.scriptsDao.getAll()) x.id}, {'one', 'two'});
    expect(result.keptHere, greaterThanOrEqualTo(2), reason: 'the store lacks them: they are sent now');
    // One the store lists, or one deleted there, is not "lacked".
    final current = await _service(b, storage, s).gatherAll(forSync: true);
    expect((await _service(b, storage, s).restoreAll(current, merge: SyncMergeBase(key: key))).keptHere, 0);
  });

  test('a script the engine would refuse, or a malformed one, is skipped; the rest of the restore goes on',
      () async {
    final blob = await _service(a, storage, s).gatherAll();
    final when = DateTime.utc(2026, 11, 20).toIso8601String();
    Map<String, Object?> row(String id, Object? name, Object? source, {Object? targets, Object? description}) => {
          'id': id, 'name': name, 'source': source, 'targets': targets, 'description': description,
          'createdAt': when, 'updatedAt': when,
        };
    blob[scripts] = [
      row('ok', '  Fine  ', 'zest.log(1)', targets: '{"hosts":["h1", 5, ""],"group":"g1","later":1}'),
      row('too-big', 'Big', 'x' * (kScriptSourceMax + 1)),
      row('no-name', '', 'zest.log(1)'),
      row('blank', 'Blank', '   '),
      row('long-name', 'n' * 400, 'zest.log(2)', description: 'd' * 5000),
      row('', 'No id', 'zest.log(1)'),
      'not a map',
      row('bad-targets', 'Bad targets', 'zest.log(3)', targets: '[1,2'),
    ];
    blob['connections'] = [
      {'id': 'h1', 'label': 'web', 'host': '192.0.2.10', 'port': 22, 'protocol': 'ssh', 'createdAt': when, 'updatedAt': when},
    ];
    expect((await _service(b, storage, s).restoreAll(blob)).success, isTrue);
    final got = {for (final x in await b.scriptsDao.getAll()) x.id: x};
    expect(got.keys.toSet(), {'ok', 'long-name', 'bad-targets'});
    expect(got['ok']!.name, 'Fine');
    expect(got['ok']!.targets, '{"hosts":["h1"],"group":"g1"}');
    expect(got['long-name']!.name.length, kScriptNameMax);
    expect(got['long-name']!.description!.length, kScriptDescriptionMax);
    expect(got['bad-targets']!.targets, isNull);
    expect(await b.connectionsDao.getById('h1'), isNotNull, reason: 'nothing else is lost to a bad script');
  });
}
