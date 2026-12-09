// ignore_for_file: invalid_use_of_protected_member
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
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
import 'package:zestssh/features/scripting/script_service.dart' show ScriptStore;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_service.dart';

import '../scripting/script_test_support.dart';
import 'mcp_test_support.dart';

/// Host scopes (5.0, step 5.4): which of the person's hosts each AI app and each script may reach,
/// held to in the shared layer before any question: a host outside is never offered and is refused
/// (out_of_scope) where it is named, a new AI app reaches none, a change counts from the next call (one
/// waiting on a question included), and a scope is kept. Names and addresses are made up.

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

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late ProviderContainer container;
  late AppDatabase tree;
  late McpTools tools;
  late _Shell web;
  late _Shell db;
  late TestConnector connector;
  late SharedPreferences prefs;
  final asked = <McpRequest>[];
  var hold = false;
  // Two AI apps, each its token (5.0, a token per app): a scope is kept by the token's id.
  const caller = McpCaller(label: 'Claude Code', tokenId: kTokenA);
  const cursor = McpCaller(label: 'Cursor', tokenId: kTokenB);

  Future<void> setUpWith(Map<String, Object> stored, {Map<String, String> keychain = const {}}) async {
    asked.clear();
    hold = false;
    FlutterSecureStorage.setMockInitialValues({...keychain});
    SharedPreferences.setMockInitialValues(stored);
    prefs = await SharedPreferences.getInstance();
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
    final at = DateTime(2026, 11, 1);
    await tree.into(tree.connectionGroups).insert(ConnectionGroupsCompanion.insert(id: 'g1', name: 'Web', createdAt: at));
    for (final (id, label, host, group) in const [
      ('h1', 'web-01', '10.50.0.11', 'g1'),
      ('h2', 'db-01', '10.50.0.21', null),
    ]) {
      await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: id, label: label, host: host, createdAt: at, updatedAt: at).copyWith(groupId: Value(group)));
    }
    web = _Shell(Terminal()..write('deploy@web-01:~\$ '));
    db = _Shell(Terminal()..write('deploy@db-01:~\$ '));
    container.read(activeSessionsProvider.notifier).state = {
      for (final (id, conn, label, shell) in [('s1', 'h1', 'web-01', web), ('s2', 'h2', 'db-01', db)])
        id: SessionState(
          status: SessionStatus.connected,
          connectionId: conn,
          connectionLabel: label,
          session: TerminalSession(id: id, connectionId: conn, terminal: shell.terminal, shell: shell, startedAt: at),
        ),
    };
    container.listen<McpRequest?>(mcpRequestProvider, (_, request) {
      if (request == null) return;
      asked.add(request);
      if (!hold) request.reply(true);
    });
    container.read(isAppLockedProvider.notifier).state = false;
    tools = container.read(_toolsProvider);
  }

  tearDown(() async {
    container.read(activeSessionsProvider.notifier).state = {};
    container.dispose();
    await tree.close();
  });

  McpTool tool(String name) => tools.all().singleWhere((t) => t.name == name);
  Future<void> scope(HostScope s, {String token = kTokenA}) =>
      container.read(mcpScopesProvider.notifier).set(mcpTokenScopeKey(token), s);
  HostScope kept(String token) => container.read(mcpScopesProvider.notifier).of(mcpTokenScopeKey(token));
  List<String> listed(McpToolResult r) => [for (final h in ((r.structured! as Map)['hosts'] as List).cast<Map>()) h['id'] as String];

  test('a new AI app reaches no host until the person chooses: list_hosts says so, every tool refuses', () async {
    await setUpWith(const {});
    final r = await tool('list_hosts').run(const {}, caller);
    expect(listed(r), isEmpty);
    expect(r.text, contains('has not chosen any hosts for Claude Code yet'));
    final open = await tool('open_session').run(const {'host_id': 'h1'}, caller);
    expect(open.text, startsWith('out_of_scope: web-01'));
    expect(open.structured, isNull, reason: 'the host to allow is for the in-app AI\'s card alone, never sent to an app');
    expect(asked, isEmpty, reason: 'refused before any question');
  });

  test('a host out of scope: never listed, refused by every tool before a question, and by every script call',
      () async {
    await setUpWith(const {});
    await scope(HostScope.hosts(['h1']));
    expect(listed(await tool('list_hosts').run(const {}, caller)), ['h1']);
    final sessions = ((await tool('list_sessions').run(const {}, caller)).structured! as Map)['sessions'] as List;
    expect([for (final s in sessions.cast<Map>()) s['session_id']], ['s1']);
    for (final (name, args) in [
      ('open_session', const {'host_id': 'h2'}),
      ('read_output', const {'session_id': 's2'}),
      ('run_command', const {'session_id': 's2', 'command': 'uptime', 'wait_seconds': 0}),
    ]) {
      final r = await tool(name).run(args, caller);
      expect((r.isError, r.text.startsWith('out_of_scope: db-01')), (true, true), reason: name);
    }
    expect(asked, isEmpty);
    expect(db.typed, isEmpty);
    // In scope, as before: asked, and typed once allowed.
    await tool('run_command').run(const {'session_id': 's1', 'command': 'uptime', 'wait_seconds': 0}, caller);
    expect(web.typed.single, contains('uptime'));

    // A script an AI app runs reaches only the app's scope too: its hosts.list, and opening one outside.
    final at = DateTime(2026, 11, 23);
    // (It opens web-01 first: with no scope of its own, the run is held to the hosts its plan names.)
    await tree.scriptsDao.insertScript(ScriptsCompanion.insert(id: 'sc1', name: 'Both', createdAt: at, updatedAt: at, source: '''
await zest.session.open('h1');
const ids = (await zest.hosts.list()).map(h => h.id);
let other = 'opened';
try { await zest.session.open('h2'); } catch (e) { other = e.code; }
console.log(JSON.stringify([ids, other]));'''));
    asked.clear();
    final run = await tool('run_script').run(const {'script_id': 'sc1'}, caller);
    expect(run.text, contains('[["h1"],"out_of_scope"]'));
    expect(connector.asked, 1, reason: 'web-01 only: db-01 was never dialled');
  });

  test("a script's own scope: its hosts.list and its opens, in the dry run and the run; none set, the hosts its "
      'plan names', () async {
    await setUpWith(const {});
    final at = DateTime(2026, 11, 23);
    await tree.scriptsDao.insertScript(ScriptsCompanion.insert(id: 'sc1', name: 'Group', createdAt: at, updatedAt: at, source: '''
const ids = (await zest.hosts.list()).map(h => h.id);
let db = 'opened';
try { await zest.session.open('h2'); } catch (e) { db = e.code; }
console.log(JSON.stringify([ids, db]));'''));
    await ScriptStore(container.read).setScope('sc1', HostScope.groups(['g1']));
    final script = (await tree.scriptsDao.getById('sc1'))!;
    expect(HostScope.decode(script.scope), HostScope.groups(['g1']), reason: 'kept with the script');
    final printed = <String>[];
    await runScriptOnSavedHosts(container.read, script.source,
        approvePlan: (_, _) async => true, ask: (_) async => true, onOutput: printed.add, scope: HostScope.decode(script.scope));
    expect(printed.single, '[["h1"],"out_of_scope"]', reason: 'the group Web: web-01 only');
  });

  test('a changed scope takes effect on the next call, a question already waiting included', () async {
    await setUpWith(const {});
    await scope(const HostScope.all());
    hold = true;
    final waiting = tool('run_command').run(const {'session_id': 's1', 'command': 'uptime', 'wait_seconds': 0}, caller);
    await pumpEventQueue();
    expect(asked, hasLength(1));
    // Taken out while the question is up, then allowed: nothing is typed.
    await scope(HostScope.hosts(['h2']));
    asked.single.reply(true);
    final r = await waiting;
    expect(r.text, startsWith('out_of_scope: web-01'));
    expect(web.typed, isEmpty);
    expect(listed(await tool('list_hosts').run(const {}, caller)), ['h2']);
    // Another app's scope is its own.
    expect(listed(await tool('list_hosts').run(const {}, cursor)), isEmpty);
  });

  test('reading a session allowed while the host was taken out of scope is not kept: back in scope, it is asked '
      'again', () async {
    await setUpWith(const {});
    await scope(const HostScope.all());
    hold = true;
    final waiting = tool('read_output').run(const {'session_id': 's1'}, caller);
    await pumpEventQueue();
    expect(asked, hasLength(1));
    await scope(HostScope.hosts(['h2']));
    asked.single.reply(true);
    expect((await waiting).text, startsWith('out_of_scope: web-01'));
    // Put back: the yes given for a host out of scope does not count.
    await scope(const HostScope.all());
    hold = false;
    final again = await tool('read_output').run(const {'session_id': 's1'}, caller);
    expect(asked, hasLength(2), reason: 'the person is asked again');
    expect(again.isError, isFalse);
    expect(again.text, contains('web-01'));
  });

  test('a scope is kept on this computer, and read back as it was; what is not one is none, never more', () async {
    await setUpWith(const {});
    await scope(HostScope.groups(['g1']));
    await scope(const HostScope.all(), token: kTokenB);
    final stored = prefs.getString(kMcpScopesKey)!;
    container.dispose();
    await tree.close();
    await setUpWith({kMcpScopesKey: stored});
    expect(kept(kTokenA), HostScope.groups(['g1']));
    expect(kept(kTokenB), const HostScope.all());
    expect(kept('cccccccccccccccc'), const HostScope.none());
    for (final bad in ['{', '{"kind":"everything"}', '[]', '{"kind":"hosts","ids":[3]}']) {
      final s = HostScope.decode(bad);
      expect(s.allows('h1', 'g1'), isFalse, reason: bad);
    }
  });

  testWidgets("Settings > AI apps: each app's hosts, chosen and kept by its token", (tester) async {
    await tester.runAsync(() => setUpWith(const {},
        keychain: {kMcpTokensKey: keptTokens([appToken(kTokenA, 'zmcp_a'), appToken(kTokenB, 'zmcp_b', label: 'Cursor')])}));
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: Locale('en'),
        home: Scaffold(body: McpAppsList()),
      ),
    ));
    for (var i = 0; i < 10 && find.byKey(const ValueKey('mcp-scope-choose-$kTokenA')).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    final en = lookupAppLocalizations(const Locale('en'));
    expect(find.text('Claude Code'), findsOneWidget);
    expect(find.text('Cursor'), findsOneWidget);
    expect(find.text(en.mcpScopeNone), findsNWidgets(2), reason: 'a new app reaches no host');
    // What an app is known by, said under the list: its token, never the name it gives itself.
    expect(find.byKey(const ValueKey('mcp-apps-note')), findsOneWidget);
    expect(find.text(en.mcpAppsNote), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('mcp-scope-choose-$kTokenA')));
    for (var i = 0; i < 10 && find.byKey(const ValueKey('mcp-scope-hosts')).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    await tester.tap(find.byKey(const ValueKey('mcp-scope-hosts')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('mcp-scope-host-h2')));
    await tester.pump();
    await tester.tap(find.text(en.save));
    await tester.pumpAndSettle();
    expect(kept(kTokenA), HostScope.hosts(['h2']));
    expect(kept(kTokenB), const HostScope.none(), reason: 'the other app keeps its own');
    expect(find.text(en.mcpScopeHostsCount(1)), findsOneWidget);
    expect(find.text(en.mcpScopeTitle('Claude Code')), findsNothing, reason: 'the dialog closed');
  });

  // The security pass's S7. Before 5.0 a scope went by the name an app gave itself and every app
  // sent the same token: a program with the token had another app's hosts by giving its name.
  test('two apps, each with its token: one that gives the other\'s name still has only its own hosts', () async {
    await setUpWith(const {});
    await scope(HostScope.hosts(['h2']));
    await scope(HostScope.hosts(['h1']), token: kTokenB);
    // B's token, A's label for a name.
    const impostor = McpCaller(name: 'Claude Code', label: 'Cursor', tokenId: kTokenB);
    final open = await tool('open_session').run(const {'host_id': 'h2'}, impostor);
    expect((open.isError, open.text.startsWith('out_of_scope: db-01')), (true, true));
    expect(asked, isEmpty, reason: 'refused before any question');
    expect(listed(await tool('list_hosts').run(const {}, impostor)), ['h1']);
    for (final (name, args) in [
      ('read_output', const {'session_id': 's2'}),
      ('run_command', const {'session_id': 's2', 'command': 'uptime', 'wait_seconds': 0}),
    ]) {
      expect((await tool(name).run(args, impostor)).text, startsWith('out_of_scope: db-01'), reason: name);
    }
    expect(db.typed, isEmpty);
    expect(listed(await tool('list_hosts').run(const {}, caller)), ['h2'], reason: 'the app whose name it gave');
  });

  test('a caller with no token reaches no host, whatever it calls itself and whatever is kept under that name',
      () async {
    await setUpWith({
      kMcpScopesKey: '{"Claude Code":{"kind":"all"},"":{"kind":"all"},"token:":{"kind":"all"},"token:null":{"kind":"all"}}',
    });
    for (final nobody in const [McpCaller(name: 'Claude Code'), McpCaller(), McpCaller(label: 'Claude Code')]) {
      expect(mcpScopeKey(nobody), isNull);
      expect(listed(await tool('list_hosts').run(const {}, nobody)), isEmpty);
      final open = await tool('open_session').run(const {'host_id': 'h1'}, nobody);
      expect(open.text, startsWith('out_of_scope: web-01'));
    }
    expect(asked, isEmpty);
    // The in-app AI has its own key, and a token its own.
    expect(mcpScopeKey(const McpCaller.inApp()), kInAppAiName);
    expect(mcpScopeKey(caller), 'token:$kTokenA');
  });
}
