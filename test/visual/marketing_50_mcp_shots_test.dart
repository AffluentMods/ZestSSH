import 'dart:async';
import 'dart:convert';
import 'dart:io' show File;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/networks/engine/network_state.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart' show ConnectivityKind;
import 'package:zestssh/features/mcp/mcp_protocol.dart' show McpCaller, McpTool, McpToolResult;
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/mcp_scopes.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/mcp/mcp_tokens.dart' show kMcpTokensKey;
import 'package:zestssh/features/mcp/widgets/mcp_dialogs.dart' show answerMcpRequests;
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
import 'package:zestssh/providers/settings_jump_provider.dart' show settingsPopupOpenProvider;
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
import 'package:zestssh/ui/screens/desktop/widgets/account_attention.dart' show accountSetupNeedsAttentionProvider;

import '../features/mcp/mcp_test_support.dart';
import '../features/scripting/script_test_support.dart' show TestConnector;
import 'shots_util.dart';

/// Marketing video frames for ZestSSH 5.0's "bring your own AI" (MCP), on a computer: an AI app
/// called Claude Code with a token of its own, the hosts it may use (none until chosen), and the
/// questions ZestSSH asks before it reads a session or runs a command. Only ZestSSH's own windows
/// are drawn; the AI app's calls are scripted here (a caller with that app's token calls the real
/// tools), so a caption must not present them as a live run. Personal Pro - Squeezed is turned on by
/// an override in this test only, and the MCP server is shown as listening without opening a port.
/// Every host, address and output is made up, on the website's demo fleet (192.168.10.x):
///
///   flutter test --dart-define=ZEST_SHOTS=true test/visual/marketing_50_mcp_shots_test.dart
///
/// Frames land in build/shots/marketing-5.0/(sequence)/, each sequence with a frames.txt for
/// ffmpeg's concat demuxer:
///
///   ffmpeg -f concat -safe 0 -i frames.txt -vf fps=30,format=yuv420p -c:v libx264 -crf 16 out.mp4
const _dir = 'marketing-5.0';

final _computer = TargetPlatformVariant.only(TargetPlatform.windows);

const _computerSize = Size(1440, 900);

/// 2160 by 1350: room to crop a vertical video out of it.
const _ratio = 1.5;

const _caller = McpCaller(label: 'Claude Code', tokenId: kTokenA);

