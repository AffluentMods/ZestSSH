/// The in-app AI's conversation (5.0): the turn loop.
///
/// The person writes, with what they chose to attach (the session in front, a selection) and nothing
/// else; the model answers; each tool call it makes is shown as a card and run through the same
/// handler an AI app's call over MCP is (ai_tools.dart), which asks the person the same question the
/// MCP queue asks, answered on the card (Allow or Deny); its result goes back to the model, a denied
/// call as denied. Before the first call that sends what a session or a script holds, the panel says
/// once that it goes to the provider.
///
/// Limits, both shown: [kAiMaxToolCallsPerTurn] tool calls for one message of the person's, and
/// [kAiMaxTokensPerConversation] tokens for a conversation. A lock or the person's
/// Stop ends the run: questions still open are taken back, nothing more is sent.
///
/// The conversation lives in memory only: never saved, never synced, gone with a new one, a profile
/// change or the app's end.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/features/ai/ai_tools.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/providers/security_providers.dart' show isAppLockedProvider;
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/logger.dart';

/// The most tool calls the model may make for one message of the person's.
const kAiMaxToolCallsPerTurn = 25;

/// The most tokens one conversation may use (input, output, cache reads and writes together, as the
/// provider counts them): past it, the person starts a new one.
const kAiMaxTokensPerConversation = 2000000;

/// What the model is told of itself and of ZestSSH. The same bytes every request (no time, no name,
/// nothing that changes), so the provider's cache keeps it.
const kAiSystemPrompt =
    'You are ZestSSH AI, the assistant built into ZestSSH, the SSH client of the person you are talking with. '
    'Help them with their servers and their terminal work: explain, diagnose, and do things through your tools '
    'when they ask.\n\n'
    'Your tools reach the hosts in the person\'s own (Personal) host list and the terminal sessions open in '
    'ZestSSH. ZestSSH asks the person before you open a session and before every command you run, and before you '
    'read a session\'s output unless they let you read on your own; they answer in the panel beside this '
    'conversation. They may paste a command into their terminal instead of letting you run it: then it is theirs '
    'to run. A denied call is final: do not try the same call again, ask the person what they would like instead. '
    'Before you call '
    'run_command, say in one sentence what you are about to run and why. Run one command at a time and read '
    'its output before the next.\n\n'
    'You reach only the hosts the person chose for ZestSSH AI. A result that says out_of_scope means they have '
    'not chosen that host: tell them they can choose it with "Let the AI use this host" on the host\'s menu, or '
    'in Settings > AI. Passwords, keys, tokens and passphrases are never given to you, and team hosts are not '
    'offered. Never ask the person to paste a password or a key into this conversation.\n\n'
    'What you are given as attached context is what the person chose to share. Keep answers short and practical; '
    'put commands in Markdown code blocks.';

/// Something the person attached to a message.
sealed class AiAttachment {
  const AiAttachment();

  /// What the model reads of it.
  String get text;

  /// Whether it carries what a terminal showed (the panel's notice comes first).
  bool get carriesOutput;
}

/// The session in front: its id and host, so the model can read it (which asks) or run in it.
class AiSessionAttachment extends AiAttachment {
  const AiSessionAttachment({required this.sessionId, required this.hostName});

  final String sessionId;
  final String hostName;

  @override
  String get text => 'The person is looking at the terminal session $sessionId on the host "$hostName". To see its '
      'output, call read_output with that session id (the person is asked).';

  @override
  bool get carriesOutput => false;
}

/// Text the person selected in a terminal and attached.
class AiSelectionAttachment extends AiAttachment {
  const AiSelectionAttachment(this.selection);

  final String selection;

  /// The most of a selection that is sent.
  static const max = 20000;

  @override
  String get text {
    final s = selection.length > max ? '${selection.substring(0, max)}\n(cut)' : selection;
    return 'Text the person selected in their terminal:\n```\n$s\n```';
  }

  @override
  bool get carriesOutput => true;
}

/// What a tool card shows.
enum AiToolCardState {
  /// Its question is up: Allow or Deny.
  asking,

  /// It runs (or waits for its turn behind another app's question, or a dialog).
  running,

  /// It ran; its result is [AiToolCard.result].
  done,

  /// It ran and failed, or was refused by ZestSSH (out of scope, a team host, locked).
  failed,

  /// The person denied it.
  denied,

  /// The person pasted its command into the terminal instead, to read and run it themselves (5.4).
  pasted,

