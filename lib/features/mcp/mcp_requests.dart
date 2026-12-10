/// What an AI app asks of the person through ZestSSH's MCP server (4.1),
/// and the path that asks it. The server has no screen of its own: its
/// questions wait in [mcpRequestProvider] and the app answers them on
/// screen, one at a time ([answerMcpRequests]). Nothing answering in time
/// is no.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/scripting/script_approvals.dart' show ScriptCommandQuestion;
import 'package:zestssh/features/scripting/script_plan.dart' show ScriptPlan;
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/type_name.dart';

/// A question for the person, answered once with yes or no.
sealed class McpRequest {
  McpRequest({required this.caller, required this.hostName, this.connectionId});

  /// The AI app: its token, the person's label for it and what it named itself.
  final McpCaller caller;

  /// The host the question is about, as the host list shows it.
  final String hostName;

  /// That host's id, where the question is about one host of the person's list: its question
  /// draws the host's own icon beside its name (5.5). Null: its name alone.
  final String? connectionId;

  final _answer = Completer<bool>();

  Future<bool> get answer => _answer.future;

  bool get isOpen => !_answer.isCompleted;

  void reply(bool allowed) {
    if (isOpen) _answer.complete(allowed);
  }
}

/// May the AI app open a session to this host? Opening runs what the person
/// set to run as the host opens (its start-up command, the port forwards
/// that start by themselves), so it is asked once for each host and app
/// until ZestSSH locks, AI apps are turned off or that app is removed. A
/// session already open is not asked about.
class McpOpenRequest extends McpRequest {
  McpOpenRequest({required super.caller, required super.hostName, super.connectionId});
}

/// May the AI app read what this session's terminal shows, while it stays
/// open? Asked once for each session.
class McpReadRequest extends McpRequest {
  McpReadRequest({required super.caller, required super.hostName, super.connectionId});
}

/// May the AI app type [command] into this session's terminal and read what
/// it prints? Asked for every command. [dangers] say what the dangerous
/// command check found in it (empty: nothing).
class McpRunRequest extends McpRequest {
  McpRunRequest({
    required super.caller,
    required super.hostName,
    required this.command,
    this.dangers = const [],
    super.connectionId,
  });

  final String command;
  final List<String> dangers;
}

/// May the AI app run the person's script [scriptName], as its dry run's [plan] shows (5.0, step
/// 5)? Asked every run, on the person's device: only their Run starts it, and nothing the AI app
/// sends answers it.
class McpScriptPlanRequest extends McpRequest {
  McpScriptPlanRequest({required super.caller, required this.scriptName, required this.plan, this.meantFor = const []})
      : super(hostName: plan.hosts.join(', '));

  final String scriptName;
  final ScriptPlan plan;

  /// The hosts and group the script says it is for (its hint).
  final List<String> meantFor;
}

/// May the AI app read the text of the person's script [scriptName] (5.0, step 5: read_script)?
/// Asked once for each script's text and app, until ZestSSH locks, AI apps are turned off or the
/// app is removed; an edit of the script asks again. The app gets the whole text as it is, a
/// password written in it too: nothing is masked (a scrub cannot be made reliable on code).
class McpReadScriptRequest extends McpRequest {
  McpReadScriptRequest({required super.caller, required this.scriptName}) : super(hostName: '');

  final String scriptName;
}

/// During a run an AI app started: may the script open its first session to a host, or type
/// [question]'s text there? Asked for every one (ScriptApprovals, askEveryCommand and
/// askEveryOpen), in the same line as the AI app's other questions.
class McpScriptQuestionRequest extends McpRequest {
  McpScriptQuestionRequest({required super.caller, required this.question}) : super(hostName: question.hostName);

  final ScriptCommandQuestion question;
}

/// The question waiting for the person, if any.
final mcpRequestProvider = StateProvider<McpRequest?>((ref) => null);

/// How many of the in-app AI's panels are on screen: while one is, the in-app AI's questions that
/// [inlineQuestion] says are answered in it are answered on its tool cards instead of a dialog; once
/// none is, an open one goes to a dialog as any AI app's does.
final inAppQuestionsShownProvider = StateProvider<int>((ref) => 0);

