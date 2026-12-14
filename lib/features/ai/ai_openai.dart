/// The OpenAI client of the in-app AI (5.0), streaming, with tools; "another compatible service"
/// (OpenRouter, Ollama, LM Studio, Azure OpenAI, a company's gateway) is this client at the address
/// the person typed. It asks through Chat Completions, and through the Responses API for a model the
/// service says Chat Completions cannot run with tools (5.5.3: Azure OpenAI's reasoning models).
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:zestssh/features/ai/ai_provider.dart';

class OpenAiClient implements AiClient {
  OpenAiClient({required String key, String base = kOpenAiBase, this.kind = AiProviderKind.openai, AiTransport? transport})
      : _key = key,
        _base = aiBaseOf(base),
        transport = transport ?? AiTransport();

  final String _key;
  final String _base;
  final AiTransport transport;

  /// The models (by address and name) a service has said Chat Completions cannot run with tools, for
  /// as long as the app runs: they are asked through the Responses API ([responsesBody]) from then on.
  /// Azure OpenAI answers a Chat Completions request with tools, for a reasoning model such as
  /// gpt-6.2-sol, with a 400 that says to use the Responses API. Most compatible services (Ollama,
  /// LM Studio, DeepSeek, OpenRouter) have no Responses API, so nothing goes there unless the service
  /// said so.
  static final Set<String> _onResponses = {};

  String _modelKey(String model) => '$_base $model';

  /// Whether [failure] is a service saying Chat Completions will not run function tools with this
  /// model (`Function tools with reasoning_effort are not supported for gpt-6.2-sol in /chat/completions.
  /// To use function tools, use /responses ...`): the one refusal after which the model is asked
  /// through the Responses API. The paths in the message are blanked before it is kept ([aiScrub]),
  /// so it is read by its words.
  static bool asksForResponsesApi(AiFailure failure) {
    if (failure.kind != AiFailureKind.badRequest) return false;
    final said = (failure.providerMessage ?? '').toLowerCase();
    return said.contains('function tools') && said.contains('reasoning_effort');
  }

  @override
  final AiProviderKind kind;

  Map<String, String> get _headers => {
        // A local service may take no key: the header is left out where none was given.
        if (_key.isNotEmpty) 'Authorization': 'Bearer $_key',
        'content-type': 'application/json',
      };

  /// The Chat Completions body sent for [messages], exactly: what the redaction guard reads.
  static Map<String, Object?> body({
    required String model,
    required String system,
    required List<AiMessage> messages,
    required List<AiToolSpec> tools,
  }) =>
      {
        'model': model,
        'stream': true,
        'stream_options': {'include_usage': true},
        'messages': [
          {'role': 'system', 'content': system},
          for (final m in messages) ..._messages(m),
        ],
        if (tools.isNotEmpty)
          'tools': [
            for (final t in tools)
              {
                'type': 'function',
                'function': {'name': t.name, 'description': t.description, 'parameters': t.inputSchema},
              },
          ],
        if (tools.isNotEmpty) 'tool_choice': 'auto',
      };

  /// The Responses API body sent for [messages], exactly: the same conversation as [body] in that
  /// API's shape. The service keeps nothing (`store: false`), so every request carries the whole
  /// conversation, as a Chat Completions one does; the model's reasoning is not sent back (nothing is
  /// kept to name it by), so it reasons again each turn. Function tools are not strict: the app's
  /// tool schemas are not written for strict mode, which the Responses API otherwise assumes.
  static Map<String, Object?> responsesBody({
    required String model,
    required String system,
    required List<AiMessage> messages,
    required List<AiToolSpec> tools,
  }) =>
      {
        'model': model,
        'stream': true,
        'store': false,
        if (system.isNotEmpty) 'instructions': system,
        'input': [for (final m in messages) ..._items(m)],
        if (tools.isNotEmpty)
          'tools': [
            for (final t in tools)
              {'type': 'function', 'name': t.name, 'description': t.description, 'parameters': t.inputSchema, 'strict': false},
          ],
        if (tools.isNotEmpty) 'tool_choice': 'auto',
      };

