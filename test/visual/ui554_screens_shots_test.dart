import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/features/ai/widgets/ai_panel.dart';
import 'package:zestssh/features/ai/widgets/ai_settings_parts.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/scripting/script_runs.dart' show scriptConnectorProvider;
import 'package:zestssh/features/workspaces/state/workspaces_provider.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/models/command_palette_item.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/server_stats_service.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/ui/screens/desktop/widgets/host_slide_out_panel.dart';
import 'package:zestssh/ui/screens/monitoring/server_monitor_screen.dart';
import 'package:zestssh/ui/screens/home/home_screen.dart';
import 'package:zestssh/ui/screens/identity/identity_list_screen.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/widgets/command_palette.dart';

import '../features/ai/ai_test_support.dart';
import '../features/scripting/script_test_support.dart' show TestConnector;
import '../helpers/monitor_table_fixture.dart';
import '../helpers/quick_wins_fixture.dart';
import 'shots_util.dart';

/// Before and after pictures of the 5.5.4 review items 11, 13 and 14 (the screens group), drawn
/// with the real fonts in Ember and Daylight. Off unless asked for:
///
///   flutter test --dart-define=ZEST_SHOTS=true --dart-define=SHOT_TAG=after test/visual/ui554_screens_shots_test.dart
///
/// Pictures land in `%TEMP%/zshots/ui554/4-screens/NAME-TAG.png`. Every name and address is made up.
const _tag = String.fromEnvironment('SHOT_TAG', defaultValue: 'after');
const _themes = ['default_dark', 'default_light'];

