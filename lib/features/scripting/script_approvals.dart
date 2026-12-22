import 'dart:async';
import 'dart:convert';

import 'package:zestssh/features/scripting/script_host.dart' show scriptHostShown;
import 'package:zestssh/features/scripting/script_plan.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/services/dangerous_command_service.dart';

/// The questions a script run asks while it runs (5.0, step 2). The person approved the run once,
/// after its dry run's plan (script_dialogs.dart, showScriptPlan), and the run is held to that plan
/// ([ScriptApprovals.plan]): a host it opens, or a send or run it types, that the plan did not show
/// is asked about whatever the dangerous command setting, and a plan that sent nothing lets nothing
/// be sent (code not_in_plan, no question). Then what the dangerous command check flags
/// (DangerousCommandService, the check snippets, workflows and MCP ask by) is asked about again
/// when the script reaches it, and so is a send that holds editing keys or other control characters
/// (what it makes the shell run is not what it reads as). A run set to ask before every command
/// ([ScriptApprovals.askEveryCommand], always for a run an AI app started) asks before each send
/// and run, and one set to ask before opening ([ScriptApprovals.askEveryOpen]) before the first
/// session on each host. A No fails that call with code refused, and the script may go on. Nobody
/// answering in [kScriptQuestionTimeout] is a No. The run's time limit keeps counting while a
/// question waits; Stop, the end of the run and ZestSSH locking answer every question No
/// ([ScriptApprovals.stop]).

/// May the script open a session to [hostName], or type [text] into its session there?
class ScriptCommandQuestion {
  ScriptCommandQuestion({
    required this.hostName,
    this.hostId = '',
    this.hostAddress = '',
    this.text = '',
    this.runs = false,
    this.opens = false,
    required this.why,
    this.dangers = const [],
    this.editingKeys = false,
    this.secret = false,
    this.pending = '',
    this.onScreen = false,
  });

  /// The session is the one on screen the script was started on, not one of the script's own.
  final bool onScreen;

  /// What the session's line held already, typed before [text] and run with it at its Enter (a
  /// security review): shown in the question, marked as typed already. For a saved password
  /// ([secret]), which is typed only on a line that holds nothing sent: the prompt the session
  /// shows, which it is typed at.
  final String pending;

  /// It types a password saved in ZestSSH: [text] is the secret's name, never the password.
  final bool secret;

  /// The host, as the host list names it, its id and its address.
  final String hostName;
  final String hostId;
  final String hostAddress;

  /// The host as the question shows it: its name with its address, so that two hosts of one name
  /// read as two ([scriptHostShown]).
  String get hostShown => scriptHostShown(hostName, hostAddress);

  /// What will be typed (send's text, its line ends each an Enter) or run (run's command), as the
  /// script gave it; empty for an open.
  final String text;

  /// A command run (session.run) rather than text typed (session.send).
  final bool runs;

  /// A session to be opened (session.open): [text] is empty.
  final bool opens;
  final ScriptApprovalWhy why;

  /// What the dangerous command check found in what will be typed (with what this session's line
  /// holds already); empty when it found nothing.
  final List<DangerousCommandMatch> dangers;

  /// The text holds editing keys or other control characters.
  final bool editingKeys;

  /// It was not in the plan the person approved.
  bool get notInPlan => why == ScriptApprovalWhy.notInPlan;

  final _answer = Completer<bool>();
  ScriptApprovalAnswer? _closedAs;

  /// True for yes. Completes once, however the question ends.
  Future<bool> get answer => _answer.future;

  bool get isOpen => !_answer.isCompleted;

  /// The person's answer (or no, where the question was closed without one).
  void reply(bool yes) {
    if (isOpen) _answer.complete(yes);
  }

  void _close(ScriptApprovalAnswer as) {
    if (!isOpen) return;
    _closedAs = as;
    _answer.complete(false);
  }
}

/// Puts [question] to the person and gives their answer: true for yes; false or null for no (null:
/// the question was closed without an answer). Whatever starts a run gives it one: the dialog of
/// script_dialogs.dart (showScriptCommandQuestion) shown where the app can show it.
typedef ScriptAsk = Future<bool?> Function(ScriptCommandQuestion question);

/// What a call may do.
enum ScriptAllow {
  yes,

