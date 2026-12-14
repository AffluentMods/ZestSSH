/// The Anthropic Messages API client of the in-app AI (5.0): raw HTTP (Dart has no official SDK),
/// streaming, with tool use.
///
/// What it sends, and why:
/// * `anthropic-version: 2026-10-21`. No temperature, top_p or top_k: that version refuses them.
/// * `thinking: {type: adaptive, display: summarized}`, so the panel can show a short summary of what
///   the model is thinking while the person waits (the newer models think adaptively and cannot have
///   it turned off). Thinking blocks come back with signatures and are sent back unchanged.
/// * `output_config: {effort: high}`, `max_tokens` 64000, `stream: true`.
/// * A top-level `cache_control` so the system prompt, the tools and the history so far are cached:
///   the system prompt and the tool list stay the same byte for byte (nothing that changes, no time).
/// * `tool_choice` auto (a forced choice is refused by the newer models); `eager_input_streaming` on
///   every tool, the input checked against the tool's schema before it is run (ai_tools.dart).
/// * Server-side fallback (`anthropic-beta: server-side-fallback-2026-07-01`, `fallbacks: "default"`):
///   a request a model declines is answered by another where the API has one. Not for Haiku models,
///   which have none. A `stop_reason` of `refusal` is shown in the panel as what it is.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:zestssh/features/ai/ai_provider.dart';

const kAnthropicVersion = '2026-10-21';
const kAnthropicFallbackBeta = 'server-side-fallback-2026-07-01';
const kAnthropicMaxTokens = 64000;

class AnthropicClient implements AiClient {
  AnthropicClient({required String key, String base = kAnthropicBase, AiTransport? transport})
      : _key = key,
        _base = aiBaseOf(base),
        transport = transport ?? AiTransport();

  final String _key;
  final String _base;
  final AiTransport transport;

  @override
  AiProviderKind get kind => AiProviderKind.anthropic;

  Map<String, String> get _headers => {
        'x-api-key': _key,
        'anthropic-version': kAnthropicVersion,
        'content-type': 'application/json',
      };

  /// Whether [model] has server-side fallback (Haiku models have none, and a fallbacks list is refused).
  static bool hasFallback(String model) => !model.toLowerCase().contains('haiku');

  /// Whether a model whose Models API `capabilities` are [capabilities] takes what [body] sends with
  /// every request: adaptive thinking and an effort of high. Older models (Claude Haiku 4.5, Sonnet 4.5
  /// and before) refuse both, so every message to them would fail: the model list leaves them out.
  /// Where the capabilities are not said, the model is kept.
  static bool takesWhatIsSent(Object? capabilities) {
    if (capabilities is! Map) return true;
    bool? said(List<String> path) {
      Object? at = capabilities;
      for (final step in path) {
        if (at is! Map) return null;
        at = at[step];
      }
      return at is Map && at['supported'] is bool ? at['supported'] as bool : null;
    }

    return said(['thinking', 'types', 'adaptive']) != false &&
        said(['effort']) != false &&
        said(['effort', 'high']) != false;
  }

  /// The body sent for [messages], exactly: what the redaction guard reads.
  static Map<String, Object?> body({
    required String model,
    required String system,
    required List<AiMessage> messages,
    required List<AiToolSpec> tools,
  }) =>
      {
        'model': model,
        'max_tokens': kAnthropicMaxTokens,
        'stream': true,
        'system': system,
        'messages': [for (final m in messages) _message(m)],
        if (tools.isNotEmpty)
          'tools': [
            for (final t in tools)
              {'name': t.name, 'description': t.description, 'input_schema': t.inputSchema, 'eager_input_streaming': true},
          ],
        if (tools.isNotEmpty) 'tool_choice': {'type': 'auto'},
        'thinking': {'type': 'adaptive', 'display': 'summarized'},
        'output_config': {'effort': 'high'},
        'cache_control': {'type': 'ephemeral'},
        if (hasFallback(model)) 'fallbacks': 'default',
      };

  static Map<String, Object?> _message(AiMessage m) => {
        'role': m.role == AiRole.user ? 'user' : 'assistant',
        'content': m.role == AiRole.user ? [for (final b in m.blocks) ?_userBlock(b)] : _assistantContent(m.blocks),
      };

  static Map<String, Object?>? _userBlock(AiBlock b) => switch (b) {
        AiTextBlock(:final text) => {'type': 'text', 'text': text},
        AiToolResultBlock(:final toolUseId, :final content, :final isError) => {
            'type': 'tool_result',
            'tool_use_id': toolUseId,
            'content': content,
            if (isError) 'is_error': true,
          },
        _ => null,
      };

