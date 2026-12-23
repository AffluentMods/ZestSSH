import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, Platform;

import 'package:cryptography/cryptography.dart' show SecretKey;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/features/ai/widgets/ai_panel.dart' show aiPanelOpenProvider;
import 'package:zestssh/features/ai/widgets/ai_room_apps.dart' show AiRoomTab, aiRoomTabProvider;
import 'package:zestssh/features/mcp/mcp_protocol.dart' show McpCaller, McpTool, McpToolResult;
import 'package:zestssh/features/mcp/mcp_scopes.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/mcp/mcp_tokens.dart' show kMcpTokensKey, mcpTokensProvider;
import 'package:zestssh/features/mcp/widgets/mcp_dialogs.dart' show answerMcpRequests, mcpWindowFocusedProvider;
import 'package:zestssh/features/networks/engine/network_state.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart' show ConnectivityKind;
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/features/scripting/script_runs.dart' show scriptConnectorProvider;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/network_providers.dart' show currentNetworkStateProvider;
import 'package:zestssh/providers/profile_avatar_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_jump_provider.dart' show SettingsJumpTarget, settingsJumpProvider, settingsPopupOpenProvider;
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/sync_health_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/theme_providers.dart';
import 'package:zestssh/providers/theme_sync_provider.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/connection_health_service.dart';
import 'package:zestssh/services/local_state_store.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/desktop/desktop_shell.dart';
import 'package:zestssh/ui/screens/desktop/focus_mode.dart' show focusModeProvider;
import 'package:zestssh/ui/screens/desktop/widgets/account_attention.dart' show accountSetupNeedsAttentionProvider;
import 'package:zestssh/ui/screens/terminal/terminal_screen.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import 'package:go_router/go_router.dart';
import 'package:zestssh/services/auto_sync_service.dart';
import 'package:zestssh/services/sync/sync_backend.dart';
import 'package:zestssh/services/sync/sync_provider_config.dart';
import 'package:zestssh/services/sync_service.dart';
import 'package:zestssh/providers/sync_providers.dart';
import 'package:zestssh/ui/screens/home/home_screen.dart';
import 'package:zestssh/ui/screens/desktop/widgets/settings_dock.dart' show SettingsDock, settingsDockProvider;

import 'package:zestssh/utils/redactor.dart' show Redactor;

import '../helpers/memory_store_backend.dart';
import '../features/ai/ai_test_support.dart';
import '../features/mcp/mcp_test_support.dart';
import '../features/scripting/script_test_support.dart' show TestConnector;
import 'shots_util.dart';

/// Marketing video frames for ZestSSH 5.2: the AI room (its button, its dock, another AI app's
/// question waiting there with Review), Read only for an AI app, the provider cards, the desktop
/// polish (tab icons, dim inactive panes, the compact session bar, focus mode) and the phone's AI
/// button. Only ZestSSH's own windows are drawn. The AI app's calls are scripted here (a caller with
/// that app's token calls the real tools) and ZestSSH AI's answers are canned (FakeAiClient), so a
/// caption must not present either as a live run. Personal Pro - Squeezed is turned on by an override
/// in this test only. Every host, address and output is made up, on the website's demo fleet
/// (192.168.10.x):
///
///   flutter test --dart-define=ZEST_SHOTS=true test/visual/marketing_52_shots_test.dart
///
/// Frames land in build/shots/marketing-5.2/(sequence)/, each with a frames.txt for ffmpeg's concat
/// demuxer:
///
///   ffmpeg -f concat -safe 0 -i frames.txt -vf fps=30,format=yuv420p -c:v libx264 -crf 16 out.mp4
const _dir = 'marketing-5.2';

final _computer = TargetPlatformVariant.only(TargetPlatform.windows);

const _computerSize = Size(1440, 900);

/// 2160 by 1350 on a computer.
const _ratio = 1.5;

const _phoneSize = Size(390, 844);

/// 1080 pixels wide on a phone.
const _phoneRatio = 1080 / 390;

const _caller = McpCaller(label: 'Claude Code', tokenId: kTokenA);

const _aiKey = 'sk-ant-demo-only-not-a-real-key-0000';