  /// [m] as Responses API input items: a tool's result as the output of the call it answers (before
  /// anything the person wrote), the model's words as an assistant message, and each call it made as
  /// a `function_call` item named by its call id only.
  static List<Map<String, Object?>> _items(AiMessage m) {
    if (m.role == AiRole.user) {
      final text = [for (final b in m.blocks) if (b is AiTextBlock) b.text].join('\n\n');
      return [
        for (final b in m.blocks)
          if (b is AiToolResultBlock)
            {'type': 'function_call_output', 'call_id': b.toolUseId, 'output': b.isError ? 'Error: ${b.content}' : b.content},
        if (text.isNotEmpty) {'role': 'user', 'content': text},
      ];
    }
    final text = [for (final b in m.blocks) if (b is AiTextBlock) b.text].join();
    return [
      if (text.isNotEmpty) {'role': 'assistant', 'content': text},
      for (final c in m.toolCalls)
        {
          'type': 'function_call',
          'call_id': c.id,
          'name': c.name,
          // As the model wrote them.
          'arguments': c.wire?['arguments'] as String? ?? jsonEncode(c.input ?? const {}),
        },
    ];
  }

  static List<Map<String, Object?>> _messages(AiMessage m) {
    if (m.role == AiRole.user) {
      // A tool's result follows the call it answers, before anything the person wrote.
      final text = [for (final b in m.blocks) if (b is AiTextBlock) b.text].join('\n\n');
      return [
        for (final b in m.blocks)
          if (b is AiToolResultBlock) {'role': 'tool', 'tool_call_id': b.toolUseId, 'content': b.isError ? 'Error: ${b.content}' : b.content},
        if (text.isNotEmpty) {'role': 'user', 'content': text},
      ];
    }
    final text = [for (final b in m.blocks) if (b is AiTextBlock) b.text].join();
    final calls = m.toolCalls;
    return [
      {
        'role': 'assistant',
        'content': text.isEmpty ? null : text,
        if (calls.isNotEmpty)
          'tool_calls': [
            for (final c in calls)
              {
                'id': c.id,
                'type': 'function',
                'function': {
                  'name': c.name,
                  // As the model wrote them.
                  'arguments': c.wire?['arguments'] as String? ?? jsonEncode(c.input ?? const {}),
                },
              },
          ],
      },
    ];
  }

  @override
  Stream<AiEvent> send({
    required String model,
    required String system,
    required List<AiMessage> messages,
    required List<AiToolSpec> tools,
  }) {
    var responses = _onResponses.contains(_modelKey(model));
    late final StreamController<AiEvent> out;
    http.Client? client;
    StreamSubscription<SseEvent>? sub;
    // Completed when the listener goes (Stop): nothing more is sent (not the Responses API either),
    // and an answer that comes after is not read.
    final cancel = Completer<void>();
    out = StreamController<AiEvent>(
      onListen: () async {
        client = transport.newClient();
        try {
          Future<http.StreamedResponse> post() {
            final payload = jsonEncode(responses
                ? responsesBody(model: model, system: system, messages: messages, tools: tools)
                : body(model: model, system: system, messages: messages, tools: tools));
            final url = Uri.parse(responses ? '$_base/responses' : '$_base/chat/completions');
            return transport.send(
              client!,
              () => http.Request('POST', url)
                ..headers.addAll({..._headers, 'accept': 'text/event-stream'})
                ..body = payload,
              key: _key,
              isCancelled: () => cancel.isCompleted,
              whenCancelled: cancel.future,
            );
          }

          http.StreamedResponse response;
          try {
            response = await post();
          } on AiFailure catch (failure) {
            // A model the service runs with tools only through the Responses API (Azure OpenAI, for a
            // reasoning model): asked there, and from then on while the app runs.
            if (cancel.isCompleted || responses || !asksForResponsesApi(failure)) rethrow;
            _onResponses.add(_modelKey(model));
            responses = true;
            client?.close();
            client = transport.newClient();
            response = await post();
          }
          if (cancel.isCompleted || out.isClosed) {
            client?.close();
            return;
          }
          final _OpenAiReader reader = responses ? ResponsesStreamReader(key: _key) : OpenAiStreamReader(key: _key);
          sub = parseSse(aiIdleLimited(response.stream, transport.idleTimeout)).listen(
            (e) {
              if (out.isClosed) return;
              try {
                for (final event in reader.add(e)) {
                  out.add(event);
                }
              } catch (error) {
                out.addError(aiFailureOfError(error));
                unawaited(sub?.cancel());
                client?.close();
                unawaited(out.close());
              }
            },
            onError: (Object error) {
              if (out.isClosed) return;
              out.addError(aiFailureOfError(error));
              client?.close();
              unawaited(out.close());
            },
            onDone: () {
              if (out.isClosed) return;
              final done = reader.finish();
              if (done != null) {
                out.add(done);
              } else if (!reader.failed) {
                out.addError(const AiFailure(AiFailureKind.badAnswer, cause: 'stream ended early'));
              }
              client?.close();
              unawaited(out.close());
            },
          );
        } catch (error) {
          client?.close();
          if (!out.isClosed) {
            out.addError(aiFailureOfError(error));
            unawaited(out.close());
          }
        }
      },
      onCancel: () async {
        if (!cancel.isCompleted) cancel.complete();
        await sub?.cancel();
        client?.close();
      },
    );
    return out.stream;
  }

