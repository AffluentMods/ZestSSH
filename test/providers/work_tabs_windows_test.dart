// The main window's tabs and the terminal windows: a tab taken out of the
// strip leaves its sessions running and the tab in front where it was; it
// comes back whole, in front, without a session that ended meanwhile; and a
// session shown in a window gets no second tab here when its host is
// opened again (two terminals drawing one session fight over its size).
import 'package:flutter/painting.dart' show Axis;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/models/pane_tree.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  void set(Map<String, SessionState> s) => state = s;
}

SessionState _s(String label) =>
    SessionState(status: SessionStatus.connected, connectionId: 'c-$label', connectionLabel: label);

void main() {
  late ProviderContainer c;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      activeSessionsProvider.overrideWith(_Sessions.new),
    ]);
    // Read first, so that it hears the sessions come.
    c.read(workTabsProvider);
  });

  tearDown(() => c.dispose());

  _Sessions sessions() => c.read(activeSessionsProvider.notifier) as _Sessions;

  test('a tab taken out keeps its sessions, and the one in front stays in front', () {
    sessions().set({'a': _s('web-01'), 'b': _s('db-01'), 'c': _s('api-01')});
    final tabs = c.read(workTabsProvider.notifier);
    final ta = tabs.tabContaining('a')!.id;
    final tc = tabs.tabContaining('c')!.id;
    tabs.setActiveTab(tc);
    final taken = tabs.takeTab(tc, thenActive: ta)!;
    expect(taken.sessionIds, ['c']);
    expect(c.read(workTabsProvider).tabs.map((t) => t.id), isNot(contains(tc)));
    expect(c.read(workTabsProvider).activeTabId, ta);
    expect(c.read(activeSessionsProvider).keys, containsAll(['a', 'b', 'c']), reason: 'no session ends');
    expect(tabs.takeTab('nope'), isNull);
  });

  test('a tab comes back whole and in front, without a session that ended meanwhile', () {
    sessions().set({'a': _s('web-01'), 'b': _s('db-01'), 'c': _s('api-01')});
    final tabs = c.read(workTabsProvider.notifier);
    final tb = tabs.tabContaining('b')!;
    final tc = tabs.tabContaining('c')!;
    tabs.takeTab(tb.id);
    tabs.takeTab(tc.id);
    final split = tb.copyWith(
        paneTree: PaneSplit(first: PaneLeaf.single(sessionId: 'b'), second: PaneLeaf.single(sessionId: 'c'), axis: Axis.horizontal));
    tabs.returnTab(split);
    var state = c.read(workTabsProvider);
    expect(state.activeTabId, tb.id);
    expect(state.activeTab!.sessionIds, ['b', 'c']);
    // Out again; 'c' ends while it is away: the tab comes back with 'b' alone.
    final again = tabs.takeTab(tb.id)!;
    sessions().set({'a': _s('web-01'), 'b': _s('db-01')});
    tabs.returnTab(again);
    state = c.read(workTabsProvider);
    expect(state.activeTab!.sessionIds, ['b']);
    expect(state.activeTab!.paneTree, isA<PaneLeaf>());
    // A tab with nothing left does not come back.
    final gone = tabs.takeTab(tb.id)!;
    sessions().set({'a': _s('web-01')});
    tabs.returnTab(gone);
    expect(c.read(workTabsProvider).tabs.map((t) => t.sessionIds), [
      ['a'],
    ]);
  });

  test('a session shown in a window gets no tab here when its host is opened again', () {
    sessions().set({'a': _s('web-01'), 'b': _s('db-01')});
    final tabs = c.read(workTabsProvider.notifier);
    final tb = tabs.tabContaining('b')!;
    tabs.takeTab(tb.id);
    c.read(detachedSessionsProvider.notifier).detach('b');
    tabs.onSessionCreated('b');
    expect(tabs.tabContaining('b'), isNull);
    expect(c.read(workTabsProvider).tabs, hasLength(1));
    // Back from its window, it is the main window's again.
    c.read(detachedSessionsProvider.notifier).reattach('b');
    tabs.onSessionCreated('b');
    expect(tabs.tabContaining('b'), isNotNull);
  });
}
