import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/local_terminal.dart' show debugLocalTerminalOnThisDevice;
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/features/workspaces/models/workspace_view.dart';
import 'package:zestssh/features/workspaces/state/workspaces_provider.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/pane_tree_provider.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/sync_health_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/connection_health_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/app_theme.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/desktop/desktop_shell.dart';
import 'package:zestssh/ui/widgets/connection_picker_dialog.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import '../../visual/shots_util.dart';
import '../sharing_ui_fakes.dart';

/// The New tab page (5.3, a computer): the + after the session tabs opens it in a tab of its own,
/// its search box taking the keyboard at once. It finds saved hosts, open tabs and workspaces as
/// one types (arrows and Enter pick, Esc closes it, back to the tab before), lists the recent
/// connections and the workspaces, and has New host, Local terminal, Open SFTP and Quick connect
/// (user@host:port read as Quick connect reads it). Not on a touch screen. Hosts are made up.

class _Health extends ConnectionHealthNotifier {}

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoOrchards implements OrchardDatabaseStorage {
  @override
  Future<bool> exists(String orchardId) async => false;

  @override
  Future<AppDatabase> open(String orchardId, String keyHex) async => throw StateError('no team');

  @override
  Future<void> delete(String orchardId) async {}

  @override
  Future<List<String>> list() async => const [];
}

/// The sessions, as the test sets them, and each one started: its host and the user typed.
class _Sessions extends FakeSessions {
  _Sessions(super.ref);

  final started = <({Connection connection, String? user})>[];

