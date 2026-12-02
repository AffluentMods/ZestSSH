// The tab menu's "Detach to new window" (it came back with terminal windows
// of their own): offered for a tab of terminals, and not for a remote screen
// (which has a window of its own), files only, or a tab with the SFTP dock;
// with a window open, "Move to window 2" beside it. It was taken out while
// it was always disabled; choosing it now moves the tab.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/terminal_windows/terminal_windows.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/pane_tree.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/sync_health_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/ui/screens/desktop/widgets/pill_bar.dart';

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  void set(Map<String, SessionState> s) => state = s;
}

SessionState _state(String label) => SessionState(
      status: SessionStatus.connected,
      connectionId: 'c-$label',
      connectionLabel: label,
      host: '10.50.0.5',
      port: 22,
      username: 'deploy',
    );

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  tearDown(() => TerminalWindows.instance.windows.value = const []);

  Future<(Map<String, String>, List<(String, String)>)> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1800, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      syncHealthClockProvider.overrideWith((ref) => const Stream<DateTime>.empty()),
      activeSessionsProvider.overrideWith((ref) => _Sessions(ref)
        ..set({
          's1': _state('web-01'),
          's2': _state('Design PC'),
          's3': _state('backups'),
          's4': _state('db-01'),
          's5': _state('db-01'),
        })),
      screenSessionsProvider.overrideWith((ref) => {'s2'}),
      filesOnlySessionsProvider.overrideWith((ref) => {'s3'}),
    ]);
    addTearDown(container.dispose);
    final tabs = container.read(workTabsProvider.notifier);
    final ids = {
      'web-01': tabs.createTab('s1'),
      'Design PC': tabs.createTab('s2'),
      'backups': tabs.createTab('s3'),
      'db-01': tabs.createTab('s4'),
    };
    // db-01's tab has the SFTP dock open.
    tabs.replaceTabTree(
        ids['db-01']!,
        PaneSplit(
            first: PaneLeaf.single(sessionId: 's4'),
            second: PaneLeaf(sessionIds: const ['s5'], type: 'sftp'),
            axis: Axis.horizontal));
    final actions = <(String, String)>[];
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: PillBar(
              activeNav: NavSection.hosts,
              activeSessionId: ids['web-01'],
              sessions: [for (final e in ids.entries) MapEntry(e.value, _state(e.key))],
              onNavChanged: (_) {},
              onSessionSelected: (_) {},
              onSessionClosed: (_) {},
              onNewSession: () {},
              onCommandPalette: () {},
              onHelp: () {},
              onTabAction: (tab, action) => actions.add((tab, action)),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
    return (ids, actions);
  }

  Future<void> openMenu(WidgetTester tester, String label) async {
    await tester.tap(find.text(label), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    expect(find.text(l10n.pillSaveLayoutAsWorkspace), findsOneWidget, reason: 'the menu is open');
  }

  Future<void> closeMenu(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
  }

  testWidgets('a tab of terminals offers Detach to new window, and choosing it moves the tab', (tester) async {
    final (ids, actions) = await pump(tester);
    await openMenu(tester, 'web-01');
    expect(find.text(l10n.pillDetachToNewWindow), findsOneWidget);
    await tester.tap(find.text(l10n.pillDetachToNewWindow));
    await tester.pumpAndSettle();
    expect(actions, [(ids['web-01'], 'detach')]);
  });

  testWidgets('a remote screen, files only and a tab with the SFTP dock stay in the main window', (tester) async {
    await pump(tester);
    for (final label in ['Design PC', 'backups', 'db-01']) {
      await openMenu(tester, label);
      expect(find.text(l10n.pillDetachToNewWindow), findsNothing, reason: label);
      await closeMenu(tester);
    }
  });

  testWidgets('with a window open, the tab can go to it', (tester) async {
    TerminalWindows.instance.windows.value = const [(id: 5, number: 2)];
    final (ids, actions) = await pump(tester);
    await openMenu(tester, 'web-01');
    expect(find.text(l10n.termWindowMoveToNumbered(2)), findsOneWidget);
    await tester.tap(find.text(l10n.termWindowMoveToNumbered(2)));
    await tester.pumpAndSettle();
    expect(actions, [(ids['web-01'], 'moveTo:5')]);
  });
}
