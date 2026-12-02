import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/button_bar/button_bar.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

/// Button bars (5.0) ride the Tree's sync in a list of their own, `button_bars`, which a version before
/// them never reads: it ignores them, and its push, without the list, deletes none (only a tombstone
/// does). The payload's version stays 22. A bar's id names whose it is (`default`, `host:<id>`,
/// `group:<id>`), so the same bar is one item on every device, newest wins. A person with no bar keeps
/// the fingerprint they had. A bar or a button that is none is skipped, the rest restored.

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
  const bars = SyncDataService.buttonBarsKey;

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

  const restart = BarButton(
      id: 'b1', label: 'Restart', action: ZestAction.text('sudo systemctl restart nginx', enter: true), color: 2);
  const logs = BarButton(id: 'b2', label: 'Logs', action: ZestAction.snippet('snip-logs'));

  Future<void> bar(AppDatabase db, String id, List<BarButton> buttons, {DateTime? at}) =>
      db.buttonBarsDao.put(id, encodeButtons(buttons), at: at ?? DateTime.utc(2026, 11, 20));

  test('bars go out in their own list and come back as they were; the round trip pushes nothing', () async {
    await bar(a, 'default', [restart, logs]);
    await bar(a, 'host:h1', [logs]);
    final blob = await _service(a, storage, s).gatherAll();
    expect(bars, 'button_bars');
    expect([for (final e in blob[bars] as List) (e as Map)['id']], ['default', 'host:h1']);
    expect(blob['schema_version'] ?? SyncDataService.supportedSchemaVersion, 22,
        reason: 'the payload keeps its version: older versions go on syncing');

    expect((await _service(b, storage, s).restoreAll(blob)).success, isTrue);
    final got = (await b.buttonBarsDao.getById('default'))!;
    expect(decodeButtons(got.buttons), [restart, logs]);
    expect(got.updatedAt.toUtc(), DateTime.utc(2026, 11, 20), reason: 'its time of change, for newest-wins');
    expect(got.createdAt.toUtc(), DateTime.utc(2026, 11, 20), reason: 'when it was made, as the blob wrote it');
    expect(decodeButtons((await b.buttonBarsDao.getById('host:h1'))!.buttons), [logs]);

    final again = await _service(b, storage, s).gatherAll();
    expect(SyncDataService.contentFingerprint(again, key), SyncDataService.contentFingerprint(blob, key));
    expect(SyncDataService.itemHashes(again, key).keys, containsAll(['button_bars/default', 'button_bars/host:h1']));
  });

  test('both ways: the same bar is one item on each device, and the later change wins', () async {
    await bar(a, 'default', [restart], at: DateTime.utc(2026, 11, 20));
    expect((await _service(b, storage, s).restoreAll(await _service(a, storage, s).gatherAll())).success, isTrue);
    await bar(b, 'default', [restart, logs], at: DateTime.utc(2026, 11, 22));
    expect((await _service(a, storage, s).restoreAll(await _service(b, storage, s).gatherAll())).success, isTrue);
    expect(decodeButtons((await a.buttonBarsDao.getById('default'))!.buttons), [restart, logs]);
    expect((await a.buttonBarsDao.getAll()).length, 1);
  });

  test('a push from a version before bars (no list) deletes none here; an older payload restores whole', () async {
    await bar(b, 'default', [restart]);
    final service = _service(b, storage, s);
    final older = await service.gatherAll()
      ..remove(bars);
    expect((await service.restoreAll(older)).success, isTrue);
    expect([for (final x in await b.buttonBarsDao.getAll()) x.id], ['default']);
    expect((await service.assessStaleReconcile(older)).localOnlyIds.containsKey(bars), isFalse);

    final fromBefore = {
      'schema_version': 22,
      'connections': [
        {'id': 'h1', 'label': 'web', 'host': '10.50.0.10', 'port': 22, 'protocol': 'ssh',
         'createdAt': DateTime.utc(2026).toIso8601String(), 'updatedAt': DateTime.utc(2026).toIso8601String()},
      ],
      'tombstones': <Object?>[],
    };
    final fresh = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(fresh.close);
    expect((await _service(fresh, storage, s).restoreAll(fromBefore)).success, isTrue);
    expect(await fresh.buttonBarsDao.getAll(), isEmpty);
  });

  test('a delete travels as a tombstone; a bar changed after the delete stays', () async {
    await bar(a, 'group:g1', [restart]);
    await bar(a, 'host:h2', [logs]);
    expect((await _service(b, storage, s).restoreAll(await _service(a, storage, s).gatherAll())).success, isTrue);
    await a.buttonBarsDao.deleteBar('group:g1');
    await a.buttonBarsDao.deleteBar('host:h2');
    await bar(b, 'host:h2', [logs, restart], at: DateTime.now().add(const Duration(minutes: 1)));
    final blob = await _service(a, storage, s).gatherAll();
    expect([for (final t in blob['tombstones'] as List) ((t as Map)['entityType'], t['entityId'])],
        containsAll([('button_bars', 'group:g1'), ('button_bars', 'host:h2')]));
    expect((await _service(b, storage, s).restoreAll(blob)).success, isTrue);
    expect({for (final x in await b.buttonBarsDao.getAll()) x.id}, {'host:h2'});
  });

  test('the fingerprint: unchanged for a person with no bar; a change of a bar counts', () async {
    final service = _service(a, storage, s);
    final none = await service.gatherAll();
    expect(none[bars], isEmpty);
    final asBefore = {...none}..remove(bars);
    expect(SyncDataService.contentFingerprint(none, key), SyncDataService.contentFingerprint(asBefore, key),
        reason: 'the update alone pushes nothing');
    await bar(a, 'default', [restart]);
    final withOne = SyncDataService.contentFingerprint(await service.gatherAll(), key);
    expect(withOne, isNot(SyncDataService.contentFingerprint(none, key)));
    await bar(a, 'default', [restart, logs], at: DateTime.utc(2026, 11, 23));
    expect(SyncDataService.contentFingerprint(await service.gatherAll(), key), isNot(withOne));
  });

  test('a bar whose id names nobody, or that is no bar, is skipped; a button that is none is left out', () async {
    final at = DateTime.utc(2026, 11, 20).toIso8601String();
    final blob = {
      'schema_version': 22,
      bars: [
        {'id': 'tab:t1', 'buttons': encodeButtons([restart]), 'createdAt': at, 'updatedAt': at},
        {'id': 'default', 'buttons': 42, 'createdAt': at, 'updatedAt': at},
        {'id': 'host:h1', 'buttons': encodeButtons([restart]), 'createdAt': at, 'updatedAt': at},
        {
          'id': 'group:g1',
          'buttons': jsonEncode({
            'v': 1,
            'buttons': [
              restart.toJson(),
              {'id': 'x', 'label': 'Evil', 'action': {'kind': 'exec', 'cmd': 'rm -rf /'}},
            ],
          }),
          'createdAt': at,
          'updatedAt': at,
        },
        'junk',
      ],
      'tombstones': <Object?>[],
    };
    expect((await _service(b, storage, s).restoreAll(blob)).success, isTrue);
    expect({for (final x in await b.buttonBarsDao.getAll()) x.id}, {'host:h1', 'group:g1'});
    expect(decodeButtons((await b.buttonBarsDao.getById('group:g1'))!.buttons), [restart]);
    // What is kept is what the app writes.
    expect((await b.buttonBarsDao.getById('group:g1'))!.buttons, encodeButtons([restart]));
  });

  test('a backup brings bars back, and they push from the device that has them where the store has none',
      () async {
    await bar(a, 'default', [restart]);
    final whole = await _service(a, storage, s).gatherAll();
    final restored = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(restored.close);
    expect((await _service(restored, storage, s).restoreAll(SyncDataService.withoutStoreCount(whole), asBackup: true))
        .success, isTrue);
    expect(decodeButtons((await restored.buttonBarsDao.getById('default'))!.buttons), [restart]);

    // A pull of a store with no bars (an older version pushed last) counts this device's bar as kept here,
    // so the push that follows sends it back.
    final storeWithout = {...whole}..remove(bars);
    final result = await _service(a, storage, s).restoreAll(storeWithout, merge: SyncMergeBase.noBase);
    expect(result.keptHere, greaterThanOrEqualTo(1));
  });

  test('ButtonBarsCompanion writes a row as a restore would', () async {
    await a.buttonBarsDao.upsertRow(ButtonBarsCompanion(
      id: const Value('default'),
      buttons: Value(encodeButtons([logs])),
      createdAt: Value(DateTime.utc(2026)),
      updatedAt: Value(DateTime.utc(2026, 2)),
    ));
    expect(decodeButtons((await a.buttonBarsDao.getById('default'))!.buttons), [logs]);
  });
}
