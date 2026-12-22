import 'dart:convert';

import 'package:crypto/crypto.dart';

/// The record of one script run (5.0, step 2), kept in memory for as long as whoever started the
/// run holds it (keeping it on disk is a later step). What it says: when the run started and
/// ended, the script's SHA-256, every call in order with the host it was for, what was typed
/// (never a password typed at a prompt: see [ScriptCallNote.sent]), each answer's size and
/// outcome, every question asked of the person and its answer, the lines zest.log noted, and how
/// the run ended. console.log is not in it: that is the run's output.

/// Who started a run.
enum ScriptStarter {
  /// The person, from the app.
  person,

  /// An AI app (through MCP, later): every command is asked about by default.
  aiApp,

  /// A workflow's Script step (5.0, step 4): held to the plan its person said yes to; with
  /// nobody there (a schedule, a link, another app), anything off it is refused.
  workflow,

  /// An alert (a trigger's action): the plan and the questions of a person's run, and no message
  /// boxes or prompts of the script, which nobody sat down for.
  alert,
}

/// How a question to the person was answered.
enum ScriptApprovalAnswer {
  yes,
  no,

  /// Nobody answered in time: taken as no.
  noAnswer,

  /// The run was stopped, ran out of time, or ZestSSH locked while it waited: taken as no.
  stopped,
}

/// Why a question was asked.
enum ScriptApprovalWhy {
  /// Before the run, with its dry run's plan.
  plan,

  /// The dangerous command check flags what is to be typed.
  flagged,

  /// The run asks before every command it types or runs.
  everyCommand,

  /// It was not in the plan the person approved (a host the plan did not open, a step it did not
  /// show).
  notInPlan,

  /// The run asks before the first session on each host (a run an AI app started).
  opening,

  /// It types a password saved in ZestSSH (zest.secret): asked the first time each run types it.
  secret,
}

/// One question asked of the person, and its answer once there is one.
class ScriptApprovalNote {
  ScriptApprovalNote(this.why, this.asked);

  final ScriptApprovalWhy why;
  final DateTime asked;
  DateTime? answered;
  ScriptApprovalAnswer? answer;

  bool get given => answer == ScriptApprovalAnswer.yes;

  Map<String, Object?> toJson() => {
        'why': _snake(why.name),
        'asked': asked.toUtc().toIso8601String(),
        if (answered != null) 'answered': answered!.toUtc().toIso8601String(),
        'answer': answer == null ? null : _snake(answer!.name),
      };
}

/// Why what a call typed is not kept.
enum ScriptNotKept {
  /// The shell did not echo it back where it was typed, as at a password prompt (the echo check
  /// the command history keeps passwords out by, CommandCapture).
  notEchoed,

  /// It looks like it carries a secret in its words (commandLooksSensitive, as the command
  /// history has it).
  looksSecret,
}

/// One call of a run.
class ScriptCallNote {
  ScriptCallNote(this.number, this.call, this.at);

  /// Its place in the run, from 1.
  final int number;

  /// The call's name in the API table (session.run, log...).
  final String call;
  final DateTime at;

  /// The host it was for, where it was for one.
  String? hostId;
  String? hostName;

  /// A zest.log line, or zest.fail's message.
  String? text;

  /// What it typed (send's text, run's command), once it is known to be safe to keep: the shell
  /// echoed it back where it was typed. Null while that is not known yet, and for good where it
  /// is not kept ([notKept]). Set with [keepSent]: [kScriptSentKept] characters at most.
  String? sent;
  ScriptNotKept? notKept;

  /// The record it is in (where [ScriptRunRecord.begin] made it), which counts what it keeps.
  ScriptRunRecord? _of;

  /// Keeps [text] as what was typed: cut past [kScriptSentKept] characters (and said cut), counted
  /// against the record's [kScriptRecordSentKept].
  void keepSent(String text) {
    final kept = text.length > kScriptSentKept ? '${text.substring(0, kScriptSentKept)} [cut]' : text;
    sent = kept;
    _of?._sentKept += kept.length;
  }

  /// The record keeps no more of what is typed: a call that would type is refused (code limit).
  bool get recordFull => (_of?._sentKept ?? 0) >= kScriptRecordSentKept;

  /// The question asked before it, if one was.
  ScriptApprovalNote? approval;

  /// Once answered: how long it took, "ok" or the error's code, and the answer's size in bytes
  /// (as JSON).
  Duration? took;
  String? outcome;
  int? answerBytes;

  Map<String, Object?> toJson() => {
        'n': number,
        'call': call,
        'at': at.toUtc().toIso8601String(),
        if (hostId != null) 'host': {'id': hostId, 'name': hostName},
        'text': ?text,
        'sent': ?sent,
        if (notKept != null) 'not_kept': _snake(notKept!.name),
        if (approval != null) 'approval': approval!.toJson(),
        if (took != null) 'ms': took!.inMilliseconds,
        'outcome': ?outcome,
        'answer_bytes': ?answerBytes,
      };
}