const _restart = 'sudo systemctl restart nginx';
const _tail = 'tail -n 3 /var/log/nginx/error.log';
const _du = 'du -sh /var/log/* | sort -h | tail -3';
const _rm = 'sudo rm /var/log/nginx/*.gz';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Juiced extends StateNotifier<bool> implements CloudSyncStatusNotifier {
  _Juiced([super.state = true]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// AI apps turned on (Settings > AI apps), for this test.
class _On extends McpEnabledNotifier {
  @override
  bool build() => true;
}

/// The server shown as listening, with no port opened by the test.
class _Listening extends McpServerController {
  @override
  McpStatus build() => McpListening(ref.read(mcpPortProvider));
}

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  void set(Map<String, SessionState> sessions) => state = sessions;
}

class _Health extends ConnectionHealthNotifier {}

/// A shell that answers what is typed with made-up output.
class _Shell extends ShellService {
  _Shell(this.terminal, this.prompt);

  final Terminal terminal;
  final String prompt;
  final typed = <String>[];
  final answers = <String, String>{};

  @override
  Future<void> connect() async {}
  @override
  Future<void> disconnect() async {}
  @override
  Stream<Uint8List> get stdout => const Stream.empty();
  @override
  Stream<Uint8List> get stderr => const Stream.empty();
  @override
  void write(Uint8List data) {
    final text = utf8.decode(data);
    typed.add(text);
    final line = text.replaceAll('\r', '').replaceAll('\n', '');
    terminal.write('$line\r\n${answers[line] ?? ''}$prompt');
  }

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

/// Sync's store: WebDAV on a made-up NAS, chosen for this test (the free kind, a store of one's own).
const _webdav = SyncProviderConfig(
  kind: SyncBackendKind.webdav,
  label: 'home NAS',
  webdavUrl: 'https://dav.example.lan',
  webdavUsername: 'demo',
  webdavPassword: 'demo-only-not-a-real-password',
  webdavPath: '/zest',
);

class _OwnStore extends SyncProviderConfigNotifier {
  @override
  SyncProviderConfig build() => _webdav;
}

/// The one object store both devices sync through (in memory: nothing leaves the test).
final _store = MemoryStore();

/// The weakest Argon2id profile sync accepts, to keep the test quick.
const _fast = {'memory': 65536, 'iterations': 3, 'parallelism': 4};

String _promptOf(String host) => '\x1b[32mdeploy@$host\x1b[0m:\x1b[34m~\x1b[0m\$ ';

const _demoAccount = UserProfile(uid: 'uid-demo', email: 'demo@example.com', displayName: 'Demo');

final _toolsProvider = Provider<McpTools>(McpTools.new);

/// A made-up session: its id, its host's id, name and address, and what its terminal shows first.
typedef _Demo = ({String id, String connection, String label, String host, String banner});

const _fleet = [
  ('c-web', 'web-01', '192.168.10.21', 0xFFFF7A1A),
  ('c-db', 'db-01', '192.168.10.31', null),
  ('c-nas', 'nas', '192.168.10.24', 0xFF4F9D69),
  ('c-pihole', 'pihole', '192.168.10.53', null),
  ('c-build', 'build-runner', '192.168.10.50', null),
];

/// One sequence's frames and how long each is held, written out as frames.txt.
class _Reel {
  _Reel(this.name, this.key, {this.ratio = _ratio});

  final String name;
  final GlobalKey key;
  final double ratio;
  final _lines = <String>[];
  int _n = 0;
  String? _last;

  Future<void> frame(WidgetTester tester, double seconds) async {
    _assertDemoOnly('$name frame $_n');
    _n++;
    final file = 'f${_n.toString().padLeft(4, '0')}';
    await saveShot(tester, key, '$_dir/$name/$file', pixelRatio: ratio);
    _lines
      ..add("file '$file.png'")
      ..add('duration ${seconds.toStringAsFixed(4)}');
    _last = file;
  }

  /// [frames] frames, one every 30th of a second, pumping the clock between them.
  Future<void> motion(WidgetTester tester, int frames) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 33));
      await frame(tester, 1 / 30);
    }
  }

  void done() {
    // The concat demuxer holds the last frame only if it is named again.
    if (_last != null) _lines.add("file '$_last.png'");
    File('build/shots/$_dir/$name/frames.txt').writeAsStringSync('${_lines.join('\n')}\n');
  }
}

class _Harness {
  _Harness(this.key, this.container, this.shells, this.terminals);
  final GlobalKey key;
  final ProviderContainer container;
  final Map<String, _Shell> shells;
  final Map<String, Terminal> terminals;

  McpTool tool(String name) => container.read(_toolsProvider).all().singleWhere((t) => t.name == name);
}

/// Answers the MCP server's questions as the app's root does.
class _Answers extends ConsumerWidget {
  const _Answers(this.navigator, this.child);
  final GlobalKey<NavigatorState> navigator;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    answerMcpRequests(ref, () => navigator.currentContext);
    return child;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  final graphite = BuiltInThemes.getById('graphite');

  setUpAll(() async {
    if (!shotsEnabled) return;
    await loadShotFonts();
  });

  setUp(() {
    L10nGlobal.update(en);
    AppColors.applyTheme(graphite.colorScheme);
  });