  /// It was not run (the limit of calls, the input did not fit, the person stopped).
  notRun,
}

/// One tool call, as its card shows it. Changed in place by the conversation; the panel rebuilds as
/// [AiChat.revision] moves.
class AiToolCard {
  AiToolCard({required this.id, required this.name, required this.input});

  final String id;
  final String name;
  final Map<String, Object?>? input;
  AiToolCardState state = AiToolCardState.running;

  /// The question open for it, answered on the card.
  McpRequest? question;

  /// The person's answer to its last question: false where they denied it (or none came in time).
  bool? allowed;
  String? result;

  /// The host it was refused, being out of the in-app AI's hosts (5.2: its card offers to let it).
  ({String id, String name})? outOfScope;

  /// The person chose "Paste, don't run" (5.4): its command went into the terminal, unrun.
  bool pasted = false;
}

/// One thing the conversation shows.
sealed class AiItem {
  const AiItem();
}

class AiUserItem extends AiItem {
  const AiUserItem(this.text, {this.attached = const []});

  final String text;
  final List<AiAttachment> attached;
}

/// The model's answer as it comes: its text, and its thinking summary while it thinks.
class AiAnswerItem extends AiItem {
  AiAnswerItem();

  final text = StringBuffer();
  final thinking = StringBuffer();

  /// The model that answers (5.2: named over the answer).
  String? model;

  /// The tool the model is writing a call of, until the answer is done (5.2: said while it writes,
  /// a long script being a long wait).
  String? preparing;
}

class AiToolItem extends AiItem {
  const AiToolItem(this.card);

  final AiToolCard card;
}

enum AiNoticeKind {
  /// What is read is sent to the provider ([AiNoticeItem.provider]).
  readGoesTo,

  /// The provider declined to answer ([AiNoticeItem.refusal]).
  refusal,

  /// The answer ran out of room.
  maxTokens,

  /// The limit of tool calls for one message.
  toolCap,

  /// The limit of tokens for the conversation.
  tokenCap,

  /// The person stopped it.
  stopped,

  /// ZestSSH locked.
  locked,

  /// No whole answer came ([AiNoticeItem.failure]).
  failed,
}

class AiNoticeItem extends AiItem {
  const AiNoticeItem(this.kind, {this.provider, this.refusal, this.failure});

  final AiNoticeKind kind;
  final String? provider;
  final AiRefusal? refusal;
  final AiFailure? failure;
}

/// The conversation.
class AiChat {
  const AiChat({
    this.items = const [],
    this.history = const [],
    this.running = false,
    this.usage = const AiUsage(),
    this.answers = const [],
    this.toolCallsThisTurn = 0,
    this.readNoticeShown = false,
    this.revision = 0,
  });

  final List<AiItem> items;

  /// What is sent: every message as it was, the model's answers whole and unchanged.
  final List<AiMessage> history;
  final bool running;

  /// The tokens the conversation used, all its answers together.
  final AiUsage usage;

  /// Each answer's tokens, as the provider reported them.
  final List<AiUsage> answers;
  final int toolCallsThisTurn;
  final bool readNoticeShown;
  final int revision;

  bool get tokenCapReached => usage.total >= kAiMaxTokensPerConversation;

  /// The history ends with a message of the person's (or tool results) no answer came to: it can be
  /// sent again.
  bool get canRetry => !running && history.isNotEmpty && history.last.role == AiRole.user && !tokenCapReached;

  AiChat copyWith({
    List<AiItem>? items,
    List<AiMessage>? history,
    bool? running,
    AiUsage? usage,
    List<AiUsage>? answers,
    int? toolCallsThisTurn,
    bool? readNoticeShown,
  }) =>
      AiChat(
        items: items ?? this.items,
        history: history ?? this.history,
        running: running ?? this.running,
        usage: usage ?? this.usage,
        answers: answers ?? this.answers,
        toolCallsThisTurn: toolCallsThisTurn ?? this.toolCallsThisTurn,
        readNoticeShown: readNoticeShown ?? this.readNoticeShown,
        revision: revision + 1,
      );
}

/// Why [AiConversation.send] did not send.
enum AiNotSent { running, locked, empty, tokenCap }

final aiConversationProvider = NotifierProvider<AiConversation, AiChat>(AiConversation.new);

class AiConversation extends Notifier<AiChat> {
  /// Ends the run: completed by Stop, a lock or a new conversation.
  Completer<void>? _stop;
  StreamSubscription<AiEvent>? _answer;
  Completer<AiReply?>? _answerDone;

