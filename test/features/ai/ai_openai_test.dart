import 'dart:async';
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

  group('a model the service runs with tools only through the Responses API (Azure OpenAI, gpt-6.2-sol)', () {
    // Azure's 400 for Chat Completions with tools to a reasoning model, as it is kept: aiScrub blanks
    // the paths in it, as the customer's report shows.
    const azure400 = 'Function tools with reasoning_effort are not supported for gpt-6.2-sol in /chat/completions. '
        "To use function tools, use /responses or set reasoning_effort to 'none'.";
    const base = 'https://example-resource.openai.azure.test/openai/v1';

    // A Responses API answer: words, then two function calls whose arguments come in pieces, usage.
    String responsesAnswer({String model = 'gpt-6.2-sol'}) => [
          for (final e in <Map<String, Object?>>[
            {'type': 'response.created', 'response': {'id': 'resp_1', 'model': model, 'status': 'in_progress'}},
            {'type': 'response.output_item.added', 'output_index': 0, 'item': {'type': 'reasoning', 'id': 'rs_1'}},
            {'type': 'response.output_item.done', 'output_index': 0, 'item': {'type': 'reasoning', 'id': 'rs_1'}},
            {'type': 'response.output_item.added', 'output_index': 1, 'item': {'type': 'message', 'id': 'msg_1', 'role': 'assistant'}},
            {'type': 'response.output_text.delta', 'output_index': 1, 'delta': 'Checking '},
            {'type': 'response.output_text.delta', 'output_index': 1, 'delta': 'both.'},
            {
              'type': 'response.output_item.added',
              'output_index': 2,
              'item': {'type': 'function_call', 'id': 'fc_a', 'call_id': 'call_a', 'name': 'read_output', 'arguments': ''},
            },
            {'type': 'response.function_call_arguments.delta', 'output_index': 2, 'delta': '{"session_'},
            {
              'type': 'response.output_item.added',
              'output_index': 3,
              'item': {'type': 'function_call', 'id': 'fc_b', 'call_id': 'call_b', 'name': 'list_hosts', 'arguments': ''},
            },
            {'type': 'response.function_call_arguments.delta', 'output_index': 2, 'delta': 'id":"s1","lines":20}'},
            {'type': 'response.function_call_arguments.done', 'output_index': 2, 'arguments': '{"session_id":"s1","lines":20}'},
            {'type': 'response.function_call_arguments.done', 'output_index': 3, 'arguments': '{}'},
            {
              'type': 'response.completed',
              'response': {
                'id': 'resp_1',
                'model': model,
                'status': 'completed',
                'usage': {'input_tokens': 500, 'input_tokens_details': {'cached_tokens': 300}, 'output_tokens': 40},
              },
            },
          ])
            'event: ${e['type']}\ndata: ${jsonEncode(e)}\n\n',
        ].join();

    // Answers each request in turn with [answers] (the last one again after them).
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
        base: base,
        kind: AiProviderKind.compatible,
        transport: AiTransport(newClient: () => mock, sleep: (_) async {}),
      );
    }

    http.StreamedResponse refused(String message) => http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode({'error': {'message': message, 'type': 'invalid_request_error'}}))),
          400,
          headers: {'content-type': 'application/json'},
        );

    http.StreamedResponse viaResponses() => http.StreamedResponse(_chunks(responsesAnswer(), 7), 200);
    http.StreamedResponse viaChat() => http.StreamedResponse(_chunks(_answer, 7), 200);

    const tools = [
      AiToolSpec(name: 'read_output', description: 'Reads output.', inputSchema: {'type': 'object'}),
      AiToolSpec(name: 'list_hosts', description: 'Lists hosts.', inputSchema: {'type': 'object'}),
    ];

    test('asked through the Responses API after the refusal, never with reasoning_effort, and from the '
        'start after that while the app runs', () async {
      final c = asking([() => refused(azure400), viaResponses]);
      final events = await c.send(model: 'gpt-6.2-sol', system: 'sys', messages: [AiMessage.userText('look')], tools: tools).toList();
      expect(requests.map((r) => r.url.toString()), ['$base/chat/completions', '$base/responses']);
      for (final b in bodies) {
        expect(b, isNot(contains('reasoning_effort')), reason: 'never sent: the model takes no none, and its own default is right');
        expect(b, isNot(contains(_key)));
      }
      expect(requests.last.headers['Authorization'], 'Bearer $_key');
      expect([for (final e in events) if (e is AiTextDelta) e.text].join(), 'Checking both.');
      expect(events.whereType<AiToolCallStarted>().map((e) => (e.id, e.name)), [('call_a', 'read_output'), ('call_b', 'list_hosts')]);
      final reply = (events.last as AiReplyDone).reply;
      expect(reply.stop, AiStop.toolUse);
      expect(reply.model, 'gpt-6.2-sol');
      expect(reply.text, 'Checking both.');
      expect(reply.toolCalls.map((c) => (c.id, c.name)), [('call_a', 'read_output'), ('call_b', 'list_hosts')]);
      expect(reply.toolCalls.map((c) => c.input), [
        {'session_id': 's1', 'lines': 20},
        <String, Object?>{},
      ]);
      expect((reply.usage.input, reply.usage.cacheRead, reply.usage.output), (200, 300, 40));

      // The next message to that model goes to the Responses API at once: one request.
      final again = asking([viaResponses]);
      await again.send(model: 'gpt-6.2-sol', system: '', messages: [AiMessage.userText('and')], tools: tools).toList();
      expect(requests.single.url.toString(), '$base/responses');

      // Another model of the same service stays on Chat Completions.
      final other = asking([viaChat]);
      await other.send(model: 'deepseek-v4-pro', system: '', messages: [AiMessage.userText('x')], tools: tools).toList();
      expect(requests.single.url.toString(), '$base/chat/completions');
    });

    test('the Responses body: instructions, the conversation as input items with each result after its '
        'call, function tools not strict, nothing kept by the service', () {
      final body = OpenAiClient.responsesBody(model: 'gpt-6.2-sol', system: 'sys', tools: tools, messages: [
        AiMessage.userText('look'),
        const AiMessage(AiRole.assistant, [
          AiTextBlock('Checking.'),
          AiToolCall(id: 'call_a', name: 'read_output', input: {'session_id': 's1'}, wire: {'arguments': '{"session_id": "s1"}'}),
        ]),
        const AiMessage(AiRole.user, [
          AiToolResultBlock(toolUseId: 'call_a', content: 'ok'),
          AiTextBlock('and now?'),
        ]),
        const AiMessage(AiRole.assistant, [
          AiToolCall(id: 'call_b', name: 'list_hosts', input: {}),
        ]),
        const AiMessage(AiRole.user, [AiToolResultBlock(toolUseId: 'call_b', content: 'no such host', isError: true)]),
      ]);
      expect(body['model'], 'gpt-6.2-sol');
      expect(body['stream'], true);
      expect(body['store'], false);
      expect(body['instructions'], 'sys');
      expect(body, isNot(contains('reasoning_effort')));
      expect(body, isNot(contains('reasoning')));
      expect(body['input'], [
        {'role': 'user', 'content': 'look'},
        {'role': 'assistant', 'content': 'Checking.'},
        // As the model wrote them, not re-encoded.
        {'type': 'function_call', 'call_id': 'call_a', 'name': 'read_output', 'arguments': '{"session_id": "s1"}'},
        {'type': 'function_call_output', 'call_id': 'call_a', 'output': 'ok'},
        {'role': 'user', 'content': 'and now?'},
        {'type': 'function_call', 'call_id': 'call_b', 'name': 'list_hosts', 'arguments': '{}'},
        {'type': 'function_call_output', 'call_id': 'call_b', 'output': 'Error: no such host'},
      ]);
      expect(body['tools'], [
        {'type': 'function', 'name': 'read_output', 'description': 'Reads output.', 'parameters': {'type': 'object'}, 'strict': false},
        {'type': 'function', 'name': 'list_hosts', 'description': 'Lists hosts.', 'parameters': {'type': 'object'}, 'strict': false},
      ]);
      expect(body['tool_choice'], 'auto');
    });

    test('an answer with words only ends the turn; one cut short says so', () {
      List<AiEvent> read(List<Map<String, Object?>> events) {
        final reader = ResponsesStreamReader(key: _key);
        final out = <AiEvent>[for (final e in events) ...reader.add(SseEvent(e['type'] as String, jsonEncode(e)))];
        final done = reader.finish();
        return [...out, ?done];
      }

      final words = read([
        {'type': 'response.output_text.delta', 'delta': 'Hello.'},
        {'type': 'response.completed', 'response': {'status': 'completed', 'model': 'gpt-6.2-sol'}},
      ]);
      expect((words.last as AiReplyDone).reply.stop, AiStop.endTurn);
      expect((words.last as AiReplyDone).reply.text, 'Hello.');

      final cut = read([
        {'type': 'response.output_text.delta', 'delta': 'Hel'},
        {'type': 'response.incomplete', 'response': {'status': 'incomplete', 'incomplete_details': {'reason': 'max_output_tokens'}}},
      ]);
      expect((cut.last as AiReplyDone).reply.stop, AiStop.maxTokens);

      final filtered = read([
        {'type': 'response.incomplete', 'response': {'status': 'incomplete', 'incomplete_details': {'reason': 'content_filter'}}},
      ]);
      expect((filtered.last as AiReplyDone).reply.stop, AiStop.refusal);

      // A stream that ends before the response said it was done is no answer.
      final early = ResponsesStreamReader(key: _key)..add(const SseEvent(null, '{"type":"response.output_text.delta","delta":"x"}'));
      expect(early.finish(), isNull);
    });

    test('a failed response or an error event is a failure, scrubbed of the key', () async {
      for (final event in <Map<String, Object?>>[
        {'type': 'response.failed', 'response': {'status': 'failed', 'error': {'code': 'server_error', 'message': 'bad $_key'}}},
        {'type': 'error', 'code': 'rate_limit_exceeded', 'message': 'slow down $_key'},
      ]) {
        final c = asking([
          () => refused(azure400),
          () => http.StreamedResponse(_chunks('event: ${event['type']}\ndata: ${jsonEncode(event)}\n\n', 9), 200),
        ]);
        final failure = await c
            .send(model: 'gpt-failing-${event['type']}', system: '', messages: [AiMessage.userText('x')], tools: tools)
            .toList()
            .then<Object?>((_) => null, onError: (Object e) => e);
        expect(failure, isA<AiFailure>());
        expect(failure.toString(), isNot(contains(_key)));
        expect(requests.last.url.toString(), '$base/responses');
      }
    });

    test('any other refusal is the failure the person sees, and Chat Completions stays', () async {
      final c = asking([() => refused('The model does not exist')]);
      final failure = await c
          .send(model: 'gpt-other-a', system: '', messages: [AiMessage.userText('hi')], tools: tools)
          .toList()
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect(failure, isA<AiFailure>());
      expect(requests, hasLength(1));
      final next = asking([viaChat]);
      await next.send(model: 'gpt-other-a', system: '', messages: [AiMessage.userText('x')], tools: tools).toList();
      expect(requests.single.url.toString(), '$base/chat/completions');
    });

    test('a refusal from the Responses API too is not asked a third time', () async {
      final c = asking([() => refused(azure400)]);
      final failure = await c
          .send(model: 'gpt-reason-c', system: '', messages: [AiMessage.userText('hi')], tools: tools)
          .toList()
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect(failure, isA<AiFailure>());
      expect(requests.map((r) => r.url.path), ['/openai/v1/chat/completions', '/openai/v1/responses']);
    });

    test('asksForResponsesApi reads only the refusal of function tools with reasoning', () {
      expect(OpenAiClient.asksForResponsesApi(const AiFailure(AiFailureKind.badRequest, providerMessage: azure400)), isTrue);
      // As kept: the paths blanked.
      expect(
          OpenAiClient.asksForResponsesApi(const AiFailure(AiFailureKind.badRequest,
              providerMessage: 'Function tools with reasoning_effort are not supported for gpt-6.2-sol in /<name>/<name>/<name> '
                  "To use function tools, use /<name>/<name> or set reasoning_effort to 'none'.")),
          isTrue);
      // 5.5.2's failure (reasoning_effort none refused) is not this refusal.
      expect(
          OpenAiClient.asksForResponsesApi(const AiFailure(AiFailureKind.badRequest,
              providerMessage: "Unsupported value: 'reasoning_effort' does not support 'none' with this model.")),
          isFalse);
      expect(OpenAiClient.asksForResponsesApi(const AiFailure(AiFailureKind.badRequest, providerMessage: 'bad json')), isFalse);
      expect(OpenAiClient.asksForResponsesApi(const AiFailure(AiFailureKind.busy, providerMessage: azure400)), isFalse);
      expect(OpenAiClient.asksForResponsesApi(const AiFailure(AiFailureKind.badRequest)), isFalse);
    });

    test('Stop while Chat Completions is being refused: the Responses API is not asked after it', () async {
      final first = Completer<http.StreamedResponse>();
      final urls = <String>[];
      final mock = MockClient.streaming((request, body) async {
        urls.add(request.url.toString());
        await body.drain<void>();
        return urls.length == 1 ? first.future : viaResponses();
      });
      final c = OpenAiClient(
          key: _key, base: base, kind: AiProviderKind.compatible, transport: AiTransport(newClient: () => mock, sleep: (_) async {}));
      final sub = c
          .send(model: 'gpt-6.2-sol-stopped', system: 'sys', messages: [AiMessage.userText('look')], tools: tools)
          .listen((_) {}, onError: (Object _) {});
      await pumpEventQueue();
      await sub.cancel();
      first.complete(refused(azure400));
      await pumpEventQueue();
      expect(urls, ['$base/chat/completions'], reason: 'nothing is sent once the person stopped');
    });

    test('Stop while the Responses API request waits for its headers: its answer is never read', () async {
      final second = Completer<http.StreamedResponse>();
      final stream = StreamController<List<int>>();
      final urls = <String>[];
      final mock = MockClient.streaming((request, body) async {
        urls.add(request.url.toString());
        await body.drain<void>();
        return urls.length == 1 ? refused(azure400) : second.future;
      });
      final c = OpenAiClient(
          key: _key, base: base, kind: AiProviderKind.compatible, transport: AiTransport(newClient: () => mock, sleep: (_) async {}));
      final sub = c
          .send(model: 'gpt-6.2-sol-late', system: 'sys', messages: [AiMessage.userText('look')], tools: tools)
          .listen((_) {}, onError: (Object _) {});
      await pumpEventQueue();
      expect(urls, ['$base/chat/completions', '$base/responses']);
      await sub.cancel();
      second.complete(http.StreamedResponse(stream.stream, 200));
      await pumpEventQueue();
      expect(stream.hasListener, isFalse, reason: 'nobody wants the answer: its stream is not read');
    });
  });
}