  @override
  Future<List<AiModelInfo>> models() async {
    final json = await transport.getJson(Uri.parse('$_base/models'), _headers, key: _key);
    if (json is! Map || json['data'] is! List) throw const AiFailure(AiFailureKind.badAnswer, cause: 'model list');
    final out = [
      for (final m in json['data'] as List)
        if (m is Map && m['id'] is String) AiModelInfo(id: m['id'] as String),
    ]..sort((a, b) => a.id.compareTo(b.id));
    return out;
  }
}

/// What reads an answer's stream: Chat Completions' ([OpenAiStreamReader]) or the Responses API's
/// ([ResponsesStreamReader]).
abstract interface class _OpenAiReader {
  List<AiEvent> add(SseEvent e);

  /// The whole answer once the stream said it was complete; null where it ended before.
  AiReplyDone? finish();

  /// Whether the stream carried an error (thrown by [add]).
  bool get failed;
}

/// A tool call while its pieces come.
class _CallBuilding {
  String id = '';
  String name = '';
  final arguments = StringBuffer();
}

/// Reads a Chat Completions stream into deltas and, at `[DONE]`, the whole answer.
class OpenAiStreamReader implements _OpenAiReader {
  OpenAiStreamReader({required this.key});

  final String key;
  final _text = StringBuffer();
  final _calls = <int, _CallBuilding>{};
  String? _finish;
  String? _model;
  AiUsage _usage = const AiUsage();
  bool _done = false;
  @override
  bool failed = false;

  @override
  List<AiEvent> add(SseEvent e) {
    final data = e.data.trim();
    if (data.isEmpty) return const [];
    if (data == '[DONE]') {
      _done = true;
      return const [];
    }
    final json = jsonDecode(data);
    if (json is! Map) return const [];
    final error = json['error'];
    if (error is Map) {
      failed = true;
      final type = error['type'] is String ? error['type'] as String : (error['code'] is String ? error['code'] as String : null);
      final message = error['message'] is String ? error['message'] as String : null;
      throw AiFailure(
        type == 'rate_limit_exceeded' || type == 'server_overloaded' ? AiFailureKind.busy : AiFailureKind.badAnswer,
        providerType: type == null ? null : aiScrub(type, key),
        providerMessage: message == null ? null : aiScrub(message, key),
      );
    }
    if (json['model'] is String) _model = json['model'] as String;
    final usage = json['usage'];
    if (usage is Map) {
      final prompt = usage['prompt_tokens'] is int ? usage['prompt_tokens'] as int : 0;
      final details = usage['prompt_tokens_details'];
      final cached = details is Map && details['cached_tokens'] is int ? details['cached_tokens'] as int : 0;
      _usage = AiUsage(
        input: prompt - cached,
        cacheRead: cached,
        output: usage['completion_tokens'] is int ? usage['completion_tokens'] as int : 0,
      );
    }
    final out = <AiEvent>[];
    final choices = json['choices'];
    if (choices is! List) return out;
    for (final choice in choices) {
      if (choice is! Map || (choice['index'] ?? 0) != 0) continue;
      final delta = choice['delta'];
      if (delta is Map) {
        final content = delta['content'];
        if (content is String && content.isNotEmpty) {
          _text.write(content);
          out.add(AiTextDelta(content));
        }
        final reasoning = delta['reasoning_content'] ?? delta['reasoning'];
        if (reasoning is String && reasoning.isNotEmpty) out.add(AiThinkingDelta(reasoning));
        final calls = delta['tool_calls'];
        if (calls is List) {
          for (final c in calls) {
            if (c is! Map) continue;
            final index = c['index'] is int ? c['index'] as int : 0;
            final building = _calls.putIfAbsent(index, _CallBuilding.new);
            final fresh = building.name.isEmpty;
            if (c['id'] is String && (c['id'] as String).isNotEmpty) building.id = c['id'] as String;
            final function = c['function'];
            if (function is Map) {
              if (function['name'] is String) building.name += function['name'] as String;
              if (function['arguments'] is String) building.arguments.write(function['arguments']);
            }
            if (fresh && building.name.isNotEmpty) out.add(AiToolCallStarted(building.id, building.name));
          }
        }
      }
      if (choice['finish_reason'] is String) _finish = choice['finish_reason'] as String;
    }
    return out;
  }