  @override
  String startSession(
    Connection connection, {
    bool allowDuplicate = false,
    String? usernameOverride,
    String? initialCommand,
    String? asAccount,
    bool unattended = false,
    Space? space,
  }) {
    started.add((connection: connection, user: usernameOverride));
    final id = 'started-${started.length}';
    show({...state, id: connectedSession(id, connection.label)});
    return id;
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = lookupAppLocalizations(const Locale('en'));
  late ProviderContainer container;
  late _Sessions sessions;
  late String firstTab;

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), (call) async => false);
    // The new host form asks the network's kind.
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
        MockStreamHandler.inline(onListen: (arguments, events) {}));
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), null);
    debugTouchLayout = null;
    debugLocalTerminalOnThisDevice = null;
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> start(WidgetTester tester) async {
    await tester.runAsync(loadShotFonts);
    AppColors.applyTheme(BuiltInThemes.getById('default_dark').colorScheme);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'cursor_blink': false});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final now = DateTime.now();
    await tester.runAsync(() async {
      Future<void> host(String id, String label, String address, {DateTime? last}) => db.into(db.connections).insert(
          ConnectionsCompanion.insert(
              id: id, label: label, host: address, createdAt: now, updatedAt: now, lastConnected: Value(last)));
      await host('h1', 'web-01', 'web-01.example.com', last: now.subtract(const Duration(hours: 1)));
      await host('h2', 'web-02', 'web-02.example.com', last: now.subtract(const Duration(days: 2)));
      await host('h3', 'db-02', 'db-02.example.com', last: now.subtract(const Duration(days: 1)));
      await host('h4', 'cache-03', 'cache-03.example.com');
    });
    tester.view.physicalSize = const Size(2200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseSessionProvider.overrideWith((ref) => DatabaseSessionNotifier()..seed(db)),
      orchardDatabaseStorageProvider.overrideWithValue(_NoOrchards()),
      syncHealthClockProvider.overrideWith((ref) => Stream.value(DateTime(2026, 12, 3, 12))),
      activeSessionsProvider.overrideWith(_Sessions.new),
      connectionHealthProvider.overrideWith((ref) => _Health()),
      isProProvider.overrideWith((ref) => _Pro(true)),
      workspacesProvider.overrideWithValue(const [
        WorkspaceView(
          id: 'w1',
          name: 'Release night',
          tabCount: 1,
          paneCount: 0,
          memberHosts: [],
          lastOpened: null,
          launchShortcutIndex: 0,
          panePreview: [],
        ),
      ]),
    ]);
    addTearDown(container.dispose);
    sessions = container.read(activeSessionsProvider.notifier) as _Sessions;
    final tabs = container.read(workTabsProvider.notifier);
    sessions.show({'s1': connectedSession('s1', 'build-07')});
    firstTab = tabs.tabContaining('s1')!.id;
    tabs.setActiveTab(firstTab);
    container.read(v3ActiveSessionTabProvider.notifier).state = 's1';
    container.read(paneTreeProvider.notifier).initSinglePane('s1');

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: const DesktopShell(),
      ),
    ));
    await settle(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  }

  const page = ValueKey('new-tab-page');
  const search = ValueKey('new-tab-search');

  Future<void> openPage(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('pill-bar-new-tab')));
    await settle(tester);
  }

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(find.byKey(search), text);
    await settle(tester);
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
    await tester.sendKeyEvent(k);
    await settle(tester);
  }

  testWidgets('the + after the tabs opens the New tab page in a tab of its own, its search box taking the keyboard; '
      'Esc closes it, back to the tab before', (tester) async {
    await start(tester);
    await openPage(tester);
    expect(find.byKey(page), findsOneWidget);
    expect(find.byKey(const ValueKey('tab-new-tab')), findsOneWidget, reason: 'a tab of its own in the strip');
    final field = tester.widget<TextField>(find.byKey(search));
    expect(field.focusNode!.hasPrimaryFocus, isTrue, reason: 'typing goes to the search at once');

    await key(tester, LogicalKeyboardKey.escape);
    expect(find.byKey(page), findsNothing);
    expect(find.byKey(const ValueKey('tab-new-tab')), findsNothing);
    expect(container.read(workTabsProvider).activeTabId, firstTab, reason: 'the tab before is in front');
    expect(sessions.started, isEmpty);
    await finish(tester);
  });

  testWidgets('typing finds saved hosts, open tabs and workspaces; arrows and Enter open the one picked', (tester) async {
    await start(tester);
    await openPage(tester);

    await type(tester, 'web');
    expect(find.byKey(const ValueKey('new-tab-host-h1')), findsOneWidget);
    expect(find.byKey(const ValueKey('new-tab-host-h2')), findsOneWidget);
    expect(find.byKey(const ValueKey('new-tab-host-h3')), findsNothing, reason: 'db-02 is not found by "web"');
    expect(find.byKey(const ValueKey('new-tab-host-h4')), findsNothing);

    await type(tester, 'build');
    expect(find.byKey(ValueKey('new-tab-open-tab-$firstTab')), findsOneWidget);
    expect(find.byKey(const ValueKey('new-tab-host-h1')), findsNothing);

    await type(tester, 'release');
    expect(find.byKey(const ValueKey('new-tab-workspace-w1')), findsOneWidget);

    // web-01 then web-02: the arrow down picks web-02, Enter opens it.
    await type(tester, 'web');
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.enter);
    expect(sessions.started.map((s) => s.connection.label), ['web-02']);
    expect(find.byKey(page), findsNothing, reason: 'the host\'s tab takes the page\'s place');

    // An open tab, picked with Enter: that tab in front.
    await openPage(tester);
    container.read(workTabsProvider.notifier).setActiveTab(container.read(workTabsProvider).tabs.last.id);
    await settle(tester);
    await openPage(tester);
    await type(tester, 'build');
    await key(tester, LogicalKeyboardKey.enter);
    expect(container.read(workTabsProvider).activeTabId, firstTab);
    expect(find.byKey(page), findsNothing);
    expect(sessions.started, hasLength(1), reason: 'switching to a tab opens nothing');
    await finish(tester);
  });

  testWidgets('with nothing typed: the recent connections, newest first, and the workspaces; each opens', (tester) async {
    await start(tester);
    await openPage(tester);
    expect(find.byKey(const ValueKey('new-tab-section-recent')), findsOneWidget);
    expect(find.byKey(const ValueKey('new-tab-section-workspaces')), findsOneWidget);
    final recent = [
      for (final id in ['h1', 'h3', 'h2']) tester.getTopLeft(find.byKey(ValueKey('new-tab-host-$id'))).dy,
    ];
    expect(recent, orderedEquals([...recent]..sort()), reason: 'web-01, db-02, web-02: newest first');
    expect(find.byKey(const ValueKey('new-tab-host-h4')), findsNothing, reason: 'never connected');

    await tester.tap(find.byKey(const ValueKey('new-tab-host-h3')));
    await settle(tester);
    expect(sessions.started.map((s) => s.connection.label), ['db-02']);

    await openPage(tester);
    await tester.tap(find.byKey(const ValueKey('new-tab-workspace-w1')));
    await settle(tester);
    expect(container.read(lastLaunchedWorkspaceIdProvider), 'w1');
    expect(find.byKey(page), findsNothing);
    await finish(tester);
  });

  testWidgets('quick actions: Local terminal, Open SFTP and New host in one row of equal height; a user@host:port '
      'typed in the search connects', (tester) async {
    debugLocalTerminalOnThisDevice = true;
    await start(tester);

    await openPage(tester);
    // Three, side by side and equally high (5.5.4: a wrap of four of uneven
    // heights, Quick connect asking for an address the search box reads).
    final cards = [
      for (final k in ['new-tab-action-new-host', 'new-tab-action-local-terminal', 'new-tab-action-sftp'])
        tester.getRect(find.byKey(ValueKey(k))),
    ];
    expect(cards.map((r) => r.height).toSet(), hasLength(1), reason: 'equal heights');
    expect(cards.map((r) => r.width.round()).toSet(), hasLength(1), reason: 'equal widths');
    expect(cards.map((r) => r.top).toSet(), hasLength(1), reason: 'one row');
    expect(find.byKey(const ValueKey('new-tab-action-quick-connect')), findsNothing);
    expect(find.text(en.desktopQuickConnect), findsNothing);
    await tester.tap(find.byKey(const ValueKey('new-tab-action-local-terminal')));
    await settle(tester);
    expect(sessions.started.single.connection.protocol, 'localShell');
    expect(find.byKey(page), findsNothing);

    await openPage(tester);
    await tester.tap(find.byKey(const ValueKey('new-tab-action-sftp')));
    await settle(tester);
    expect(find.byType(ConnectionPickerDialog), findsOneWidget, reason: 'the host to open SFTP on is asked');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);

    await openPage(tester);
    await tester.tap(find.byKey(const ValueKey('new-tab-action-new-host')));
    await settle(tester);
    expect(find.text(en.hostsNewHost), findsWidgets, reason: 'the new host form');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);

    // An address typed in the search box: the box's Connect chip, with
    // Enter on it as Enter connects.
    await openPage(tester);
    await type(tester, 'deploy@web-09.example.com:2222');
    expect(find.byKey(const ValueKey('new-tab-connect-chip')), findsOneWidget);
    expect(find.byKey(const ValueKey('new-tab-connect-enter')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('new-tab-connect-chip')));
    await settle(tester);
    final quick = sessions.started.last;
    expect(quick.connection.host, 'web-09.example.com');
    expect(quick.connection.port, 2222);
    expect(quick.user, 'deploy');

    // Its row, picked with Enter.
    await openPage(tester);
    await type(tester, 'ops@10.50.0.5:2200');
    expect(find.byKey(const ValueKey('new-tab-direct-connect')), findsOneWidget);
    await key(tester, LogicalKeyboardKey.enter);
    final typed = sessions.started.last;
    expect((typed.connection.host, typed.connection.port, typed.user), ('10.50.0.5', 2200, 'ops'));

    // A plain word is no address: no chip.
    await openPage(tester);
    await type(tester, 'web');
    expect(find.byKey(const ValueKey('new-tab-connect-chip')), findsNothing);
    await finish(tester);
  });

  testWidgets('Ctrl+Enter in the search box opens the host picked beside the panes of the tab in front',
      (tester) async {
    await start(tester);
    await openPage(tester);
    await type(tester, 'web-02');
    expect(tester.widget<TextField>(find.byKey(search)).focusNode!.hasPrimaryFocus, isTrue);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    expect(sessions.started.map((s) => s.connection.label), ['web-02']);
    final started = 'started-1';
    expect(container.read(workTabsProvider.notifier).tabContaining(started)?.id, firstTab,
        reason: 'beside build-07, in its tab (it opened a tab of its own)');
    expect(find.byKey(page), findsNothing);
    await finish(tester);
  });

  testWidgets('a row picked keeps its content where it was: its border is always there', (tester) async {
    await start(tester);
    await openPage(tester);
    // "l": the open tab build-07 (picked, first), the hosts, and the
    // workspace Release night last.
    await type(tester, 'l');
    final workspace = find.byKey(const ValueKey('new-tab-workspace-w1'));
    final name = find.descendant(of: workspace, matching: find.text('Release night'));
    expect(name, findsOneWidget);
    final before = tester.getTopLeft(name);
    // Up from the first goes round to the last: the workspace.
    await key(tester, LogicalKeyboardKey.arrowUp);
    final box = tester.widget<Container>(find.descendant(of: workspace, matching: find.byType(Container)).first);
    expect((box.decoration! as BoxDecoration).color, isNot(Colors.transparent), reason: 'the workspace is picked now');
    // (A border that came with the pick moved it a pixel right and down.)
    expect(tester.getTopLeft(name), before, reason: 'picking it moves nothing');
    await finish(tester);
  });

  testWidgets('a touch screen keeps its strip\'s Quick connect: no New tab page', (tester) async {
    debugTouchLayout = true;
    await start(tester);
    expect(find.byKey(const ValueKey('pill-bar-new-tab')), findsNothing);
    expect(find.byKey(page), findsNothing);
    await finish(tester);
  });

  // 5.5.4 (review item 8): said by its hint alone, the search box had no
  // name once something was typed in it.
  testWidgets('the search box is said by its name, also with words typed in it', (tester) async {
    final handle = tester.ensureSemantics();
    await start(tester);
    await openPage(tester);
    await type(tester, 'web');
    expect(tester.getSemantics(find.byKey(search)).label.split('\n'), contains(en.commonSearch));
    handle.dispose();
    await finish(tester);
  });
}
