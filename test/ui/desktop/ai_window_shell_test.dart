import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/ai/widgets/ai_panel.dart' show AiDock, aiPanelOpenProvider;
import 'package:zestssh/features/ai/widgets/ai_window.dart';
import 'package:zestssh/features/button_bar/button_bar_providers.dart' show appActionRunnerProvider;
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/features/screens/window/view_windows.dart';
import 'package:zestssh/features/shortcuts/shortcut_action.dart';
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

import '../../visual/shots_util.dart';
import '../sharing_ui_fakes.dart';

/// The AI panel in its window of its own (5.3), from the desktop shell: the pill bar's AI button
/// and the AI shortcut (Ctrl+Shift+A) bring that window forward, rather than opening the dock to
/// say the panel is elsewhere. The runner's channel is a stand-in. Hosts are made up.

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

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/ai_shell_view_windows');
  late List<MethodCall> calls;

  /// What was asked of the runner, but where the window is (kept every few seconds while it is open).
  List<String> asked() => [for (final c in calls) if (c.method != 'frame') c.method];

  setUp(() {
    calls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), (call) async => false);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'open' ? {'id': 1000, 'viewId': 7} : null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets('while the panel is in its window, the pill bar\'s AI button and the AI shortcut bring that window '
      'forward and leave the dock as it was', (tester) async {
    await tester.runAsync(loadShotFonts);
    AppColors.applyTheme(BuiltInThemes.getById('default_dark').colorScheme);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'cursor_blink': false});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    tester.view.physicalSize = const Size(2200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final windows = ViewWindows(channel: channel, viewOf: (id) => tester.view);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseSessionProvider.overrideWith((ref) => DatabaseSessionNotifier()..seed(db)),
      orchardDatabaseStorageProvider.overrideWithValue(_NoOrchards()),
      syncHealthClockProvider.overrideWith((ref) => Stream.value(DateTime(2026, 12, 3, 12))),
      activeSessionsProvider.overrideWith(FakeSessions.new),
      connectionHealthProvider.overrideWith((ref) => _Health()),
      isProProvider.overrideWith((ref) => _Pro(true)),
      aiViewWindowsProvider.overrideWithValue(windows),
      aiMainWindowForwardProvider.overrideWithValue(() async {}),
    ]);
    addTearDown(container.dispose);

    final sessions = container.read(activeSessionsProvider.notifier) as FakeSessions;
    final tabs = container.read(workTabsProvider.notifier);
    sessions.show({'s1': connectedSession('s1', 'web-01')});
    tabs.setActiveTab(tabs.tabContaining('s1')!.id);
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
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await settle();

    // The panel goes to its window; its dock is then closed with its X.
    final popped = container.read(aiWindowProvider.notifier).popOut();
    await settle();
    expect(await popped, isTrue);
    expect(container.read(aiWindowProvider), isTrue);
    container.read(aiPanelOpenProvider.notifier).state = false;
    await settle();
    expect(find.byType(AiDock), findsNothing);
    calls.clear();

    // The pill bar's AI button.
    await tester.tap(find.byKey(const ValueKey('pill-bar-ai')));
    await settle();
    expect(asked(), ['focus'], reason: 'the AI window comes forward');
    expect(calls.firstWhere((c) => c.method == 'focus').arguments, {'id': 1000});
    expect(container.read(aiPanelOpenProvider), isFalse, reason: 'no dock opened to say it is elsewhere');
    expect(find.byType(AiDock), findsNothing);

    // The AI shortcut as the shell runs it for a key or a button of the button bar
    // (its app actions: Ctrl+Shift+A typed in the terminal in front).
    calls.clear();
    expect(container.read(appActionRunnerProvider).run(ShortcutAction.toggleAiPanel), isTrue);
    await settle();
    expect(asked(), ['focus']);
    expect(container.read(aiPanelOpenProvider), isFalse);

    // Docked back, the button opens and closes the dock as ever.
    final closed = container.read(aiWindowProvider.notifier).closeWindow();
    await settle();
    await closed;
    await tester.tap(find.byKey(const ValueKey('pill-bar-ai')));
    await settle();
    expect(container.read(aiPanelOpenProvider), isTrue);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  });
}