  /// The whole answer, once `[DONE]` came (or the stream ended after a finish reason: some
  /// compatible services send no `[DONE]`); null where it ended before either.
  @override
  AiReplyDone? finish() {
    if (failed || (!_done && _finish == null)) return null;
    final blocks = <AiBlock>[
      if (_text.isNotEmpty) AiTextBlock(_text.toString()),
      for (final i in (_calls.keys.toList()..sort())) _call(i, _calls[i]!),
    ];
    final hasCalls = blocks.any((b) => b is AiToolCall);
    return AiReplyDone(AiReply(
      blocks: blocks,
      stop: switch (_finish) {
        'tool_calls' || 'function_call' => AiStop.toolUse,
        'length' => AiStop.maxTokens,
        'content_filter' => AiStop.refusal,
        'stop' => hasCalls ? AiStop.toolUse : AiStop.endTurn,
        _ => hasCalls ? AiStop.toolUse : AiStop.other,
      },
      usage: _usage,
      model: _model,
      refusal: _finish == 'content_filter' ? const AiRefusal(category: 'content_filter') : null,
    ));
  }

  static AiToolCall _call(int index, _CallBuilding b) =>
      _toolCall(b.id.isEmpty ? 'call_$index' : b.id, b.name, b.arguments.toString());
}

/// A tool call from the arguments the model wrote ([raw]): parsed, and kept as written to be sent
/// back (Chat Completions and the Responses API both take them so).
AiToolCall _toolCall(String id, String name, String raw) {
  Map<String, Object?>? input;
  String? problem;
  if (raw.trim().isEmpty) {
    input = <String, Object?>{};
  } else {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, Object?>) {
        input = decoded;
      } else {
        problem = 'The arguments are not a JSON object.';
      }
    } on FormatException {
      problem = 'The arguments are not complete JSON (cut short?).';
    }
  }
  return AiToolCall(id: id, name: name, input: input, inputProblem: problem, wire: {'arguments': raw.isEmpty ? '{}' : raw});
}

/// A function call of a Responses API answer while its pieces come, by its place in the output.
class _ResponsesCall {
  String callId = '';
  String name = '';
  final arguments = StringBuffer();

  /// The whole arguments, once the service said them in full (they replace the pieces).
  String? whole;
}

/// Reads a Responses API stream (`response.output_text.delta`, the function call events,
/// `response.completed`) into deltas and, once the response is complete, the whole answer.
class ResponsesStreamReader implements _OpenAiReader {
  ResponsesStreamReader({required this.key});

  final String key;
  final _text = StringBuffer();
  final _refusal = StringBuffer();
  final _calls = <int, _ResponsesCall>{};
  String? _model;
  AiUsage _usage = const AiUsage();

  /// How the response ended (completed, incomplete with [_why]); null until it said.
  String? _status;
  String? _why;
  @override
  bool failed = false;

