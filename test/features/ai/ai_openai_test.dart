import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zestssh/features/ai/ai_openai.dart';
import 'package:zestssh/features/ai/ai_provider.dart';

/// The Chat Completions client of the in-app AI (5.0), which "another compatible service" uses too:
/// its request, the tool calls it puts together from their pieces, usage, and the history it sends
/// back. A MockClient answers; the key is made up.

const _key = 'sk-test-openai-0123456789ABCD';

String _sse(List<Object> chunks) => [for (final c in chunks) 'data: ${c is String ? c : jsonEncode(c)}\n\n'].join();

Stream<List<int>> _chunks(String text, int size) async* {
  final bytes = utf8.encode(text);
  for (var i = 0; i < bytes.length; i += size) {
    yield bytes.sublist(i, i + size > bytes.length ? bytes.length : i + size);
  }
}

Map<String, Object?> _delta(Map<String, Object?> delta, {String? finish}) => {
      'model': 'gpt-test',
      'choices': [
        {'index': 0, 'delta': delta, 'finish_reason': finish},
      ],
    };

final _answer = _sse([
  _delta({'role': 'assistant', 'content': 'Checking '}),
  _delta({'content': 'both.'}),
  _delta({
    'tool_calls': [
      {'index': 0, 'id': 'call_a', 'type': 'function', 'function': {'name': 'read_output', 'arguments': ''}},
    ],
  }),
  _delta({
    'tool_calls': [
      {'index': 0, 'function': {'arguments': '{"session_'}},
    ],
  }),
  _delta({
    'tool_calls': [
      {'index': 1, 'id': 'call_b', 'type': 'function', 'function': {'name': 'list_hosts', 'arguments': '{}'}},
    ],
  }),
  _delta({
    'tool_calls': [
      {'index': 0, 'function': {'arguments': 'id":"s1","lines":20}'}},
    ],
  }),
  _delta({}, finish: 'tool_calls'),
  {
    'model': 'gpt-test',
    'choices': <Object>[],
    'usage': {'prompt_tokens': 500, 'completion_tokens': 40, 'prompt_tokens_details': {'cached_tokens': 300}},
  },
  '[DONE]',
]);