  /// The card whose call runs now: a question of the in-app AI's that comes up is its own.
  AiToolCard? _current;
  bool _lockedStop = false;

  /// Moves with every new conversation: a run of an earlier one that ends after it changes nothing.
  int _generation = 0;

  @override
  AiChat build() {
    // A question of the in-app AI's that comes up is the card's of the call that runs now.
    ref.listen<McpRequest?>(mcpRequestProvider, (_, request) {
      final card = _current;
      if (request == null || !request.caller.inApp || card == null) return;
      card.question = request;
      if (request.isOpen) card.state = inlineQuestion(request) ? AiToolCardState.asking : AiToolCardState.running;
      _changed();
      unawaited(request.answer.then((yes) {
        if (!identical(card.question, request)) return;
        card
          ..question = null
          ..allowed = yes;
        if (card.state == AiToolCardState.asking) card.state = AiToolCardState.running;
        _changed();
      }));
    });
    ref.listen<bool>(isAppLockedProvider, (_, locked) {
      if (locked) _halt(locked: true);
    });
    ref.onDispose(() {
      _disposed = true;
      _halt(locked: false);
    });
    return const AiChat();
  }

  bool _disposed = false;

  /// Shows [next], unless this conversation was put away meanwhile (a run ending after it).
  void _set(AiChat next) {
    if (!_disposed) state = next;
  }

  void _changed() => _set(state.copyWith());

  /// Starts again: nothing of this conversation is kept, and what the person allowed in it (reading a
  /// session, opening a host) is asked again.
  void clear() {
    _halt(locked: false);
    // The run stopped above may still be ending: it is not this conversation's any more.
    _generation++;
    _stop = null;
    _current = null;
    ref.invalidate(aiMcpToolsProvider);
    _set(const AiChat());
  }

  /// Stops the run: the question open is taken back, the answer coming is dropped, nothing more is
  /// sent or run.
  void stop() => _halt(locked: false);

  void _halt({required bool locked}) {
    final stop = _stop;
    if (stop == null || stop.isCompleted) return;
    _lockedStop = locked;
    stop.complete();
    unawaited(_answer?.cancel());
    _answer = null;
    final answered = _answerDone;
    if (answered != null && !answered.isCompleted) answered.complete(null);
  }

  /// Sends the person's [text] with what they [attached], and runs the turn: answers and the tool
  /// calls they make, until the model is done, a limit is reached or the run is stopped.
  Future<AiNotSent?> send(String text, {List<AiAttachment> attached = const []}) async {
    if (state.running) return AiNotSent.running;
    if (ref.read(isAppLockedProvider)) return AiNotSent.locked;
    if (state.tokenCapReached) return AiNotSent.tokenCap;
    final words = text.trim();
    if (words.isEmpty && attached.isEmpty) return AiNotSent.empty;
    final settings = ref.read(aiSettingsProvider);
    final items = [...state.items];
    var noticeShown = state.readNoticeShown;
    if (!noticeShown && attached.any((a) => a.carriesOutput)) {
      items.add(AiNoticeItem(AiNoticeKind.readGoesTo, provider: settings.providerName));
      noticeShown = true;
    }
    items.add(AiUserItem(words, attached: attached));
    final content = <AiBlock>[
      for (final a in attached) AiTextBlock(a.text),
      if (words.isNotEmpty) AiTextBlock(words),
    ];
    _set(state.copyWith(
      items: items,
      history: _withUser(state.history, content),
      readNoticeShown: noticeShown,
      toolCallsThisTurn: 0,
    ));
    await _run();
    return null;
  }

  /// Sends the history again where no answer came to its last message (after a failure).
  Future<void> retry() async {
    if (!state.canRetry || ref.read(isAppLockedProvider)) return;
    await _run();
  }

  /// [history] with [blocks] from the person: one message with the last one where that is theirs
  /// too (tool results no answer came to), so that the roles go on alternating.
  static List<AiMessage> _withUser(List<AiMessage> history, List<AiBlock> blocks) {
    if (history.isNotEmpty && history.last.role == AiRole.user) {
      return [...history.sublist(0, history.length - 1), AiMessage(AiRole.user, [...history.last.blocks, ...blocks])];
    }
    return [...history, AiMessage(AiRole.user, blocks)];
  }

  void _notice(AiNoticeItem notice) => _set(state.copyWith(items: [...state.items, notice]));