  /// The person said No, or nobody answered.
  no,

  /// The plan sent nothing, and this would: refused with no question.
  notInPlan,
}

/// How long a question waits for an answer once it is asked.
const kScriptQuestionTimeout = Duration(minutes: 2);

/// The pause before a question, after the run started (a second click meant for the plan's Run)
/// and after the question before it, so that no click meant for something else answers it unread
/// (as MCP's questions have it).
const kScriptQuestionGap = Duration(milliseconds: 700);

/// The questions of one run.
class ScriptApprovals {
  ScriptApprovals({
    required this.ask,
    this.askEveryCommand = false,
    this.askEveryOpen = false,
    this.checkDangers = true,
    this.plan,
    this.timeout = kScriptQuestionTimeout,
    this.gap = kScriptQuestionGap,
    DateTime Function()? clock,
  })  : _clock = clock ?? DateTime.now,
        _turn = Future<void>.delayed(gap);

  final ScriptAsk ask;

  /// Every send and run is asked about.
  final bool askEveryCommand;

  /// The first session on each host is asked about.
  final bool askEveryOpen;

  /// The dangerous command check is on (the person's setting, as snippets and workflows read it).
  final bool checkDangers;

  /// The plan the person approved, which the run is held to (none: nothing is held).
  final ScriptPlan? plan;
  final Duration timeout;
  final Duration gap;
  final DateTime Function() _clock;

  final _open = <ScriptCommandQuestion>{};
  Future<void> _turn;
  var _stopped = false;

  /// The hosts this run may open without asking again.
  final _opened = <String>{};

  /// The questions waiting now (on screen, or for their turn).
  int get waiting => _open.length;

  /// Whether [text] may be typed into [hostName]'s session ([runs]: as a command). [checkText] is
  /// what the dangerous command check reads (the text with what the session's line holds already;
  /// [text] where null). Yes at once where nothing needs asking; otherwise asks, in turn, and notes
  /// the question and its answer in [note].
  ///
  /// Where a password the run knows is in it, [text] and [checkText] have its mask in its place, as the plan, the
  /// question and the record do, and [exact] is what is really typed, with what the line really holds before it:
  /// the dangerous command check and the look for editing keys read that. Nothing of it is kept or shown.
  Future<ScriptAllow> allow({
    required String hostId,
    required String hostName,
    String hostAddress = '',
    required String text,
    String? checkText,
    ({String line, String text})? exact,
    required bool runs,
    bool onScreen = false,
    ScriptCallNote? note,
  }) async {
    final held = plan;
    if (held != null && !held.sendsAnything && !held.asksPerson) return ScriptAllow.notInPlan;
    // The step as the plan showed it, and each line it ends as the plan composed it (D5).
    final line = checkText ?? text;
    final inPlan = held == null ||
        (held.holds(hostId, text, runs: runs) && held.holdsLines(hostId, scriptCompletedLines(line, text, runs: runs)));
    final asksFlagged = checkDangers || askEveryCommand;
    final judged = exact ?? (line: line, text: text);
    var dangers = asksFlagged ? DangerousCommandService.checkFilled(judged.line) : const <DangerousCommandMatch>[];
    if (judged.line != line) {
      // Where it was found, and its words, are of the exact text: only what was found goes on.
      dangers = [for (final d in dangers) DangerousCommandMatch(d.pattern, d.kind)];
    }
    final editingKeys = !runs && kScriptEditingKeys.hasMatch(judged.text);
    final why = !inPlan
        ? ScriptApprovalWhy.notInPlan
        : dangers.isNotEmpty || (editingKeys && asksFlagged)
            ? ScriptApprovalWhy.flagged
            : askEveryCommand
                ? ScriptApprovalWhy.everyCommand
                : null;
    if (why == null) return ScriptAllow.yes;
    final yes = await _asked(
      ScriptCommandQuestion(
          hostName: hostName,
          hostId: hostId,
          hostAddress: hostAddress,
          text: text,
          runs: runs,
          onScreen: onScreen,
          why: why,
          dangers: dangers,
          editingKeys: editingKeys,
          pending: line.length > text.length && line.endsWith(text) ? line.substring(0, line.length - text.length) : ''),
      note,
    );
    return yes ? ScriptAllow.yes : ScriptAllow.no;
  }

