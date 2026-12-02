import 'dart:async';

import 'package:zestssh/features/ai/ai_provider.dart';

/// A provider that answers as a test scripts it: each request is answered by the next of [replies]
/// (a reply, or a function of the messages sent), and every request's messages are kept.
class FakeAiClient implements AiClient {
  FakeAiClient(this.replies, {this.kind = AiProviderKind.anthropic});

  final List<Object> replies;
  @override
  final AiProviderKind kind;

  /// What each request sent: the messages (a copy), the system prompt and the tools' names.
  final sent = <({List<AiMessage> messages, String system, List<String> tools, String model})>[];

  /// A request that has no reply scripted is held open until the test ends it.
  final held = <StreamController<AiEvent>>[];

  @override
  Stream<AiEvent> send({
    required String model,
    required String system,
    required List<AiMessage> messages,
    required List<AiToolSpec> tools,
  }) {
    sent.add((messages: [...messages], system: system, tools: [for (final t in tools) t.name], model: model));
    final n = sent.length - 1;
    if (n >= replies.length) {
      final c = StreamController<AiEvent>();
      held.add(c);
      return c.stream;
    }
    final r = replies[n];
    final reply = r is AiReply ? r : (r as AiReply Function(List<AiMessage>))(messages);
    return Stream.fromIterable([
      for (final b in reply.blocks)
        if (b is AiTextBlock) AiTextDelta(b.text),
      AiReplyDone(reply),
    ]);
  }

  @override
  Future<List<AiModelInfo>> models() async => const [AiModelInfo(id: 'claude-opus-5-5', displayName: 'Claude Opus 5.5')];
}

AiReply toolReply(List<AiToolCall> calls, {String text = '', AiStop stop = AiStop.toolUse}) => AiReply(
      blocks: [
        if (text.isNotEmpty) AiTextBlock(text, wire: {'type': 'text', 'text': text}),
        ...calls,
      ],
      stop: stop,
      usage: const AiUsage(input: 100, output: 20),
    );

AiReply textReply(String text) => AiReply(
      blocks: [AiTextBlock(text, wire: {'type': 'text', 'text': text})],
      stop: AiStop.endTurn,
      usage: const AiUsage(input: 50, output: 10),
    );

AiToolCall call(String id, String name, Map<String, Object?> input) =>
    AiToolCall(id: id, name: name, input: input, wire: {'type': 'tool_use', 'id': id, 'name': name, 'input': input});
