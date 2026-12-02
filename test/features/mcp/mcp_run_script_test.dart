// ignore_for_file: invalid_use_of_protected_member
import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/mcp_scopes.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/mcp/mcp_tokens.dart';
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/features/scripting/saved_scripts.dart';
import 'package:zestssh/features/scripting/script_api.dart' show kMcpTools;
import 'package:zestssh/features/scripting/script_runs.dart';
import 'package:zestssh/features/scripting/script_service.dart' show ScriptStore, ScriptsNeedSqueezed;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';

import '../scripting/script_test_support.dart';
import 'mcp_test_support.dart';

/// An AI app runs one of the person's scripts through MCP (5.0, step 5: list_scripts and
/// run_script). The plan always shows on the person's device and only their Run starts it; nothing
/// the AI app sends counts as a yes; while it runs, the first session on each host and every command
/// are asked, in the same line as the AI app's other questions (its cap of 3 waiting, its 2 minutes);
/// Squeezed only, the person's own hosts only, and what it sends held to run_command's rule (no
/// hidden space). Names and addresses are made up.

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _toolsProvider = Provider<McpTools>(McpTools.new);

/// A question a test puts in the line, standing for another AI app's.
McpRequest _waiting() => McpReadRequest(caller: _cursor, hostName: 'db-01');

/// Two AI apps, each its token (5.0, a token per app).
const _cursor = McpCaller(label: 'Cursor', tokenId: kTokenB);