/// The approval a run ran under where its plan was said yes to before it (a workflow's Script step,
/// 5.0, step 5): the plan's mark then (its hosts, ScriptPlan.mark), when, whether on this device,
/// whether what it flagged may run with nobody there, and whether this run's plan opens those same
/// hosts (a run whose hosts differ is refused before it starts, so a record that has this says
/// yes).
class ScriptRanUnder {
  const ScriptRanUnder({
    required this.planMark,
    required this.approvedAt,
    required this.onThisDevice,
    required this.flaggedAllowed,
    required this.sameHosts,
    this.varies = false,
  });

  final String? planMark;
  final DateTime? approvedAt;
  final bool onThisDevice;
  final bool flaggedAllowed;
  final bool sameHosts;

  /// Its commands may change from run to run (a security review).
  final bool varies;

  Map<String, Object?> toJson() => {
        'plan_sha256': planMark,
        'approved': approvedAt?.toUtc().toIso8601String(),
        'on_this_device': onThisDevice,
        'flagged_allowed': flaggedAllowed,
        'same_hosts': sameHosts,
        if (varies) 'varies': true,
      };
}

/// The record of a run.
class ScriptRunRecord {
  ScriptRunRecord({
    required String source,
    this.starter = ScriptStarter.person,
    this.askEveryCommand = false,
    DateTime Function()? clock,
  })  : _clock = clock ?? DateTime.now,
        scriptSha256 = sha256.convert(utf8.encode(source)).toString() {
    started = _clock();
  }

  final DateTime Function() _clock;
  final String scriptSha256;
  final ScriptStarter starter;
  final bool askEveryCommand;
  late final DateTime started;
  DateTime? ended;

  /// How it ended: ok, error, stopped, timeout, refused (by the engine), cancelled (the person
  /// said Cancel to its plan), locked (ZestSSH was locked, before or while it ran).
  String? endedAs;

  /// Its error, as the script's author reads it (the script's own words, where it threw).
  String? error;

  /// The question before the run (the plan), where one was asked.
  ScriptApprovalNote? plan;

  /// Where its plan was said yes to before the run (a workflow's Script step): that approval.
  ScriptRanUnder? ranUnder;

  /// The calls, in order: the first [kScriptRecordCalls] of them.
  final calls = <ScriptCallNote>[];

  /// The calls past [kScriptRecordCalls], counted and not listed (a script that loops on a call
  /// for its whole time would hold millions).
  var unlisted = 0;

  /// How much of what was typed the calls keep, together.
  var _sentKept = 0;

  DateTime now() => _clock();

  /// A note for the next call, [call] by name (filled in, and not kept, past [kScriptRecordCalls]).
  ScriptCallNote begin(String call) {
    final note = ScriptCallNote(calls.length + unlisted + 1, call, _clock()).._of = this;
    if (calls.length >= kScriptRecordCalls) {
      unlisted++;
    } else {
      calls.add(note);
    }
    return note;
  }

  /// Every question asked during the run, in order: the plan's, then each command's.
  List<ScriptApprovalNote> get approvals => [?plan, for (final c in calls) ?c.approval];

  /// The lines zest.log noted, in order.
  List<String> get logLines => [for (final c in calls) if (c.call == 'log' && c.text != null) c.text!];

  void finish(String endedAs, {String? error}) {
    if (ended != null) return;
    ended = _clock();
    this.endedAs = endedAs;
    this.error = error;
  }

  Map<String, Object?> toJson() => {
        'script_sha256': scriptSha256,
        'started_by': _snake(starter.name),
        'ask_every_command': askEveryCommand,
        'started': started.toUtc().toIso8601String(),
        if (ended != null) 'ended': ended!.toUtc().toIso8601String(),
        'ended_as': ?endedAs,
        'error': ?error,
        if (plan != null) 'plan': plan!.toJson(),
        if (ranUnder != null) 'ran_under': ranUnder!.toJson(),
        'calls': [for (final c in calls) c.toJson()],
        if (unlisted > 0) 'calls_not_listed': unlisted,
      };

  /// The record as indented JSON, for a developer to read.
  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());
}

/// The most calls a run's record lists one by one.
const kScriptRecordCalls = 10000;

/// The most of what one call typed that the record keeps, and of what all of them typed.
const kScriptSentKept = 4096;
const kScriptRecordSentKept = 4 << 20;

String _snake(String camel) => camel.replaceAllMapped(RegExp('[A-Z]'), (m) => '_${m[0]!.toLowerCase()}');