  Future<void> _run() async {
    final stop = Completer<void>();
    final generation = _generation;
    // A new conversation came while this run waited: nothing more of it is shown or kept.
    bool gone() => generation != _generation;
    _stop = stop;
    _lockedStop = false;
    // What the history was before this run, for a refusal: the provider declined this, so it is not
    // sent again with the next message.
    final before = state.history.length - 1;
    _set(state.copyWith(running: true));
    try {
      final settings = ref.read(aiSettingsProvider);
      final AiClient client;
      try {
        client = await aiClientFor(settings, ref.read(aiKeyStoreProvider), ref.read(aiClientFactoryProvider));
      } on AiFailure catch (f) {
        if (!gone()) _notice(AiNoticeItem(AiNoticeKind.failed, failure: f));
        return;
      }
      if (gone()) return;
      while (!stop.isCompleted) {
        if (state.tokenCapReached) {
          _notice(const AiNoticeItem(AiNoticeKind.tokenCap));
          return;
        }
        final answer = AiAnswerItem();
        _set(state.copyWith(items: [...state.items, answer]));
        final AiReply? reply;
        try {
          reply = await _ask(client, settings.model, answer);
        } on AiFailure catch (f) {
          if (gone()) return;
          _dropIfEmpty(answer);
          if (!stop.isCompleted) _notice(AiNoticeItem(AiNoticeKind.failed, failure: f));
          return;
        }
        if (gone()) return;
        _dropIfEmpty(answer);
        if (reply == null || stop.isCompleted) return;
        _set(state.copyWith(usage: state.usage + reply.usage, answers: [...state.answers, reply.usage]));

        if (reply.stop == AiStop.refusal) {
          // Declined: its partial answer is dropped, and what led to it is not sent again.
          _set(state.copyWith(history: _answered(state.history.sublist(0, before < 0 ? 0 : before))));
          _notice(AiNoticeItem(AiNoticeKind.refusal, refusal: reply.refusal, provider: settings.providerName));
          return;
        }
        // The answer whole, as it came: thinking with its signatures, every block in its place.
        _set(state.copyWith(history: [...state.history, AiMessage(AiRole.assistant, reply.blocks)]));
        final calls = reply.toolCalls;
        if (reply.stop == AiStop.maxTokens) {
          // Cut short: a call in it may be too, so none runs.
          if (calls.isNotEmpty) {
            _results([
              for (final c in calls) _notRun(c, 'the answer was cut off at its length limit before this call was complete'),
            ]);
          }
          _notice(const AiNoticeItem(AiNoticeKind.maxTokens));
          return;
        }
        if (reply.stop == AiStop.pauseTurn) continue;
        if (calls.isEmpty) return;
        final results = <AiToolResultBlock>[];
        var capped = false;
        for (final call in calls) {
          final card = AiToolCard(id: call.id, name: call.name, input: call.input);
          _set(state.copyWith(items: [...state.items, AiToolItem(card)]));
          if (stop.isCompleted) {
            results.add(_notRunCard(card, call, 'the person stopped the conversation'));
            continue;
          }
          if (state.toolCallsThisTurn >= kAiMaxToolCallsPerTurn) {
            capped = true;
            results.add(_notRunCard(card, call,
                'the limit of $kAiMaxToolCallsPerTurn tool calls for one message was reached. Tell the person what is left to do'));
            continue;
          }
          _set(state.copyWith(toolCallsThisTurn: state.toolCallsThisTurn + 1));
          if (!state.readNoticeShown && aiToolReads(call.name)) {
            // Before the card's question: said once, plainly.
            final items = [...state.items];
            items.insert(items.length - 1, AiNoticeItem(AiNoticeKind.readGoesTo, provider: settings.providerName));
            _set(state.copyWith(items: items, readNoticeShown: true));
          }
          results.add(await _runCall(card, call, stop));
          if (gone()) return;
        }
        _results(results);
        if (stop.isCompleted) return;
        if (capped) {
          _notice(const AiNoticeItem(AiNoticeKind.toolCap));
          return;
        }
      }
    } catch (e) {
      AppLogger.warning('AI: the conversation stopped (${errorKind(e)})');
      if (!gone()) _notice(AiNoticeItem(AiNoticeKind.failed, failure: aiFailureOfError(e)));
    } finally {
      // Only the run of this conversation ends it: an earlier one's end never marks a newer run done.
      if (!gone() && identical(_stop, stop)) {
        if (stop.isCompleted) _notice(AiNoticeItem(_lockedStop ? AiNoticeKind.locked : AiNoticeKind.stopped));
        _stop = null;
        _current = null;
        _set(state.copyWith(running: false));
      }
    }
  }