  /// An answer's blocks as they are sent back: unchanged, except that where another model took over
  /// in the middle of it (a `fallback` block), the thinking, tool calls and blocks the app does not
  /// know from before the last such block are left out, as the API asks; the `fallback` block itself
  /// stays where it was.
  static List<Map<String, Object?>> _assistantContent(List<AiBlock> blocks) {
    final lastFallback = blocks.lastIndexWhere((b) => b is AiOpaqueBlock && b.type == 'fallback');
    final out = <Map<String, Object?>>[];
    for (var i = 0; i < blocks.length; i++) {
      final b = blocks[i];
      final before = i < lastFallback;
      switch (b) {
        case AiTextBlock(:final text, :final wire):
          out.add(wire ?? {'type': 'text', 'text': text});
        case AiThinkingBlock(:final wire):
          if (!before) out.add(wire);
        case AiToolCall(:final id, :final name, :final input, :final wire):
          // As it came where it came from this API; a call another provider made earlier in the
          // conversation (kept in that provider's shape) is written as a tool_use block.
          if (!before) {
            out.add(wire != null && wire['type'] == 'tool_use'
                ? wire
                : {'type': 'tool_use', 'id': id, 'name': name, 'input': input ?? const {}});
          }
        case AiOpaqueBlock(:final wire, :final type):
          if (type == 'fallback' || !before) out.add(wire);
        case AiToolResultBlock():
          break;
      }
    }
    return out;
  }

