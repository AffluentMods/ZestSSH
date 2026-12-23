// ignore_for_file: invalid_use_of_protected_member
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
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/mcp_scopes.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/mcp/mcp_tokens.dart';
import 'package:zestssh/features/mcp/widgets/mcp_settings_parts.dart';
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/features/scripting/script_runs.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_service.dart';

import '../scripting/script_test_support.dart';
import 'mcp_test_support.dart';

/// Read only (5.1.0): an AI app the person made read only is listed only the tools that change
/// nothing, and the others refuse it before any question (read_only), a call already waiting on the
/// person included; its reads are still asked; another app is untouched; the switch is kept with the
/// app's token. Names and addresses are made up.

class _Shell extends ShellService {
  _Shell(this.terminal);

  final Terminal terminal;
  final typed = <String>[];

  @override
  Future<void> connect() async {}
  @override
  Future<void> disconnect() async {}
  @override
  Stream<Uint8List> get stdout => const Stream.empty();
  @override
  Stream<Uint8List> get stderr => const Stream.empty();
  @override
  void write(Uint8List data) => typed.add(utf8.decode(data));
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
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _toolsProvider = Provider<McpTools>(McpTools.new);

const _reads = ['list_hosts', 'list_sessions', 'read_output', 'list_scripts', 'read_script'];
const _changes = ['open_session', 'run_command', 'run_script', 'propose_script'];

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late ProviderContainer container;
  late AppDatabase tree;
  late McpTools tools;
  late _Shell web;
  late TestConnector connector;
  final asked = <McpRequest>[];
  var hold = false;
  const claude = McpCaller(label: 'Claude Code', tokenId: kTokenA);
  const cursor = McpCaller(label: 'Cursor', tokenId: kTokenB);