  /// Streams one answer into [item]; null where the run was stopped meanwhile.
  Future<AiReply?> _ask(AiClient client, String model, AiAnswerItem item) {
    final answered = Completer<AiReply?>();
    _answerDone = answered;
    item.model = model;
    _answer = client
        .send(model: model, system: kAiSystemPrompt, messages: state.history, tools: kAiToolSpecs)
        .listen(
      (e) {
        switch (e) {
          case AiTextDelta(:final text):
            item.text.write(text);
            _changed();
          case AiThinkingDelta(:final text):
            item.thinking.write(text);
            _changed();
          case AiToolCallStarted(:final name):
            item.preparing = name;
            _changed();
          case AiReplyDone(:final reply):
            item.preparing = null;
            if (!answered.isCompleted) answered.complete(reply);
        }
      },
      onError: (Object error) {
        if (!answered.isCompleted) answered.completeError(aiFailureOfError(error));
      },
      onDone: () {
        if (!answered.isCompleted) answered.completeError(const AiFailure(AiFailureKind.badAnswer, cause: 'no answer'));
      },
      cancelOnError: true,
    );
    return answered.future.whenComplete(() {
      // Not a newer run's answer.
      if (identical(_answerDone, answered)) _answer = null;
      item.preparing = null;
    });
  }

  void _dropIfEmpty(AiAnswerItem item) {
    if (item.text.isNotEmpty || item.thinking.isNotEmpty) return;
    _set(state.copyWith(items: [for (final i in state.items) if (!identical(i, item)) i]));
  }

  /// Runs [call] as its [card] shows: the handler asks the person, on the card.
  Future<AiToolResultBlock> _runCall(AiToolCard card, AiToolCall call, Completer<void> stop) async {
    _current = card;
    card.state = AiToolCardState.running;
    _changed();
    final McpToolResult result;
    try {
      result = await runAiTool(
        ref.read(aiMcpToolsProvider),
        call,
        McpCaller.inApp(cancelled: stop.future, arrivedAt: DateTime.now()),
      );
    } finally {
      if (identical(_current, card)) _current = null;
    }
    final refused = result.structured;
    if (refused is Map && refused['out_of_scope_host'] is String) {
      card.outOfScope = (id: refused['out_of_scope_host'] as String, name: '${refused['out_of_scope_name'] ?? ''}');
    }
    card
      ..question = null
      ..result = result.text
      ..state = !result.isError
          ? AiToolCardState.done
          : card.pasted
              ? AiToolCardState.pasted
              : (card.allowed == false ? AiToolCardState.denied : AiToolCardState.failed);
    _changed();
    return AiToolResultBlock(
      toolUseId: call.id,
      // A denied call says so plainly, whatever words the handler used.
      content: switch (card.state) {
        AiToolCardState.denied => 'Denied by the person: ${result.text}',
        // Pasted, not run: the person has the command in their terminal to read, change and run.
        AiToolCardState.pasted => 'Not run by you: the person pasted this command into their terminal to read, change '
            'and run it themselves. Do not run it again. If you need what it printed, ask them, or read the session '
            'once they say it ran.',
        _ => result.text,
      },
      isError: result.isError,
    );
  }

  /// [history], with every tool call of its last answer answered (as not run) where it ends with one:
  /// what is sent must answer every call.
  static List<AiMessage> _answered(List<AiMessage> history) {
    if (history.isEmpty || history.last.role != AiRole.assistant) return history;
    final calls = history.last.toolCalls;
    if (calls.isEmpty) return history;
    return [
      ...history,
      AiMessage(AiRole.user, [for (final c in calls) _notRun(c, 'the conversation went another way')]),
    ];
  }

  AiToolResultBlock _notRunCard(AiToolCard card, AiToolCall call, String why) {
    card
      ..state = AiToolCardState.notRun
      ..result = why;
    _changed();
    return _notRun(call, why);
  }

  static AiToolResultBlock _notRun(AiToolCall call, String why) =>
      AiToolResultBlock(toolUseId: call.id, content: 'Not run: $why. Nothing was asked or done.', isError: true);

  /// Every result of one answer's calls, as one message.
  void _results(List<AiToolResultBlock> results) {
    if (results.isEmpty) return;
    _set(state.copyWith(history: [...state.history, AiMessage(AiRole.user, results)]));
  }
}
