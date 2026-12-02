import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/models/pane_tree.dart';
import 'package:zestssh/models/saved_tab_group.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/local_state_store.dart';
import 'package:zestssh/services/session_persistence_service.dart';
import 'package:zestssh/ui/screens/desktop/app_closing.dart';

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  final accounts = <String, String>{};

  void set(Map<String, SessionState> s) => state = s;

  @override
  String? accountOf(String sessionId) => accounts[sessionId];
}

/// The open tabs kept for the next start, and how they open again. The tab
/// in front was kept by its place among all tabs, though tabs that are not
/// kept (a session still connecting) move the others up; a session signed
/// in as another of its host's accounts came back as the host's own; and
/// one tab whose hosts were all gone (or that held an empty place) stopped
/// every tab after it from opening. Made-up hosts.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets('the tab in front and each session\'s account are kept', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final store = LocalStateStore(db);
    late WidgetRef ref;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        databaseProvider.overrideWithValue(db),
        localStateStoreProvider.overrideWithValue(store),
        activeSessionsProvider.overrideWith(_Sessions.new),
      ],
      child: Consumer(builder: (context, r, _) {
        ref = r;
        return const SizedBox();
      }),
    ));
    SessionState session(String connectionId, String label, {SessionStatus status = SessionStatus.connected}) =>
        SessionState(status: status, connectionId: connectionId, connectionLabel: label);
    final sessions = {
      's-a': session('c-a', 'web-01', status: SessionStatus.connecting),
      's-b': session('c-b', 'db-01'),
      's-c': session('c-b', 'db-01'),
    };
    final notifier = ref.read(activeSessionsProvider.notifier) as _Sessions;
    notifier.accounts['s-c'] = 'read-only';
    ref.read(workTabsProvider);
    notifier.set(sessions);
    final tabs = ref.read(workTabsProvider.notifier);
    tabs.clearAllTabs();
    final first = tabs.createTab('s-a');
    final second = tabs.createTab('s-b');
    tabs.replaceTabTree(second, PaneLeaf(id: 'l-db', sessionIds: ['s-b', 's-c']));
    tabs.setActiveTab(second);
    expect(ref.read(workTabsProvider).tabs.map((t) => t.id), [first, second]);

    await tester.runAsync(() => saveOpenTabs(ref, sessions, inWindows: const []));
    final kept = (await tester.runAsync(() => SessionPersistenceService(prefs, store).loadTabSnapshots()))!;
    expect(kept.tabs, hasLength(1), reason: 'the tab still connecting is not kept');
    expect(kept.activeTabIndex, 0, reason: 'the tab in front, by its place among the tabs kept');
    final launches = kept.tabs.single.launches['l-db']!;
    expect([for (final l in launches) (l.host, l.account)], [('c-b', null), ('c-b', 'read-only')]);
  });

  group('opening the kept tabs', () {
    final at = DateTime(2026, 10, 1);
    late AppDatabase db;
    final hosts = <String, Connection>{};
    setUpAll(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      var n = 2;
      for (final id in ['c-web', 'c-db', 'c-a', 'c-b', 'c-c', 'c-d']) {
        await db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: id, label: id, host: '192.168.10.${n++}', createdAt: at, updatedAt: at));
        hosts[id] = (await (db.select(db.connections)..where((t) => t.id.equals(id))).getSingle());
      }
    });
    tearDownAll(() => db.close());

    Future<({List<({int index, PaneNode tree})> tabs, bool limitReached})> open(
      List<TabSnapshot> snaps, {
      Set<String> gone = const {},
      int limit = 100,
      List<(String, String?)>? started,
    }) {
      var n = 0;
      return openKeptTabs(
        snaps,
        hostOf: (id) async => gone.contains(id) ? null : hosts[id],
        start: (conn, launch) {
          if (n >= limit) return null;
          started?.add((conn.id, launch?.account));
          return 's-${++n}';
        },
      );
    }

    test('a tab whose hosts are all gone is left out, and the tabs after it open', () async {
      final result = await open([
        TabSnapshot(paneTreeOfConnIds: PaneLeaf.single(sessionId: 'c-gone')),
        TabSnapshot(paneTreeOfConnIds: PaneLeaf.single(sessionId: 'c-web')),
      ], gone: {'c-gone'});
      expect(result.limitReached, isFalse);
      expect([for (final t in result.tabs) t.index], [1]);
    });

    test('a gone host leaves its pane, its split giving the room to the other side', () async {
      final result = await open([
        TabSnapshot(
          paneTreeOfConnIds: PaneSplit(
            first: PaneLeaf.single(sessionId: 'c-gone'),
            second: PaneLeaf.single(sessionId: 'c-web'),
            axis: Axis.horizontal,
          ),
        ),
      ], gone: {'c-gone'});
      expect(result.tabs.single.tree, isA<PaneLeaf>());
      expect((result.tabs.single.tree as PaneLeaf).sessionIds, ['s-1']);
    });

    test('an empty place stays, and the tabs after it open', () async {
      final result = await open([
        TabSnapshot(
          paneTreeOfConnIds: PaneSplit(
            first: PaneLeaf.placeholder(),
            second: PaneLeaf.single(sessionId: 'c-web'),
            axis: Axis.horizontal,
          ),
        ),
        TabSnapshot(paneTreeOfConnIds: PaneLeaf.placeholder()),
        TabSnapshot(paneTreeOfConnIds: PaneLeaf.single(sessionId: 'c-db')),
      ]);
      expect([for (final t in result.tabs) t.index], [0, 2], reason: 'a tab of empty places alone is not opened');
      expect([for (final l in result.tabs.first.tree.allLeaves) l.isPlaceholder], [true, false]);
    });

    test('each session opens with the account it was kept with', () async {
      final started = <(String, String?)>[];
      await open([
        TabSnapshot(
          paneTreeOfConnIds: PaneLeaf(id: 'l-db', sessionIds: ['c-db', 'c-db']),
          launches: {
            'l-db': [const SessionLaunch(host: 'c-db'), const SessionLaunch(host: 'c-db', account: 'read-only')],
          },
        ),
      ], started: started);
      expect(started, [('c-db', null), ('c-db', 'read-only')]);
    });

    test('at the plan\'s session limit nothing more starts, and what opened stays', () async {
      final result = await open([
        TabSnapshot(paneTreeOfConnIds: PaneLeaf(sessionIds: ['c-a', 'c-b', 'c-c'])),
        TabSnapshot(paneTreeOfConnIds: PaneLeaf.single(sessionId: 'c-d')),
      ], limit: 2);
      expect(result.limitReached, isTrue);
      expect(result.tabs, hasLength(1));
      expect(result.tabs.single.tree.allLeaves.single.sessionIds, ['s-1', 's-2']);
    });
  });
}
