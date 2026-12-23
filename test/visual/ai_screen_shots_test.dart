import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/features/ai/widgets/ai_panel.dart';
import 'package:zestssh/features/ai/widgets/ai_room_apps.dart';
import 'package:zestssh/features/ai/widgets/ai_settings_parts.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/mcp/mcp_tokens.dart';
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/sync_health_provider.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/desktop/widgets/settings_inline_view.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import 'shots_util.dart';

/// Pictures of the AI screens on a computer: ZestSSH AI beside a terminal before it is set up, set
/// up, its AI apps (MCP) tab with the server off and on, and Settings > AI's two pages. Off unless
/// asked for:
///
///   flutter test --dart-define=ZEST_SHOTS=true test/visual/ai_screen_shots_test.dart
///
/// Pictures land in build/shots/ai-screen-*.png. Names are made up.

class _NoOrchards implements OrchardDatabaseStorage {
  @override
  Future<bool> exists(String orchardId) async => false;
  @override
  Future<AppDatabase> open(String orchardId, String keyHex) async => throw StateError('no team here');
  @override
  Future<void> delete(String orchardId) async {}
  @override
  Future<List<String>> list() async => const [];
}

class _Plan extends StateNotifier<bool> implements ProStatusNotifier {
  _Plan() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Listening extends McpServerController {
  @override
  McpStatus build() => ref.watch(mcpEnabledProvider) ? McpListening(ref.watch(mcpPortProvider)) : const McpOff();
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<void> draw(WidgetTester tester, String name,
      {required Widget home,
      required Size size,
      bool key = false,
      bool server = false,
      List<String> apps = const [],
      AiRoomTab tab = AiRoomTab.chat,
      String section = 'assistant',
      bool hosts = true,
      bool phone = false,
      double scale = 1,
      String locale = 'en',
      String theme = 'default_dark'}) async {
    final shot = GlobalKey();
    debugTouchLayout = phone;
    debugDefaultTargetPlatformOverride = phone ? TargetPlatform.android : null;
    await tester.runAsync(loadShotFonts);
    L10nGlobal.update(lookupAppLocalizations(Locale(locale)));
    final t = BuiltInThemes.getById(theme);
    AppColors.applyTheme(t.colorScheme);
    FlutterSecureStorage.setMockInitialValues({
      if (key) aiSecretName(AiProviderKind.anthropic): 'sk-ant-shots-demo-0000',
    });
    SharedPreferences.setMockInitialValues({
      kSettingsLastSectionKey: section,
      if (key && hosts) 'mcp_host_scopes': '{"ZestSSH AI":{"kind":"hosts","ids":["h1","h2"]}}',
    });
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseSessionProvider.overrideWith((ref) => DatabaseSessionNotifier()..seed(db)),
      orchardDatabaseStorageProvider.overrideWithValue(_NoOrchards()),
      syncHealthClockProvider.overrideWith((ref) => Stream.value(DateTime(2026, 12, 20, 12))),
      mcpServerProvider.overrideWith(_Listening.new),
      isProProvider.overrideWith((ref) => _Plan()),
    ]);
    addTearDown(container.dispose);
    container.read(aiRoomTabProvider.notifier).state = tab;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: t.toThemeData(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: Locale(locale),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: RepaintBoundary(key: shot, child: child),
        ),
        home: Scaffold(body: home),
      ),
    ));
    Future<void> settle() async {
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await settle();
    if (server) await tester.runAsync(() => container.read(mcpEnabledProvider.notifier).set(true));
    for (final a in apps) {
      await tester.runAsync(() => container.read(mcpTokensProvider.notifier).add(a));
    }
    await settle();
    await saveShot(tester, shot, 'ai-screen-$name', pixelRatio: 2);
    debugTouchLayout = null;
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(minutes: 10));
  }

  const dock = Row(children: [Expanded(child: SizedBox()), AiDock()]);
  const dockSize = Size(860, 820);
  const page = Size(1100, 1050);

  testWidgets('the dock and Settings > AI', (tester) async {
    await draw(tester, 'dock-new', home: dock, size: dockSize);
    await draw(tester, 'dock-ready', home: dock, size: dockSize, key: true);
    await draw(tester, 'dock-apps-off', home: dock, size: dockSize, key: true, tab: AiRoomTab.apps);
    await draw(tester, 'dock-apps-on',
        home: dock, size: dockSize, key: true, tab: AiRoomTab.apps, server: true, apps: ['Claude Code on this PC']);
    await draw(tester, 'settings-new', home: const SettingsInlineView(), size: page);
    await draw(tester, 'settings-ready', home: const SettingsInlineView(), size: page, key: true);
    await draw(tester, 'settings-apps-off', home: const SettingsInlineView(), size: page, section: 'ai');
    await draw(tester, 'settings-apps-on',
        home: const SettingsInlineView(), size: page, section: 'ai', server: true, apps: ['Claude Code on this PC']);
    await draw(tester, 'dock-new-light', home: dock, size: dockSize, theme: 'default_light');
    await draw(tester, 'dock-ready-light', home: dock, size: dockSize, key: true, theme: 'default_light');
    await draw(tester, 'dock-no-hosts', home: dock, size: dockSize, key: true, hosts: false);
    await draw(tester, 'dock-ready-de', home: dock, size: dockSize, key: true, locale: 'de');
    await draw(tester, 'dock-apps-ar', home: dock, size: dockSize, tab: AiRoomTab.apps, locale: 'ar', apps: ['Cursor']);
    await draw(tester, 'dock-new-big', home: dock, size: dockSize, scale: 1.5);
    const phoneSize = Size(390, 780);
    await draw(tester, 'phone-new', home: const AiPanel(), size: phoneSize, phone: true);
    await draw(tester, 'phone-ready', home: const AiPanel(), size: phoneSize, phone: true, key: true);
    await draw(tester, 'phone-settings-new', home: const AiSettingsScreen(), size: phoneSize, phone: true);
    await draw(tester, 'phone-settings-ready', home: const AiSettingsScreen(), size: phoneSize, phone: true, key: true);
  }, skip: !shotsEnabled);
}
