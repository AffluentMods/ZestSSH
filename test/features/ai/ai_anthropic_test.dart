import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/features/ai/ai_anthropic.dart';
import 'package:zestssh/features/ai/ai_provider.dart';

/// The Anthropic Messages client of the in-app AI (5.0): the request it makes, the stream it reads
/// (however its bytes are cut), the answer it gives back to the history unchanged, and its retries.
/// No real service is called: a MockClient answers. The key is made up.

const _key = 'sk-ant-test-0123456789abcdefWXYZ';

String _sse(List<(String, Map<String, Object?>)> events) =>
    events.map((e) => 'event: ${e.$1}\ndata: ${jsonEncode(e.$2)}\n\n').join();

/// A streamed answer: thinking with its signature, text, and a tool call whose arguments come in pieces.
final _answer = _sse([
  ('message_start', {
    'type': 'message_start',
    'message': {
      'id': 'msg_1',
      'model': 'claude-opus-5-5',
      'usage': {'input_tokens': 120, 'cache_read_input_tokens': 900, 'cache_creation_input_tokens': 40, 'output_tokens': 1},
    },
  }),
  ('ping', {'type': 'ping'}),
  ('content_block_start', {'type': 'content_block_start', 'index': 0, 'content_block': {'type': 'thinking', 'thinking': '', 'signature': ''}}),
  ('content_block_delta', {'type': 'content_block_delta', 'index': 0, 'delta': {'type': 'thinking_delta', 'thinking': 'Checking the '}}),
  ('content_block_delta', {'type': 'content_block_delta', 'index': 0, 'delta': {'type': 'thinking_delta', 'thinking': 'disk.'}}),
  ('content_block_delta', {'type': 'content_block_delta', 'index': 0, 'delta': {'type': 'signature_delta', 'signature': 'EqQBCkYIARgCIkB=='}}),
  ('content_block_stop', {'type': 'content_block_stop', 'index': 0}),
  ('content_block_start', {'type': 'content_block_start', 'index': 1, 'content_block': {'type': 'text', 'text': ''}}),
  ('content_block_delta', {'type': 'content_block_delta', 'index': 1, 'delta': {'type': 'text_delta', 'text': 'I will run '}}),
  ('content_block_delta', {'type': 'content_block_delta', 'index': 1, 'delta': {'type': 'text_delta', 'text': 'df -h.'}}),
  ('content_block_stop', {'type': 'content_block_stop', 'index': 1}),
  ('content_block_start', {
    'type': 'content_block_start',
    'index': 2,
    'content_block': {'type': 'tool_use', 'id': 'toolu_01', 'name': 'run_command', 'input': {}},
  }),
  ('content_block_delta', {'type': 'content_block_delta', 'index': 2, 'delta': {'type': 'input_json_delta', 'partial_json': '{"session_id": "s1", "comm'}}),
  ('content_block_delta', {'type': 'content_block_delta', 'index': 2, 'delta': {'type': 'input_json_delta', 'partial_json': 'and": "df -h"}'}}),
  ('content_block_stop', {'type': 'content_block_stop', 'index': 2}),
  ('message_delta', {'type': 'message_delta', 'delta': {'stop_reason': 'tool_use'}, 'usage': {'output_tokens': 87}}),
  ('message_stop', {'type': 'message_stop'}),
]);

/// [text] as bytes cut every [size] bytes: lines, JSON and a multi-byte character split across chunks.
Stream<List<int>> _chunks(String text, int size) async* {
  final bytes = utf8.encode(text);
  for (var i = 0; i < bytes.length; i += size) {
    yield bytes.sublist(i, i + size > bytes.length ? bytes.length : i + size);
  }
}

/// A MockClient that answers each request with the next of [answers] and keeps the requests.
({MockClient client, List<http.BaseRequest> requests, List<String> bodies}) _mock(
    List<http.StreamedResponse Function()> answers) {
  final requests = <http.BaseRequest>[];
  final bodies = <String>[];
  var n = 0;
  final client = MockClient.streaming((request, body) async {
    requests.add(request);
    bodies.add(await body.bytesToString());
    return answers[n++]();
  });
  return (client: client, requests: requests, bodies: bodies);
}

