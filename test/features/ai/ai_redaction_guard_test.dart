// ignore_for_file: invalid_use_of_protected_member
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/ai/ai_anthropic.dart';
import 'package:zestssh/features/ai/ai_conversation.dart';
import 'package:zestssh/features/ai/ai_openai.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/scripting/script_runs.dart' show scriptConnectorProvider;
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/utils/error_report.dart';
import 'package:zestssh/utils/logger.dart';

import '../scripting/script_test_support.dart' show TestConnector;

/// The redaction guard of the in-app AI (5.0): a whole conversation, through the real Anthropic client
/// and the MCP server's own tools, where the hosts have notes, start-up commands and a saved password,
/// and the provider is a MockClient that keeps every request. Nothing secret is in any request body;
/// the key is in its header and nowhere else (no body, no log line, no Copy details); and the key is
/// kept in the keychain only, never in the settings store. Every secret here is made up.

const _apiKey = 'sk-ant-guard-KEY-5f3a9c1e7b2d4a60';
const _secrets = ['hunter2', 's3cret-token-value', 'correct horse battery staple', 'BEGIN OPENSSH PRIVATE KEY'];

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
  void write(Uint8List data) {
    terminal.write('${utf8.decode(data).replaceAll('\r', '')}\r\n/dev/sda1  40G  12G  28G  30% /\r\n\$ ');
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

String _sse(List<Map<String, Object?>> blocks, String stop) {
  final out = StringBuffer();
  void event(String name, Map<String, Object?> data) => out.write('event: $name\ndata: ${jsonEncode(data)}\n\n');
  event('message_start', {
    'type': 'message_start',
    'message': {'model': 'claude-opus-5-5', 'usage': {'input_tokens': 10, 'output_tokens': 1}},
  });
  for (var i = 0; i < blocks.length; i++) {
    final b = blocks[i];
    if (b['type'] == 'tool_use') {
      event('content_block_start', {'type': 'content_block_start', 'index': i, 'content_block': {...b, 'input': {}}});
      event('content_block_delta', {
        'type': 'content_block_delta',
        'index': i,
        'delta': {'type': 'input_json_delta', 'partial_json': jsonEncode(b['input'])},
      });
    } else {
      event('content_block_start', {'type': 'content_block_start', 'index': i, 'content_block': {'type': 'text', 'text': ''}});
      event('content_block_delta', {'type': 'content_block_delta', 'index': i, 'delta': {'type': 'text_delta', 'text': b['text']}});
    }
    event('content_block_stop', {'type': 'content_block_stop', 'index': i});
  }
  event('message_delta', {'type': 'message_delta', 'delta': {'stop_reason': stop}, 'usage': {'output_tokens': 20}});
  event('message_stop', {'type': 'message_stop'});
  return out.toString();
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('a whole conversation: no secret of a host or a key in any request body, and the API key only in its header',
      () async {
    AppLogger.init();
    AppLogger.forget();
    FlutterSecureStorage.setMockInitialValues({
      aiSecretName(AiProviderKind.anthropic): _apiKey,
      // A saved password and a private key, as the vault keeps them.
      'identity_i1_password': 'correct horse battery staple',
      'identity_i1_private_key': '-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaA==\n-----END OPENSSH PRIVATE KEY-----',
    });
    SharedPreferences.setMockInitialValues({'mcp_host_scopes': '{"ZestSSH AI":{"kind":"all"}}'});
    final prefs = await SharedPreferences.getInstance();
    final tree = AppDatabase.forTesting(NativeDatabase.memory());
    final requests = <http.BaseRequest>[];
    final bodies = <String>[];
    final answers = [
      _sse([
        {'type': 'text', 'text': 'Let me look.'},
        {'type': 'tool_use', 'id': 'toolu_1', 'name': 'list_hosts', 'input': {}},
        {'type': 'tool_use', 'id': 'toolu_2', 'name': 'read_output', 'input': {'session_id': 's1'}},
        {'type': 'tool_use', 'id': 'toolu_3', 'name': 'run_command', 'input': {'session_id': 's1', 'command': 'df -h /', 'wait_seconds': 1}},
      ], 'tool_use'),
      _sse([
        {'type': 'text', 'text': 'The disk is 30% full.'},
      ], 'end_turn'),
    ];
    final mock = MockClient.streaming((request, body) async {
      requests.add(request);
      bodies.add(await body.bytesToString());
      return http.StreamedResponse(Stream.value(utf8.encode(answers[requests.length - 1])), 200);
    });
    final container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-me', email: 'me@example.com')),
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro(true)),
      scriptConnectorProvider.overrideWithValue(TestConnector((_) => throw StateError('nothing is opened here'))),
      mcpNavigatorProvider.overrideWithValue(() => null),
      aiClientFactoryProvider.overrideWithValue((kind, {required key, baseUrl}) =>
          AnthropicClient(key: key, transport: AiTransport(newClient: () => mock, sleep: (_) async {}))),
    ]);
    addTearDown(() async {
      container.read(activeSessionsProvider.notifier).state = {};
      container.dispose();
      await tree.close();
    });
    container.read(databaseSessionProvider.notifier).seed(tree);
    final at = DateTime(2026, 11, 1);
    await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
        id: 'h1', label: 'web-01', host: '10.50.0.11', createdAt: at, updatedAt: at).copyWith(
      note: const Value('root password is hunter2'),
      startupCommand: const Value('export API_TOKEN=s3cret-token-value'),
    ));
    final terminal = Terminal()..write('deploy@web-01:~\$ ');
    container.read(activeSessionsProvider.notifier).state = {
      's1': SessionState(
        status: SessionStatus.connected,
        connectionId: 'h1',
        connectionLabel: 'web-01',
        host: '10.50.0.11',
        port: 22,
        session: TerminalSession(id: 's1', connectionId: 'h1', terminal: terminal, shell: _Shell(terminal), startedAt: at),
      ),
    };
    container.listen<McpRequest?>(mcpRequestProvider, (_, r) => r?.reply(true));
    container.read(isAppLockedProvider.notifier).state = false;
    container.listen(aiConversationProvider, (_, _) {});

    await container.read(aiConversationProvider.notifier).send('How full is the disk on web-01?');

    expect(requests, hasLength(2));
    expect(bodies[1], contains('/dev/sda1'), reason: 'what the person allowed to be read is sent');
    expect(bodies[1], contains('web-01'));
    for (final body in bodies) {
      for (final secret in [..._secrets, _apiKey]) {
        expect(body, isNot(contains(secret)), reason: 'a request body carried "$secret"');
      }
    }
    for (final r in requests) {
      expect(r.headers['x-api-key'], _apiKey);
      final others = {...r.headers}..remove('x-api-key');
      expect(others.values.join('\n'), isNot(contains(_apiKey)));
      expect(r.url.toString(), isNot(contains(_apiKey)));
    }
    expect(AppLogger.recent(200).join('\n'), isNot(contains(_apiKey)));
    // The key is in the keychain, and nothing of it is in the settings store.
    for (final k in prefs.getKeys()) {
      expect('${prefs.get(k)}', isNot(contains(_apiKey)), reason: k);
    }
  });

  test('a refused key: the failure, its Copy details and the log hold nothing of the key, even where the service '
      'repeats it', () async {
    AppLogger.init();
    AppLogger.forget();
    final mock = MockClient((request) async => http.Response(
          jsonEncode({'type': 'error', 'error': {'type': 'authentication_error', 'message': 'invalid x-api-key: $_apiKey'}}),
          401,
          headers: {'request-id': 'req_011'},
        ));
    final client = AnthropicClient(key: _apiKey, transport: AiTransport(newClient: () => mock, sleep: (_) async {}));
    Object? failure;
    try {
      await client.send(model: 'claude-opus-5-5', system: '', messages: [AiMessage.userText('hi')], tools: const []).toList();
    } catch (e) {
      failure = e;
      AppLogger.warning('AI: $e');
    }
    expect(failure, isA<AiFailure>());
    final f = failure! as AiFailure;
    expect(f.code.code, 'ZS-1970');
    final details = aiFailureDetails(f, where: 'AI panel');
    expect(details, contains('ZS-1970'));
    expect(details, contains('req_011'));
    for (final text in [f.toString(), details, AppLogger.recent(200).join('\n'), ErrorReport.build(what: 'x', error: f)]) {
      expect(text, isNot(contains(_apiKey)));
      expect(text, isNot(contains('5f3a9c1e7b2d4a60')));
    }
  });

  test('a key of no known shape (a company gateway\'s), repeated by the service, is taken out all the same', () async {
    const plain = 'qZ7mVx2LrT9wKp4N';
    final mock = MockClient((request) async =>
        http.Response(jsonEncode({'error': {'type': 'invalid_api_key', 'message': 'bad key $plain for gateway'}}), 401));
    final client = OpenAiClient(
      key: plain,
      base: 'https://llm.example.com',
      kind: AiProviderKind.compatible,
      transport: AiTransport(newClient: () => mock, sleep: (_) async {}),
    );
    Object? failure;
    try {
      await client.models();
    } catch (e) {
      failure = e;
    }
    final f = failure! as AiFailure;
    expect(f.kind, AiFailureKind.keyRefused);
    for (final text in [f.toString(), aiFailureDetails(f, where: 'Settings > AI')]) {
      expect(text, isNot(contains(plain)));
    }
  });

  test('the key is kept in the keychain only; what is shown again is its last four characters', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    addTearDown(container.dispose);
    expect(await container.read(aiKeyHintsProvider.future), isEmpty);
    await container.read(aiKeyHintsProvider.notifier).save(AiProviderKind.anthropic, '  $_apiKey  ');
    expect(container.read(aiKeyHintsProvider).value, {AiProviderKind.anthropic: '4a60'});
    expect(await const FlutterSecureStorage().read(key: 'ai_key_anthropic'), _apiKey, reason: 'kept trimmed');
    expect(prefs.getKeys().where((k) => '${prefs.get(k)}'.contains(_apiKey)), isEmpty);
    await container.read(aiKeyHintsProvider.notifier).forget(AiProviderKind.anthropic);
    expect(await const FlutterSecureStorage().read(key: 'ai_key_anthropic'), isNull);
    expect(container.read(aiKeyHintsProvider).value, isEmpty);
  });

  test('a pasted key is checked: no spaces or control characters inside, a sane length', () {
    expect(aiKeyProblem(''), AiKeyProblem.empty);
    expect(aiKeyProblem('short'), AiKeyProblem.notAKey);
    expect(aiKeyProblem('sk-ant-abc def-0123456789'), AiKeyProblem.notAKey);
    expect(aiKeyProblem('sk-ant-abc\ndef-0123456789'), AiKeyProblem.notAKey);
    expect(aiKeyProblem(' $_apiKey\n'), isNull);
  });
}