  @override
  Stream<AiEvent> send({
    required String model,
    required String system,
    required List<AiMessage> messages,
    required List<AiToolSpec> tools,
  }) {
    final payload = jsonEncode(body(model: model, system: system, messages: messages, tools: tools));
    final headers = {
      ..._headers,
      'accept': 'text/event-stream',
      if (hasFallback(model)) 'anthropic-beta': kAnthropicFallbackBeta,
    };
    late final StreamController<AiEvent> out;
    http.Client? client;
    StreamSubscription<SseEvent>? sub;
    // Completed when the listener goes (Stop): nothing more is sent, and an answer that comes after is not read.
    final cancel = Completer<void>();
    out = StreamController<AiEvent>(
      onListen: () async {
        client = transport.newClient();
        try {
          final response = await transport.send(
            client!,
            () => http.Request('POST', Uri.parse('$_base/messages'))
              ..headers.addAll(headers)
              ..body = payload,
            key: _key,
            isCancelled: () => cancel.isCompleted,
            whenCancelled: cancel.future,
          );
          if (cancel.isCompleted || out.isClosed) {
            client?.close();
            return;
          }
          final reader = AnthropicStreamReader(key: _key);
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
    final out = <AiModelInfo>[];
    String? after;
    for (var page = 0; page < 5; page++) {
      final url = Uri.parse('$_base/models').replace(queryParameters: {
        'limit': '1000',
        'after_id': ?after,
      });
      final json = await transport.getJson(url, _headers, key: _key);
      if (json is! Map || json['data'] is! List) throw const AiFailure(AiFailureKind.badAnswer, cause: 'model list');
      for (final m in json['data'] as List) {
        if (m is! Map || m['id'] is! String) continue;
        if (!takesWhatIsSent(m['capabilities'])) continue;
        out.add(AiModelInfo(
          id: m['id'] as String,
          displayName: m['display_name'] is String ? m['display_name'] as String : null,
          maxInputTokens: m['max_input_tokens'] is int ? m['max_input_tokens'] as int : null,
          maxOutputTokens: m['max_tokens'] is int ? m['max_tokens'] as int : null,
        ));
      }
      if (json['has_more'] != true || json['last_id'] is! String) break;
      after = json['last_id'] as String;
    }
    return out;
  }
}

/// A block of the answer while its deltas come.
class _Building {
  _Building(this.start);

  final Map<String, Object?> start;
  final text = StringBuffer();
  final thinking = StringBuffer();
  final signature = StringBuffer();
  final json = StringBuffer();
  final citations = <Object?>[];
  AiBlock? done;

  String get type => start['type'] is String ? start['type'] as String : '';
}

/// Reads the Messages API's stream, event by event, into deltas for the panel and, at its end, the
/// whole answer ([finish]).
class AnthropicStreamReader {
  AnthropicStreamReader({required this.key});

  /// The key, so that a provider's message that repeats it is scrubbed.
  final String key;

  final _blocks = <int, _Building>{};
  AiUsage _usage = const AiUsage();
  String? _model;
  String? _stopReason;
  AiRefusal? _refusal;
  bool _stopped = false;

  /// An `error` event came (the stream's error is thrown from [add]).
  bool failed = false;

  /// The deltas [e] brings. Throws [AiFailure] for an `error` event, [FormatException] for data
  /// that is not JSON.
  List<AiEvent> add(SseEvent e) {
    if (e.data.isEmpty) return const [];
    final data = jsonDecode(e.data);
    if (data is! Map<String, Object?>) return const [];
    final type = e.event ?? data['type'];
    switch (type) {
      case 'message_start':
        final message = data['message'];
        if (message is Map) {
          _model = message['model'] is String ? message['model'] as String : null;
          _readUsage(message['usage']);
        }
        return const [];
      case 'content_block_start':
        final index = data['index'];
        final block = data['content_block'];
        if (index is! int || block is! Map) return const [];
        final building = _Building(Map<String, Object?>.from(block));
        _blocks[index] = building;
        if (building.type == 'text' && block['text'] is String) building.text.write(block['text']);
        if (building.type == 'thinking' && block['thinking'] is String) building.thinking.write(block['thinking']);
        if (building.type == 'tool_use') {
          return [AiToolCallStarted(block['id'] as String? ?? '', block['name'] as String? ?? '')];
        }
        return const [];
      case 'content_block_delta':
        final index = data['index'];
        final delta = data['delta'];
        final building = index is int ? _blocks[index] : null;
        if (building == null || delta is! Map) return const [];
        switch (delta['type']) {
          case 'text_delta':
            final t = delta['text'] as String? ?? '';
            building.text.write(t);
            return [AiTextDelta(t)];
          case 'thinking_delta':
            final t = delta['thinking'] as String? ?? '';
            building.thinking.write(t);
            return [AiThinkingDelta(t)];
          case 'signature_delta':
            building.signature.write(delta['signature'] as String? ?? '');
          case 'input_json_delta':
            building.json.write(delta['partial_json'] as String? ?? '');
          case 'citations_delta':
            building.citations.add(delta['citation']);
        }
        return const [];
      case 'content_block_stop':
        final index = data['index'];
        final building = index is int ? _blocks[index] : null;
        if (building != null) building.done = _finished(building);
        return const [];
      case 'message_delta':
        final delta = data['delta'];
        if (delta is Map) {
          if (delta['stop_reason'] is String) _stopReason = delta['stop_reason'] as String;
          _readRefusal(delta['stop_details']);
        }
        _readUsage(data['usage']);
        return const [];
      case 'message_stop':
        _stopped = true;
        return const [];
      case 'error':
        failed = true;
        final error = data['error'];
        final errorType = error is Map && error['type'] is String ? error['type'] as String : null;
        final message = error is Map && error['message'] is String ? error['message'] as String : null;
        throw AiFailure(
          switch (errorType) {
            'overloaded_error' || 'rate_limit_error' => AiFailureKind.busy,
            'api_error' => AiFailureKind.serviceDown,
            'authentication_error' || 'permission_error' => AiFailureKind.keyRefused,
            'invalid_request_error' || 'request_too_large' => AiFailureKind.badRequest,
            'not_found_error' => AiFailureKind.notFound,
            _ => AiFailureKind.badAnswer,
          },
          providerType: errorType == null ? null : aiScrub(errorType, key),
          providerMessage: message == null ? null : aiScrub(message, key),
        );
      default:
        // ping, and events the app does not know.
        return const [];
    }
  }

  void _readUsage(Object? usage) {
    if (usage is! Map) return;
    int? n(String k) => usage[k] is int ? usage[k] as int : null;
    _usage = _usage.merged(
      input: n('input_tokens'),
      output: n('output_tokens'),
      cacheRead: n('cache_read_input_tokens'),
      cacheCreation: n('cache_creation_input_tokens'),
    );
  }

  void _readRefusal(Object? details) {
    if (details is! Map) return;
    _refusal = AiRefusal(
      category: details['category'] is String ? details['category'] as String : null,
      explanation: details['explanation'] is String ? details['explanation'] as String : null,
    );
  }

  static AiBlock _finished(_Building b) {
    switch (b.type) {
      case 'text':
        final wire = {...b.start, 'text': b.text.toString()};
        if (b.citations.isNotEmpty) wire['citations'] = [...?(b.start['citations'] as List?), ...b.citations];
        return AiTextBlock(b.text.toString(), wire: wire);
      case 'thinking':
        final signature = b.signature.isEmpty ? (b.start['signature'] as String? ?? '') : b.signature.toString();
        return AiThinkingBlock(b.thinking.toString(), wire: {...b.start, 'thinking': b.thinking.toString(), 'signature': signature});
      case 'tool_use':
        final raw = b.json.toString();
        Map<String, Object?>? input;
        String? problem;
        if (raw.trim().isEmpty) {
          input = b.start['input'] is Map ? Map<String, Object?>.from(b.start['input'] as Map) : <String, Object?>{};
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
        final id = b.start['id'] as String? ?? '';
        final name = b.start['name'] as String? ?? '';
        return AiToolCall(
          id: id,
          name: name,
          input: input,
          inputProblem: problem,
          wire: {...b.start, 'input': input ?? const <String, Object?>{}},
        );
      default:
        return AiOpaqueBlock(b.start);
    }
  }

  /// The whole answer, once `message_stop` came; null where the stream ended before it.
  AiReplyDone? finish() {
    if (!_stopped || failed) return null;
    final indexes = _blocks.keys.toList()..sort();
    final blocks = [for (final i in indexes) _blocks[i]!.done ?? _finished(_blocks[i]!)];
    return AiReplyDone(AiReply(
      blocks: blocks,
      stop: switch (_stopReason) {
        'end_turn' => AiStop.endTurn,
        'tool_use' => AiStop.toolUse,
        'max_tokens' || 'model_context_window_exceeded' => AiStop.maxTokens,
        'refusal' => AiStop.refusal,
        'pause_turn' => AiStop.pauseTurn,
        _ => AiStop.other,
      },
      usage: _usage,
      model: _model,
      refusal: _stopReason == 'refusal' ? (_refusal ?? const AiRefusal()) : null,
    ));
  }
}