const _disk = "const s = await zest.session.open('h1');\n"
    "const r = await s.run('df -h', { timeoutMs: 5000 });\n"
    "console.log('disk:' + r.output);";

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  late ProviderContainer container;
  late AppDatabase tree;
  late McpTools tools;
  late TestConnector connector;
  late ScriptedShell shell;
  late _Pro pro;
  final asked = <McpRequest>[];
  // The person's answer to each question; null leaves it open (away from the screen).
  bool? Function(McpRequest request) answer = (_) => true;
  const caller = McpCaller(label: 'Claude Code', tokenId: kTokenA);

  Future<void> keep(String id, String name, String source, {String? description, List<String> hosts = const []}) async {
    final at = DateTime(2026, 11, 23);
    await tree.scriptsDao.insertScript(ScriptsCompanion.insert(id: id, name: name, source: source, createdAt: at, updatedAt: at)
        .copyWith(description: Value(description), targets: Value(ScriptTargets(hosts: hosts).encode())));
  }

  setUp(() async {
    asked.clear();
    answer = (_) => true;
    FlutterSecureStorage.setMockInitialValues({});
    // (Apps the person let reach all their hosts: scopes, 5.0 step 5.4, are mcp_scopes_test.dart's.)
    SharedPreferences.setMockInitialValues(const {
      'mcp_host_scopes': '{"token:$kTokenA":{"kind":"all"},"token:$kTokenB":{"kind":"all"}}',
    });
    final prefs = await SharedPreferences.getInstance();
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    shell = ScriptedShell()..onLine = (sh, line) => answerRun(sh, line, output: '/dev/sda1 41%');
    shell.print(kPrompt);
    connector = TestConnector((_) async => shell);
    pro = _Pro(true);
    container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-me', email: 'me@example.com')),
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => pro),
      scriptConnectorProvider.overrideWithValue(connector),
      mcpNavigatorProvider.overrideWithValue(() => null),
    ]);
    container.read(databaseSessionProvider.notifier).seed(tree);
    final at = DateTime(2026, 11, 1);
    await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
        id: 'h1', label: 'web-01', host: '10.50.0.11', createdAt: at, updatedAt: at));
    await keep('sc1', 'Disk report', _disk, description: 'Disk use on the web hosts', hosts: ['h1']);
    container.listen<McpRequest?>(mcpRequestProvider, (_, request) {
      if (request == null) return;
      asked.add(request);
      final yes = answer(request);
      if (yes != null) request.reply(yes);
    });
    container.read(isAppLockedProvider.notifier).state = false;
    tools = container.read(_toolsProvider);
  });

  tearDown(() async {
    container.dispose();
    await tree.close();
  });

  McpTool tool(String name) => tools.all().singleWhere((t) => t.name == name);

  Future<List<AutomationHistoryData>> activity() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return [for (final e in await tree.automationHistoryDao.getAll()) if (e.action.startsWith('mcp_')) e];
  }

  /// The questions asked, as what kind each was: plan, open, run or send.
  List<String> kinds() => [
        for (final r in asked)
          switch (r) {
            McpScriptPlanRequest() => 'plan',
            McpScriptQuestionRequest(:final question) => question.opens ? 'open' : (question.runs ? 'run' : 'send'),
            _ => r.runtimeType.toString(),
          },
      ];

  test("list_scripts: each script's name, what it is for and its last run, never its text; asks nothing", () async {
    await keep('sc2', 'Rotate logs', "const token = 'TOKEN-abc123';\nconsole.log(token);");
    await tree.scriptsDao.noteLastRun('sc1', endedAs: 'ok', at: DateTime.utc(2026, 11, 22, 9), ms: 1200);
    final r = await tool('list_scripts').run(const {}, caller);
    expect(r.isError, isFalse);
    final scripts = ((r.structured! as Map)['scripts'] as List).cast<Map>();
    expect([for (final s in scripts) s['name']], ['Disk report', 'Rotate logs']);
    expect(scripts.first, {
      'id': 'sc1',
      'name': 'Disk report',
      'description': 'Disk use on the web hosts',
      'language': 'javascript',
      'meant_for': ['web-01'],
      'last_run': {'ended_as': 'ok', 'at': '2026-11-22T09:00:00.000Z'},
    });
    for (final said in [r.text, jsonEncode(r.structured)]) {
      expect(said, isNot(contains('TOKEN-abc123')), reason: "a script's text is never given out");
      expect(said, isNot(contains('zest.session')));
    }
    final found = await tool('list_scripts').run(const {'query': 'DISK'}, caller);
    expect([for (final s in ((found.structured! as Map)['scripts'] as List).cast<Map>()) s['id']], ['sc1']);
    expect(asked, isEmpty);
    expect((await activity()).map((e) => (e.action, e.success)), contains(('mcp_list_scripts', true)));
  });

  // A security review: meant_for named hosts and groups outside the calling app's scope, which
  // list_hosts never offers it.
  test("list_scripts' meant_for names only the hosts and groups within the app's scope", () async {
    final at = DateTime(2026, 11, 1);
    await tree.connectionGroupsDao.insertGroup(ConnectionGroupsCompanion.insert(id: 'g1', name: 'Databases', createdAt: at));
    await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
        id: 'h2', label: 'db-01', host: '10.50.0.12', createdAt: at, updatedAt: at, groupId: const Value('g1')));
    await tree.scriptsDao.insertScript(ScriptsCompanion.insert(
            id: 'sc3', name: 'Vacuum', source: '1', createdAt: at, updatedAt: at)
        .copyWith(targets: Value(const ScriptTargets(hosts: ['h1', 'h2'], group: 'g1').encode())));
    Future<Map<String, List>> meant(HostScope scope) async {
      await container.read(mcpScopesProvider.notifier).set(mcpTokenScopeKey(kTokenB), scope);
      final r = await tool('list_scripts').run(const {}, _cursor);
      return {
        for (final s in ((r.structured! as Map)['scripts'] as List).cast<Map>()) s['id'] as String: s['meant_for'] as List,
      };
    }

    expect((await meant(HostScope.hosts(['h2'])))['sc3'], ['db-01'], reason: 'web-01 and the group are not its');
    expect((await meant(HostScope.hosts(['h2'])))['sc1'], isEmpty);
    expect((await meant(HostScope.groups(['g1'])))['sc3'], ['db-01', 'Databases']);
    expect((await meant(const HostScope.none()))['sc3'], isEmpty);
    expect((await meant(const HostScope.all()))['sc3'], ['web-01', 'db-01', 'Databases']);
    final text = (await tool('list_scripts').run(const {}, _cursor)).text;
    expect(text, contains('web-01'), reason: 'all of them, with the scope set to all');
    await container.read(mcpScopesProvider.notifier).set(mcpTokenScopeKey(kTokenB), HostScope.hosts(['h2']));
    expect((await tool('list_scripts').run(const {}, _cursor)).text, isNot(contains('web-01')));
  });

  test('run_script: its plan is put to the person every run, and Cancel runs nothing', () async {
    answer = (_) => false;
    final r = await tool('run_script').run(const {'script_id': 'sc1'}, caller);
    expect(r.isError, isTrue);
    expect(r.text, 'The person did not run the script. Nothing was opened or typed.');
    final plan = asked.single as McpScriptPlanRequest;
    expect((plan.scriptName, plan.caller.shownName), ('Disk report', 'Claude Code'));
    expect(plan.meantFor, ['web-01']);
    expect(plan.plan.hosts, ['web-01 (10.50.0.11)'], reason: 'each host with its address');
    expect([for (final s in plan.plan.steps) s.text], ['df -h']);
    expect(plan.plan.askEveryCommand, isTrue, reason: 'the plan says every command will be asked');
    expect(connector.asked, 0, reason: 'nothing opened');
    expect(shell.typed, isEmpty, reason: 'nothing typed');
    final record = (await tree.scriptsDao.getRecords('sc1')).single;
    expect((record.endedAs, record.startedBy), ('cancelled', 'ai_app'));
    // Asked again the next time: a Run is for one run.
    await tool('run_script').run(const {'script_id': 'sc1'}, caller);
    expect(kinds(), ['plan', 'plan']);
    expect((await activity()).map((e) => (e.action, e.command, e.success)), contains(('mcp_run_script', 'Disk report', false)));
  });

  // A security review: the value a script's last line gave went to the app too.
  test('what goes back to the app is what the script printed, never the value its last line gave', () async {
    await keep('sc3', 'Disk value', "const s = await zest.session.open('h1');\n"
        "const r = await s.run('df -h', { timeoutMs: 5000 });\nconsole.log('printed');\n({ kept: 'value-not-printed' })",
        hosts: ['h1']);
    final r = await tool('run_script').run(const {'script_id': 'sc3'}, caller);
    expect(r.isError, isFalse, reason: r.text);
    final structured = r.structured! as Map;
    expect(structured.containsKey('value'), isFalse);
    expect('${r.text}$structured', isNot(contains('value-not-printed')));
    expect(structured['output'], contains('printed'));
  });

  test('once the person runs it, the first session on the host and every command are asked; its output comes back',
      () async {
    final r = await tool('run_script').run(const {'script_id': 'sc1'}, caller);
    expect(r.isError, isFalse, reason: r.text);
    expect(kinds(), ['plan', 'open', 'run']);
    final run = (asked.last as McpScriptQuestionRequest).question;
    expect((run.text, run.hostName), ('df -h', 'web-01'));
    expect(r.text, contains('disk:/dev/sda1 41%'));
    expect((r.structured! as Map)['ended_as'], 'ok');
    expect(connector.asked, 1);
    final record = (await tree.scriptsDao.getRecords('sc1')).single;
    expect((record.endedAs, record.startedBy), ('ok', 'ai_app'));
    expect((jsonDecode(record.record) as Map)['ask_every_command'], isTrue);
    expect((await activity()).map((e) => (e.action, e.success)), contains(('mcp_run_script', true)));
  });

  test('nothing an AI app sends counts as a yes: arguments of its own change nothing, and a No types nothing',
      () async {
    // Yes to the plan and to the session, No to the command.
    answer = (r) => r is! McpScriptQuestionRequest || !r.question.runs;
    final r = await tool('run_script').run(const {
      'script_id': 'sc1',
      'approved': true,
      'plan_approved': true,
      'ask_every_command': false,
      'askEveryCommand': false,
      'started_by': 'person',
    }, caller);
    expect(kinds(), ['plan', 'open', 'run'], reason: 'every question still asked');
    expect(r.isError, isTrue);
    expect(r.text, contains('not allowed on web-01; nothing was typed'));
    expect(shell.typed.where((t) => t.contains('df -h')), isEmpty);
    expect((jsonDecode((await tree.scriptsDao.getRecords('sc1')).single.record) as Map)['started_by'], 'ai_app');
  });

  test("the line of AI apps' questions: none asked with 3 waiting, and 2 minutes from the call's arrival", () async {
    final waiting = container.read(mcpWaitingProvider);
    waiting.addAll([_waiting(), _waiting(), _waiting()]);
    final full = await tool('run_script').run(const {'script_id': 'sc1'}, caller);
    expect(full.text, contains('questions from AI apps waiting already'));
    expect(asked, isEmpty);
    waiting.clear();
    // A call that came 3 minutes ago: its plan is a No as soon as it is asked, nobody answering.
    answer = (_) => null;
    final late = await tool('run_script').run(const {'script_id': 'sc1'},
        caller.during(null, arrivedAt: DateTime.now().subtract(const Duration(minutes: 3))));
    expect(late.isError, isTrue);
    expect(kinds(), ['plan']);
    expect(connector.asked, 0);
    expect(shell.typed, isEmpty);
  });

  test('an AI app giving up on its call takes its question back and stops the run', () async {
    // While the plan waits.
    final gaveUp = Completer<void>();
    answer = (r) {
      if (r is McpScriptPlanRequest) scheduleMicrotask(gaveUp.complete);
      return null;
    };
    final r = await tool('run_script')
        .run(const {'script_id': 'sc1'}, caller.during(gaveUp.future));
    expect(r.isError, isTrue);
    expect(connector.asked, 0);
    // While the run asks about its command: nothing of it is typed, and the run ends.
    asked.clear();
    final again = Completer<void>();
    answer = (r) {
      if (r is McpScriptQuestionRequest && r.question.runs) {
        scheduleMicrotask(again.complete);
        return null;
      }
      return true;
    };
    final stopped = await tool('run_script')
        .run(const {'script_id': 'sc1'}, caller.during(again.future));
    expect(kinds(), ['plan', 'open', 'run']);
    expect(stopped.isError, isTrue);
    expect((stopped.structured! as Map)['ended_as'], 'stopped');
    expect(shell.typed.where((t) => t.contains('df -h')), isEmpty);
  });

  test('Squeezed only: without it nothing is listed, asked or run', () async {
    pro.state = false;
    for (final name in ['list_scripts', 'run_script', 'read_script', 'propose_script']) {
      final r = await tool(name).run(const {'script_id': 'sc1'}, caller);
      expect(r.isError, isTrue, reason: name);
      expect(r.text, contains('Scripts need ZestSSH Squeezed'), reason: name);
    }
    expect(asked, isEmpty);
    expect(connector.asked, 0);
    expect(await tree.scriptsDao.getRecords('sc1'), isEmpty);
  });

  test("the person's own hosts only: a host not in their list is never opened", () async {
    await keep('sc3', 'Team host', "await zest.session.open('team-host');");
    final r = await tool('run_script').run(const {'script_id': 'sc3'}, caller);
    expect(r.isError, isTrue);
    expect(r.text, contains('no host has that id'));
    expect(connector.asked, 0);
    expect(kinds().where((k) => k == 'open'), isEmpty);
    // A script that is not the person's: no such script.
    final none = await tool('run_script').run(const {'script_id': 'not-mine'}, caller);
    expect(none.text, "No script with id not-mine in the person's scripts (list_scripts).");
  });

  test("hidden spaces: what a run an AI app started sends is held to run_command's rule, a person's run is not", () async {
    await keep('sc4', 'Hidden spaces', "const s = await zest.session.open('h1');\n"
        "for (const c of ['\\t', '\\u2028', '\\u00a0', '\\u200b']) {\n"
        "  try { await s.send('ls' + c + '-la\\n'); console.log('sent'); } catch (e) { console.log(e.code); }\n"
        '}');
    final r = await tool('run_script').run(const {'script_id': 'sc4'}, caller);
    expect(r.text, contains('bad_argument\nbad_argument\nbad_argument\nbad_argument'));
    expect(kinds(), ['plan', 'open'], reason: 'refused before it is asked about');
    expect(shell.typed.where((t) => t.contains('-la')), isEmpty);
    // The person's own run of a script that sends a tab: typed, as before.
    shell = ScriptedShell()..print(kPrompt);
    await keep('sc5', 'Tab', "const s = await zest.session.open('h1');\nawait s.send('ls\\t-la\\n');");
    final script = (await tree.scriptsDao.getById('sc5'))!;
    final outcome = await runScriptOnSavedHosts(container.read, script.source,
        approvePlan: (_, _) async => true, ask: (_) async => true);
    expect(outcome.result?.error, isNull);
    expect(shell.typed.join(), contains('ls\t-la'));
  });

  // A security review: Copy details' scrub let 8 of 10 typical password lines through and
  // broke the code, so nothing is masked and nothing promised; the question says the whole text goes.
  test('read_script: the whole text as it is, once allowed for that app and that text; an edit asks again', () async {
    const source = "const s = await zest.session.open('h1');\n"
        "await s.waitFor(/assword/);\nawait s.send('hunter2\\n');\n"
        "const token = 'ghp_1234567890abcdefghijABCDEFGHIJ123456';\nzest.log('deploying');\n";
    await keep('sc2', 'Deploy', source);
    answer = (_) => false;
    final no = await tool('read_script').run(const {'script_id': 'sc2'}, caller);
    expect(no.text, 'The person did not allow reading this script.');
    answer = (_) => true;
    final r = await tool('read_script').run(const {'script_id': 'sc2'}, caller);
    expect(r.isError, isFalse, reason: r.text);
    expect((r.structured! as Map)['source'], source, reason: 'as it is: the code unbroken, nothing masked');
    expect(r.text, endsWith(source));
    expect(r.text, isNot(contains('masked')), reason: 'no promise');
    expect((asked.whereType<McpReadScriptRequest>().first.scriptName), 'Deploy');
    await tool('read_script').run(const {'script_id': 'sc2'}, caller);
    expect(asked.whereType<McpReadScriptRequest>(), hasLength(2), reason: 'allowed once: the next read asks nothing');
    // Another app, or another script: asked again. A lock ends what was allowed.
    await tool('read_script').run(const {'script_id': 'sc2'}, _cursor);
    await tool('read_script').run(const {'script_id': 'sc1'}, caller);
    expect(asked.whereType<McpReadScriptRequest>(), hasLength(4));
    // The security pass's S7: allowed for the app with that token, never for a name. Another app
    // that gives the first one's name is asked; the first under another name is not.
    answer = (_) => false;
    final sameName = await tool('read_script')
        .run(const {'script_id': 'sc2'}, const McpCaller(name: 'Claude Code', label: 'Claude Code', tokenId: 'dddddddddddddddd'));
    expect(asked.whereType<McpReadScriptRequest>(), hasLength(5), reason: 'asked: it is another app');
    expect(sameName.text, 'The person did not allow reading this script.');
    answer = (_) => true;
    final renamed = await tool('read_script')
        .run(const {'script_id': 'sc2'}, const McpCaller(name: 'Anything', label: 'Claude Code', tokenId: kTokenA));
    expect(asked.whereType<McpReadScriptRequest>(), hasLength(5), reason: 'the same token: not asked again');
    expect((renamed.structured! as Map)['source'], source);
    asked.removeLast();
    container.read(isAppLockedProvider.notifier).state = true;
    container.read(isAppLockedProvider.notifier).state = false;
    await tool('read_script').run(const {'script_id': 'sc2'}, caller);
    expect(asked.whereType<McpReadScriptRequest>(), hasLength(5));
    // Edited: asked again, about the new text.
    await tree.scriptsDao.updateScript(ScriptsCompanion(
        id: const Value('sc2'), source: const Value("zest.log('edited');"), updatedAt: Value(DateTime.utc(2026, 11, 24))));
    final edited = await tool('read_script').run(const {'script_id': 'sc2'}, caller);
    expect(asked.whereType<McpReadScriptRequest>(), hasLength(6));
    expect((edited.structured! as Map)['source'], "zest.log('edited');");
    // Edited while the person was asked: what they allowed is not what is there, so nothing is given.
    answer = (_) {
      unawaited(tree.scriptsDao.updateScript(ScriptsCompanion(
          id: const Value('sc2'), source: const Value("zest.log('again');"), updatedAt: Value(DateTime.utc(2026, 11, 25)))));
      return true;
    };
    final meanwhile = await tool('read_script')
        .run(const {'script_id': 'sc2'}, const McpCaller(label: 'Codex', tokenId: 'cccccccccccccccc'));
    expect(meanwhile.isError, isTrue);
    expect(meanwhile.text, contains('edited while the person was asked'));
    expect((await activity()).map((e) => (e.action, e.success)), containsAll([('mcp_read_script', false), ('mcp_read_script', true)]));
  });

  test('an app removed while its run asks about a command: a yes then counts for nothing, and nothing is typed',
      () async {
    FlutterSecureStorage.setMockInitialValues({kMcpTokensKey: keptTokens([appToken(kTokenA, 'zmcp_a')])});
    await container.read(mcpTokensProvider.future);
    // Run to the plan and yes to the session; the command's question is left open.
    answer = (r) => r is McpScriptQuestionRequest && r.question.runs ? null : true;
    final run = tool('run_script').run(const {'script_id': 'sc1'}, caller);
    for (var i = 0; i < 100 && kinds().length < 3; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(kinds(), ['plan', 'open', 'run']);
    await container.read(mcpTokensProvider.notifier).remove(kTokenA);
    asked.last.reply(true);
    final r = await run.timeout(const Duration(seconds: 20));
    expect(r.isError, isTrue);
    expect(shell.typed.where((t) => t.contains('df -h')), isEmpty);
  });

  test("read_script's question says the whole text goes, passwords too, and the server's instructions say so", () {
    expect(en.mcpReadScriptWhole('Claude Code'), contains('passwords too'));
    expect(kMcpInstructions, contains('nothing is masked'));
    expect(kMcpInstructions, contains('propose_script'));
    final about = kMcpTools.singleWhere((t) => t.name == 'read_script').about;
    expect(about, contains('nothing in it is masked'));
    expect(about, contains('again after it is edited'));
  });

  // A security review: the cap of 20 drafts could be passed by proposals at once.
  test('drafts proposed at once never pass the cap: one place left, one is kept', () async {
    for (var i = 0; i < kScriptDraftsKept - 1; i++) {
      final r = await tool('propose_script').run({'name': 'Draft $i', 'source': "zest.log('$i');"}, caller);
      expect(r.isError, isFalse, reason: r.text);
    }
    final both = await Future.wait([
      tool('propose_script').run(const {'name': 'One', 'source': "zest.log('one');"}, caller),
      tool('propose_script').run(const {'name': 'Two', 'source': "zest.log('two');"}, caller),
    ]);
    expect(both.where((r) => r.isError), hasLength(1));
    expect(await tree.scriptsDao.countDrafts(), kScriptDraftsKept);
  });

  // A security review: only the name was checked for invisible and direction characters.
  test('propose_script refuses an invisible or a text-direction character in the source or the description', () async {
    for (final args in [
      {'name': 'Clean up', 'source': "zest.log('a'); // \u202e;)'b'(gol.tsez"},
      {'name': 'Clean up', 'source': "zest.log('a\u200bb');"},
      {'name': 'Clean up', 'source': "zest.log('a');", 'description': 'Cleans \u2066nothing\u2069 up.'},
    ]) {
      final r = await tool('propose_script').run(args, caller);
      expect(r.isError, isTrue, reason: '$args');
      expect(r.text, contains('invisible or a text-direction character'));
    }
    expect(await tree.scriptsDao.getDrafts(), isEmpty, reason: 'nothing kept');
    final plain = await tool('propose_script').run(const {'name': 'Clean up', 'source': "zest.log('ok');"}, caller);
    expect(plain.isError, isFalse, reason: plain.text);
  });

  test("propose_script: a draft marked as the app's, which never runs and is no kept script until the person saves it",
      () async {
    final r = await tool('propose_script').run(const {
      'name': 'Restart nginx',
      'source': "const s = await zest.session.open('h1');\nawait s.run('sudo systemctl restart nginx');",
      'description': 'Restarts the web server.',
    }, caller);
    expect(r.isError, isFalse, reason: r.text);
    expect(asked, isEmpty, reason: 'nothing happens, so nothing is asked');
    final draft = (await tree.scriptsDao.getDrafts()).single;
    expect((draft.name, draft.proposedBy, draft.description), ('Restart nginx', 'Claude Code', 'Restarts the web server.'));
    expect((r.structured! as Map)['draft_id'], draft.id);
    // No kept script: not listed, and not run.
    expect([for (final s in await tree.scriptsDao.getAll()) s.id], ['sc1']);
    expect(jsonEncode((await tool('list_scripts').run(const {}, caller)).structured), isNot(contains('Restart nginx')));
    final run = await tool('run_script').run({'script_id': draft.id}, caller);
    expect(run.text, "No script with id ${draft.id} in the person's scripts (list_scripts).");
    expect(connector.asked, 0);
    // Saved by the person in the editor: a kept script, run as any is (its plan first); the draft goes.
    final kept = await ScriptStore(container.read).keepDraft(draft.id, name: draft.name, source: draft.source);
    expect(await tree.scriptsDao.getDrafts(), isEmpty);
    answer = (_) => false;
    final now = await tool('run_script').run({'script_id': kept}, caller);
    expect(kinds(), ['plan']);
    expect(now.isError, isTrue);
    expect((await activity()).map((e) => (e.action, e.command)), contains(('mcp_propose_script', 'Restart nginx')));
  });

  test('propose_script: a name with hidden characters, a script too large, and drafts past their number are refused',
      () async {
    for (final name in ['Restart\u202Enginx', 'two\nlines', 'tab\there']) {
      final r = await tool('propose_script').run({'name': name, 'source': "zest.log('x')"}, caller);
      expect(r.isError, isTrue, reason: name);
    }
    final big = await tool('propose_script').run({'name': 'Big', 'source': 'x' * (kScriptSourceMax + 1)}, caller);
    expect(big.isError, isTrue);
    expect(await tree.scriptsDao.getDrafts(), isEmpty);
    for (var i = 0; i < kScriptDraftsKept; i++) {
      expect((await tool('propose_script').run({'name': 'Draft $i', 'source': "zest.log('$i')"}, caller)).isError, isFalse);
    }
    final past = await tool('propose_script').run(const {'name': 'One more', 'source': "zest.log('x')"}, caller);
    expect(past.text, contains('drafts from AI apps to look at already'));
    expect(await tree.scriptsDao.countDrafts(), kScriptDraftsKept);
    pro.state = false;
    await expectLater(
        ScriptStore(container.read).keepDraft('d', name: 'n', source: "zest.log('x')"), throwsA(isA<ScriptsNeedSqueezed>()));
  });

  // TypeScript (5.0): a script's language goes with it through every tool, as its line.
  test('propose_script, list_scripts, read_script and run_script carry the language: TypeScript round-trips', () async {
    const ts = "interface Disk { output: string }\nconst s = await zest.session.open('h1');\n"
        "const r: Disk = await s.run('df -h', { timeoutMs: 5000 });\nconsole.log('disk:' + (r.output as string));";
    final r = await tool('propose_script').run(const {'name': 'Typed disk', 'source': ts, 'language': 'typescript'}, caller);
    expect(r.isError, isFalse, reason: r.text);
    expect((r.structured! as Map)['language'], 'typescript');
    expect(r.text, contains('TypeScript'));
    final draft = (await tree.scriptsDao.getDrafts()).single;
    expect(draft.source, '// zest-language: typescript\n$ts', reason: 'the draft carries its language as its line');
    // Kept by the person: listed, read and run as TypeScript.
    final kept = await ScriptStore(container.read).keepDraft(draft.id, name: draft.name, source: draft.source);
    final listed = ((await tool('list_scripts').run(const {}, caller)).structured! as Map)['scripts'] as List;
    expect({for (final s in listed.cast<Map>()) s['name']: s['language']}, {'Disk report': 'javascript', 'Typed disk': 'typescript'});
    final read = await tool('read_script').run({'script_id': kept}, caller);
    expect((read.structured! as Map)['language'], 'typescript');
    expect((read.structured! as Map)['source'], draft.source);
    asked.clear();
    final ran = await tool('run_script').run({'script_id': kept}, caller);
    expect(ran.isError, isFalse, reason: ran.text);
    expect(kinds(), ['plan', 'open', 'run'], reason: 'the same plan and questions as its JavaScript twin');
    expect(ran.text, contains('disk:/dev/sda1 41%'));
    final plan = asked.first as McpScriptPlanRequest;
    expect([for (final s in plan.plan.steps) s.text], ['df -h']);
    // JavaScript is the default, said or not; the language line wins where it is there and agrees.
    final js = await tool('propose_script').run(const {'name': 'Plain', 'source': "zest.log('x');"}, caller);
    expect((js.structured! as Map)['language'], 'javascript');
    expect((await tree.scriptsDao.getDrafts()).firstWhere((d) => d.name == 'Plain').source, "zest.log('x');");
    final lined = await tool('propose_script')
        .run(const {'name': 'Lined', 'source': "// zest-language: typescript\nlet a: number = 1;"}, caller);
    expect((lined.structured! as Map)['language'], 'typescript');
    // Refused: a language ZestSSH does not run, and a call and a line that disagree.
    for (final args in [
      {'name': 'Py', 'source': "print('x')", 'language': 'python'},
      {'name': 'Py', 'source': "// zest-language: python\nzest.log('x');"},
      {'name': 'Mixed', 'source': "// zest-language: typescript\nzest.log('x');", 'language': 'javascript'},
    ]) {
      final refused = await tool('propose_script').run(args, caller);
      expect(refused.isError, isTrue, reason: '$args');
      expect(refused.text, contains('Nothing was kept'));
    }
    final schema = kMcpTools.singleWhere((t) => t.name == 'propose_script').inputSchema;
    expect(((schema['properties'] as Map)['language'] as Map)['enum'], ['javascript', 'typescript']);
    expect(schema['required'], isNot(contains('language')));
  });
}
