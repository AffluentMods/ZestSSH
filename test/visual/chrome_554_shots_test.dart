import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/workspaces/models/workspace_view.dart';
import 'package:zestssh/features/workspaces/state/workspaces_provider.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/connection/connection_edit_screen.dart';
import 'package:zestssh/ui/screens/desktop/new_tab_page.dart';
import 'package:zestssh/ui/widgets/window_bar.dart';

import 'shots_util.dart';

// Pictures of the 5.5.4 chrome review's surfaces that the shell's own
// pictures do not show close up: the host editor's Protocol choice in a
// narrow dock and a wide dialog, and the New tab page, in Ember and Daylight.
// Off unless asked for (--dart-define=ZEST_SHOTS=true); they land in
// build/shots/chrome-554/. Hosts are made up.

const _dir = 'chrome-554';
const _themes = ['default_dark', 'default_light'];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  setUpAll(() async {
    if (shotsEnabled) await loadShotFonts();
  });
  setUp(() {
    L10nGlobal.update(en);
    ConnectionEditScreen.debugDesktopShell = true;
    debugHostFormOnComputer = true;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
        MockStreamHandler.inline(onListen: (arguments, events) {}));
  });
  tearDown(() {
    ConnectionEditScreen.debugDesktopShell = null;
    debugHostFormOnComputer = null;
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<GlobalKey> pump(WidgetTester tester, String themeId, Size size, Widget Function() home) async {
    final theme = BuiltInThemes.getById(themeId);
    AppColors.applyTheme(theme.colorScheme);
    SharedPreferences.setMockInitialValues({'app_theme_id': themeId});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final now = DateTime.now();
    await tester.runAsync(() async {
      Future<void> host(String id, String label, String address, {DateTime? last}) => db.into(db.connections).insert(
          ConnectionsCompanion.insert(
              id: id, label: label, host: address, createdAt: now, updatedAt: now, lastConnected: Value(last)));
      await host('h1', 'web-01', 'web-01.example.com', last: now.subtract(const Duration(hours: 1)));
      await host('h2', 'db-02', 'db-02.example.com', last: now.subtract(const Duration(days: 1)));
      await host('h3', 'build-runner', '192.168.10.50', last: now.subtract(const Duration(days: 2)));
    });
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      healthChecksEnabledProvider.overrideWith((ref) => false),
      workspacesProvider.overrideWithValue(const [
        WorkspaceView(
          id: 'w1',
          name: 'Release night',
          tabCount: 2,
          paneCount: 3,
          memberHosts: [],
          lastOpened: null,
          launchShortcutIndex: 0,
          panePreview: [],
        ),
      ]),
    ]);
    addTearDown(c.dispose);
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme.toThemeData(),
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: home()),
        ),
      ),
    ));
    await settle(tester);
    return key;
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 1));
  }

  // The window's controls close up, maximized (the restore mark) and not.
  for (final maximized in [false, true]) {
    testWidgets('the window controls, ${maximized ? 'maximized' : 'restored'}', (tester) async {
      if (!shotsEnabled) return;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('window_manager'), (call) async => call.method == 'isMaximized' ? maximized : null);
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('window_manager'), null));
      final key = await pump(tester, 'default_dark', const Size(200, 48),
          () => const Align(alignment: Alignment.topRight, child: WindowControls()));
      await saveShot(tester, key, '$_dir/window-controls-${maximized ? 'maximized' : 'restored'}', pixelRatio: 3);
      await finish(tester);
    });
  }

  for (final themeId in _themes) {
    for (final width in [460.0, 900.0]) {
      testWidgets('the new host editor, Protocol, ${width.toInt()} wide, $themeId', (tester) async {
        if (!shotsEnabled) return;
        final key = await pump(tester, themeId, Size(width, 760),
            () => ConnectionEditScreen(inDialog: true, onClose: () {}));
        await saveShot(tester, key, '$_dir/protocol-${width.toInt()}-$themeId', pixelRatio: 1.5);
        await finish(tester);
      });
    }

    testWidgets('the New tab page, $themeId', (tester) async {
      if (!shotsEnabled) return;
      final key = await pump(
        tester,
        themeId,
        const Size(1000, 720),
        () => NewTabPage(
          onConnectHost: (_) {},
          onSwitchTab: (_) {},
          onOpenWorkspace: (_) {},
          onNewHost: () {},
          onLocalTerminal: () {},
          onOpenSftp: () {},
          onQuickConnect: (_) {},
          onClose: () {},
        ),
      );
      await saveShot(tester, key, '$_dir/new-tab-$themeId', pixelRatio: 1.5);
      // A user@host typed: the box says it connects on Enter.
      await tester.enterText(find.byKey(const ValueKey('new-tab-search')), 'deploy@192.168.10.21');
      await settle(tester);
      await saveShot(tester, key, '$_dir/new-tab-typed-$themeId', pixelRatio: 1.5);
      await finish(tester);
    });
  }
}
