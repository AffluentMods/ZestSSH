import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/models/pane_tree.dart';
import 'package:zestssh/models/saved_tab_group.dart';
import 'package:zestssh/models/work_tab.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/local_state_store.dart';
import 'package:zestssh/services/session_persistence_service.dart';
import 'package:zestssh/ui/screens/desktop/app_closing.dart';

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  void set(Map<String, SessionState> s) => state = s;
}

/// The tabs kept for the next start hold the tabs shown in terminal windows
/// of their own, each with its window's number. They are in no tab strip of
/// the main window, so they were lost at every close: their sessions ended
/// with the app, and no tab of them came back. Made-up hosts.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets('a tab in a window of its own is kept with its window\'s number, after the main window\'s tabs',
      (tester) async {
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
    SessionState open(String connectionId, String label) =>
        SessionState(status: SessionStatus.connected, connectionId: connectionId, connectionLabel: label);
    // (Read first, so that it hears the session come and gives it a tab.)
    ref.read(workTabsProvider);
    final sessions = {
      's-a': open('c-a', 'web-01'),
      's-b': open('c-b', 'db-01'),
      's-c': open('c-c', 'db-02'),
      's-d': open('c-d', 'api-01'),
    };
    (ref.read(activeSessionsProvider.notifier) as _Sessions).set({'s-a': sessions['s-a']!});
    expect(ref.read(workTabsProvider).tabs, hasLength(1), reason: 'the main window\'s one tab');

    final split = WorkTab(
      customName: 'databases',
      paneTree: PaneSplit(
        first: PaneLeaf.single(sessionId: 's-b'),
        second: PaneLeaf.single(sessionId: 's-c'),
        axis: Axis.horizontal,
      ),
    );
    final single = WorkTab(paneTree: PaneLeaf.single(sessionId: 's-d'));
    await tester.runAsync(() => saveOpenTabs(ref, sessions, inWindows: [
          (number: 2, tab: split),
          (number: 2, tab: single),
          (number: 3, tab: WorkTab(paneTree: PaneLeaf.single(sessionId: 's-gone'))),
        ]));

    final kept = await tester.runAsync(() => SessionPersistenceService(prefs, store).loadTabSnapshots());
    List<String> hosts(TabSnapshot t) => [for (final l in t.paneTreeOfConnIds.allLeaves) ...l.sessionIds];
    expect(kept!.tabs.map((t) => (t.window, hosts(t).join(','), t.customName)), [
      (null, 'c-a', null),
      (2, 'c-b,c-c', 'databases'),
      (2, 'c-d', null),
    ], reason: 'a split whole, with its name; a tab whose session has gone is not kept');
    expect(kept.activeTabIndex, 0, reason: 'the tab in front is the main window\'s');

    // With no window open, what is kept is the main window's tabs, as before.
    await tester.runAsync(() => saveOpenTabs(ref, sessions));
    final plain = await tester.runAsync(() => SessionPersistenceService(prefs, store).loadTabSnapshots());
    expect(plain!.tabs.map((t) => t.window), [null]);
  });

  test('a kept tab says its window as it is written and read; what is no window\'s number is the main window', () {
    final tab = TabSnapshot(paneTreeOfConnIds: PaneLeaf.single(sessionId: 'c-a'), window: 3);
    expect(tab.toJson()['window'], 3);
    expect(TabSnapshot.fromJson(tab.toJson())!.window, 3);
    final main = TabSnapshot(paneTreeOfConnIds: PaneLeaf.single(sessionId: 'c-a'));
    expect(main.toJson().containsKey('window'), isFalse, reason: 'a main window\'s tab is written as it always was');
    for (final junk in <Object?>[0, 1, -4, 1000000, '2', 2.5, null]) {
      expect(TabSnapshot.fromJson({...main.toJson(), 'window': junk})!.window, isNull, reason: '$junk');
    }
  });

  test('a tab that loses a host the person would not reopen keeps its window', () {
    final tabs = [
      TabSnapshot(
        paneTreeOfConnIds: PaneSplit(
          first: PaneLeaf.single(sessionId: 'c-telnet'),
          second: PaneLeaf.single(sessionId: 'c-ssh'),
          axis: Axis.horizontal,
        ),
        window: 2,
      ),
    ];
    final back = tabsWithoutHosts(tabs, {'c-telnet'});
    expect(back.tabs.single.window, 2);
    expect(back.tabs.single.paneTreeOfConnIds.allLeaves.single.sessionIds, ['c-ssh']);
  });
}