  @override
  List<AiEvent> add(SseEvent e) {
    final data = e.data.trim();
    if (data.isEmpty || data == '[DONE]') return const [];
    final json = jsonDecode(data);
    if (json is! Map) return const [];
    final type = json['type'] is String ? json['type'] as String : (e.event ?? '');
    final out = <AiEvent>[];
    switch (type) {
      case 'error':
        _fail(json['code'] ?? json['type'], json['message']);
      case 'response.failed':
        final response = json['response'];
        final error = response is Map ? response['error'] : null;
        _fail(error is Map ? error['code'] : null, error is Map ? error['message'] : null);
      case 'response.created' || 'response.in_progress' || 'response.completed' || 'response.incomplete':
        _readResponse(json['response']);
      case 'response.output_text.delta':
        final delta = json['delta'];
        if (delta is String && delta.isNotEmpty) {
          _text.write(delta);
          out.add(AiTextDelta(delta));
        }
      case 'response.refusal.delta':
        final delta = json['delta'];
        if (delta is String) _refusal.write(delta);
      case 'response.reasoning_summary_text.delta' || 'response.reasoning_text.delta':
        final delta = json['delta'];
        if (delta is String && delta.isNotEmpty) out.add(AiThinkingDelta(delta));
      case 'response.output_item.added' || 'response.output_item.done':
        final item = json['item'];
        final index = json['output_index'];
        if (item is Map && item['type'] == 'function_call' && index is int) {
          final call = _calls.putIfAbsent(index, _ResponsesCall.new);
          final fresh = call.name.isEmpty;
          if (item['call_id'] is String) call.callId = item['call_id'] as String;
          if (item['name'] is String) call.name = item['name'] as String;
          if (type == 'response.output_item.done' && item['arguments'] is String) call.whole = item['arguments'] as String;
          if (fresh && call.name.isNotEmpty) out.add(AiToolCallStarted(call.callId, call.name));
        }
      case 'response.function_call_arguments.delta':
        final index = json['output_index'];
        final delta = json['delta'];
        if (index is int && delta is String) _calls.putIfAbsent(index, _ResponsesCall.new).arguments.write(delta);
      case 'response.function_call_arguments.done':
        final index = json['output_index'];
        final whole = json['arguments'];
        if (index is int && whole is String) _calls.putIfAbsent(index, _ResponsesCall.new).whole = whole;
    }
    return out;
  }

  Never _fail(Object? code, Object? message) {
    failed = true;
    final type = code is String ? code : null;
    final said = message is String ? message : null;
    throw AiFailure(
      type == 'rate_limit_exceeded' || type == 'server_overloaded' || type == 'server_is_overloaded'
          ? AiFailureKind.busy
          : AiFailureKind.badAnswer,
      providerType: type == null ? null : aiScrub(type, key),
      providerMessage: said == null ? null : aiScrub(said, key),
    );
  }

  void _readResponse(Object? response) {
    if (response is! Map) return;
    if (response['model'] is String) _model = response['model'] as String;
    final status = response['status'];
    if (status == 'completed' || status == 'incomplete') _status = status as String;
    final details = response['incomplete_details'];
    if (details is Map && details['reason'] is String) _why = details['reason'] as String;
    final usage = response['usage'];
    if (usage is Map) {
      final input = usage['input_tokens'] is int ? usage['input_tokens'] as int : 0;
      final inputDetails = usage['input_tokens_details'];
      final cached = inputDetails is Map && inputDetails['cached_tokens'] is int ? inputDetails['cached_tokens'] as int : 0;
      _usage = AiUsage(
        input: input - cached,
        cacheRead: cached,
        output: usage['output_tokens'] is int ? usage['output_tokens'] as int : 0,
      );
    }
  }

  /// The whole answer, once the response said it was complete or incomplete; null where the stream
  /// ended before.
  @override
  AiReplyDone? finish() {
    if (failed || _status == null) return null;
    final calls = [
      for (final i in (_calls.keys.toList()..sort()))
        if (_calls[i]!.name.isNotEmpty)
          _toolCall(
            _calls[i]!.callId.isEmpty ? 'call_$i' : _calls[i]!.callId,
            _calls[i]!.name,
            _calls[i]!.whole ?? _calls[i]!.arguments.toString(),
          ),
    ];
    final refused = _refusal.isNotEmpty || _why == 'content_filter';
    final blocks = <AiBlock>[
      if (_text.isNotEmpty) AiTextBlock(_text.toString()),
      if (_text.isEmpty && _refusal.isNotEmpty) AiTextBlock(_refusal.toString()),
      ...calls,
    ];
    return AiReplyDone(AiReply(
      blocks: blocks,
      stop: calls.isNotEmpty
          ? AiStop.toolUse
          : refused
              ? AiStop.refusal
              : _status == 'incomplete'
                  ? (_why == 'max_output_tokens' ? AiStop.maxTokens : AiStop.other)
                  : AiStop.endTurn,
      usage: _usage,
      model: _model,
      refusal: refused
          ? AiRefusal(
              category: _why == 'content_filter' ? 'content_filter' : null,
              explanation: _refusal.isEmpty ? null : _refusal.toString(),
            )
          : null,
    ));
  }
}