http.StreamedResponse _ok(String sse, {int chunk = 7}) =>
    http.StreamedResponse(_chunks(sse, chunk), 200, headers: {'content-type': 'text/event-stream'});

http.StreamedResponse _status(int status, {Map<String, String> headers = const {}, String body = ''}) =>
    http.StreamedResponse(Stream.value(utf8.encode(body)), status, headers: headers);

AnthropicClient _client(MockClient mock, List<Duration> waits) => AnthropicClient(
      key: _key,
      transport: AiTransport(newClient: () => mock, sleep: (d) async => waits.add(d)),
    );

const _tools = [
  AiToolSpec(name: 'run_command', description: 'Runs a command.', inputSchema: {'type': 'object'}),
];

Future<AiReply> _reply(Stream<AiEvent> events) async =>
    ((await events.toList()).last as AiReplyDone).reply;

void main() {
  test('server-sent events: one event however the bytes are cut, a character split across chunks included', () async {
    const text = 'event: content_block_delta\r\ndata: {"t":"café ✓"}\r\n\r\n: a comment\n\nevent: ping\ndata: {}\n\n';
    for (final size in [1, 2, 3, 5, 64]) {
      final events = await parseSse(_chunks(text, size)).toList();
      expect(events.map((e) => (e.event, e.data)), [
        ('content_block_delta', '{"t":"café ✓"}'),
        ('ping', '{}'),
      ], reason: 'chunks of $size bytes');
    }
  });

  test('the request: version 2026-10-21, the key in its header only, adaptive thinking, high effort, '
      'caching, fallback, eager tool input, and no sampling parameters', () async {
    final mock = _mock([() => _ok(_answer)]);
    await _reply(_client(mock.client, []).send(
      model: 'claude-opus-5-5',
      system: 'You are ZestSSH AI.',
      messages: [AiMessage.userText('How full is the disk?')],
      tools: _tools,
    ));
    final r = mock.requests.single;
    expect(r.url.toString(), 'https://api.anthropic.com/v1/messages');
    expect(r.headers['x-api-key'], _key);
    expect(r.headers['anthropic-version'], '2026-10-21');
    expect(r.headers['anthropic-beta'], 'server-side-fallback-2026-07-01');
    final body = jsonDecode(mock.bodies.single) as Map<String, Object?>;
    expect(body['model'], 'claude-opus-5-5');
    expect(body['max_tokens'], 64000);
    expect(body['stream'], isTrue);
    expect(body['thinking'], {'type': 'adaptive', 'display': 'summarized'});
    expect(body['output_config'], {'effort': 'high'});
    expect(body['cache_control'], {'type': 'ephemeral'});
    expect(body['fallbacks'], 'default');
    expect(body['tool_choice'], {'type': 'auto'});
    expect((body['tools'] as List).single, containsPair('eager_input_streaming', true));
    for (final k in ['temperature', 'top_p', 'top_k']) {
      expect(body.containsKey(k), isFalse, reason: '$k is refused on this API version');
    }
    expect(mock.bodies.single, isNot(contains(_key)), reason: 'the key goes in its header, never the body');
  });

  test('a Haiku model is sent no fallbacks (it has none)', () {
    final body = AnthropicClient.body(model: 'claude-haiku-5-5', system: '', messages: const [], tools: const []);
    expect(body.containsKey('fallbacks'), isFalse);
  });

  test('the stream: deltas as they come, then the whole answer; the tool input assembled from its pieces; '
      'usage per answer', () async {
    final mock = _mock([() => _ok(_answer, chunk: 3)]);
    final events = await _client(mock.client, []).send(
      model: 'claude-opus-5-5',
      system: '',
      messages: [AiMessage.userText('disk?')],
      tools: _tools,
    ).toList();
    expect([for (final e in events) if (e is AiThinkingDelta) e.text].join(), 'Checking the disk.');
    expect([for (final e in events) if (e is AiTextDelta) e.text].join(), 'I will run df -h.');
    expect(events.whereType<AiToolCallStarted>().single.name, 'run_command');
    final reply = (events.last as AiReplyDone).reply;
    expect(reply.stop, AiStop.toolUse);
    expect(reply.model, 'claude-opus-5-5');
    final call = reply.toolCalls.single;
    expect((call.id, call.name, call.inputProblem), ('toolu_01', 'run_command', null));
    expect(call.input, {'session_id': 's1', 'command': 'df -h'});
    expect((reply.usage.input, reply.usage.output, reply.usage.cacheRead, reply.usage.cacheCreation), (120, 87, 900, 40));
  });

  test('the answer goes back into the history unchanged: thinking with its signature, text, the tool call; '
      'the results as one user message', () async {
    final mock = _mock([() => _ok(_answer)]);
    final reply = await _reply(_client(mock.client, []).send(
      model: 'claude-opus-5-5', system: '', messages: [AiMessage.userText('disk?')], tools: _tools));
    final body = AnthropicClient.body(
      model: 'claude-opus-5-5',
      system: '',
      tools: _tools,
      messages: [
        AiMessage.userText('disk?'),
        AiMessage(AiRole.assistant, reply.blocks),
        const AiMessage(AiRole.user, [
          AiToolResultBlock(toolUseId: 'toolu_01', content: 'Denied by the person.', isError: true),
        ]),
      ],
    );
    final messages = body['messages'] as List;
    expect(messages[1], {
      'role': 'assistant',
      'content': [
        {'type': 'thinking', 'thinking': 'Checking the disk.', 'signature': 'EqQBCkYIARgCIkB=='},
        {'type': 'text', 'text': 'I will run df -h.'},
        {'type': 'tool_use', 'id': 'toolu_01', 'name': 'run_command', 'input': {'session_id': 's1', 'command': 'df -h'}},
      ],
    });
    expect(messages[2], {
      'role': 'user',
      'content': [
        {'type': 'tool_result', 'tool_use_id': 'toolu_01', 'content': 'Denied by the person.', 'is_error': true},
      ],
    });
  });

  test('a conversation that began with another provider goes on: a tool call OpenAI or a compatible service made '
      'is sent as a tool_use block, not as that provider\'s own shape', () {
    // As the OpenAI client keeps a call: its arguments as they came, in its own wire shape.
    const call = AiToolCall(
      id: 'call_7',
      name: 'open_session',
      input: {'host_id': 'h1'},
      wire: {'arguments': '{"host_id":"h1"}'},
    );
    final body = AnthropicClient.body(model: 'claude-opus-5-5', system: '', tools: const [], messages: [
      AiMessage.userText('open web-01'),
      const AiMessage(AiRole.assistant, [AiTextBlock('Opening it.'), call]),
      const AiMessage(AiRole.user, [AiToolResultBlock(toolUseId: 'call_7', content: 'Connected.')]),
    ]);
    final content = ((body['messages'] as List)[1] as Map)['content'] as List;
    expect(content, [
      {'type': 'text', 'text': 'Opening it.'},
      {'type': 'tool_use', 'id': 'call_7', 'name': 'open_session', 'input': {'host_id': 'h1'}},
    ]);
  });

  test('a fallback in the middle of an answer: before its last fallback block only text is sent back, the block '
      'stays where it was, and only the calls after it are run', () {
    const before = AiToolCall(id: 'toolu_a', name: 'list_hosts', input: {}, wire: {'type': 'tool_use', 'id': 'toolu_a', 'name': 'list_hosts', 'input': {}});
    const after = AiToolCall(id: 'toolu_b', name: 'list_sessions', input: {}, wire: {'type': 'tool_use', 'id': 'toolu_b', 'name': 'list_sessions', 'input': {}});
    const reply = AiReply(
      blocks: [
        AiThinkingBlock('x', wire: {'type': 'thinking', 'thinking': 'x', 'signature': 's'}),
        AiTextBlock('Partial ', wire: {'type': 'text', 'text': 'Partial '}),
        before,
        AiOpaqueBlock({'type': 'fallback', 'from': {'model': 'claude-opus-5-5'}, 'to': {'model': 'claude-opus-5'}}),
        AiTextBlock('Rest', wire: {'type': 'text', 'text': 'Rest'}),
        after,
      ],
      stop: AiStop.toolUse,
      usage: AiUsage(),
    );
    expect(reply.toolCalls.map((c) => c.id), ['toolu_b']);
    final content = ((AnthropicClient.body(
      model: 'claude-opus-5-5',
      system: '',
      tools: const [],
      messages: [AiMessage(AiRole.assistant, reply.blocks)],
    )['messages'] as List).single as Map)['content'] as List;
    expect(content.map((b) => (b as Map)['type']), ['text', 'fallback', 'text', 'tool_use']);
  });

  test('an error event in the stream ends it with a failure, its message scrubbed of the key', () async {
    final sse = _sse([
      ('message_start', {'type': 'message_start', 'message': {'model': 'claude-opus-5-5', 'usage': {'input_tokens': 5}}}),
      ('error', {'type': 'error', 'error': {'type': 'overloaded_error', 'message': 'Overloaded for $_key'}}),
    ]);
    final mock = _mock([() => _ok(sse)]);
    final failure = await _client(mock.client, []).send(
      model: 'claude-opus-5-5', system: '', messages: [AiMessage.userText('hi')], tools: const []).toList().then<Object?>(
      (_) => null,
      onError: (Object e) => e,
    );
    expect(failure, isA<AiFailure>());
    final f = failure! as AiFailure;
    expect(f.kind, AiFailureKind.busy);
    expect(f.code, ErrorCodes.aiBusy);
    expect(f.toString(), isNot(contains(_key)));
    expect(f.providerMessage, contains('Overloaded'));
  });

  test('a stream that ends before message_stop is a failure, not half an answer', () async {
    final whole = _answer;
    final mock = _mock([() => _ok(whole.substring(0, whole.indexOf('event: message_delta')))]);
    expect(
      _client(mock.client, []).send(model: 'm', system: '', messages: [AiMessage.userText('x')], tools: const []).toList(),
      throwsA(isA<AiFailure>().having((f) => f.kind, 'kind', AiFailureKind.badAnswer)),
    );
  });

  test('a refusal: its stop reason with the category and explanation the API gave', () async {
    final sse = _sse([
      ('message_start', {'type': 'message_start', 'message': {'model': 'claude-opus-5-5', 'usage': {'input_tokens': 5}}}),
      ('message_delta', {
        'type': 'message_delta',
        'delta': {'stop_reason': 'refusal', 'stop_details': {'type': 'refusal', 'category': 'cyber', 'explanation': 'Declined.'}},
        'usage': {'output_tokens': 0},
      }),
      ('message_stop', {'type': 'message_stop'}),
    ]);
    final mock = _mock([() => _ok(sse)]);
    final reply = await _reply(
        _client(mock.client, []).send(model: 'claude-opus-5-5', system: '', messages: [AiMessage.userText('x')], tools: const []));
    expect(reply.stop, AiStop.refusal);
    expect((reply.refusal!.category, reply.refusal!.explanation), ('cyber', 'Declined.'));
  });

  test('retries: 429 waits what retry-after asks, 529 and 500 are tried again, at most twice', () async {
    final waits = <Duration>[];
    final mock = _mock([
      () => _status(429, headers: {'retry-after': '3'}, body: '{"type":"error","error":{"type":"rate_limit_error","message":"slow down"}}'),
      () => _status(529, body: '{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}'),
      () => _ok(_answer),
    ]);
    final reply = await _reply(
        _client(mock.client, waits).send(model: 'claude-opus-5-5', system: '', messages: [AiMessage.userText('x')], tools: _tools));
    expect(reply.stop, AiStop.toolUse);
    expect(mock.requests, hasLength(3));
    expect(waits.first, const Duration(seconds: 3));

    final three = _mock([for (var i = 0; i < 3; i++) () => _status(500, body: '{"type":"error","error":{"type":"api_error","message":"boom"}}')]);
    await expectLater(
      _client(three.client, []).send(model: 'm', system: '', messages: [AiMessage.userText('x')], tools: const []).toList(),
      throwsA(isA<AiFailure>().having((f) => (f.kind, f.status), 'kind', (AiFailureKind.serviceDown, 500))),
    );
    expect(three.requests, hasLength(3), reason: 'the first try and two more');
  });

  test('never retried: 400, 401, 403, 404, or where the service says x-should-retry: false', () async {
    for (final (status, kind) in [
      (400, AiFailureKind.badRequest),
      (401, AiFailureKind.keyRefused),
      (403, AiFailureKind.keyRefused),
      (404, AiFailureKind.notFound),
    ]) {
      final mock = _mock([
        () => _status(status, headers: {'request-id': 'req_9'}, body: '{"type":"error","error":{"type":"x","message":"key $_key no"}}'),
        () => _ok(_answer),
      ]);
      final failure = await _client(mock.client, [])
          .send(model: 'm', system: '', messages: [AiMessage.userText('x')], tools: const [])
          .toList()
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect((failure! as AiFailure).kind, kind, reason: '$status');
      expect((failure as AiFailure).requestId, 'req_9');
      expect(failure.toString(), isNot(contains(_key)));
      expect(mock.requests, hasLength(1), reason: '$status is not tried again');
    }
    final no = _mock([() => _status(503, headers: {'x-should-retry': 'false'}), () => _ok(_answer)]);
    await expectLater(
      _client(no.client, []).send(model: 'm', system: '', messages: [AiMessage.userText('x')], tools: const []).toList(),
      throwsA(isA<AiFailure>()),
    );
    expect(no.requests, hasLength(1));
  });

  test('a connection that fails is tried again, then named as unreachable', () async {
    var n = 0;
    final client = MockClient.streaming((request, body) async {
      n++;
      throw http.ClientException('Connection refused');
    });
    final waits = <Duration>[];
    await expectLater(
      _client(client, waits).send(model: 'm', system: '', messages: [AiMessage.userText('x')], tools: const []).toList(),
      throwsA(isA<AiFailure>().having((f) => f.code, 'code', ErrorCodes.aiUnreachable)),
    );
    expect(n, 3);
    expect(waits, hasLength(2));
  });

  test('retry-after as a date, retry-after-ms, and the cap on any wait', () {
    final t = AiTransport(sleep: (_) async {});
    final now = DateTime.utc(2026, 11, 24, 12);
    expect(t.waitBefore(1, {'retry-after-ms': '1500'}), const Duration(milliseconds: 1500));
    expect(t.waitBefore(1, {'retry-after': 'Tue, 24 Nov 2026 12:00:05 GMT'}, now: now), const Duration(seconds: 5));
    expect(t.waitBefore(1, {'retry-after': '3600'}), AiTransport.maxWait);
    expect(t.waitBefore(2, null), lessThanOrEqualTo(const Duration(seconds: 1)));
  });

  test('the model list: id, display name and limits, every page', () async {
    final mock = _mock([
      () => _status(200, body: jsonEncode({
            'data': [
              {'id': 'claude-opus-5-5', 'display_name': 'Claude Opus 5.5', 'max_input_tokens': 1000000, 'max_tokens': 128000},
            ],
            'has_more': true,
            'last_id': 'claude-opus-5-5',
          })),
      () => _status(200, body: jsonEncode({
            'data': [
              {'id': 'claude-haiku-5-5', 'display_name': 'Claude Haiku 5.5'},
            ],
            'has_more': false,
          })),
    ]);
    final models = await _client(mock.client, []).models();
    expect(models.map((m) => (m.id, m.shownName)), [('claude-opus-5-5', 'Claude Opus 5.5'), ('claude-haiku-5-5', 'Claude Haiku 5.5')]);
    expect(models.first.maxInputTokens, 1000000);
    expect(mock.requests.last.url.queryParameters['after_id'], 'claude-opus-5-5');
    expect(mock.requests.first.headers['x-api-key'], _key);
  });

  test('the model list leaves out a model that takes no adaptive thinking or no effort, which every request sends; '
      'a model whose capabilities are not said stays', () async {
    Map<String, Object?> caps({required bool adaptive, required bool effort}) => {
          'thinking': {
            'supported': true,
            'types': {
              'enabled': {'supported': !adaptive},
              'adaptive': {'supported': adaptive},
            },
          },
          'effort': {
            'supported': effort,
            'high': {'supported': effort},
          },
        };
    final mock = _mock([
      () => _status(200, body: jsonEncode({
            'data': [
              {'id': 'claude-opus-5-5', 'capabilities': caps(adaptive: true, effort: true)},
              {'id': 'claude-haiku-4-5', 'capabilities': caps(adaptive: false, effort: false)},
              {'id': 'claude-sonnet-4-5', 'capabilities': caps(adaptive: false, effort: false)},
              {'id': 'claude-opus-4-5', 'capabilities': caps(adaptive: false, effort: true)},
              {'id': 'claude-made-up-model', 'capabilities': caps(adaptive: true, effort: false)},
              {'id': 'claude-sonnet-5-5'},
            ],
            'has_more': false,
          })),
    ]);
    final models = await _client(mock.client, []).models();
    expect(models.map((m) => m.id), ['claude-opus-5-5', 'claude-sonnet-5-5']);
  });

  test('addresses of a compatible service: https anywhere, http only here or on a private network', () {
    expect(aiAddressProblem('https://openrouter.ai/api'), isNull);
    expect(aiAddressProblem('http://localhost:11434'), isNull);
    expect(aiAddressProblem('http://127.0.0.1:1234/v1'), isNull);
    expect(aiAddressProblem('http://192.168.1.20:8080'), isNull);
    expect(aiAddressProblem('http://10.0.0.5'), isNull);
    expect(aiAddressProblem('http://[::1]:8080'), isNull);
    expect(aiAddressProblem('http://api.example.com'), AiAddressProblem.httpNotPrivate);
    expect(aiAddressProblem('http://172.32.0.1'), AiAddressProblem.httpNotPrivate);
    expect(aiAddressProblem('ftp://example.com'), AiAddressProblem.notAnAddress);
    expect(aiAddressProblem('https://user:pw@example.com'), AiAddressProblem.notAnAddress);
    expect(aiBaseOf('https://openrouter.ai/api/v1/'), 'https://openrouter.ai/api/v1');
  });

  test('a stream that goes quiet past its idle limit fails as unreachable', () async {
    final controller = StreamController<List<int>>();
    final mock = MockClient.streaming((request, body) async => http.StreamedResponse(controller.stream, 200));
    final client = AnthropicClient(
      key: _key,
      transport: AiTransport(newClient: () => mock, idleTimeout: const Duration(milliseconds: 50), sleep: (_) async {}),
    );
    await expectLater(
      client.send(model: 'm', system: '', messages: [AiMessage.userText('x')], tools: const []).toList(),
      throwsA(isA<AiFailure>().having((f) => f.kind, 'kind', AiFailureKind.unreachable)),
    );
    await controller.close();
  });

  test('Stop while the request waits for its headers: the answer that comes after is never read', () async {
    final headers = Completer<http.StreamedResponse>();
    final body = StreamController<List<int>>();
    var sent = 0;
    final mock = MockClient.streaming((request, b) async {
      sent++;
      await b.drain<void>();
      return headers.future;
    });
    final c = AnthropicClient(key: _key, transport: AiTransport(newClient: () => mock, sleep: (_) async {}));
    final sub = c
        .send(model: 'claude-opus-5-5', system: 'sys', messages: [AiMessage.userText('hi')], tools: _tools)
        .listen((_) {}, onError: (Object _) {});
    await pumpEventQueue();
    expect(sent, 1);
    await sub.cancel();
    headers.complete(http.StreamedResponse(body.stream, 200, headers: {'content-type': 'text/event-stream'}));
    await pumpEventQueue();
    expect(body.hasListener, isFalse, reason: 'nobody wants the answer: its stream is not read');
  });

  test('Stop during a Retry-After wait: no request is sent again after it', () async {
    var sent = 0;
    final mock = MockClient.streaming((request, b) async {
      sent++;
      await b.drain<void>();
      return _status(429, headers: {'retry-after': '30'});
    });
    final wake = Completer<void>();
    var waits = 0;
    final c = AnthropicClient(
      key: _key,
      transport: AiTransport(newClient: () => mock, sleep: (_) {
        waits++;
        return wake.future;
      }),
    );
    final sub = c
        .send(model: 'claude-opus-5-5', system: 'sys', messages: [AiMessage.userText('hi')], tools: _tools)
        .listen((_) {}, onError: (Object _) {});
    await pumpEventQueue();
    expect((sent, waits), (1, 1));
    await sub.cancel();
    wake.complete();
    await pumpEventQueue();
    expect(sent, 1, reason: 'stopped: not tried again');
  });
}