  Future<void> settle(WidgetTester tester, [int rounds = 10]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<_Harness> pumpDesktop(
    WidgetTester tester, {
    required List<_Demo> sessions,
    HostScope? scope,
    bool readOnly = false,
    Map<String, Object> prefs = const {},
    String section = 'ai',
    bool guest = false,
    bool pro = true,
    Map<String, String> secure = const {},
    List<Override> extra = const [],
  }) async {
    realShadows();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('window_manager'), (call) async {
      switch (call.method) {
        case 'isMaximized':
        case 'isFullScreen':
        case 'isMinimized':
          return false;
        case 'isFocused':
          return true;
        default:
          return null;
      }
    });
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity_status'), (call) async => null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);

    FlutterSecureStorage.setMockInitialValues({
      kMcpTokensKey: keptTokens([appToken(kTokenA, 'demo-token-not-real', label: 'Claude Code')]),
      aiSecretName(AiProviderKind.anthropic): _aiKey,
      ...secure,
    });
    SharedPreferences.setMockInitialValues({
      'app_theme_id': 'graphite',
      if (kAppToTerminalThemeId['graphite'] != null) 'terminal_theme': kAppToTerminalThemeId['graphite']!,
      'cursor_blink': false,
      'terminal_font_size': 15.0,
      'settings_last_section': section,
      'ai_dock_width': 440.0,
      // ZestSSH AI may use every host (the room's hosts pill); Claude Code has its own hosts.
      'mcp_host_scopes': '{"ZestSSH AI":{"kind":"all"}}',
      'os_kind_c-web': 'ubuntu',
      'os_kind_c-db': 'debian',
      ...prefs,
    });
    final shared = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final at = DateTime(2026, 11, 30);
    await tester.runAsync(() async {
      for (final (id, label, host, color) in _fleet) {
        await db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: id, label: label, host: host, colorValue: Value(color), lastConnected: Value(at),
            createdAt: at, updatedAt: at));
      }
    });
    tester.view.physicalSize = _computerSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(shared),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      localStateStoreProvider.overrideWithValue(LocalStateStore(db)),
      healthChecksEnabledProvider.overrideWith((ref) => false),
      // A made-up network on the demo fleet's subnet: never this computer's own.
      currentNetworkStateProvider.overrideWith((ref) async => const NetworkState(
          localAddresses: ['192.168.10.12'], connectivityKind: ConnectivityKind.ethernet)),
      currentUserProvider.overrideWith((_) => guest ? null : _demoAccount),
      isCloudSyncProvider.overrideWith((ref) => _Juiced(!guest)),
      syncedAvatarUrlProvider.overrideWith((ref) => SyncedAvatarNotifier()),
      authStateProvider.overrideWith((_) => const Stream.empty()),
      accountSetupNeedsAttentionProvider.overrideWith((_) async => false),
      appThemeIdProvider.overrideWith((ref) => 'graphite'),
      recordingModeProvider.overrideWith((ref) => false),
      activeSessionsProvider.overrideWith(_Sessions.new),
      connectionHealthProvider.overrideWith((ref) => _Health()),
      syncHealthClockProvider.overrideWith((ref) => Stream.value(DateTime(2026, 12, 9, 10, 42))),
      // Personal Pro - Squeezed, for this test only (the sync scenes stay on the free plan).
      if (pro) isProProvider.overrideWith((ref) => _Pro()),
      mcpEnabledProvider.overrideWith(_On.new),
      mcpServerProvider.overrideWith(_Listening.new),
      // ZestSSH's window is the one in front: another AI app's question waits in the room.
      mcpWindowFocusedProvider.overrideWithValue(() async => true),
      scriptConnectorProvider.overrideWithValue(TestConnector((_) => throw StateError('nothing is opened here'))),
      mcpNavigatorProvider.overrideWithValue(() => null),
      // ZestSSH AI never reaches a model here.
      aiClientFactoryProvider.overrideWithValue((kind, {required key, baseUrl}) => FakeAiClient(const [])),
      ...extra,
    ]);
    addTearDown(container.dispose);
    container.read(databaseSessionProvider.notifier).seed(db);
    container.read(isAppLockedProvider.notifier).state = false;
    if (scope != null) {
      await tester.runAsync(() => container.read(mcpScopesProvider.notifier).set(mcpTokenScopeKey(kTokenA), scope));
    }
    if (readOnly) {
      await tester.runAsync(() => container.read(mcpTokensProvider.notifier).setReadOnly(kTokenA, true));
    }

    final key = GlobalKey();
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          navigatorKey: navigator,
          debugShowCheckedModeBanner: false,
          theme: graphite.toThemeData(),
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: _Answers(navigator, const DesktopShell()),
        ),
      ),
    ));
    await settle(tester);

    final shells = <String, _Shell>{};
    final terminals = <String, Terminal>{};
    final states = <String, SessionState>{};
    for (final s in sessions) {
      final terminal = Terminal(maxLines: 1000);
      terminals[s.id] = terminal;
      final shell = shells[s.id] = _Shell(terminal, _promptOf(s.label));
      states[s.id] = SessionState(
        status: SessionStatus.connected,
        connectionId: s.connection,
        connectionLabel: s.label,
        host: s.host,
        port: 22,
        username: 'deploy',
        session: TerminalSession(
            id: s.id, connectionId: s.connection, terminal: terminal, shell: shell,
            startedAt: DateTime.now().subtract(const Duration(minutes: 18, seconds: 5))),
      );
    }
    (container.read(activeSessionsProvider.notifier) as _Sessions).set(states);
    await settle(tester);
    final first = sessions.first.id;
    final tabs = container.read(workTabsProvider.notifier);
    final tab = tabs.tabContaining(first);
    if (tab != null) tabs.setActiveTab(tab.id);
    container.read(v3ActiveSessionTabProvider.notifier).state = first;
    container.read(desktopSelectedTabProvider.notifier).state = 0;
    await settle(tester);
    for (final s in sessions) {
      terminals[s.id]!.write('${s.banner}${_promptOf(s.label)}');
    }
    await settle(tester);
    return _Harness(key, container, shells, terminals);
  }

  Future<void> tearDownShell(WidgetTester tester) async {
    plainShadows();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 7));
  }

  /// Starts an AI app's call; it waits for the person's answer on screen.
  Future<McpToolResult> mcpCall(_Harness h, String name, Map<String, Object?> args) => h.tool(name).run(args, _caller);

  Future<T> finish<T>(WidgetTester tester, Future<T> f) async {
    T? out;
    var done = false;
    unawaited(f.then((v) {
      out = v;
      done = true;
    }));
    for (var i = 0; i < 60 && !done; i++) {
      await settle(tester, 1);
    }
    expect(done, isTrue, reason: 'the call answered');
    return out as T;
  }

  /// [line] typed into [terminal] as the person types it, echoed, two characters a frame.
  Future<void> typeInto(WidgetTester tester, _Reel reel, Terminal terminal, String line) async {
    for (var i = 0; i < line.length; i++) {
      terminal.write(line[i]);
      if (i.isOdd) {
        await tester.pump(const Duration(milliseconds: 33));
        await reel.frame(tester, 1 / 20);
      }
    }
  }

  const web = (
    id: 's-web',
    connection: 'c-web',
    label: 'web-01',
    host: '192.168.10.21',
    banner: 'web-01  nginx for the blog\r\n  site   /srv/blog\r\n\r\n',
  );

  testWidgets('computer: Claude Code asks while I type; the question waits in the AI room until Review',
      (tester) async {
    if (!shotsEnabled) return;
    final h = await pumpDesktop(tester, sessions: [web], scope: HostScope.hosts(const {'c-web', 'c-db'}));
    h.shells['s-web']!.answers[_tail] =
        '2026/12/09 10:38:02 [warn] 812#812: *41 upstream timed out (110)\r\n'
        '2026/12/09 10:40:17 [warn] 812#812: *58 upstream timed out (110)\r\n'
        '2026/12/09 10:41:55 [warn] 812#812: *63 upstream timed out (110)\r\n';
    final reel = _Reel('dock-review', h.key);
    await reel.frame(tester, 0.8);

    // The AI button in the pill bar opens the room beside the terminal.
    await tester.tap(find.byKey(const ValueKey('pill-bar-ai')));
    await settle(tester);
    expect(h.container.read(aiPanelOpenProvider), isTrue);
    await reel.motion(tester, 8);
    await reel.frame(tester, 1.0);

    // Claude Code asks to restart nginx: it waits in the room, not over the terminal.
    final restart = mcpCall(h, 'run_command', const {'session_id': 's-web', 'command': _restart, 'wait_seconds': 0});
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-room-waiting')), findsOneWidget);
    expect(find.text(en.mcpRunAllow), findsNothing, reason: 'no dialog over the work');
    await reel.motion(tester, 10);
    await reel.frame(tester, 1.2);

    // The person finishes what they were doing first.
    await typeInto(tester, reel, h.terminals['s-web']!, _tail);
    h.terminals['s-web']!.write('\r\n${h.shells['s-web']!.answers[_tail]}${_promptOf('web-01')}');
    await reel.motion(tester, 6);
    await reel.frame(tester, 1.4);

    // Review: the question in its dialog, then Don't allow.
    await tester.tap(find.byKey(const ValueKey('ai-room-review')));
    await settle(tester);
    expect(find.text(en.mcpRunAllow), findsOneWidget);
    await reel.motion(tester, 6);
    await reel.frame(tester, 2.4);
    await tester.tap(find.text(en.mcpDeny));
    expect((await finish(tester, restart)).isError, isTrue);
    await settle(tester);
    expect(h.shells['s-web']!.typed, isEmpty, reason: 'nothing was typed for Claude Code');
    await reel.motion(tester, 6);
    await reel.frame(tester, 0.8);

    // The room's AI apps tab: the no is in what AI apps did.
    h.container.read(aiRoomTabProvider.notifier).state = AiRoomTab.apps;
    await settle(tester);
    final activity = find.byKey(const ValueKey('mcp-activity'));
    expect(activity, findsOneWidget);
    await tester.ensureVisible(activity);
    await settle(tester);
    await reel.frame(tester, 2.6);
    reel.done();
    await tearDownShell(tester);
  }, variant: _computer);

  testWidgets('computer: Read only for Claude Code: it may read, but a command is refused before asking',
      (tester) async {
    if (!shotsEnabled) return;
    final h = await pumpDesktop(tester, sessions: [web], scope: HostScope.hosts(const {'c-web', 'c-db'}));
    h.shells['s-web']!.answers[_du] = '';
    h.terminals['s-web']!.write('$_du\r\n412M\t/var/log/journal\r\n1.2G\t/var/log/syslog.d\r\n3.1G\t/var/log/nginx\r\n'
        '${_promptOf('web-01')}');
    final reel = _Reel('read-only', h.key);
    await settle(tester);

    // Settings > AI > MCP server: Read only, off, then on.
    h.container.read(settingsPopupOpenProvider.notifier).state = true;
    await settle(tester, 14);
    final toggle = find.byKey(const ValueKey('mcp-app-read-only-$kTokenA'));
    expect(toggle, findsOneWidget);
    await tester.ensureVisible(toggle);
    await settle(tester);
    await reel.frame(tester, 1.6);
    await tester.tap(toggle);
    await settle(tester);
    await reel.motion(tester, 6);
    await reel.frame(tester, 1.8);
    await tester.tap(find.byKey(const ValueKey('settings-popup-close')));
    await settle(tester, 10);
    expect(find.byKey(const ValueKey('settings-popup-close')), findsNothing);

    // The room open on its AI apps tab.
    h.container.read(aiRoomTabProvider.notifier).state = AiRoomTab.apps;
    h.container.read(aiPanelOpenProvider.notifier).state = true;
    await settle(tester);
    await reel.motion(tester, 6);
    await reel.frame(tester, 0.6);

    // Reading the terminal still asks, once.
    final read = mcpCall(h, 'read_output', const {'session_id': 's-web'});
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-room-waiting')), findsOneWidget);
    await reel.motion(tester, 6);
    await reel.frame(tester, 1.2);
    await tester.tap(find.byKey(const ValueKey('ai-room-review')));
    await settle(tester);
    expect(find.text(en.mcpReadAllow), findsOneWidget);
    await reel.frame(tester, 1.6);
    await tester.tap(find.text(en.mcpReadAllow));
    expect((await finish(tester, read)).isError, isFalse);
    await settle(tester);
    await reel.motion(tester, 4);
    await reel.frame(tester, 0.8);

    // A command: refused at once, with nothing asked and nothing typed.
    final rm = await finish(tester, mcpCall(h, 'run_command', const {'session_id': 's-web', 'command': _rm, 'wait_seconds': 0}));
    await settle(tester);
    expect(rm.isError, isTrue);
    expect(find.byKey(const ValueKey('ai-room-waiting')), findsNothing, reason: 'nothing is asked');
    expect(h.shells['s-web']!.typed, isEmpty);
    final activity = find.byKey(const ValueKey('mcp-activity'));
    expect(activity, findsOneWidget);
    await tester.ensureVisible(activity);
    await settle(tester);
    await reel.frame(tester, 3.0);
    reel.done();
    await tearDownShell(tester);
  }, variant: _computer);

  testWidgets('computer: Settings > AI, the provider cards', (tester) async {
    if (!shotsEnabled) return;
    final h = await pumpDesktop(tester, sessions: [web], section: 'assistant');
    final reel = _Reel('providers', h.key);
    h.container.read(settingsPopupOpenProvider.notifier).state = true;
    await settle(tester, 14);
    final cards = find.byKey(const ValueKey('ai-provider'));
    expect(cards, findsOneWidget);
    await reel.frame(tester, 3.0);
    reel.done();
    await tearDownShell(tester);
  }, variant: _computer);

  testWidgets('computer: tab icons, dim inactive panes, the compact session bar, then focus mode', (tester) async {
    if (!shotsEnabled) return;
    final h = await pumpDesktop(tester,
        sessions: [
          web,
          (id: 's-db', connection: 'c-db', label: 'db-01', host: '192.168.10.31', banner: ''),
          (id: 's-nas', connection: 'c-nas', label: 'nas', host: '192.168.10.24', banner: ''),
          (id: 's-build', connection: 'c-build', label: 'build-runner', host: '192.168.10.50', banner: ''),
          (id: 's-pihole', connection: 'c-pihole', label: 'pihole', host: '192.168.10.53', banner: ''),
        ],
        prefs: const {'compact_session_bar': true, 'dim_inactive_panes': true});
    // What each terminal's title says runs there (OSC 2), as the hosts would send it.
    for (final (id, title) in const [
      ('s-web', 'deploy@web-01: htop'),
      ('s-db', 'deploy@db-01: vim /etc/postgresql/16/main/postgresql.conf'),
      ('s-nas', 'deploy@nas: docker compose logs -f'),
      ('s-build', 'deploy@build-runner: git pull'),
    ]) {
      h.container.read(terminalTitleProvider(id).notifier).state = title;
    }
    h.terminals['s-build']!.write('git pull\r\nAlready up to date.\r\n${_promptOf('build-runner')}');
    h.terminals['s-pihole']!.write('pihole status\r\n  [\u2713] FTL is listening on port 53\r\n'
        '  [\u2713] Pi-hole blocking is enabled\r\n${_promptOf('pihole')}');
    // build-runner and pihole side by side in one tab.
    final split = h.container.read(workTabsProvider.notifier).gatherInTab(const ['s-build', 's-pihole']);
    expect(split, isNotNull);
    h.container.read(workTabsProvider.notifier).setActiveTab(split!);
    h.container.read(v3ActiveSessionTabProvider.notifier).state = 's-build';
    await settle(tester);
    final reel = _Reel('polish', h.key);
    await reel.frame(tester, 2.4);

    // The other pane gets the keyboard: the dim moves.
    await tester.tapAt(const Offset(1200, 400));
    await settle(tester);
    await reel.frame(tester, 1.6);

    // Focus mode: the terminals fill the window.
    h.container.read(focusModeProvider.notifier).state = true;
    await settle(tester);
    await reel.motion(tester, 8);
    await reel.frame(tester, 2.4);
    reel.done();
    await tearDownShell(tester);
  }, variant: _computer);

  testWidgets('phone: the AI button on the terminal bar, a command waiting, Don\'t allow', (tester) async {
    if (!shotsEnabled) return;
    realShadows();
    debugPhoneKeysRow = true;
    addTearDown(() => debugPhoneKeysRow = null);
    debugTouchLayout = true;
    addTearDown(() => debugTouchLayout = null);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity_status'), (call) async => null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    FlutterSecureStorage.setMockInitialValues({aiSecretName(AiProviderKind.anthropic): _aiKey});
    SharedPreferences.setMockInitialValues({
      'app_theme_id': 'graphite',
      if (kAppToTerminalThemeId['graphite'] != null) 'terminal_theme': kAppToTerminalThemeId['graphite']!,
      'cursor_blink': false,
      'mcp_host_scopes': '{"ZestSSH AI":{"kind":"all"}}',
      'os_kind_c-web': 'ubuntu',
    });
    final shared = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final at = DateTime(2026, 11, 30);
    await tester.runAsync(() => db.into(db.connections).insert(ConnectionsCompanion.insert(
        id: 'c-web', label: 'web-01', host: '192.168.10.21', colorValue: const Value(0xFFFF7A1A),
        lastConnected: Value(at), createdAt: at, updatedAt: at)));
    tester.view.physicalSize = _phoneSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final fake = FakeAiClient([
      toolReply([call('t1', 'run_command', {'session_id': 's-web', 'command': _du, 'wait_seconds': 0})],
          text: "Let's see what's using the space in /var/log."),
      toolReply([call('t2', 'run_command', {'session_id': 's-web', 'command': _rm, 'wait_seconds': 0})],
          text: 'Old nginx logs take 3.1G. Rotated .gz files can usually go. Shall I delete them?'),
      textReply("Okay, I won't delete anything. To keep fewer of them, lower `rotate` in /etc/logrotate.d/nginx."),
    ]);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(shared),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      healthChecksEnabledProvider.overrideWith((ref) => false),
      appThemeIdProvider.overrideWith((ref) => 'graphite'),
      recordingModeProvider.overrideWith((ref) => false),
      activeSessionsProvider.overrideWith(_Sessions.new),
      connectionHealthProvider.overrideWith((ref) => _Health()),
      // Personal Pro - Squeezed, for this test only.
      isProProvider.overrideWith((ref) => _Pro()),
      scriptConnectorProvider.overrideWithValue(TestConnector((_) => throw StateError('nothing is opened here'))),
      mcpNavigatorProvider.overrideWithValue(() => null),
      aiClientFactoryProvider.overrideWithValue((kind, {required key, baseUrl}) => fake),
    ]);
    addTearDown(container.dispose);
    container.read(databaseSessionProvider.notifier).seed(db);
    container.read(isAppLockedProvider.notifier).state = false;

    final terminal = Terminal(maxLines: 1000);
    final shell = _Shell(terminal, _promptOf('web-01'))
      ..answers[_du] = '412M\t/var/log/journal\r\n1.2G\t/var/log/syslog.d\r\n3.1G\t/var/log/nginx\r\n';
    (container.read(activeSessionsProvider.notifier) as _Sessions).set({
      's-web': SessionState(
        status: SessionStatus.connected,
        connectionId: 'c-web',
        connectionLabel: 'web-01',
        host: '192.168.10.21',
        port: 22,
        username: 'deploy',
        session: TerminalSession(
            id: 's-web', connectionId: 'c-web', terminal: terminal, shell: shell,
            startedAt: DateTime.now().subtract(const Duration(minutes: 12, seconds: 40))),
      ),
    });

    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: graphite.toThemeData(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: const TerminalScreen(sessionId: 's-web'),
        ),
      ),
    ));
    await settle(tester);
    terminal.write('web-01  nginx for the blog\r\n  logs   /var/log/nginx\r\n\r\n'
        '\x1b[33mDisk: / is 91% full\x1b[0m\r\n\r\n${_promptOf('web-01')}');
    await settle(tester);
    final reel = _Reel('phone-dock', key, ratio: _phoneRatio);
    await reel.frame(tester, 1.0);

    // The AI button on the phone's terminal bar.
    final button = find.byIcon(LucideIcons.sparkles);
    expect(button, findsWidgets);
    await tester.tap(button.first);
    await reel.motion(tester, 12);
    await settle(tester);
    await reel.frame(tester, 0.8);

    const question = "why is web-01's disk almost full?";
    final input = find.byKey(const ValueKey('ai-input'));
    for (var i = 2; i <= question.length; i += 2) {
      await tester.enterText(input, question.substring(0, i));
      await tester.pump(const Duration(milliseconds: 33));
      await reel.frame(tester, 1 / 15);
    }
    await tester.enterText(input, question);
    await tester.pump();
    await reel.frame(tester, 0.4);

    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-allow-t1')), findsOneWidget);
    await reel.motion(tester, 6);
    await reel.frame(tester, 1.6);
    await tester.tap(find.byKey(const ValueKey('ai-allow-t1')));
    await settle(tester);
    await reel.motion(tester, 6);
    expect(find.byKey(const ValueKey('ai-allow-t2')), findsOneWidget);
    await reel.frame(tester, 2.6);

    await tester.tap(find.byKey(const ValueKey('ai-deny-t2')));
    await settle(tester);
    expect(shell.typed, ['$_du\r'], reason: 'the rm was denied, so nothing more was typed');
    await reel.motion(tester, 6);
    await reel.frame(tester, 2.6);
    reel.done();

    plainShadows();
    await tester.pumpWidget(const SizedBox());
    container.read(activeSessionsProvider.notifier).state = {};
    await tester.pump(const Duration(hours: 1));
  });

  // ── Sync to your own storage, desktop to phone ─────────────────────────────
  // Both scenes run the app's real sync: the hosts are encrypted on the device (Argon2id, AES-256-GCM)
  // and pushed to, then pulled from, one store. The store is in memory here ([_store]) and stands for
  // the WebDAV share named on screen; nothing reaches a network. No account: a guest, on the free
  // plan, with storage of their own.
  late SecretKey syncDek;
  late SecretKey syncMek;
  late Uint8List syncSalt;
  late Uint8List syncCheck;
  var keysMade = false;
  Future<void> makeKeys() async {
    if (keysMade) return;
    syncSalt = SyncService.generateSalt();
    syncDek = SyncService.generateDek();
    syncMek = await SyncService.deriveKey('demo sync password, not real', syncSalt, params: _fast);
    syncCheck = await SyncService.computeVerificationHash(syncMek);
    keysMade = true;
  }

  List<Override> ownStore(MemoryStoreBackend backend) => [
        syncProviderConfigProvider.overrideWith(_OwnStore.new),
        syncBackendProvider.overrideWithValue(backend),
        // The app's own sync service, minus the account-key check that follows a cycle (no account).
        autoSyncServiceProvider.overrideWith((ref) {
          final service = AutoSyncService(
            syncDataService: ref.watch(syncDataServiceProvider),
            settingsService: ref.watch(settingsServiceProvider),
            secureStorage: ref.watch(secureStorageProvider),
            resolveBackend: () => backend,
          );
          ref.onDispose(service.retire);
          return service;
        }),
      ];

  testWidgets('computer: a new host, synced to my own WebDAV storage', (tester) async {
    if (!shotsEnabled) return;
    await tester.runAsync(makeKeys);
    _store
      ..bytes = null
      ..etag = null;
    final backend = MemoryStoreBackend(_store);
    final h = await pumpDesktop(tester,
        sessions: [web],
        guest: true,
        pro: false,
        section: 'account',
        secure: {'sync_setup_complete': 'true', 'sync_salt': base64Encode(syncSalt)},
        prefs: {'last_sync_time': DateTime.now().subtract(const Duration(hours: 3)).toIso8601String()},
        extra: ownStore(backend));
    final c = h.container;
    // Sync set up earlier on this computer: its keys kept here, the fleet already in the store.
    await tester.runAsync(() async {
      await c.read(autoSyncServiceProvider).storeSyncCredentials(syncDek, syncCheck, argon2Params: _fast);
      final first = await backend.push(
        data: await c.read(syncDataServiceProvider).gatherAll(),
        dek: syncDek,
        salt: syncSalt,
        verificationHash: syncCheck,
        wrappedDekPassword: await SyncService.wrapDek(syncDek, syncMek),
        createOnly: true,
        argon2Params: _fast,
      );
      await c.read(settingsServiceProvider).setSyncServerVersion(first.version);
    });
    // The Hosts page.
    await tester.tap(find.text('Hosts').first);
    await settle(tester, 14);
    expect(find.text('db-01'), findsWidgets, reason: 'the Hosts page lists the fleet');
    final reel = _Reel('sync-desktop', h.key);
    await reel.frame(tester, 1.2);

    // A new host, grafana.
    final at = DateTime(2026, 12, 9, 10, 40);
    await tester.runAsync(() => h.container.read(databaseProvider).into(h.container.read(databaseProvider).connections).insert(
        ConnectionsCompanion.insert(
            id: 'c-grafana', label: 'grafana', host: '192.168.10.60', createdAt: at, updatedAt: at,
            colorValue: const Value(0xFF6C8CFF))));
    await settle(tester);
    await reel.motion(tester, 8);
    await reel.frame(tester, 1.4);

    // Settings > Account: Sync on, storage of my own (WebDAV), then Sync now.
    Redactor.instance.enabled = true;
    addTearDown(() => Redactor.instance.enabled = false);
    c.read(recordingModeProvider.notifier).state = true;
    c.read(settingsJumpProvider.notifier).state = SettingsJumpTarget.account;
    c.read(settingsPopupOpenProvider.notifier).state = true;
    await settle(tester, 14);
    final now = find.text(en.accountSyncNow);
    expect(now, findsOneWidget, reason: 'sync is set up here');
    await tester.runAsync(() => Scrollable.ensureVisible(tester.element(now), alignment: 0.12));
    await settle(tester);
    // This computer's own name (Settings > Account > Devices) is real: recording mode masks it.
    expect(find.text(Platform.localHostname.trim()), findsNothing, reason: "this computer's name never shows");
    await reel.frame(tester, 2.2);
    await tester.tap(now);
    await tester.pump(const Duration(milliseconds: 50));
    await reel.frame(tester, 0.3);
    for (var i = 0; i < 40 && c.read(syncStatusProvider).isSyncing; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 33));
    }
    await settle(tester);
    await reel.motion(tester, 6);
    await reel.frame(tester, 2.0);
    final pulled = await tester.runAsync(() => backend.pull());
    final kept = await tester.runAsync(() => SyncService.decrypt(pulled!.encryptedData, syncDek));
    expect([for (final h in kept!['connections'] as List) (h as Map)['label']], contains('grafana'),
        reason: 'grafana went to the store, encrypted');

    // The store itself: WebDAV, its address and path, the password hidden. (This computer's name
    // is not on this page, so recording mode goes off again and the made-up store shows as it is.)
    Redactor.instance.enabled = false;
    c.read(recordingModeProvider.notifier).state = false;
    c.read(settingsDockProvider.notifier).state = SettingsDock.syncBackend;
    await settle(tester, 12);
    await reel.motion(tester, 6);
    await reel.frame(tester, 2.4);
    final secret = find.byWidgetPredicate(
        (w) => w is EditableText && w.controller.text == 'demo-only-not-a-real-password');
    expect(secret, findsOneWidget);
    expect(find.text(Platform.localHostname.trim()), findsNothing, reason: "this computer's name never shows");
    expect(tester.widget<EditableText>(secret).obscureText, isTrue, reason: 'the password is masked');
    reel.done();
    await tearDownShell(tester);
  }, variant: _computer);

  testWidgets('phone: sync brings the host from my own storage, then I open it', (tester) async {
    if (!shotsEnabled) return;
    expect(_store.bytes, isNotNull, reason: 'the computer scene runs first and fills the store');
    realShadows();
    debugTouchLayout = true;
    addTearDown(() => debugTouchLayout = null);
    debugPhoneKeysRow = true;
    addTearDown(() => debugPhoneKeysRow = null);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity_status'), (call) async => null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    FlutterSecureStorage.setMockInitialValues({'sync_setup_complete': 'true', 'sync_salt': base64Encode(syncSalt)});
    SharedPreferences.setMockInitialValues({
      'app_theme_id': 'graphite',
      if (kAppToTerminalThemeId['graphite'] != null) 'terminal_theme': kAppToTerminalThemeId['graphite']!,
      'cursor_blink': false,
      'os_kind_c-web': 'ubuntu',
      'os_kind_c-db': 'debian',
      'last_sync_time': DateTime.now().subtract(const Duration(hours: 3)).toIso8601String(),
    });
    final shared = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final at = DateTime(2026, 11, 30);
    await tester.runAsync(() async {
      for (final (id, label, host, color) in _fleet) {
        await db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: id, label: label, host: host, colorValue: Value(color), lastConnected: Value(at),
            createdAt: at, updatedAt: at));
      }
    });
    tester.view.physicalSize = _phoneSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final backend = MemoryStoreBackend(_store);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(shared),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      healthChecksEnabledProvider.overrideWith((ref) => false),
      currentUserProvider.overrideWith((_) => null),
      isCloudSyncProvider.overrideWith((ref) => _Juiced(false)),
      authStateProvider.overrideWith((_) => const Stream.empty()),
      appThemeIdProvider.overrideWith((ref) => 'graphite'),
      recordingModeProvider.overrideWith((ref) => false),
      activeSessionsProvider.overrideWith(_Sessions.new),
      connectionHealthProvider.overrideWith((ref) => _Health()),
      syncHealthClockProvider.overrideWith((ref) => Stream.value(DateTime(2026, 12, 9, 10, 44))),
      ...ownStore(backend),
    ]);
    addTearDown(container.dispose);
    container.read(databaseSessionProvider.notifier).seed(db);
    container.read(isAppLockedProvider.notifier).state = false;
    // The phone holds the same keys (set up with the sync password), and has not pulled since grafana.
    await tester.runAsync(
        () => container.read(autoSyncServiceProvider).storeSyncCredentials(syncDek, syncCheck, argon2Params: _fast));

    final terminal = Terminal(maxLines: 1000);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, _) => const HomeScreen()),
      GoRoute(path: '/grafana', builder: (_, _) => const TerminalScreen(sessionId: 's-graf')),
      GoRoute(path: '/:rest(.*)', builder: (_, state) => const SizedBox()),
    ]);
    final key = GlobalKey();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          debugShowCheckedModeBanner: false,
          theme: graphite.toThemeData(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          routerConfig: router,
        ),
      ),
    ));
    await settle(tester, 14);
    final reel = _Reel('sync-phone', key, ratio: _phoneRatio);
    expect(find.text('grafana'), findsNothing);
    await reel.frame(tester, 1.2);

    // Sync: the real pull, merge and push, from the same store.
    await finish(tester, container.read(autoSyncServiceProvider).syncNowManual());
    await settle(tester);
    expect(find.text('grafana'), findsWidgets, reason: 'grafana came from the store');
    await reel.motion(tester, 8);
    await reel.frame(tester, 1.8);

    // Open it: a session on grafana (made up, as every terminal here).
    final shell = _Shell(terminal, _promptOf('grafana'));
    (container.read(activeSessionsProvider.notifier) as _Sessions).set({
      's-graf': SessionState(
        status: SessionStatus.connected,
        connectionId: 'c-grafana',
        connectionLabel: 'grafana',
        host: '192.168.10.60',
        port: 22,
        username: 'deploy',
        session: TerminalSession(
            id: 's-graf', connectionId: 'c-grafana', terminal: terminal, shell: shell,
            startedAt: DateTime.now().subtract(const Duration(seconds: 4))),
      ),
    });
    router.go('/grafana');
    await settle(tester);
    terminal.write('grafana  dashboards for the homelab\r\n  port   3000\r\n\r\n${_promptOf('grafana')}');
    await settle(tester);
    await reel.motion(tester, 6);
    await reel.frame(tester, 2.0);
    reel.done();

    plainShadows();
    await tester.pumpWidget(const SizedBox());
    container.read(activeSessionsProvider.notifier).state = {};
    await tester.pump(const Duration(hours: 1));
  });
}

/// Fails where a text in the picture holds an address outside the demo fleet's 192.168.10.x and
/// 192.168.20.x, or a 10.x or a 172.16/12 one: these pictures are public.
void _assertDemoOnly(String name) {
  final private = RegExp(r'(?<![0-9.])(10\.[0-9]{1,3}|172\.(1[6-9]|2[0-9]|3[01]))\.[0-9]{1,3}\.[0-9]{1,3}(?![0-9])');
  for (final e in find.byWidgetPredicate((w) => w is RichText || w is EditableText, skipOffstage: false).evaluate()) {
    final w = e.widget;
    final text = w is RichText ? w.text.toPlainText() : (w as EditableText).controller.text;
    if (private.hasMatch(text)) throw StateError('An address outside the demo fleet is in $name: "$text"');
  }
}
