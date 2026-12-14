// ignore_for_file: invalid_use_of_protected_member
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/ai/ai_conversation.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/features/ai/ai_tools.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/mcp_scopes.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/features/scripting/script_runs.dart' show scriptConnectorProvider;
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_service.dart';

import '../scripting/script_test_support.dart' show TestConnector;
import 'ai_test_support.dart';

/// The in-app AI's turn loop (5.0), driven by a fake provider, through the MCP server's own tools:
/// every call asks the person (on its card), a denied call is denied to the model, its hosts are the
/// scope the person set for "ZestSSH AI" (none at first), team hosts are refused, a lock ends the run,
/// and only Squeezed may send. Hosts and addresses are made up.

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
  void write(Uint8List data) {
    final text = utf8.decode(data);
    typed.add(text);
    terminal.write('${text.replaceAll('\r', '')}\r\n');
    terminal.write(' 10:02:11 up 12 days, load average: 0.10\r\ndeploy@web-01:~\$ ');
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

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _key = 'sk-ant-test-conversation-9876';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late ProviderContainer container;
  late AppDatabase tree;
  late Terminal terminal;
  late _Shell shell;
  late FakeAiClient fake;
  final asked = <McpRequest>[];
  var answer = true;
  var hold = false;

  Future<void> start({required List<Object> replies, bool squeezed = true, Map<String, Object> prefs = const {}}) async {
    asked.clear();
    answer = true;
    hold = false;
    FlutterSecureStorage.setMockInitialValues({aiSecretName(AiProviderKind.anthropic): _key});
    SharedPreferences.setMockInitialValues(prefs);
    final store = await SharedPreferences.getInstance();
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    fake = FakeAiClient(replies);
    container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-me', email: 'me@example.com')),
      sharedPreferencesProvider.overrideWithValue(store),
      isProProvider.overrideWith((ref) => _Pro(squeezed)),
      scriptConnectorProvider.overrideWithValue(TestConnector((_) => throw StateError('nothing is opened here'))),
      mcpNavigatorProvider.overrideWithValue(() => null),
      aiClientFactoryProvider.overrideWithValue((kind, {required key, baseUrl}) {
        expect(key, _key, reason: 'the key comes from the keychain');
        return fake;
      }),
    ]);
    container.read(databaseSessionProvider.notifier).seed(tree);
    final at = DateTime(2026, 11, 1);
    for (final (id, label, host) in const [('h1', 'web-01', '10.50.0.11'), ('h2', 'db-01', '10.50.0.21')]) {
      await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: id, label: label, host: host, createdAt: at, updatedAt: at).copyWith(
        startupCommand: const Value('export TOKEN=s3cret'),
        note: const Value('the root password is hunter2'),
      ));
    }
    terminal = Terminal();
    terminal.write('deploy@web-01:~\$ ');
    shell = _Shell(terminal);
    container.read(activeSessionsProvider.notifier).state = {
      's1': SessionState(
        status: SessionStatus.connected,
        connectionId: 'h1',
        connectionLabel: 'web-01',
        host: '10.50.0.11',
        port: 22,
        session: TerminalSession(id: 's1', connectionId: 'h1', terminal: terminal, shell: shell, startedAt: at),
      ),
      // A team's host: not in the person's own list.
      's9': SessionState(
        status: SessionStatus.connected,
        connectionId: 'team-host',
        connectionLabel: 'acme-prod',
        session: TerminalSession(
            id: 's9', connectionId: 'team-host', terminal: Terminal(), shell: _Shell(Terminal()), startedAt: at),
      ),
    };
    container.listen<McpRequest?>(mcpRequestProvider, (_, request) {
      if (request == null) return;
      asked.add(request);
      if (!hold) request.reply(answer);
    });
    container.read(isAppLockedProvider.notifier).state = false;
    container.listen(aiConversationProvider, (_, _) {});
  }

  /// Every host of the person's for "ZestSSH AI".
  const allHosts = {'mcp_host_scopes': '{"ZestSSH AI":{"kind":"all"}}'};

  tearDown(() async {
    container.read(activeSessionsProvider.notifier).state = {};
    container.dispose();
    await tree.close();
  });

  AiConversation chat() => container.read(aiConversationProvider.notifier);
  AiChat now() => container.read(aiConversationProvider);
  List<AiToolCard> cards() => [for (final i in now().items) if (i is AiToolItem) i.card];

  /// The tool results the second request sent back.
  List<AiToolResultBlock> resultsSent([int request = 1]) =>
      fake.sent[request].messages.last.blocks.whereType<AiToolResultBlock>().toList();

  test('every tool call asks the person, as "ZestSSH AI", on its card; an allowed one runs and every result of '
      'the answer goes back as one message', () async {
    await start(prefs: allHosts, replies: [
      toolReply([
        call('t1', 'read_output', {'session_id': 's1'}),
        call('t2', 'run_command', {'session_id': 's1', 'command': 'uptime', 'wait_seconds': 2}),
      ], text: 'I will look, then run uptime.'),
      textReply('The load is low.'),
    ]);
    await chat().send('How loaded is web-01?');
    expect(asked.map((r) => r.runtimeType), [McpReadRequest, McpRunRequest]);
    for (final r in asked) {
      expect(r.caller.inApp, isTrue);
      expect(r.caller.shownName, 'ZestSSH AI');
      expect(inlineQuestion(r), isTrue, reason: 'answered on the card while the panel is on screen');
    }
    expect(shell.typed, ['uptime\r']);
    expect(cards().map((c) => c.state), [AiToolCardState.done, AiToolCardState.done]);
    final results = resultsSent();
    expect(results.map((r) => (r.toolUseId, r.isError)), [('t1', false), ('t2', false)]);
    expect(results[1].content, contains('load average'));
    // The answer whole and unchanged in what was sent next.
    expect(fake.sent[1].messages[1].role, AiRole.assistant);
    expect(fake.sent[1].messages[1].blocks.whereType<AiToolCall>().map((c) => c.id), ['t1', 't2']);
    expect(now().running, isFalse);
    expect(now().usage.total, 180);
    expect(now().answers, hasLength(2));
    // Said once, before the first read: where what is read goes.
    final notices = [for (final i in now().items) if (i is AiNoticeItem && i.kind == AiNoticeKind.readGoesTo) i];
    expect(notices.single.provider, 'Anthropic');
    final firstCard = now().items.indexWhere((i) => i is AiToolItem);
    expect(now().items.indexOf(notices.single), lessThan(firstCard));
    // In the one activity log, under its own name.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final log = await tree.activityLogDao.getAll();
    expect({for (final e in log) (e.actor, e.actorName, e.action)}, containsAll([
      ('ai_app', 'ZestSSH AI', 'read_output'),
      ('ai_app', 'ZestSSH AI', 'run_command'),
    ]));
  });

  test('a denied call is denied to the model: nothing typed, its result an error that says the person denied it',
      () async {
    await start(prefs: allHosts, replies: [
      toolReply([call('t1', 'run_command', {'session_id': 's1', 'command': 'reboot', 'wait_seconds': 0})]),
      textReply('Understood, I will not reboot.'),
    ]);
    answer = false;
    await chat().send('Reboot web-01');
    expect(asked.single, isA<McpRunRequest>());
    expect(shell.typed, isEmpty);
    expect(cards().single.state, AiToolCardState.denied);
    final result = resultsSent().single;
    expect(result.isError, isTrue);
    expect(result.content, startsWith('Denied by the person'));
  });

  test('a new "ZestSSH AI" has no hosts: none listed, a host named is out of scope, and nothing is asked', () async {
    await start(replies: [
      toolReply([
        call('t1', 'list_hosts', {}),
        call('t2', 'open_session', {'host_id': 'h2'}),
        call('t3', 'read_output', {'session_id': 's1'}),
      ]),
      textReply('You have not chosen any hosts for me.'),
    ]);
    await chat().send('What hosts do I have?');
    expect(asked, isEmpty);
    final results = resultsSent();
    expect(results[0].content, contains('has not chosen any hosts'));
    expect(results[0].content, isNot(contains('web-01')));
    expect(results[1].content, startsWith('out_of_scope'));
    expect(results[2].content, startsWith('out_of_scope'));
    expect(container.read(activeSessionsProvider).length, 2, reason: 'no session was opened');

    // The person lets it use web-01 only (as "Let the AI use this host" does).
    await container.read(mcpScopesProvider.notifier).set(kInAppAiName, HostScope.hosts(['h1']));
    expect(container.read(mcpScopesProvider.notifier).ofCaller(const McpCaller.inApp()), HostScope.hosts(['h1']));
  });

  test('an AI app over MCP that calls itself "ZestSSH AI" is not the in-app AI: not its scope, not its cards', () async {
    await start(replies: []);
    const outsider = McpCaller(name: 'ZestSSH AI');
    expect(outsider.inApp, isFalse);
    expect(outsider.shownName, isNot('ZestSSH AI'));
    expect(mcpScopeKey(outsider), isNull, reason: 'no token: no scope at all, whatever it calls itself');
    // With a token, and whatever the person called it: its token's scope, never the in-app AI's.
    const labelled = McpCaller(name: 'ZestSSH AI', label: 'ZestSSH AI', tokenId: '0123456789abcdef');
    expect(mcpScopeKey(labelled), isNot(kInAppAiName));
    expect(labelled.shownName, isNot('ZestSSH AI'));
    expect(const McpCaller(label: 'ZestSSH AI', tokenId: '0123456789abcdef').shownName, isNot('ZestSSH AI'));
    expect(outsider.during(Future<void>.value()).inApp, isFalse);
    expect(const McpCaller.inApp().during(Future<void>.value()).inApp, isTrue);
  });

  test('"Let the AI use this host": none becomes that host, chosen hosts gain it, chosen groups become their hosts '
      'with it; taking it out works on chosen hosts only', () async {
    await start(replies: []);
    final groupOf = {'h1': 'g1', 'h2': null, 'h3': 'g1'};
    expect(aiScopeWithHost(const HostScope.none(), 'h2', null, groupOf), HostScope.hosts(['h2']));
    expect(aiScopeWithHost(HostScope.hosts(['h1']), 'h2', null, groupOf), HostScope.hosts(['h1', 'h2']));
    expect(aiScopeWithHost(HostScope.groups(['g1']), 'h2', null, groupOf), HostScope.hosts(['h1', 'h3', 'h2']));
    expect(aiScopeWithHost(HostScope.groups(['g1']), 'h1', 'g1', groupOf), HostScope.groups(['g1']));
    expect(aiScopeWithHost(const HostScope.all(), 'h1', 'g1', groupOf), const HostScope.all());
    expect(aiScopeWithoutHost(HostScope.hosts(['h1', 'h2']), 'h1'), HostScope.hosts(['h2']));
    expect(aiScopeWithoutHost(const HostScope.all(), 'h1'), const HostScope.all());
  });

  test('a team host\'s session is refused, as for any AI app, with nothing asked', () async {
    await start(prefs: allHosts, replies: [
      toolReply([
        call('t1', 'read_output', {'session_id': 's9'}),
        call('t2', 'run_command', {'session_id': 's9', 'command': 'id', 'wait_seconds': 0}),
      ]),
      textReply('That host is not offered.'),
    ]);
    await chat().send('Look at acme-prod');
    expect(asked, isEmpty);
    expect(resultsSent().map((r) => r.isError), [true, true]);
    expect(cards().map((c) => c.state), [AiToolCardState.failed, AiToolCardState.failed]);
  });

  test('a lock ends the run: the open question is taken back, nothing is typed, nothing more is sent', () async {
    await start(prefs: allHosts, replies: [
      toolReply([
        call('t1', 'run_command', {'session_id': 's1', 'command': 'uptime', 'wait_seconds': 0}),
        call('t2', 'run_command', {'session_id': 's1', 'command': 'df -h', 'wait_seconds': 0}),
      ]),
      textReply('never sent'),
    ]);
    hold = true;
    final run = chat().send('uptime please');
    await pumpEventQueue();
    final question = asked.single;
    expect(question.isOpen, isTrue);
    expect(cards().first.state, AiToolCardState.asking);
    expect(cards().first.question, same(question));

    container.read(isAppLockedProvider.notifier).state = true;
    await run.timeout(const Duration(seconds: 5));
    expect(question.isOpen, isFalse);
    question.reply(true);
    expect(shell.typed, isEmpty);
    expect(fake.sent, hasLength(1), reason: 'the results are not sent to the model after a lock');
    expect(now().running, isFalse);
    expect(now().items.whereType<AiNoticeItem>().map((n) => n.kind), contains(AiNoticeKind.locked));
    expect(cards().map((c) => c.state), [AiToolCardState.denied, AiToolCardState.notRun]);
    // The history stays one that can be sent: every call has its result.
    expect(now().history.last.blocks.whereType<AiToolResultBlock>(), hasLength(2));
  });

  test('Stop while an answer comes: it is dropped, and the run ends', () async {
    await start(prefs: allHosts, replies: const []);
    final run = chat().send('hello');
    await pumpEventQueue();
    expect(now().running, isTrue);
    chat().stop();
    await run.timeout(const Duration(seconds: 5));
    expect(now().running, isFalse);
    expect(now().items.whereType<AiNoticeItem>().single.kind, AiNoticeKind.stopped);
    expect(now().canRetry, isTrue);
  });

  test('free on every plan (5.2): the free plan sends and gets its answer', () async {
    await start(prefs: allHosts, squeezed: false, replies: [textReply('Up for 3 days.')]);
    expect(await chat().send('hello'), isNull);
    expect(fake.sent, hasLength(1));
    expect(now().items.whereType<AiAnswerItem>(), hasLength(1));
    expect(now().items.whereType<AiNoticeItem>(), isEmpty, reason: 'nothing stopped it');
  });

  test('a call whose input does not fit its tool is not run and nothing is asked', () async {
    await start(prefs: allHosts, replies: [
      toolReply([
        call('t1', 'run_command', {'session_id': 's1'}),
        call('t2', 'run_command', {'session_id': 's1', 'command': 'ls', 'sudo': true}),
        call('t3', 'read_output', {'session_id': 's1', 'lines': 5000}),
        const AiToolCall(id: 't4', name: 'list_hosts', input: null, inputProblem: 'The arguments are not complete JSON.'),
      ]),
      textReply('ok'),
    ]);
    await chat().send('x');
    expect(asked, isEmpty);
    expect(resultsSent().map((r) => (r.isError, r.content.startsWith('Not run'))), List.filled(4, (true, true)));
  });

  test('the limit of tool calls for one message: past it a call is not run, and the turn ends', () async {
    await start(prefs: allHosts, replies: [
      toolReply([for (var i = 0; i < kAiMaxToolCallsPerTurn + 2; i++) call('t$i', 'list_sessions', {})]),
      textReply('never sent'),
    ]);
    await chat().send('x');
    expect(fake.sent, hasLength(1));
    expect(cards().where((c) => c.state == AiToolCardState.done), hasLength(kAiMaxToolCallsPerTurn));
    expect(cards().where((c) => c.state == AiToolCardState.notRun), hasLength(2));
    expect(now().items.whereType<AiNoticeItem>().last.kind, AiNoticeKind.toolCap);
    expect(now().history.last.blocks, hasLength(kAiMaxToolCallsPerTurn + 2), reason: 'every call has its result');
  });

  test('an answer cut off at its length: no call in it runs', () async {
    await start(prefs: allHosts, replies: [
      toolReply([call('t1', 'run_command', {'session_id': 's1', 'command': 'uptime'})], stop: AiStop.maxTokens),
    ]);
    await chat().send('x');
    expect(asked, isEmpty);
    expect(shell.typed, isEmpty);
    expect(now().items.whereType<AiNoticeItem>().last.kind, AiNoticeKind.maxTokens);
  });

  test('a refusal is shown, and what led to it is not sent again', () async {
    await start(prefs: allHosts, replies: [
      const AiReply(
        blocks: [],
        stop: AiStop.refusal,
        usage: AiUsage(input: 10),
        refusal: AiRefusal(category: 'cyber', explanation: 'Declined.'),
      ),
      textReply('Hello.'),
    ]);
    await chat().send('something declined');
    final refusal = now().items.whereType<AiNoticeItem>().single;
    expect((refusal.kind, refusal.refusal?.category), (AiNoticeKind.refusal, 'cyber'));
    await chat().send('hello');
    expect(fake.sent[1].messages.map((m) => (m.role, (m.blocks.single as AiTextBlock).text)), [(AiRole.user, 'hello')]);
  });

  test('context is only what the person attaches; a selection is said to go to the provider first', () async {
    await start(prefs: allHosts, replies: [textReply('a'), textReply('b')]);
    await chat().send('what is this?');
    expect(fake.sent[0].messages.single.blocks.map((b) => (b as AiTextBlock).text), ['what is this?'],
        reason: 'nothing of a session goes unasked');
    await chat().send('explain', attached: const [
      AiSessionAttachment(sessionId: 's1', hostName: 'web-01'),
      AiSelectionAttachment('Permission denied (publickey)'),
    ]);
    final sent = fake.sent[1].messages.last.blocks.map((b) => (b as AiTextBlock).text).join('\n');
    expect(sent, contains('session s1'));
    expect(sent, contains('Permission denied (publickey)'));
    expect(now().items.whereType<AiNoticeItem>().single.kind, AiNoticeKind.readGoesTo);
  });

  test('the system prompt and the tools are the same bytes every request (cached)', () async {
    await start(prefs: allHosts, replies: [
      toolReply([call('t1', 'list_sessions', {})]),
      textReply('ok'),
    ]);
    await chat().send('x');
    expect(fake.sent[0].system, fake.sent[1].system);
    expect(fake.sent[0].system, kAiSystemPrompt);
    expect(fake.sent[0].tools, [for (final t in kAiToolSpecs) t.name]);
    expect(fake.sent[0].model, 'claude-opus-5-5', reason: 'Claude is the default');
  });

  test('a failure is shown with its code, and Retry sends the same history again', () async {
    await start(prefs: allHosts, replies: <Object>[]);
    final run = chat().send('hello');
    await pumpEventQueue();
    fake.held.single.addError(const AiFailure(AiFailureKind.busy, status: 529));
    await run;
    final failed = now().items.whereType<AiNoticeItem>().single;
    expect(failed.failure!.code.code, 'ZS-1973');
    expect(now().canRetry, isTrue);
    fake.replies.add(textReply('late'));
    fake.replies.add(textReply('hello'));
    await chat().retry();
    expect(fake.sent, hasLength(2));
    expect(fake.sent[1].messages.single.role, AiRole.user);
  });

  test('a new conversation forgets what was allowed: reading a session is asked again', () async {
    await start(prefs: allHosts, replies: [
      toolReply([call('t1', 'read_output', {'session_id': 's1'})]),
      textReply('a'),
      toolReply([call('t2', 'read_output', {'session_id': 's1'})]),
      textReply('b'),
    ]);
    await chat().send('read it');
    expect(asked, hasLength(1));
    // (The same McpTools: allowed once for the session.)
    expect(container.read(aiMcpToolsProvider), same(container.read(aiMcpToolsProvider)));
    chat().clear();
    expect(now().items, isEmpty);
    await chat().send('read it again');
    expect(asked, hasLength(2));
  });

  test('a new conversation while a call waits for its answer: nothing of the old run lands in the new one '
      '(no orphaned tool results that would make the next request a 400, no card, no notice)', () async {
    await start(prefs: allHosts, replies: [
      toolReply([
        call('t1', 'run_command', {'session_id': 's1', 'command': 'uptime', 'wait_seconds': 0}),
        call('t2', 'run_command', {'session_id': 's1', 'command': 'df -h', 'wait_seconds': 0}),
      ]),
    ]);
    hold = true;
    final run = chat().send('uptime please');
    await pumpEventQueue();
    expect(asked.single.isOpen, isTrue);

    chat().clear();
    expect(now().items, isEmpty);
    await run.timeout(const Duration(seconds: 5));
    await pumpEventQueue();
    expect(now().history, isEmpty, reason: 'the old run\'s tool results are not the new conversation\'s');
    expect(now().items, isEmpty, reason: 'no card or notice of the old run');
    expect(now().running, isFalse);
    expect(shell.typed, isEmpty);
  });

  test('a new conversation while an answer comes, then a message at once: the old run ending does not mark the '
      'new run as done, so a second message cannot overlap it', () async {
    await start(prefs: allHosts, replies: const []);
    final first = chat().send('hello');
    await pumpEventQueue();
    expect(now().running, isTrue);

    chat().clear();
    final second = chat().send('hello again');
    await pumpEventQueue();
    expect(fake.sent, hasLength(2));
    expect(now().running, isTrue, reason: 'the new run is still waiting for its answer');
    expect(await chat().send('a third'), AiNotSent.running);
    expect(now().items.whereType<AiNoticeItem>(), isEmpty, reason: 'the old run\'s Stop notice is not shown here');

    fake.held[1].add(AiReplyDone(textReply('Hi.')));
    await second.timeout(const Duration(seconds: 5));
    await first.timeout(const Duration(seconds: 5));
    expect(now().running, isFalse);
    expect(now().history.map((m) => m.role), [AiRole.user, AiRole.assistant]);
  });
}