/// Whether [request] is answered on the in-app AI's tool card where its panel is on screen: the
/// in-app AI's questions of one Allow or Deny. A script's plan and its run's questions keep their own
/// dialogs, as for any AI app.
bool inlineQuestion(McpRequest request) =>
    request.caller.inApp && request is! McpScriptPlanRequest && request is! McpScriptQuestionRequest;

/// How many AI rooms (the in-app AI's panel, 5.2) are on screen to show another AI app's question as
/// waiting for the person. While one is and ZestSSH's window is the one in front, such a question
/// waits there with Review, which opens the same dialog as ever; otherwise (the window is behind
/// another, or no room is open) the dialog comes up at once, the window brought forward, as before.
final roomQuestionsShownProvider = StateProvider<int>((ref) => 0);

/// Whether [request] can wait in the AI room: another AI app's question (not the in-app AI's, which
/// is answered on its own card).
bool roomQuestion(McpRequest request) => !request.caller.inApp;

/// The questions waiting their turn behind the one on screen.
final mcpWaitingProvider = Provider<List<McpRequest>>((ref) => []);

/// How long a question waits, counted from when its request reached the
/// server ([McpCaller.arrivedAt]).
const kMcpRequestTimeout = Duration(minutes: 2);

/// How many questions may wait behind the one on screen. An AI app (or a
/// few) asking faster than the person answers would otherwise put up one
/// question after another long after anyone wanted them.
const kMcpMaxWaiting = 3;

/// The pause between one question and the next that waited for it.
const kMcpQuestionGap = Duration(milliseconds: 700);

/// [askMcp] did not ask: [kMcpMaxWaiting] questions wait already.
class McpQuestionsWaiting implements Exception, HasTypeName {
  const McpQuestionsWaiting();

  @override
  String get typeName => 'McpQuestionsWaiting';

  @override
  String toString() => 'McpQuestionsWaiting';
}

/// Something that can read providers: a provider's `Ref` or a screen's `WidgetRef`.
typedef McpRead = T Function<T>(ProviderListenable<T> provider);

/// Puts [request] to the person, after any question already open, and waits
/// for the answer; no when none comes in [timeout] from when its request
/// arrived (its time runs while it waits its turn too), and no when
/// [cancelled] completes first (the AI app gave up on its call, AI apps were
/// turned off, ZestSSH locked): the question is taken back, whether it was
/// waiting its turn or on screen. Throws [McpQuestionsWaiting], asking
/// nothing, where [kMcpMaxWaiting] questions wait already.
///
/// (A request whose client closed its connection is not noticed here: the
/// server of dart:io says nothing of a client gone while its request is
/// being answered. Such a question goes at its time, or when the app sends
/// `notifications/cancelled`, as the SDKs do.)
Future<bool> askMcp(
  McpRead read,
  McpRequest request, {
  Duration timeout = kMcpRequestTimeout,
  Future<void>? cancelled,
}) async {
  final waiting = read(mcpWaitingProvider);
  if (waiting.length >= kMcpMaxWaiting) throw const McpQuestionsWaiting();
  final left = (request.caller.arrivedAt ?? DateTime.now()).add(timeout).difference(DateTime.now());
  final deadline = Timer(left.isNegative ? Duration.zero : left, () {
    if (request.isOpen) AppLogger.info('MCP: nobody answered in time; taken as no');
    request.reply(false);
  });
  if (cancelled != null) {
    unawaited(cancelled.then((_) {
      if (request.isOpen) AppLogger.info('MCP: the AI app gave up on its call; its question is taken back');
      request.reply(false);
    }));
  }
  waiting.add(request);
  try {
    while (true) {
      if (!request.isOpen) {
        deadline.cancel();
        return await request.answer;
      }
      final open = read(mcpRequestProvider);
      if (open == null || !open.isOpen) break;
      try {
        await Future.any([open.answer, request.answer]);
      } catch (_) {}
      // After another question: a pause first, so a second click meant for
      // the one before (a double click on Run it) cannot answer this one
      // unread. (Looked at again after it: another question may have come up
      // meanwhile, and goes first.)
      await Future<void>.delayed(kMcpQuestionGap);
    }
  } finally {
    waiting.remove(request);
  }
  final controller = read(mcpRequestProvider.notifier);
  controller.state = request;
  try {
    return await request.answer;
  } finally {
    deadline.cancel();
    if (identical(controller.state, request)) controller.state = null;
  }
}