  /// The secrets this run may type again without asking, by host, name and the prompt each was
  /// typed at.
  final _secretsAllowed = <String>{};

  /// Whether the password saved as [name] may be typed into [hostId]'s session (zest.secret) at
  /// [prompt], what the session shows on the line it is typed on: asked the first time this run
  /// types it there at that prompt, and where the plan did not show it (a security review). The
  /// question shows the prompt: a Yes is for a password typed at it, not at whatever the session
  /// shows another time.
  Future<ScriptAllow> allowSecret({
    required String hostId,
    required String hostName,
    String hostAddress = '',
    required String name,
    String prompt = '',
    ScriptCallNote? note,
  }) async {
    final held = plan;
    if (held != null && !held.sendsAnything && !held.asksPerson) return ScriptAllow.notInPlan;
    final key = jsonEncode([hostId, name, prompt]);
    final inPlan = held == null || held.holdsSecret(hostId, name);
    if (inPlan && _secretsAllowed.contains(key)) return ScriptAllow.yes;
    final yes = await _asked(
      ScriptCommandQuestion(
          hostName: hostName,
          hostId: hostId,
          hostAddress: hostAddress,
          text: name,
          secret: true,
          pending: prompt,
          why: inPlan ? ScriptApprovalWhy.secret : ScriptApprovalWhy.notInPlan),
      note,
    );
    if (yes) _secretsAllowed.add(key);
    return yes ? ScriptAllow.yes : ScriptAllow.no;
  }

  /// Whether a session may be opened to [hostId]: asked where the plan did not open it, or where
  /// the run asks before opening (once for each host).
  Future<ScriptAllow> allowOpen(
      {required String hostId, required String hostName, String hostAddress = '', ScriptCallNote? note}) async {
    final held = plan;
    if (held != null && !held.sendsAnything && !held.asksPerson) return ScriptAllow.notInPlan;
    if (_opened.contains(hostId)) return ScriptAllow.yes;
    final inPlan = held == null || held.opens(hostId);
    final why = !inPlan
        ? ScriptApprovalWhy.notInPlan
        : askEveryOpen
            ? ScriptApprovalWhy.opening
            : null;
    if (why == null) return ScriptAllow.yes;
    final yes = await _asked(
        ScriptCommandQuestion(hostName: hostName, hostId: hostId, hostAddress: hostAddress, opens: true, why: why), note);
    if (yes) _opened.add(hostId);
    return yes ? ScriptAllow.yes : ScriptAllow.no;
  }

  Future<bool> _asked(ScriptCommandQuestion question, ScriptCallNote? note) async {
    final approval = ScriptApprovalNote(question.why, _clock());
    note?.approval = approval;
    ScriptApprovalAnswer outcome;
    if (_stopped) {
      outcome = ScriptApprovalAnswer.stopped;
    } else {
      _open.add(question);
      try {
        outcome = await _inTurn(question);
      } finally {
        _open.remove(question);
      }
    }
    approval
      ..answer = outcome
      ..answered = _clock();
    return outcome == ScriptApprovalAnswer.yes;
  }

  /// One question at a time: after the one before (or the run's start), and a pause after it.
  Future<ScriptApprovalAnswer> _inTurn(ScriptCommandQuestion question) {
    final mine = _turn.then((_) => _ask(question));
    _turn = mine.then((_) => Future<void>.delayed(gap), onError: (Object _) {});
    return mine;
  }

  Future<ScriptApprovalAnswer> _ask(ScriptCommandQuestion question) async {
    if (question.isOpen) {
      final timer = Timer(timeout, () => question._close(ScriptApprovalAnswer.noAnswer));
      unawaited(Future.sync(() => ask(question)).then(
        (yes) => question.reply(yes ?? false),
        onError: (Object _) => question.reply(false),
      ));
      await question.answer;
      timer.cancel();
    }
    if (await question.answer) return ScriptApprovalAnswer.yes;
    return question._closedAs ?? ScriptApprovalAnswer.no;
  }

  /// The run is over (stopped, ended, out of time, ZestSSH locked): every question waiting is
  /// answered No and taken off the screen, and none is asked from now on.
  void stop() {
    _stopped = true;
    for (final q in _open.toList()) {
      q._close(ScriptApprovalAnswer.stopped);
    }
  }
}
