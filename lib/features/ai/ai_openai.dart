/// The OpenAI Chat Completions client of the in-app AI (5.0), streaming, with tools; "another
/// compatible service" (OpenRouter, Ollama, LM Studio, a company's gateway) is this client at the
/// address the person typed.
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

  /// The models (by address and name) a service has said it will not run with tools while it reasons,
  /// for as long as the app runs: they are asked again with `reasoning_effort` set to `none`. Azure
  /// OpenAI answers a Chat Completions request that has tools, for a reasoning model with its own
  /// default effort, with a 400 that says so; most services never send one.
  static final Set<String> _withoutReasoning = {};

  String _reasoningKey(String model) => '$_base $model';

  /// Whether [failure] is a service saying tools do not go with reasoning on this endpoint, and that
  /// `reasoning_effort` set to `none` does: the one refusal the request is made again after.
  static bool asksForNoReasoning(AiFailure failure) {
    if (failure.kind != AiFailureKind.badRequest) return false;
    final said = (failure.providerMessage ?? '').toLowerCase();
    return said.contains('reasoning_effort') && said.contains('none');
  }

  @override
  final AiProviderKind kind;

  Map<String, String> get _headers => {
        // A local service may take no key: the header is left out where none was given.
        if (_key.isNotEmpty) 'Authorization': 'Bearer $_key',
        'content-type': 'application/json',
      };

  /// The body sent for [messages], exactly: what the redaction guard reads.
  static Map<String, Object?> body({
    required String model,
    required String system,
    required List<AiMessage> messages,
    required List<AiToolSpec> tools,
    bool withoutReasoning = false,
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
        // Only where the service said it must be (see [asksForNoReasoning]): never to one that did not.
        if (withoutReasoning) 'reasoning_effort': 'none',
      };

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
    String payloadFor({required bool withoutReasoning}) =>
        jsonEncode(body(model: model, system: system, messages: messages, tools: tools, withoutReasoning: withoutReasoning));
    var payload = payloadFor(withoutReasoning: _withoutReasoning.contains(_reasoningKey(model)));
    late final StreamController<AiEvent> out;
    http.Client? client;
    StreamSubscription<SseEvent>? sub;
    out = StreamController<AiEvent>(
      onListen: () async {
        client = transport.newClient();
        try {
          Future<http.StreamedResponse> post() => transport.send(
                client!,
                () => http.Request('POST', Uri.parse('$_base/chat/completions'))
                  ..headers.addAll({..._headers, 'accept': 'text/event-stream'})
                  ..body = payload,
                key: _key,
              );
          http.StreamedResponse response;
          try {
            response = await post();
          } on AiFailure catch (failure) {
            // A service that will not run tools while it reasons (Azure OpenAI, for a reasoning model):
            // asked again, once, with reasoning off, and remembered for this model while the app runs.
            if (payload.contains('"reasoning_effort"') || !asksForNoReasoning(failure)) rethrow;
            _withoutReasoning.add(_reasoningKey(model));
            payload = payloadFor(withoutReasoning: true);
            client?.close();
            client = transport.newClient();
            response = await post();
          }
          if (out.isClosed) return;
          final reader = OpenAiStreamReader(key: _key);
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

/// A tool call while its pieces come.
class _CallBuilding {
  String id = '';
  String name = '';
  final arguments = StringBuffer();
}

/// Reads a Chat Completions stream into deltas and, at `[DONE]`, the whole answer.
class OpenAiStreamReader {
  OpenAiStreamReader({required this.key});

  final String key;
  final _text = StringBuffer();
  final _calls = <int, _CallBuilding>{};
  String? _finish;
  String? _model;
  AiUsage _usage = const AiUsage();
  bool _done = false;
  bool failed = false;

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

  static AiToolCall _call(int index, _CallBuilding b) {
    final raw = b.arguments.toString();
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
    return AiToolCall(
      id: b.id.isEmpty ? 'call_$index' : b.id,
      name: b.name,
      input: input,
      inputProblem: problem,
      wire: {'arguments': raw.isEmpty ? '{}' : raw},
    );
  }
}