const _status = 'systemctl status nginx --no-pager | head -5';
const _restart = 'sudo systemctl restart nginx';
const _df = 'df -h /';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Juiced extends StateNotifier<bool> implements CloudSyncStatusNotifier {
  _Juiced() : super(true);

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

/// A shell that answers what is typed with made-up output, as web-01 would.
class _Shell extends ShellService {
  _Shell(this.terminal);

  final Terminal terminal;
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
    terminal.write('$line\r\n${answers[line] ?? ''}$_prompt');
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

const _prompt = '\x1b[32mdeploy@web-01\x1b[0m:\x1b[34m~\x1b[0m\$ ';

const _demoAccount = UserProfile(uid: 'uid-demo', email: 'demo@example.com', displayName: 'Demo');

final _toolsProvider = Provider<McpTools>(McpTools.new);

/// One sequence's frames and how long each is held, written out as frames.txt.
class _Reel {
  _Reel(this.name, this.key);

  final String name;
  final GlobalKey key;
  final _lines = <String>[];
  int _n = 0;
  String? _last;

  Future<void> frame(WidgetTester tester, double seconds) async {
    _assertDemoOnly('$name frame $_n');
    _n++;
    final file = 'f${_n.toString().padLeft(4, '0')}';
    await saveShot(tester, key, '$_dir/$name/$file', pixelRatio: _ratio);
    _lines
      ..add("file '$file.png'")
      ..add('duration ${seconds.toStringAsFixed(4)}');
    _last = file;
  }

  void done() {
    // The concat demuxer holds the last frame only if it is named again.
    if (_last != null) _lines.add("file '$_last.png'");
    File('build/shots/$_dir/$name/frames.txt').writeAsStringSync('${_lines.join('\n')}\n');
  }
}

class _Harness {
  _Harness(this.key, this.container, this.db, this.shell, this.asked);
  final GlobalKey key;
  final ProviderContainer container;
  final AppDatabase db;
  final _Shell shell;
  final List<McpRequest> asked;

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

  Future<_Harness> pumpShell(WidgetTester tester, {HostScope? scope}) async {
    realShadows();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('window_manager'), (call) async {
      switch (call.method) {
        case 'isMaximized':
        case 'isFullScreen':
        case 'isMinimized':
          return false;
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
    });
    SharedPreferences.setMockInitialValues({
      'app_theme_id': 'graphite',
      if (kAppToTerminalThemeId['graphite'] != null) 'terminal_theme': kAppToTerminalThemeId['graphite']!,
      'cursor_blink': false,
      'terminal_font_size': 15.0,
      'settings_last_section': 'ai',
      'os_kind_c-web': 'ubuntu',
      'os_kind_c-db': 'debian',
    });
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final at = DateTime(2026, 11, 30);
    await tester.runAsync(() async {
      for (final (id, label, host, color) in const [
        ('c-web', 'web-01', '192.168.10.21', 0xFFFF7A1A),
        ('c-db', 'db-01', '192.168.10.31', null),
        ('c-nas', 'nas', '192.168.10.24', 0xFF4F9D69),
        ('c-pihole', 'pihole', '192.168.10.53', null),
        ('c-build', 'build-runner', '192.168.10.50', null),
      ]) {
        await db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: id, label: label, host: host, colorValue: Value(color), lastConnected: Value(at),
            createdAt: at, updatedAt: at));
      }
    });
    tester.view.physicalSize = _computerSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      localStateStoreProvider.overrideWithValue(LocalStateStore(db)),
      healthChecksEnabledProvider.overrideWith((ref) => false),
      // A made-up network on the demo fleet's subnet: never this computer's own.
      currentNetworkStateProvider.overrideWith((ref) async => const NetworkState(
          localAddresses: ['192.168.10.12'], connectivityKind: ConnectivityKind.ethernet)),
      currentUserProvider.overrideWith((_) => _demoAccount),
      isCloudSyncProvider.overrideWith((ref) => _Juiced()),
      syncedAvatarUrlProvider.overrideWith((ref) => SyncedAvatarNotifier()),
      authStateProvider.overrideWith((_) => const Stream.empty()),
      accountSetupNeedsAttentionProvider.overrideWith((_) async => false),
      appThemeIdProvider.overrideWith((ref) => 'graphite'),
      recordingModeProvider.overrideWith((ref) => false),
      activeSessionsProvider.overrideWith(_Sessions.new),
      connectionHealthProvider.overrideWith((ref) => _Health()),
      syncHealthClockProvider.overrideWith((ref) => Stream.value(DateTime(2026, 12, 2, 10, 42))),
      // Personal Pro - Squeezed, for this test only.
      isProProvider.overrideWith((ref) => _Pro()),
      mcpEnabledProvider.overrideWith(_On.new),
      mcpServerProvider.overrideWith(_Listening.new),
      scriptConnectorProvider.overrideWithValue(TestConnector((_) => throw StateError('nothing is opened here'))),
      mcpNavigatorProvider.overrideWithValue(() => null),
    ]);
    addTearDown(container.dispose);
    container.read(databaseSessionProvider.notifier).seed(db);
    container.read(isAppLockedProvider.notifier).state = false;
    if (scope != null) {
      await tester.runAsync(() => container.read(mcpScopesProvider.notifier).set(mcpTokenScopeKey(kTokenA), scope));
    }

    final terminal = Terminal(maxLines: 1000);
    final shell = _Shell(terminal)
      ..answers[_status] = '\x1b[1;32m\u25cf\x1b[0m nginx.service - A high performance web server\r\n'
          '     Loaded: loaded (/lib/systemd/system/nginx.service; enabled)\r\n'
          '     Active: \x1b[1;32mactive (running)\x1b[0m since Tue 2026-12-01 08:14:02 UTC; 1 day ago\r\n'
          '   Main PID: 812 (nginx)\r\n'
          '      Tasks: 3 (limit: 2283)\r\n'
      ..answers[_df] = 'Filesystem      Size  Used Avail Use% Mounted on\r\n/dev/vda1        40G   23G   15G  61% /\r\n';

    final asked = <McpRequest>[];
    container.listen<McpRequest?>(mcpRequestProvider, (_, r) {
      if (r != null) asked.add(r);
    });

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
            startedAt: DateTime.now().subtract(const Duration(minutes: 18, seconds: 5))),
      ),
    });
    await settle(tester);
    // web-01's tab in front.
    final tabs = container.read(workTabsProvider.notifier);
    final tab = tabs.tabContaining('s-web');
    if (tab != null) tabs.setActiveTab(tab.id);
    container.read(v3ActiveSessionTabProvider.notifier).state = 's-web';
    container.read(desktopSelectedTabProvider.notifier).state = 0;
    await settle(tester);
    terminal.write('web-01  nginx for the blog\r\n  site   /srv/blog\r\n\r\n$_prompt');
    await settle(tester);
    return _Harness(key, container, db, shell, asked);
  }

  Future<void> tearDownShell(WidgetTester tester) async {
    plainShadows();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 7));
  }

  /// Starts an AI app's call; it waits for the person's answer on screen.
  Future<McpToolResult> call(WidgetTester tester, _Harness h, String name, Map<String, Object?> args) {
    final result = h.tool(name).run(args, _caller);
    return result;
  }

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

  /// Holds on what is on screen, then the next frames ease in.
  Future<void> hold(WidgetTester tester, _Reel reel, double seconds) => reel.frame(tester, seconds);

  testWidgets('computer: Claude Code, its own token, and the hosts it may use (none until chosen)', (tester) async {
    if (!shotsEnabled) return;
    final h = await pumpShell(tester);
    final reel = _Reel('mcp-leash', h.key);
    await hold(tester, reel, 1.0);

    h.container.read(settingsPopupOpenProvider.notifier).state = true;
    await settle(tester, 14);
    final apps = find.byKey(const ValueKey('mcp-apps'));
    expect(apps, findsOneWidget);
    await tester.ensureVisible(apps);
    await settle(tester);
    expect(find.byKey(const ValueKey('mcp-app-$kTokenA')), findsOneWidget);
    expect(find.text(en.mcpScopeNone), findsWidgets, reason: 'a new AI app reaches no hosts until they are chosen');
    await hold(tester, reel, 2.4);

    await tester.tap(find.byKey(const ValueKey('mcp-scope-choose-$kTokenA')));
    await settle(tester);
    await hold(tester, reel, 1.4);
    await tester.tap(find.byKey(const ValueKey('mcp-scope-hosts')));
    await settle(tester);
    await hold(tester, reel, 0.8);
    await tester.tap(find.byKey(const ValueKey('mcp-scope-host-c-web')));
    await settle(tester);
    await hold(tester, reel, 0.7);
    await tester.tap(find.byKey(const ValueKey('mcp-scope-host-c-db')));
    await settle(tester);
    await hold(tester, reel, 1.4);
    await tester.tap(find.text(en.save).last);
    await settle(tester, 10);
    expect(h.container.read(mcpScopesProvider)[mcpTokenScopeKey(kTokenA)]?.ids, {'c-web', 'c-db'});
    await hold(tester, reel, 1.6);

    // Claude Code asks for the host list: only the two it may use come back, and the call is kept in
    // what AI apps did.
    final listed = await finish(tester, call(tester, h, 'list_hosts', const {}));
    final names = [for (final x in (listed.structured! as Map)['hosts'] as List) (x as Map)['name']];
    expect(names.toSet(), {'web-01', 'db-01'});
    await settle(tester);
    final activity = find.byKey(const ValueKey('mcp-activity'));
    expect(activity, findsOneWidget);
    await tester.ensureVisible(activity);
    await settle(tester);
    await hold(tester, reel, 2.6);
    reel.done();
    await tearDownShell(tester);
  }, variant: _computer);

  testWidgets('computer: Claude Code asks to read web-01, to run a command (allowed) and a restart (not allowed)',
      (tester) async {
    if (!shotsEnabled) return;
    final h = await pumpShell(tester, scope: HostScope.hosts(const {'c-web', 'c-db'}));
    final reel = _Reel('mcp-asks', h.key);
    await hold(tester, reel, 1.2);

    // Read the session: asked once, for this session.
    final read = call(tester, h, 'read_output', const {'session_id': 's-web'});
    await settle(tester);
    expect(find.text(en.mcpReadAllow), findsOneWidget);
    await hold(tester, reel, 2.2);
    await tester.tap(find.text(en.mcpReadAllow));
    expect((await finish(tester, read)).isError, isFalse);
    await settle(tester, 8);
    await hold(tester, reel, 0.6);

    // A command: typed only once that very command is allowed.
    final status = call(tester, h, 'run_command', const {'session_id': 's-web', 'command': _status, 'wait_seconds': 1});
    await settle(tester);
    expect(find.text(en.mcpRunAllow), findsOneWidget);
    expect(h.shell.typed, isEmpty);
    await hold(tester, reel, 2.6);
    await tester.tap(find.text(en.mcpRunAllow));
    expect((await finish(tester, status)).isError, isFalse);
    await settle(tester);
    await hold(tester, reel, 2.0);

    // A restart: the person says no, and nothing is typed.
    final restart = call(tester, h, 'run_command', const {'session_id': 's-web', 'command': _restart, 'wait_seconds': 0});
    await settle(tester);
    expect(find.text(en.mcpRunAllow), findsOneWidget);
    await hold(tester, reel, 2.8);
    await tester.tap(find.text(en.mcpDeny));
    expect((await finish(tester, restart)).isError, isTrue);
    await settle(tester);
    expect(h.shell.typed, ['$_status\r'], reason: 'only the allowed command was typed');
    await hold(tester, reel, 1.4);

    // What the AI app did, in Settings > AI apps.
    h.container.read(settingsPopupOpenProvider.notifier).state = true;
    await settle(tester, 14);
    final activity = find.byKey(const ValueKey('mcp-activity'));
    expect(activity, findsOneWidget);
    await tester.ensureVisible(activity);
    await settle(tester);
    await hold(tester, reel, 3.2);
    reel.done();
    await tearDownShell(tester);
  }, variant: _computer);

  testWidgets('computer: locking ZestSSH takes back the question on screen and what was allowed before',
      (tester) async {
    if (!shotsEnabled) return;
    final h = await pumpShell(tester, scope: HostScope.hosts(const {'c-web', 'c-db'}));
    final reel = _Reel('mcp-lock', h.key);

    final read = call(tester, h, 'read_output', const {'session_id': 's-web'});
    await settle(tester);
    await tester.tap(find.text(en.mcpReadAllow));
    expect((await finish(tester, read)).isError, isFalse);
    expect(h.asked, hasLength(1));
    await settle(tester, 8);
    await hold(tester, reel, 0.8);

    // A command waits for an answer; the app locks.
    final df = call(tester, h, 'run_command', const {'session_id': 's-web', 'command': _df, 'wait_seconds': 0});
    await settle(tester);
    expect(find.text(en.mcpRunAllow), findsOneWidget);
    await hold(tester, reel, 2.4);
    h.container.read(isAppLockedProvider.notifier).state = true;
    final taken = await finish(tester, df);
    await settle(tester);
    expect(taken.isError, isTrue);
    expect(find.text(en.mcpRunAllow), findsNothing, reason: 'the question is taken back');
    expect(h.shell.typed, isEmpty);
    await hold(tester, reel, 1.6);

    // Unlocked: reading the session asks again (what was allowed before the lock no longer counts).
    h.container.read(isAppLockedProvider.notifier).state = false;
    await settle(tester);
    final again = call(tester, h, 'read_output', const {'session_id': 's-web'});
    await settle(tester);
    expect(find.text(en.mcpReadAllow), findsOneWidget);
    expect(h.asked.whereType<McpReadRequest>(), hasLength(2));
    await hold(tester, reel, 2.4);
    await tester.tap(find.text(en.mcpDeny));
    await finish(tester, again);
    reel.done();
    await tearDownShell(tester);
  }, variant: _computer);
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
