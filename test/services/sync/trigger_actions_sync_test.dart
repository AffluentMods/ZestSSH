import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/highlights/highlight_sets.dart';
import 'package:zestssh/features/highlights/highlight_style.dart';
import 'package:zestssh/features/triggers/trigger_action.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

/// Triggers that act and richer highlighting (5.0) in the Tree's sync, payload version 22 still:
/// - what an alert does when it matches and how its highlight draws travel on the alert, only where it
///   has them: an alert that never had them travels exactly as before (and a person with none keeps
///   the fingerprint they had); a blob without them (a version before them) changes nothing of them
///   here; one taken away travels as an empty value; what is no action is kept as none.
/// - highlight sets travel in a list of their own, `highlight_sets`, which a version before them
///   never reads, as button bars do: newest wins, deletes as tombstones, what is no rule left out.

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
  const sets = SyncDataService.highlightSetsKey;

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

  const pager = TriggerAct(action: ZestAction.text(' '), cooldownMs: 1000, perMinute: 60);
  const bold = TriggerHighlightStyle(foreground: 0xFFEF4444, bold: true, noBackground: true);

  Future<void> alert(AppDatabase db, String id, {String? action, String? style, DateTime? at}) =>
      db.terminalTriggersDao.upsert(TerminalTriggersCompanion.insert(
        id: id,
        name: 'Pager',
        pattern: '--More--',
        highlight: const Value(true),
        triggerAction: Value(action),
        highlightStyle: Value(style),
        createdAt: DateTime.utc(2026, 11, 20),
        updatedAt: Value(at ?? DateTime.utc(2026, 11, 20)),
      ));

  group('What an alert does, and how it draws', () {
    test('travel on the alert where it has them, and come back as they were', () async {
      await alert(a, 't1', action: pager.encode(), style: bold.encode());
      final blob = await _service(a, storage, s).gatherAll();
      expect(blob['schema_version'] ?? SyncDataService.supportedSchemaVersion, 22);
      // Beside the row, never in it: a version before them hashes a row whole.
      final sent = (blob['terminal_triggers'] as List).single as Map;
      expect([sent.containsKey('triggerAction'), sent.containsKey('highlightStyle')], [false, false]);
      expect((blob[SyncDataService.rowExtrasKey] as Map)['terminal_triggers'], {
        't1': {'highlightStyle': bold.encode(), 'triggerAction': pager.encode()},
      });
      final row = (SyncDataService.withRowExtrasJoined(blob)['terminal_triggers'] as List).single as Map;
      expect(row['triggerAction'], pager.encode());
      expect(row['highlightStyle'], bold.encode());

      expect((await _service(b, storage, s).restoreAll(blob)).success, isTrue);
      final got = (await b.terminalTriggersDao.getById('t1'))!;
      expect(TriggerAct.decode(got.triggerAction), pager);
      expect(TriggerHighlightStyle.decode(got.highlightStyle), bold);
      final again = await _service(b, storage, s).gatherAll();
      expect(SyncDataService.contentFingerprint(again, key), SyncDataService.contentFingerprint(blob, key));
    });

    test('an alert that never had them travels exactly as before them', () async {
      await alert(a, 't1');
      final blob = await _service(a, storage, s).gatherAll();
      final row = (blob['terminal_triggers'] as List).single as Map;
      expect(row.containsKey('triggerAction'), isFalse);
      expect(row.containsKey('highlightStyle'), isFalse);
    });

    test('a blob without them (a version before them) changes nothing of them here', () async {
      await alert(b, 't1', action: pager.encode(), style: bold.encode(), at: DateTime.utc(2026, 11, 20));
      // An older device edited the alert (later), and sends it without the two fields.
      await alert(a, 't1', at: DateTime.utc(2026, 11, 22));
      final older = await _service(a, storage, s).gatherAll();
      expect(((older['terminal_triggers'] as List).single as Map).containsKey('triggerAction'), isFalse);
      expect((await _service(b, storage, s).restoreAll(older)).success, isTrue);
      final got = (await b.terminalTriggersDao.getById('t1'))!;
      expect(TriggerAct.decode(got.triggerAction), pager);
      expect(TriggerHighlightStyle.decode(got.highlightStyle), bold);
    });

    test('taken away travels as an empty value; what is no action is kept as none', () async {
      await alert(b, 't1', action: pager.encode(), at: DateTime.utc(2026, 11, 20));
      await alert(a, 't1', action: TriggerAct.toKeep(TriggerAct.none, pager.encode()), at: DateTime.utc(2026, 11, 22));
      expect((await _service(b, storage, s).restoreAll(await _service(a, storage, s).gatherAll())).success, isTrue);
      expect(TriggerAct.decode((await b.terminalTriggersDao.getById('t1'))!.triggerAction), TriggerAct.none);

      final blob = await _service(a, storage, s).gatherAll();
      final row = Map<String, dynamic>.from((blob['terminal_triggers'] as List).single as Map)
        ..['triggerAction'] = '{"v":1,"action":{"kind":"app","action":"closeTab"}}'
        ..['updatedAt'] = DateTime.utc(2026, 11, 23).toIso8601String();
      blob['terminal_triggers'] = [row];
      expect((await _service(b, storage, s).restoreAll(blob)).success, isTrue);
      expect(TriggerAct.decode((await b.terminalTriggersDao.getById('t1'))!.triggerAction), TriggerAct.none,
          reason: "an app action is no alert's action");
    });
  });

  group('Highlight sets', () {
    const errors = HighlightRule(
      pattern: r'\berror\b',
      look: HighlightLook(foreground: 0xFFEF4444, bold: true),
    );
    const prompt = HighlightRule(
      pattern: r'#\s*$',
      caseSensitive: true,
      look: HighlightLook(background: 0xFF3B82F6, reverse: true),
    );

    Future<void> set(AppDatabase db, String id, List<HighlightRule> rules, Set<String> scopes, {DateTime? at}) =>
        db.highlightSetsDao.put(id,
            name: 'Network gear',
            rules: encodeHighlightRules(rules),
            scopes: encodeHighlightScopes(scopes),
            at: at ?? DateTime.utc(2026, 11, 20));

    test('go out in their own list and come back as they were; the round trip pushes nothing', () async {
      await set(a, 's1', [errors, prompt], {'host:h1', 'group:g1'});
      final blob = await _service(a, storage, s).gatherAll();
      expect(sets, 'highlight_sets');
      expect([for (final e in blob[sets] as List) (e as Map)['id']], ['s1']);
      expect((await _service(b, storage, s).restoreAll(blob)).success, isTrue);
      final got = (await b.highlightSetsDao.getById('s1'))!;
      expect(decodeHighlightRules(got.rules), [errors, prompt]);
      expect(decodeHighlightScopes(got.scopes), {'host:h1', 'group:g1'});
      expect(got.updatedAt.toUtc(), DateTime.utc(2026, 11, 20));
      final again = await _service(b, storage, s).gatherAll();
      expect(SyncDataService.contentFingerprint(again, key), SyncDataService.contentFingerprint(blob, key));
      expect(SyncDataService.itemHashes(again, key).keys, contains('highlight_sets/s1'));
    });

    test('the fingerprint is unchanged for a person with no set', () async {
      final none = await _service(a, storage, s).gatherAll();
      expect(none[sets], isEmpty);
      expect(SyncDataService.contentFingerprint(none, key),
          SyncDataService.contentFingerprint({...none}..remove(sets), key));
    });

    test('a push from a version before them deletes none; a delete travels as a tombstone', () async {
      await set(b, 's1', [errors], {'host:h1'});
      final service = _service(b, storage, s);
      final older = await service.gatherAll()
        ..remove(sets);
      expect((await service.restoreAll(older)).success, isTrue);
      expect(await b.highlightSetsDao.getById('s1'), isNotNull);

      await set(a, 's2', [errors], {'host:h2'});
      expect((await _service(b, storage, s).restoreAll(await _service(a, storage, s).gatherAll())).success, isTrue);
      await a.highlightSetsDao.deleteSet('s2');
      expect((await _service(b, storage, s).restoreAll(await _service(a, storage, s).gatherAll())).success, isTrue);
      expect(await b.highlightSetsDao.getById('s2'), isNull);
    });

    test('what is no rule, no scope or no set is left out, the rest restored', () async {
      final at = DateTime.utc(2026, 11, 20).toIso8601String();
      final blob = {
        'schema_version': 22,
        sets: [
          {
            'id': 's1',
            'name': 'Mixed',
            'rules': '{"v":1,"rules":[{"pattern":"x"},{"pattern":"err","fg":4293870660},"junk"]}',
            'scopes': '["host:h1","tab:t1","group:","group:g1"]',
            'createdAt': at,
            'updatedAt': at,
          },
          {'id': 's2', 'name': '', 'rules': '{"v":1,"rules":[]}', 'createdAt': at, 'updatedAt': at},
          {'id': 's3', 'name': 'No rules', 'rules': 42, 'createdAt': at, 'updatedAt': at},
          'junk',
        ],
        'tombstones': <Object?>[],
      };
      expect((await _service(b, storage, s).restoreAll(blob)).success, isTrue);
      expect([for (final x in await b.highlightSetsDao.getAll()) x.id], ['s1']);
      final got = (await b.highlightSetsDao.getById('s1'))!;
      expect(decodeHighlightRules(got.rules),
          [const HighlightRule(pattern: 'err', look: HighlightLook(foreground: 0xFFEF4444))]);
      expect(decodeHighlightScopes(got.scopes), {'host:h1', 'group:g1'});
    });
  });
}