  Future<void> setUpWith({bool claudeReadOnly = true}) async {
    asked.clear();
    hold = false;
    FlutterSecureStorage.setMockInitialValues({
      kMcpTokensKey: keptTokens([
        appToken(kTokenA, 'zmcp_a').withReadOnly(claudeReadOnly),
        appToken(kTokenB, 'zmcp_b', label: 'Cursor'),
      ]),
    });
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    final shell = ScriptedShell()..onLine = answerRun;
    shell.print(kPrompt);
    connector = TestConnector((_) async => shell);
    container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-me', email: 'me@example.com')),
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro(true)),
      scriptConnectorProvider.overrideWithValue(connector),
      mcpNavigatorProvider.overrideWithValue(() => null),
    ]);
    container.read(databaseSessionProvider.notifier).seed(tree);
    final at = DateTime(2026, 12, 1);
    await tree.into(tree.connections).insert(
        ConnectionsCompanion.insert(id: 'h1', label: 'web-01', host: '10.50.0.11', createdAt: at, updatedAt: at));
    await tree.scriptsDao.insertScript(ScriptsCompanion.insert(
        id: 'sc1', name: 'Uptime', createdAt: at, updatedAt: at, source: "console.log('hi');"));
    web = _Shell(Terminal()..write('deploy@web-01:~\$ '));
    container.read(activeSessionsProvider.notifier).state = {
      's1': SessionState(
        status: SessionStatus.connected,
        connectionId: 'h1',
        connectionLabel: 'web-01',
        session: TerminalSession(id: 's1', connectionId: 'h1', terminal: web.terminal, shell: web, startedAt: at),
      ),
    };
    container.listen<McpRequest?>(mcpRequestProvider, (_, request) {
      if (request == null) return;
      asked.add(request);
      if (!hold) request.reply(true);
    });
    container.read(isAppLockedProvider.notifier).state = false;
    for (final token in [kTokenA, kTokenB]) {
      await container.read(mcpScopesProvider.notifier).set(mcpTokenScopeKey(token), const HostScope.all());
    }
    await container.read(mcpTokensProvider.future);
    tools = container.read(_toolsProvider);
  }

  tearDown(() async {
    container.read(activeSessionsProvider.notifier).state = {};
    container.dispose();
    await tree.close();
  });

  McpTool tool(String name) => tools.all().singleWhere((t) => t.name == name);
  Map<String, Object?> argsOf(String name) => switch (name) {
        'open_session' => const {'host_id': 'h1'},
        'run_command' => const {'session_id': 's1', 'command': 'uptime', 'wait_seconds': 0},
        'run_script' => const {'script_id': 'sc1'},
        'propose_script' => const {'name': 'Mine', 'source': "console.log('x');"},
        'read_output' => const {'session_id': 's1'},
        'read_script' => const {'script_id': 'sc1'},
        _ => const {},
      };

  test('the tools that change nothing are the five reads, by the table the server is made from', () async {
    await setUpWith();
    expect([for (final t in tools.all()) if (t.readOnly) t.name], _reads);
    expect([for (final t in tools.all()) if (!t.readOnly) t.name], _changes);
  });

  test('tools/list: a read-only app is offered only the reads; another app every tool', () async {
    await setUpWith();
    final protocol = McpProtocol(
        serverName: 'ZestSSH', serverVersion: 't', instructions: '', tools: tools.all, toolsFor: tools.forCaller);
    Future<List<String>> listed(String token) async {
      final r = await protocol.handle(
        'POST',
        const {'content-type': 'application/json'},
        jsonEncode({'jsonrpc': '2.0', 'id': 1, 'method': 'tools/list'}),
        newSessionId: () => 'x',
        tokenId: token,
      );
      return [for (final t in ((r.json!['result']! as Map)['tools'] as List).cast<Map>()) t['name'] as String];
    }

    expect(await listed(kTokenA), _reads);
    expect(await listed(kTokenB), [..._reads.take(2), 'open_session', 'read_output', 'run_command', 'list_scripts',
        'run_script', 'read_script', 'propose_script']);
  });

  test('every tool that changes something refuses a read-only app before any question, and says so in the '
      'activity log; another app is not touched', () async {
    await setUpWith();
    for (final name in _changes) {
      final r = await tool(name).run(argsOf(name), claude);
      expect((r.isError, r.text.startsWith('read_only: ')), (true, true), reason: name);
      expect(r.text, contains('Settings > AI > MCP server'), reason: name);
    }
    expect(asked, isEmpty, reason: 'nothing was asked');
    expect(web.typed, isEmpty);
    expect(connector.asked, 0, reason: 'no host was dialled');
    expect(await tree.scriptsDao.countDrafts(), 0, reason: 'no draft was left');
    await pumpEventQueue();
    final log = [for (final e in await tree.activityLogDao.getAll()) (e.action, e.actorName, e.outcome)];
    expect(log.toSet(), {for (final name in _changes) (name, 'Claude Code', 'refused')});
    // What AI apps did (5.2): each names what it was for and says read only refused it.
    final history = {for (final e in await tree.automationHistoryDao.getAll()) e.action: e};
    expect({for (final name in _changes) name: (history['mcp_$name']!.connectionId, history['mcp_$name']!.command)}, {
      'open_session': ('h1', ''),
      'run_command': ('h1', 'uptime'),
      'run_script': ('', 'Uptime'),
      'propose_script': ('', 'Mine'),
    });
    final en = lookupAppLocalizations(const Locale('en'));
    for (final name in _changes) {
      final e = history['mcp_$name']!;
      expect(e.stderr, kMcpReadOnlyRefused, reason: name);
      expect(mcpActionText(en, e.action, success: e.success, reason: e.stderr), endsWith('(refused: read only)'),
          reason: name);
    }
    expect(mcpActionText(en, 'mcp_run_command', success: false), endsWith('(not done)'), reason: 'another refusal');

    // Cursor is not read only: asked, and typed.
    final ran = await tool('run_command').run(argsOf('run_command'), cursor);
    expect(ran.isError, isFalse);
    expect(web.typed.single, contains('uptime'));
  });

  test("a read-only app's reads are still asked and still read", () async {
    await setUpWith();
    expect((await tool('list_hosts').run(const {}, claude)).isError, isFalse);
    final out = await tool('read_output').run(argsOf('read_output'), claude);
    expect(out.isError, isFalse);
    expect(out.text, contains('web-01'));
    final script = await tool('read_script').run(argsOf('read_script'), claude);
    expect(script.isError, isFalse);
    expect(script.text, contains("console.log('hi')"));
    expect(asked, hasLength(2), reason: 'the session and the script, each asked');
  });

  test('made read only while a command waits on the person: a yes types nothing', () async {
    await setUpWith(claudeReadOnly: false);
    hold = true;
    final waiting = tool('run_command').run(argsOf('run_command'), claude);
    await pumpEventQueue();
    expect(asked, hasLength(1));
    await container.read(mcpTokensProvider.notifier).setReadOnly(kTokenA, true);
    asked.single.reply(true);
    final r = await waiting;
    expect((r.isError, r.text.startsWith('read_only: ')), (true, true));
    expect(web.typed, isEmpty);
  });

  test('made read only while reading waits on the person: the read still goes', () async {
    await setUpWith(claudeReadOnly: false);
    hold = true;
    final waiting = tool('read_output').run(argsOf('read_output'), claude);
    await pumpEventQueue();
    await container.read(mcpTokensProvider.notifier).setReadOnly(kTokenA, true);
    asked.single.reply(true);
    expect((await waiting).isError, isFalse);
  });

  test("made read only while its script runs: the run's next question, allowed, opens nothing", () async {
    await setUpWith(claudeReadOnly: false);
    final at = DateTime(2026, 12, 1);
    await tree.scriptsDao.insertScript(ScriptsCompanion.insert(id: 'sc2', name: 'Open', createdAt: at, updatedAt: at,
        source: "const s = await zest.session.open('h1'); console.log('opened');"));
    hold = true;
    final run = tool('run_script').run(const {'script_id': 'sc2'}, claude);
    Future<void> until(int n) async {
      for (var i = 0; i < 200 && asked.length < n; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(asked, hasLength(n));
    }

    await until(1);
    expect(asked.single, isA<McpScriptPlanRequest>());
    asked.single.reply(true);
    await until(2);
    expect(asked.last, isA<McpScriptQuestionRequest>(), reason: 'the run asks before opening web-01');
    await container.read(mcpTokensProvider.notifier).setReadOnly(kTokenA, true);
    asked.last.reply(true);
    final r = await run;
    expect(r.text, contains('not allowed to open web-01'));
    expect(r.text, contains('(it printed nothing)'));
    expect(connector.asked, 0, reason: 'web-01 was never dialled');
  });

  test('the switch is kept with the token in the keychain, and read back; turned off, the app may ask again',
      () async {
    await setUpWith(claudeReadOnly: false);
    final notifier = container.read(mcpTokensProvider.notifier);
    await notifier.setReadOnly(kTokenA, true);
    final kept = await container.read(secureStorageProvider).read(key: kMcpTokensKey);
    final back = [for (final e in jsonDecode(kept!) as List) McpAppToken.fromJson(e)!];
    expect({for (final t in back) t.id: t.readOnly}, {kTokenA: true, kTokenB: false});
    // Its last use does not lose it.
    notifier.used(kTokenA, DateTime(2026, 12, 2, 9));
    expect(container.read(mcpTokensProvider).value!.first.readOnly, isTrue);
    expect((await tool('run_command').run(argsOf('run_command'), claude)).text, startsWith('read_only: '));
    await notifier.setReadOnly(kTokenA, false);
    final ran = await tool('run_command').run(argsOf('run_command'), claude);
    expect(ran.isError, isFalse);
    expect(web.typed.single, contains('uptime'));
    // A token kept before 5.1.0 has no such field: not read only.
    expect(McpAppToken.fromJson(appToken(kTokenA, 'zmcp_a').toJson())!.readOnly, isFalse);
    expect(appToken(kTokenA, 'zmcp_a').toJson().containsKey('readOnly'), isFalse);
  });

  test('the in-app AI has no token and is never read only', () async {
    await setUpWith();
    await container.read(mcpScopesProvider.notifier).set(kInAppAiName, const HostScope.all());
    final r = await tool('run_command').run(argsOf('run_command'), const McpCaller.inApp());
    expect(r.text, isNot(startsWith('read_only')));
  });

  testWidgets('Settings > AI apps: a Read only switch on each app, kept by its token', (tester) async {
    await tester.runAsync(() => setUpWith(claudeReadOnly: false));
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: Locale('en'),
        home: Scaffold(body: McpAppsList()),
      ),
    ));
    await tester.pump();
    final en = lookupAppLocalizations(const Locale('en'));
    expect(find.text(en.mcpAppReadOnly), findsNWidgets(2));
    expect(find.text(en.mcpAppReadOnlyNote), findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('mcp-app-read-only-$kTokenA')));
    for (var i = 0; i < 10 && !container.read(mcpTokensProvider).value!.first.readOnly; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect({for (final t in container.read(mcpTokensProvider).value!) t.id: t.readOnly}, {kTokenA: true, kTokenB: false});
  });
}