void main() {
  late List<http.BaseRequest> requests;
  late List<String> bodies;

  OpenAiClient client(String sse, {String base = kOpenAiBase, AiProviderKind kind = AiProviderKind.openai}) {
    requests = [];
    bodies = [];
    final mock = MockClient.streaming((request, body) async {
      requests.add(request);
      bodies.add(await body.bytesToString());
      return http.StreamedResponse(_chunks(sse, 5), 200);
    });
    return OpenAiClient(key: _key, base: base, kind: kind, transport: AiTransport(newClient: () => mock, sleep: (_) async {}));
  }

  test('tool calls put together from their pieces, by index, with usage; text as it came', () async {
    final events = await client(_answer).send(
      model: 'gpt-test',
      system: 'sys',
      messages: [AiMessage.userText('look')],
      tools: const [AiToolSpec(name: 'read_output', description: 'd', inputSchema: {'type': 'object'})],
    ).toList();
    expect([for (final e in events) if (e is AiTextDelta) e.text].join(), 'Checking both.');
    expect(events.whereType<AiToolCallStarted>().map((e) => e.name), ['read_output', 'list_hosts']);
    final reply = (events.last as AiReplyDone).reply;
    expect(reply.stop, AiStop.toolUse);
    expect(reply.toolCalls.map((c) => (c.id, c.name)), [('call_a', 'read_output'), ('call_b', 'list_hosts')]);
    expect(reply.toolCalls.map((c) => c.input), [
      {'session_id': 's1', 'lines': 20},
      <String, Object?>{},
    ]);
    expect((reply.usage.input, reply.usage.cacheRead, reply.usage.output), (200, 300, 40));
  });

  test('the request: the key as a bearer header only, tools as functions, streaming with usage', () async {
    await client(_answer).send(
      model: 'gpt-test',
      system: 'sys',
      messages: [AiMessage.userText('look')],
      tools: const [AiToolSpec(name: 'list_hosts', description: 'Lists hosts.', inputSchema: {'type': 'object'})],
    ).toList();
    expect(requests.single.url.toString(), 'https://api.openai.com/v1/chat/completions');
    expect(requests.single.headers['Authorization'], 'Bearer $_key');
    final body = jsonDecode(bodies.single) as Map<String, Object?>;
    expect(body['stream_options'], {'include_usage': true});
    expect(body['tools'], [
      {
        'type': 'function',
        'function': {'name': 'list_hosts', 'description': 'Lists hosts.', 'parameters': {'type': 'object'}},
      },
    ]);
    expect((body['messages'] as List).first, {'role': 'system', 'content': 'sys'});
    expect(bodies.single, isNot(contains(_key)));
  });

  test('the history sent back: the assistant\'s calls with their arguments as written, each result a tool '
      'message after them', () async {
    final reply = ((await client(_answer).send(model: 'gpt-test', system: '', messages: [AiMessage.userText('x')], tools: const [])
            .toList())
        .last as AiReplyDone)
        .reply;
    final body = OpenAiClient.body(model: 'gpt-test', system: 's', tools: const [], messages: [
      AiMessage.userText('look'),
      AiMessage(AiRole.assistant, reply.blocks),
      const AiMessage(AiRole.user, [
        AiToolResultBlock(toolUseId: 'call_a', content: 'line 1'),
        AiToolResultBlock(toolUseId: 'call_b', content: 'Denied by the person.', isError: true),
      ]),
    ]);
    final messages = body['messages'] as List;
    expect(messages[2], {
      'role': 'assistant',
      'content': 'Checking both.',
      'tool_calls': [
        {'id': 'call_a', 'type': 'function', 'function': {'name': 'read_output', 'arguments': '{"session_id":"s1","lines":20}'}},
        {'id': 'call_b', 'type': 'function', 'function': {'name': 'list_hosts', 'arguments': '{}'}},
      ],
    });
    expect(messages[3], {'role': 'tool', 'tool_call_id': 'call_a', 'content': 'line 1'});
    expect(messages[4], {'role': 'tool', 'tool_call_id': 'call_b', 'content': 'Error: Denied by the person.'});
  });

  test('arguments cut short are not a call that runs: they say why', () async {
    final sse = _sse([
      _delta({
        'tool_calls': [
          {'index': 0, 'id': 'call_x', 'function': {'name': 'run_command', 'arguments': '{"session_id":"s1","comm'}},
        ],
      }),
      _delta({}, finish: 'length'),
      '[DONE]',
    ]);
    final reply = ((await client(sse).send(model: 'm', system: '', messages: [AiMessage.userText('x')], tools: const []).toList())
            .last as AiReplyDone)
        .reply;
    expect(reply.stop, AiStop.maxTokens);
    expect(reply.toolCalls.single.input, isNull);
    expect(reply.toolCalls.single.inputProblem, isNotNull);
  });

  test('a compatible service: its typed address, /v1 added once; its model list', () async {
    final c = client('', base: 'http://localhost:11434/v1/', kind: AiProviderKind.compatible);
    expect(c.kind, AiProviderKind.compatible);
    requests = [];
    final mock = MockClient((request) async {
      requests.add(request);
      return http.Response(jsonEncode({'data': [{'id': 'qwen-coder'}, {'id': 'llama-4'}]}), 200);
    });
    final models = await OpenAiClient(
      key: '',
      base: 'http://localhost:11434/v1/',
      kind: AiProviderKind.compatible,
      transport: AiTransport(newClient: () => mock, sleep: (_) async {}),
    ).models();
    expect(models.map((m) => m.id), ['llama-4', 'qwen-coder']);
    expect(requests.single.url.toString(), 'http://localhost:11434/v1/models');
    expect(requests.single.headers.containsKey('Authorization'), isFalse, reason: 'no key, no header');
  });

  test('an error object in the stream is a failure, scrubbed of the key', () async {
    final sse = _sse([
      {'error': {'message': 'Invalid key $_key', 'type': 'invalid_request_error'}},
    ]);
    final failure = await client(sse)
        .send(model: 'm', system: '', messages: [AiMessage.userText('x')], tools: const [])
        .toList()
        .then<Object?>((_) => null, onError: (Object e) => e);
    expect(failure, isA<AiFailure>());
    expect(failure.toString(), isNot(contains(_key)));
  });

  group('a service that will not run tools while it reasons (Azure OpenAI, for a reasoning model)', () {
    const azure400 = "Function tools with reasoning_effort are not supported for gpt-reason in /chat/completions. "
        "To use function tools, use /responses or set reasoning_effort to 'none'.";

    // Answers each request in turn: [first] a 400 with [azure400] (or [message]), then the stream.
    OpenAiClient asking(List<http.StreamedResponse Function()> answers) {
      requests = [];
      bodies = [];
      var n = 0;
      final mock = MockClient.streaming((request, body) async {
        requests.add(request);
        bodies.add(await body.bytesToString());
        return answers[n++ < answers.length ? n - 1 : answers.length - 1]();
      });
      return OpenAiClient(
        key: _key,
        base: 'https://example-resource.openai.azure.test/openai/v1',
        kind: AiProviderKind.compatible,
        transport: AiTransport(newClient: () => mock, sleep: (_) async {}),
      );
    }

    http.StreamedResponse refused(String message) => http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode({'error': {'message': message, 'type': 'invalid_request_error'}}))),
          400,
          headers: {'content-type': 'application/json'},
        );

    http.StreamedResponse answered() => http.StreamedResponse(_chunks(_answer, 7), 200);

    const tool = AiToolSpec(name: 'list_hosts', description: 'd', inputSchema: {'type': 'object'});

    test('asked again once with reasoning off, and remembered for that model while the app runs', () async {
      final c = asking([() => refused(azure400), answered]);
      final first = await c.send(model: 'gpt-reason-a', system: '', messages: [AiMessage.userText('hi')], tools: [tool]).toList();
      expect(first.whereType<AiReplyDone>(), isNotEmpty, reason: 'the second request was answered');
      expect(requests, hasLength(2));
      expect(jsonDecode(bodies[0]) as Map, isNot(contains('reasoning_effort')), reason: 'never sent unasked');
      expect((jsonDecode(bodies[1]) as Map)['reasoning_effort'], 'none');

      // The next message to that model goes with it from the start: one request.
      final again = asking([answered]);
      await again.send(model: 'gpt-reason-a', system: '', messages: [AiMessage.userText('and')], tools: [tool]).toList();
      expect(requests, hasLength(1));
      expect((jsonDecode(bodies[0]) as Map)['reasoning_effort'], 'none');

      // Another model of the same service is not changed.
      final other = asking([answered]);
      await other.send(model: 'gpt-other', system: '', messages: [AiMessage.userText('x')], tools: [tool]).toList();
      expect(jsonDecode(bodies[0]) as Map, isNot(contains('reasoning_effort')));
    });

    test('any other refusal is not asked again, and is the failure the person sees', () async {
      final c = asking([() => refused('The model does not exist')]);
      final failure = await c
          .send(model: 'gpt-reason-b', system: '', messages: [AiMessage.userText('hi')], tools: [tool])
          .toList()
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect(failure, isA<AiFailure>());
      expect(requests, hasLength(1));
    });

    test('a service that still refuses with reasoning off is asked no third time', () async {
      final c = asking([() => refused(azure400)]);
      final failure = await c
          .send(model: 'gpt-reason-c', system: '', messages: [AiMessage.userText('hi')], tools: [tool])
          .toList()
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect(failure, isA<AiFailure>());
      expect(requests, hasLength(2));
    });

    test('asksForNoReasoning reads only the refusal that names reasoning_effort and none', () {
      expect(OpenAiClient.asksForNoReasoning(const AiFailure(AiFailureKind.badRequest, providerMessage: azure400)), isTrue);
      expect(OpenAiClient.asksForNoReasoning(const AiFailure(AiFailureKind.badRequest, providerMessage: 'bad json')), isFalse);
      expect(OpenAiClient.asksForNoReasoning(const AiFailure(AiFailureKind.busy, providerMessage: azure400)), isFalse);
      expect(OpenAiClient.asksForNoReasoning(const AiFailure(AiFailureKind.badRequest)), isFalse);
    });
  });

}
