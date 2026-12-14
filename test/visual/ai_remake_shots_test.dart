import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/features/ai/widgets/ai_panel.dart';
import 'package:zestssh/features/mcp/mcp_in_app_mode.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/scripting/script_runs.dart' show scriptConnectorProvider;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/ui/screens/terminal/terminals_shown.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import '../features/ai/ai_test_support.dart';
import '../features/scripting/script_test_support.dart' show TestConnector;
import 'shots_util.dart';

/// The ZestSSH AI panel as 5.4 draws it (the context card, the question card, one line per tool
/// call, the empty conversation), with the real fonts. Off unless asked for:
///
///   flutter test --dart-define=ZEST_SHOTS=true test/visual/ai_remake_shots_test.dart
///
/// Pictures land in build/shots/ai54-*.png. Hosts, commands and output are made up.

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
  void write(Uint8List data) => terminal.write('${utf8.decode(data).replaceAll('\r', '')}\r\n');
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

  Future<ProviderContainer> start(WidgetTester tester, GlobalKey shot,
      {required Size size, List<Object> replies = const [], String screen = '', AiPermissionMode? mode}) async {
    await loadShotFonts();
    FlutterSecureStorage.setMockInitialValues({aiSecretName(AiProviderKind.anthropic): 'sk-ant-shots-demo-0000'});
    SharedPreferences.setMockInitialValues({
      'mcp_host_scopes': '{"ZestSSH AI":{"kind":"hosts","ids":["h1","h2"]}}',
      if (mode != null) kAiPermissionModeKey: mode.name,
    });
    final prefs = await SharedPreferences.getInstance();
    final tree = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(tree.close);
    final container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-demo', email: 'demo@example.com')),
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      scriptConnectorProvider.overrideWithValue(TestConnector((_) => throw StateError('nothing is opened here'))),
      mcpNavigatorProvider.overrideWithValue(() => null),
      aiClientFactoryProvider.overrideWithValue((kind, {required key, baseUrl}) => FakeAiClient(replies)),
    ]);
    addTearDown(container.dispose);
    container.read(databaseSessionProvider.notifier).seed(tree);
    final at = DateTime(2026, 12, 1);
    await tester.runAsync(() async {
      await tree.into(tree.connections).insert(
          ConnectionsCompanion.insert(id: 'h1', label: 'web-01', host: '192.0.2.11', createdAt: at, updatedAt: at));
      await tree.into(tree.connections).insert(
          ConnectionsCompanion.insert(id: 'h2', label: 'db-01', host: '192.0.2.21', createdAt: at, updatedAt: at));
    });
    final terminal = Terminal()..write('$screen\$ ');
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
        theme: ThemeData.dark().copyWith(textTheme: ThemeData.dark().textTheme.apply(fontFamily: 'GeistSans')),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: RepaintBoundary(
          key: shot,
          child: Scaffold(
            backgroundColor: AppColors.v3Surface,
            body: DefaultTextStyle.merge(style: const TextStyle(fontFamily: 'GeistSans'), child: const AiPanel()),
          ),
        ),
      ),
    ));
    await settle(tester);
    return container;
  }

  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(minutes: 10));
    await tester.binding.setSurfaceSize(null);
  }

  setUp(() {
    TerminalsShown.add('s1');
    debugTouchLayout = true;
  });
  tearDown(() {
    TerminalsShown.remove('s1');
    debugTouchLayout = null;
  });

  testWidgets('empty, an error on screen', (tester) async {
    final shot = GlobalKey();
    // (The touch layout: the session in front is the one shown, so the heading names it.)
    await start(tester, shot,
        size: const Size(420, 640),
        screen: "\$ psql -c 'select 1'\r\npsql: error: connection to server failed: No such file or directory\r\n");
    debugTouchLayout = true;
    await saveShot(tester, shot, 'ai54-empty', pixelRatio: 2);
    await end(tester);
  }, skip: !shotsEnabled);

  testWidgets('a question, after a read', (tester) async {
    final shot = GlobalKey();
    debugTouchLayout = false;
    await start(tester, shot,
        size: const Size(420, 860),
        mode: AiPermissionMode.readsOnItsOwn,
        screen: 'worker[31877]: Error: connect ECONNREFUSED 192.0.2.40:6379\r\n',
        replies: [
          toolReply([call('t1', 'read_output', {'session_id': 's1', 'lines': 40})],
              text: 'Let me look at what the terminal shows.'),
          toolReply([call('t2', 'run_command', {'session_id': 's1', 'command': 'sudo systemctl stop app-worker', 'wait_seconds': 0})],
              text: 'The worker cannot reach the cache at 192.0.2.40:6379, exits, and systemd starts it again every few '
                  'seconds: that loop is the load. Stopping it brings the load down; then the cache needs a look.'),
        ]);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Why is web-01 slow?');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester, 40);
    debugTouchLayout = true;
    await saveShot(tester, shot, 'ai54-question', pixelRatio: 2);
    await end(tester);
  }, skip: !shotsEnabled);

  testWidgets('phone: the same question', (tester) async {
    final shot = GlobalKey();
    await start(tester, shot,
        size: const Size(390, 760),
        mode: AiPermissionMode.readsOnItsOwn,
        replies: [
          toolReply([call('t2', 'run_command', {'session_id': 's1', 'command': 'sudo systemctl stop app-worker', 'wait_seconds': 0})],
              text: 'The worker restarts every few seconds, which keeps the load high. Stopping it ends the loop.'),
        ]);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Why is web-01 slow?');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester, 40);
    await saveShot(tester, shot, 'ai54-phone', pixelRatio: 2);
    await end(tester);
  }, skip: !shotsEnabled);
}