Future<void> _save(WidgetTester tester, GlobalKey key, String name) async {
  final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = '${Platform.environment['TEMP']}/zshots/ui554/4-screens';
    File('$dir/$name-$_tag.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
}

class _Shell extends ShellService {
  _Shell(this.terminal);

  final Terminal terminal;

  @override
  Future<void> connect() async {}
  @override
  Future<void> disconnect() async {}
  @override
  Stream<Uint8List> get stdout => const Stream.empty();
  @override
  Stream<Uint8List> get stderr => const Stream.empty();
  @override
  void write(Uint8List data) => terminal.write(utf8.decode(data));
  @override
  void resize(int width, int height) {}
  @override
  bool get isConnected => true;
  @override
  Stream<bool> get connectionState => const Stream.empty();
  @override
  bool get exitedCleanly => false;
  @override
  bool get isEncryptedSsh => true;
}

/// The demo fleet with its root filesystems reported (the Disk gauge's caption).
class _DiskFleet extends MonitorFleet {
  @override
  Map<String, ServerStats> get stats => {
        for (final MapEntry(key: id, value: st) in super.stats.entries)
          id: st.diskPercent == null
              ? st
              : st.copyWith(filesystems: [
                  FilesystemUsage(
                    mount: '/',
                    usedBytes: (st.diskPercent! / 100 * 120 * 1073741824).round(),
                    totalBytes: 120 * 1073741824,
                    usedPercent: st.diskPercent!,
                  ),
                ]),
      };
}

/// web-01 and web-02 with one session each, db-primary with two, one of them on its way.
class _PhoneSessions extends ActiveSessionsNotifier {
  _PhoneSessions(super.ref) {
    state = {
      's1': SessionState(
          status: SessionStatus.disconnected,
          connectionId: 'c0',
          connectionLabel: 'web-01',
          host: '192.168.10.21',
          lastStartedAt: DateTime(2026, 9, 24, 11, 2)),
      's2': SessionState(
          status: SessionStatus.disconnected,
          connectionId: 'c1',
          connectionLabel: 'web-02',
          host: '192.168.10.22',
          lastStartedAt: DateTime(2026, 9, 24, 10, 45)),
      's3': SessionState(
          status: SessionStatus.disconnected,
          connectionId: 'c6',
          connectionLabel: 'db-primary',
          host: '192.168.10.31',
          lastStartedAt: DateTime(2026, 9, 24, 9, 31)),
      's4': SessionState.connecting('c6', connectionLabel: 'db-primary', host: '192.168.10.31', port: 22),
    };
  }
}

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<void> settle(WidgetTester tester, [int rounds = 20]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  void theme(String themeId) {
    L10nGlobal.update(lookupAppLocalizations(const Locale('en')));
    AppColors.applyTheme(BuiltInThemes.getById(themeId).colorScheme);
  }

  /// The AI panel or Settings > AI's provider cards, in [themeId].
  Future<void> ai(WidgetTester tester, GlobalKey shot, String themeId, Widget child, Size size) async {
    await loadShotFonts();
    theme(themeId);
    FlutterSecureStorage.setMockInitialValues({aiSecretName(AiProviderKind.anthropic): 'sk-ant-shots-demo-0000'});
    SharedPreferences.setMockInitialValues({'mcp_host_scopes': '{"ZestSSH AI":{"kind":"all"}}'});
    final prefs = await SharedPreferences.getInstance();
    final tree = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(tree.close);
    final container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-demo', email: 'demo@example.com')),
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      scriptConnectorProvider.overrideWithValue(TestConnector((_) => throw StateError('nothing is opened here'))),
      mcpNavigatorProvider.overrideWithValue(() => null),
      aiClientFactoryProvider.overrideWithValue((kind, {required key, baseUrl}) => FakeAiClient(const [])),
    ]);
    addTearDown(container.dispose);
    container.read(databaseSessionProvider.notifier).seed(tree);
    final at = DateTime(2026, 12, 1);
    final terminal = Terminal()..write('\$ ');
    container.read(activeSessionsProvider.notifier).state = {
      's1': SessionState(
        status: SessionStatus.connected,
        connectionId: 'h1',
        connectionLabel: 'web-01',
        host: '192.0.2.11',
        port: 22,
        session: TerminalSession(id: 's1', connectionId: 'h1', terminal: terminal, shell: _Shell(terminal), startedAt: at),
      ),
    };
    container.read(isAppLockedProvider.notifier).state = false;
    await tester.binding.setSurfaceSize(size);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: BuiltInThemes.getById(themeId).toThemeData(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: RepaintBoundary(
          key: shot,
          child: Scaffold(
            backgroundColor: AppColors.v3Background,
            body: DefaultTextStyle.merge(style: const TextStyle(fontFamily: 'GeistSans'), child: child),
          ),
        ),
      ),
    ));
    await settle(tester);
  }

  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(minutes: 10));
    await tester.binding.setSurfaceSize(null);
  }

  group('item 14', () {
    Future<void> phone(WidgetTester tester, Widget home, String name, String themeId,
        {Future<void> Function()? then}) async {
      debugTouchLayout = true;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        mockQuickWinsChannels();
        await tester.runAsync(loadShotFonts);
        final r = await pumpQuickWins(tester, home, const Size(412, 915),
            themeId: themeId, extra: [activeSessionsProvider.overrideWith(_PhoneSessions.new)]);
        if (then != null) await then();
        await settleQuickWins(tester);
        await _save(tester, r.key, '14-$name-$themeId');
        await unpumpQuickWins(tester);
      } finally {
        debugTouchLayout = null;
        debugDefaultTargetPlatformOverride = null;
      }
    }

    for (final themeId in _themes) {
      testWidgets('phone Sessions and the tab bar, $themeId', (tester) async {
        await phone(tester, const HomeScreen(), 'phone-sessions', themeId, then: () async {
          await tester.tap(find.descendant(
              of: find.byKey(const ValueKey('phone-tab-bar')), matching: find.byKey(const ValueKey('phone-tab-1'))));
        });
      }, skip: !shotsEnabled);

      testWidgets('phone Hosts, something typed in quick connect, $themeId', (tester) async {
        await phone(tester, const HomeScreen(), 'phone-quick-connect', themeId, then: () async {
          await tester.enterText(find.byKey(const ValueKey('quick-connect-bar-field')), 'deploy@web');
        });
      }, skip: !shotsEnabled);

      testWidgets('phone Keys list, $themeId', (tester) async {
        await phone(tester, const IdentityListScreen(), 'phone-identities', themeId);
      }, skip: !shotsEnabled);

      // The computer's Hosts drawer with no workspace saved yet (its Save
      // current layout above the host list), then its edge under the pointer.
      testWidgets('desktop Hosts drawer, no workspaces, $themeId', (tester) async {
        mockQuickWinsChannels();
        await tester.runAsync(loadShotFonts);
        final r = await pumpQuickWins(
            tester,
            Scaffold(
              body: Row(children: [
                HostSlideOutPanel(onConnectTo: (_) {}, onManageHosts: () {}, onClose: () {}),
                const Expanded(child: SizedBox()),
              ]),
            ),
            const Size(640, 720),
            themeId: themeId,
            extra: [
              activeSessionsProvider.overrideWith(_PhoneSessions.new),
              workspacesProvider.overrideWithValue(const []),
            ]);
        await _save(tester, r.key, '14-desktop-drawer-empty-workspaces-$themeId');
        final panel = tester.getRect(find.byType(HostSlideOutPanel));
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset(panel.right - 3, panel.center.dy));
        await settleQuickWins(tester);
        await _save(tester, r.key, '14-desktop-drawer-edge-hover-$themeId');
        await mouse.removePointer();
        await unpumpQuickWins(tester);
      }, skip: !shotsEnabled);
    }
  });

  group('item 11', () {
    for (final themeId in _themes) {
      for (final (name, size, touch) in [('desktop', const Size(1100, 900), false), ('phone', const Size(390, 900), true)]) {
        testWidgets('server monitor cards, $name, $themeId', (tester) async {
          debugTouchLayout = touch;
          debugDefaultTargetPlatformOverride = touch ? TargetPlatform.android : TargetPlatform.windows;
          try {
            await tester.runAsync(loadShotFonts);
            theme(themeId);
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            final fleet = _DiskFleet();
            final db = (await tester.runAsync(fleet.database))!;
            final prefs = (await tester.runAsync(fleet.preferences))!;
            final shot = GlobalKey();
            await tester.pumpWidget(RepaintBoundary(
              key: shot,
              child: fleet.app(fleet.overrides(db, prefs), const ServerMonitorScreen(),
                  theme: BuiltInThemes.getById(themeId).toThemeData()),
            ));
            for (var i = 0; i < 8; i++) {
              await tester.pump(const Duration(milliseconds: 50));
            }
            await _save(tester, shot, '11-monitor-$name-$themeId');
            await tester.pumpWidget(const SizedBox());
            await tester.pump(const Duration(seconds: 5));
            await tester.runAsync(db.close);
          } finally {
            debugTouchLayout = null;
            debugDefaultTargetPlatformOverride = null;
          }
        }, skip: !shotsEnabled);
      }
    }
  });

  group('item 13', () {
    for (final themeId in _themes) {
      testWidgets('AI composer, empty then typed, $themeId', (tester) async {
        final shot = GlobalKey();
        await ai(tester, shot, themeId, const AiPanel(), const Size(420, 420));
        await _save(tester, shot, '13-ai-composer-empty-$themeId');
        await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Why is nginx returning 502 on web-01?');
        await settle(tester, 4);
        await _save(tester, shot, '13-ai-composer-typed-$themeId');
        await end(tester);
      }, skip: !shotsEnabled);

      testWidgets('AI provider cards, $themeId', (tester) async {
        final shot = GlobalKey();
        await ai(
          tester,
          shot,
          themeId,
          const Padding(padding: EdgeInsets.all(16), child: Align(alignment: Alignment.topLeft, child: AiProviderChooser())),
          const Size(760, 200),
        );
        await _save(tester, shot, '13-ai-providers-760-$themeId');
        await tester.binding.setSurfaceSize(const Size(440, 260));
        await settle(tester, 4);
        await _save(tester, shot, '13-ai-providers-440-$themeId');
        await end(tester);
      }, skip: !shotsEnabled);

      testWidgets('command palette, $themeId', (tester) async {
        await tester.runAsync(loadShotFonts);
        theme(themeId);
        tester.view.physicalSize = const Size(1200, 820);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final fleet = MonitorFleet();
        final db = (await tester.runAsync(fleet.database))!;
        final prefs = await fleet.preferences();
        late BuildContext at;
        late WidgetRef refAt;
        final shot = GlobalKey();
        await tester.pumpWidget(RepaintBoundary(
          key: shot,
          child: fleet.app(
            fleet.overrides(db, prefs),
            Consumer(builder: (context, ref, _) {
              at = context;
              refAt = ref;
              return const SizedBox.expand();
            }),
            theme: BuiltInThemes.getById(themeId).toThemeData(),
          ),
        ));
        await settle(tester, 10);
        showCommandPalette(at, refAt, onConnect: (_) {}, actions: [
          CommandPaletteItem(
            id: 'new-host',
            category: CommandCategory.action,
            title: 'New host',
            subtitle: 'Add a server to connect to',
            icon: LucideIcons.plus,
            onSelect: () {},
          ),
          CommandPaletteItem(
            id: 'monitor',
            category: CommandCategory.action,
            title: 'Server monitor',
            subtitle: 'Watch your servers',
            icon: LucideIcons.activity,
            onSelect: () {},
          ),
        ]).ignore();
        await settle(tester, 12);
        await _save(tester, shot, '13-palette-$themeId');
        await tester.enterText(find.byKey(const ValueKey('palette-query')), '@web');
        await settle(tester, 8);
        await _save(tester, shot, '13-palette-hosts-$themeId');
        Navigator.of(at, rootNavigator: true).pop();
        await settle(tester, 8);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 5));
        await tester.runAsync(db.close);
      }, skip: !shotsEnabled);
    }
  });
}
