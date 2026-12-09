import 'dart:async';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/ai/widgets/ai_panel.dart' show AiDock, aiPanelOpenProvider;
import 'package:zestssh/features/mcp/mcp_protocol.dart' show McpCaller, kInAppAiName;
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/widgets/mcp_dialogs.dart' show answerMcpRequests;
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/features/shortcuts/default_bindings.dart';
import 'package:zestssh/features/shortcuts/shortcut_action.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/help_dock_provider.dart';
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
import 'package:zestssh/ui/screens/desktop/focus_mode.dart';
import 'package:zestssh/ui/screens/desktop/widgets/desktop_terminal_area.dart';
import 'package:zestssh/ui/screens/desktop/widgets/help_dock.dart';
import 'package:zestssh/ui/screens/desktop/widgets/host_slide_out_panel.dart';
import 'package:zestssh/ui/screens/desktop/widgets/inspector_panel.dart';
import 'package:zestssh/ui/screens/desktop/widgets/narrow_sidebar.dart';
import 'package:zestssh/ui/screens/desktop/widgets/sftp_dock.dart';

import '../../visual/shots_util.dart';
import '../sharing_ui_fakes.dart';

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

class _McpHost extends ConsumerWidget {
  const _McpHost({required this.navigatorKey, required this.child});

  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    answerMcpRequests(ref, () => navigatorKey.currentContext);
    return child;
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), (call) async => false);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), null);
  });

  test('Shift+F11 is the default shortcut with no collisions, and focus mode is ephemeral', () async {
    final binding = defaultShortcutBindings[ShortcutAction.toggleFocusMode];
    expect(binding, isNotNull);
    expect(binding!.keyId, LogicalKeyboardKey.f11.keyId);
    expect(binding.shift, isTrue);
    expect(binding.ctrl, isFalse);
    expect(binding.alt, isFalse);
    expect(binding.meta, isFalse);

    // No other default shortcut shares Shift+F11.
    final others = defaultShortcutBindings.entries
        .where((e) => e.key != ShortcutAction.toggleFocusMode && e.value == binding)
        .toList();
    expect(others, isEmpty);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    addTearDown(container.dispose);
    expect(container.read(focusModeProvider), isFalse);
    container.read(focusModeProvider.notifier).state = true;
    expect(prefs.getKeys(), isEmpty, reason: 'focus mode is never persisted');
  });

  testWidgets(
      'Shift+F11 unmounts side panels and AI dock so MCP questions show a dialog, restores them, and sidebar switch exits',
      (tester) async {
    await tester.runAsync(loadShotFonts);
    AppColors.applyTheme(BuiltInThemes.getById('default_dark').colorScheme);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'cursor_blink': false, 'desktop_host_panel_visible': true});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    tester.view.physicalSize = const Size(2200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final navKey = GlobalKey<NavigatorState>();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseSessionProvider.overrideWith((ref) => DatabaseSessionNotifier()..seed(db)),
      orchardDatabaseStorageProvider.overrideWithValue(_NoOrchards()),
      syncHealthClockProvider.overrideWith((ref) => Stream.value(DateTime(2026, 12, 3, 12))),
      activeSessionsProvider.overrideWith(FakeSessions.new),
      connectionHealthProvider.overrideWith((ref) => _Health()),
      isProProvider.overrideWith((ref) => _Pro(true)),
    ]);
    addTearDown(container.dispose);

    final sessions = container.read(activeSessionsProvider.notifier) as FakeSessions;
    final tabs = container.read(workTabsProvider.notifier);
    sessions.show({'s1': connectedSession('s1', 'web-01')});
    tabs.setActiveTab(tabs.tabContaining('s1')!.id);
    container.read(v3ActiveSessionTabProvider.notifier).state = 's1';
    container.read(paneTreeProvider.notifier).initSinglePane('s1');
    container.read(sessionSlidePanelVisibleProvider.notifier).state = true;
    container.read(helpDockProvider.notifier).state = HelpPage.support;
    container.read(aiPanelOpenProvider.notifier).state = true;

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: _McpHost(
        navigatorKey: navKey,
        child: MaterialApp(
          navigatorKey: navKey,
          theme: AppTheme.dark(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: const DesktopShell(),
        ),
      ),
    ));
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.byType(NarrowSidebar), findsOneWidget);
    expect(find.byType(HostSlideOutPanel), findsOneWidget);
    expect(find.byType(InspectorPanel), findsOneWidget);
    expect(find.byType(HelpDock), findsOneWidget);
    expect(find.byType(AiDock), findsOneWidget);
    expect(container.read(inAppQuestionsShownProvider), 1);

    // Enter focus mode via Shift+F11.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.f11);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.f11);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(container.read(focusModeProvider), isTrue);
    expect(find.byType(NarrowSidebar, skipOffstage: false), findsNothing);
    expect(find.byType(HostSlideOutPanel, skipOffstage: false), findsNothing);
    expect(find.byType(InspectorPanel, skipOffstage: false), findsNothing);
    expect(find.byType(HelpDock, skipOffstage: false), findsNothing);
    expect(find.byType(AiDock, skipOffstage: false), findsNothing,
        reason: 'AI dock must be unmounted, not Offstage');
    expect(container.read(inAppQuestionsShownProvider), 0,
        reason: 'mounted AI question counter must drop to 0 in focus mode');

    // While AI dock is hidden by focus mode, an incoming MCP question must show a dialog.
    final en = lookupAppLocalizations(const Locale('en'));
    final request = McpRunRequest(
      caller: const McpCaller.inApp(),
      hostName: 'web-01',
      command: 'uptime',
    );
    final answer = askMcp(container.read, request);
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text(en.mcpRunTitle(kInAppAiName)), findsOneWidget,
        reason: 'dialog must show while AI dock is hidden by focus mode');
    await tester.tap(find.text(en.mcpDeny));
    await tester.pump(const Duration(milliseconds: 400));
    expect(await answer, isFalse);

    // Exit focus mode via Shift+F11 -> every panel and dock returns.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.f11);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.f11);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(container.read(focusModeProvider), isFalse);
    expect(find.byType(NarrowSidebar), findsOneWidget);
    expect(find.byType(HostSlideOutPanel), findsOneWidget);
    expect(find.byType(InspectorPanel), findsOneWidget);
    expect(find.byType(HelpDock), findsOneWidget);
    expect(find.byType(AiDock), findsOneWidget);
    expect(container.read(inAppQuestionsShownProvider), 1);

    // Entering focus mode and switching to a sidebar page auto-exits focus mode.
    container.read(focusModeProvider.notifier).state = true;
    await tester.pump();
    expect(find.byType(NarrowSidebar), findsNothing);
    container.read(activeSidebarNavProvider.notifier).state = NavSection.keys;
    container.read(workTabsProvider.notifier).clearActiveTab();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(container.read(focusModeProvider), isFalse, reason: 'switching to a sidebar page exits focus mode');
    expect(find.byType(NarrowSidebar), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  });

  testWidgets('hiding the SFTP dock in focus mode keeps the live SFTP browser and session intact', (tester) async {
    await tester.runAsync(loadShotFonts);
    AppColors.applyTheme(BuiltInThemes.getById('default_dark').colorScheme);
    SharedPreferences.setMockInitialValues({'cursor_blink': false});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(2200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      activeSessionsProvider.overrideWith(FakeSessions.new),
      connectionHealthProvider.overrideWith((ref) => _Health()),
    ]);
    addTearDown(container.dispose);

    final tabs = container.read(workTabsProvider.notifier);
    final sessions = container.read(activeSessionsProvider.notifier) as FakeSessions;
    sessions.show({'s1': connectedSession('s1', 'db-primary')});
    tabs.setActiveTab(tabs.tabContaining('s1')!.id);
    container.read(v3ActiveSessionTabProvider.notifier).state = 's1';
    final tree = container.read(paneTreeProvider.notifier)..initSinglePane('s1');
    tree.splitPaneWithSftp(container.read(paneTreeProvider)!.allLeaves.first.id, Axis.horizontal, 's1');
    container.read(sessionSlidePanelVisibleProvider.notifier).state = true;

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: DesktopTerminalArea(
            onConnectTo: (_) {},
            onToggleSftp: (_) {},
            onApplyLayout: (_) {},
          ),
        ),
      ),
    ));
    await tester.pump();

    Finder sftpPane({bool skipOffstage = true}) => find.descendant(
          of: find.byType(SftpDockFrame, skipOffstage: skipOffstage),
          matching: find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_SftpLeafPane',
            skipOffstage: skipOffstage,
          ),
          skipOffstage: skipOffstage,
        );

    expect(find.byType(SftpDockFrame), findsOneWidget);
    expect(find.byType(InspectorPanel), findsOneWidget);
    final sftpStateBefore = tester.state(sftpPane());
    final terminalHeightBefore = tester.getSize(find.byType(TerminalView)).height;

    // Enter focus mode: SFTP dock hidden visually, Inspector unmounted, SFTP state NOT disposed.
    container.read(focusModeProvider.notifier).state = true;
    await tester.pump();

    expect(find.byType(SftpDockFrame), findsNothing, reason: 'SFTP dock hidden visually');
    expect(find.byType(InspectorPanel, skipOffstage: false), findsNothing, reason: 'Inspector unmounted');
    expect(find.byType(SftpDockFrame, skipOffstage: false), findsOneWidget);
    expect(identical(tester.state(sftpPane(skipOffstage: false)), sftpStateBefore), isTrue,
        reason: 'SFTP pane state survived focus mode without disposing its session');
    expect(tester.getSize(find.byType(TerminalView)).height, greaterThan(terminalHeightBefore),
        reason: 'terminal expands to fill the space freed by the hidden SFTP dock');

    // Exit focus mode: SFTP dock and Inspector return with the same SFTP state.
    container.read(focusModeProvider.notifier).state = false;
    await tester.pump();

    expect(find.byType(SftpDockFrame), findsOneWidget);
    expect(find.byType(InspectorPanel), findsOneWidget);
    expect(identical(tester.state(sftpPane()), sftpStateBefore), isTrue);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  });
}
