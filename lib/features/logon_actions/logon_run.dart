import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/features/logon_actions/logon_actions.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart';
import 'package:zestssh/features/triggers/trigger_pattern_check.dart' show boundTriggerLine;
import 'package:zestssh/utils/hidden_characters.dart' show visibleCommand;

/// How a saved password step went ([LogonTarget.typePassword]).
enum LogonPasswordTyped {
  /// Typed (and Enter, where the step asks).
  typed,

  /// None of the person's own sign-ins by that name has a saved password.
  missing,

  /// More than one has that name: which one is meant is not known.
  ambiguous,

  /// A team's host: its logon actions never type a saved password.
  team,

  /// A Telnet session, and the host does not allow a saved password over it.
  telnet,

  /// The app is locked.
  locked,

  /// Recording mode is on.
  recording,

  /// Not typed for another reason: the session is not connected, or the
  /// password holds a character that would be keys there.
  refused,
}

/// The session a run types into and reads from: the live terminal the
/// person looks at (ActiveSessionsNotifier's), or a test's.
abstract interface class LogonTarget {
  /// Whether the app is locked now.
  bool get locked;

  /// Whether recording mode is on now (the screen is shown to others).
  bool get recording;

  /// The line the terminal's cursor is on, as the screen shows it.
  String screenLine();

  /// Types [text] as the person would. False where nothing was typed.
  bool typeText(String text);

  /// Presses Enter. False where nothing was typed.
  bool pressEnter();

  /// Types the saved password called [name], then Enter where [enter]; the
  /// run never holds it. Nothing is typed where [stillGoing] says no once the
  /// password is read (the run was stopped, or its session ended, meanwhile).
  Future<LogonPasswordTyped> typePassword(String name, {required bool enter, required bool Function() stillGoing});
}

/// Where a run is.
enum LogonRunPhase {
  /// Waiting for a step's text ([LogonRunView.step]).
  waiting,

  /// A step typed what it types.
  sent,

  /// Every step ran.
  done,

  /// It stopped before the end ([LogonRunView.reason]).
  stopped,
}

/// Why a run stopped before the end.
enum LogonStopReason {
  /// A wait's text did not come in its time.
  timeout,

  /// The person stopped it.
  byPerson,

  /// The app was locked.
  locked,

  /// Recording mode is on, and a step types a saved password.
  recording,

  /// A step cannot run (a pattern the checks refuse, a step no longer
  /// readable): nothing was typed.
  stepUnusable,

  /// A saved password step could not type ([LogonPasswordTyped]).
  password,

  /// The session stopped taking what is typed.
  notConnected,

  /// The actions arrived from somewhere else and nobody was there to say yes.
  nobodyToAsk,

  /// The actions arrived from somewhere else and the person said no.
  declined,
}

/// What the strip shows of a run.
@immutable
class LogonRunView {
  const LogonRunView({
    required this.phase,
    required this.index,
    required this.count,
    this.step,
    this.secondsLeft,
    this.reason,
    this.password,
  });

  final LogonRunPhase phase;

  /// The step it is at (0-based).
  final int index;

  /// How many steps there are.
  final int count;

  /// The step it is at, or the one that stopped it.
  final LogonStep? step;

  /// A wait's seconds left.
  final int? secondsLeft;

  /// Why it stopped.
  final LogonStopReason? reason;

  /// How a password step went, where one stopped it.
  final LogonPasswordTyped? password;

  bool get running => phase == LogonRunPhase.waiting || phase == LogonRunPhase.sent;

  /// The code a stop is said with; null for a run that ran or the person
  /// stopped.
  ErrorCode? get code => switch (reason) {
        LogonStopReason.timeout => ErrorCodes.logonWaitTimedOut,
        LogonStopReason.password || LogonStopReason.recording || LogonStopReason.locked =>
          ErrorCodes.logonPasswordNotTyped,
        LogonStopReason.stepUnusable => ErrorCodes.logonStepUnusable,
        _ => null,
      };

  /// What Copy details carries of it, in English: the step by its number and
  /// kind, what a wait waited for and how long, and why it stopped. Never
  /// what a step types, nor a saved password's name.
  String details() {
    final s = step;
    return [
      'Logon actions: step ${index + 1} of $count${s == null ? '' : ' (${s.kind.name})'}',
      if (s != null && s.kind == LogonStepKind.wait) ...[
        'Waited for: ${visibleCommand(s.text)}${s.regex ? ' (regular expression)' : ''}'
            '${s.caseSensitive ? '' : ' (any case)'}',
        'Timeout: ${s.timeoutSeconds} s',
      ],
      if (reason != null) 'Stopped: ${reason!.name}',
      if (password != null) 'Saved password: ${password!.name}',
    ].join('\n');
  }

  @override
  bool operator ==(Object other) =>
      other is LogonRunView &&
      other.phase == phase &&
      other.index == index &&
      other.count == count &&
      other.step == step &&
      other.secondsLeft == secondsLeft &&
      other.reason == reason &&
      other.password == password;

  @override
  int get hashCode => Object.hash(phase, index, count, step, secondsLeft, reason, password);

  @override
  String toString() => 'LogonRunView(${phase.name}, ${index + 1}/$count${reason == null ? '' : ', ${reason!.name}'})';
}

/// The most of what the host printed that a wait keeps to look in.
const int kLogonOutputKept = 16 * 1024;

/// One run of a host's logon actions against a live session: each step in
/// order, waits reading what the host prints as it comes (and, for a first
/// step that waits, the line on screen as the run starts), sends typing as
/// the person would. A wait that times out stops the rest; so does the
/// person ([stop]), a lock, and recording mode before a saved password.
///
/// Waits look only at what came after the last wait matched, as the
/// engine's `session.waitFor` does: a prompt typed over and printed again is
/// not taken for the next one. Text is found as it is (or in any case); a
/// regular expression only as the alert rules run theirs, under their checks
/// and their time budget, matched against the end of what came.
class LogonRun {
  LogonRun({
    required this.actions,
    required this.target,
    required this.onView,
    this.tick = const Duration(seconds: 1),
  });

  final LogonActions actions;
  final LogonTarget target;

  /// Told of every change of what the strip shows.
  final void Function(LogonRunView view) onView;

  /// How often a wait's seconds left are told, and a lock looked for.
  final Duration tick;

  final _finished = Completer<LogonRunView>();
  final StringBuffer _buffer = StringBuffer();
  String _carry = '';
  bool _ended = false;
  bool _started = false;
  LogonRunView? _last;

  // The wait in progress.
  _Wait? _wait;

  /// The last view, once it ended.
  Future<LogonRunView> get finished => _finished.future;

  /// Whether it is still going.
  bool get running => _started && !_ended;

  /// What it shows now.
  LogonRunView? get view => _last;

  /// Starts the steps. Once.
  void start() {
    if (_started) return;
    _started = true;
    unawaited(_go());
  }

  /// What the host printed: a piece of the session's output as it came.
  void output(String raw) {
    if (_ended) return;
    final clean = _cleanOf(raw);
    if (clean.isEmpty) return;
    _buffer.write(clean);
    if (_buffer.length > kLogonOutputKept) {
      final all = _buffer.toString();
      _buffer
        ..clear()
        ..write(all.substring(all.length - kLogonOutputKept));
    }
    _wait?.look();
  }

  /// The person stops it.
  void stop() => _stop(LogonStopReason.byPerson);

  /// Ends it without a word (the session ended or connects again).
  void cancel() {
    if (_ended) return;
    _ended = true;
    _wait?.finish(false);
    if (!_finished.isCompleted) {
      _finished.complete(_last ?? LogonRunView(phase: LogonRunPhase.stopped, index: 0, count: actions.steps.length));
    }
  }

  void _show(LogonRunView v) {
    _last = v;
    onView(v);
  }

  void _stop(LogonStopReason reason, {int? index, LogonPasswordTyped? password}) {
    if (_ended) return;
    final at = index ?? _last?.index ?? 0;
    _ended = true;
    _wait?.finish(false);
    final v = LogonRunView(
      phase: LogonRunPhase.stopped,
      index: at,
      count: actions.steps.length,
      step: at < actions.steps.length ? actions.steps[at] : null,
      reason: reason,
      password: password,
    );
    _show(v);
    if (!_finished.isCompleted) _finished.complete(v);
  }

  Future<void> _go() async {
    final steps = actions.steps;
    // A step that cannot run stops the run before anything is typed.
    final problem = actions.firstProblem;
    if (problem != null) return _stop(LogonStopReason.stepUnusable, index: problem.index);
    for (var i = 0; i < steps.length; i++) {
      if (_ended) return;
      if (target.locked) return _stop(LogonStopReason.locked, index: i);
      final s = steps[i];
      switch (s.kind) {
        case LogonStepKind.wait:
          final matched = await _waitFor(i, s, onScreenFirst: i == 0);
          if (!matched) return;
        case LogonStepKind.send:
          if (!target.typeText(s.text) || (s.enter && !target.pressEnter())) {
            return _stop(LogonStopReason.notConnected, index: i);
          }
          _show(LogonRunView(phase: LogonRunPhase.sent, index: i, count: steps.length, step: s));
        case LogonStepKind.password:
          if (target.recording) return _stop(LogonStopReason.recording, index: i);
          final typed = await target.typePassword(s.text, enter: s.enter, stillGoing: () => !_ended);
          if (_ended) return;
          if (typed != LogonPasswordTyped.typed) {
            return _stop(
                switch (typed) {
                  LogonPasswordTyped.locked => LogonStopReason.locked,
                  LogonPasswordTyped.recording => LogonStopReason.recording,
                  _ => LogonStopReason.password,
                },
                index: i,
                password: typed);
          }
          _show(LogonRunView(phase: LogonRunPhase.sent, index: i, count: steps.length, step: s));
        case LogonStepKind.enter:
          if (!target.pressEnter()) return _stop(LogonStopReason.notConnected, index: i);
          _show(LogonRunView(phase: LogonRunPhase.sent, index: i, count: steps.length, step: s));
      }
    }
    if (_ended) return;
    _ended = true;
    final v = LogonRunView(phase: LogonRunPhase.done, index: steps.length - 1, count: steps.length);
    _show(v);
    if (!_finished.isCompleted) _finished.complete(v);
  }

  Future<bool> _waitFor(int index, LogonStep step, {required bool onScreenFirst}) {
    final matcher = _Matcher.of(step);
    if (matcher == null) {
      _stop(LogonStopReason.stepUnusable, index: index);
      return Future.value(false);
    }
    if (onScreenFirst) {
      // The prompt may be on screen already, printed before the run began.
      // (Read on its own: what the output holds back of a cut code stays.)
      final line = stripAnsi(target.screenLine());
      if (line.isNotEmpty && matcher.find(line) != null) return Future.value(true);
    }
    // Counted by the ticks (a timer's time, as its timeout's is).
    var ticks = 0;
    int left() {
      final ms = step.timeoutSeconds * 1000 - ticks * tick.inMilliseconds;
      return ms <= 0 ? 0 : (ms + 999) ~/ 1000;
    }

    final wait = _Wait(this, matcher);
    _wait = wait;
    _show(LogonRunView(
        phase: LogonRunPhase.waiting, index: index, count: actions.steps.length, step: step, secondsLeft: left()));
    wait.timeout = Timer(Duration(seconds: step.timeoutSeconds), () => _stop(LogonStopReason.timeout, index: index));
    wait.ticker = Timer.periodic(tick, (_) {
      if (_ended) return;
      if (target.locked) return _stop(LogonStopReason.locked, index: index);
      ticks++;
      _show(LogonRunView(
          phase: LogonRunPhase.waiting, index: index, count: actions.steps.length, step: step, secondsLeft: left()));
    });
    // What came while the steps before it ran.
    wait.look();
    return wait.done.future.whenComplete(() {
      if (identical(_wait, wait)) _wait = null;
    });
  }

  /// [raw] as a wait reads it: no colours or other codes of the terminal's,
  /// no carriage returns; a code cut in two by the pieces output comes in is
  /// held for the next piece.
  String _cleanOf(String raw) {
    var text = _carry + raw;
    _carry = '';
    final esc = text.lastIndexOf('\x1B');
    if (esc >= 0 && !_escapeComplete(text.substring(esc)) && text.length - esc <= 256) {
      _carry = text.substring(esc);
      text = text.substring(0, esc);
    }
    return stripAnsi(text);
  }

  static final _completeEscape = RegExp(r'^\x1B(?:\[[0-9;?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\)|[@-Z\\^_`a-z~])');

  static bool _escapeComplete(String tail) => _completeEscape.hasMatch(tail);
}

/// A wait in progress.
class _Wait {
  _Wait(this._run, this._matcher);

  final LogonRun _run;
  final _Matcher _matcher;
  final done = Completer<bool>();
  Timer? timeout;
  Timer? ticker;

  void look() {
    if (done.isCompleted) return;
    final text = _run._buffer.toString();
    final end = _matcher.find(text);
    if (end == null) return;
    // What came after the match is what the next wait looks in.
    _run._buffer
      ..clear()
      ..write(text.substring(end));
    finish(true);
  }

  void finish(bool matched) {
    timeout?.cancel();
    ticker?.cancel();
    if (!done.isCompleted) done.complete(matched);
  }
}

/// What a wait looks for, and where in a text it ends.
class _Matcher {
  _Matcher._(this.step, this.trigger);

  final LogonStep step;
  final CompiledTrigger? trigger;

  static _Matcher? of(LogonStep step) {
    if (!step.regex) return _Matcher._(step, null);
    final t = CompiledTrigger.tryCompile(
      id: 'logon',
      name: '',
      pattern: step.text,
      caseSensitive: step.caseSensitive,
      notify: true,
      highlight: false,
      highlightColor: null,
      playSound: false,
      connectionId: null,
    );
    return t == null ? null : _Matcher._(step, t);
  }

  /// Where in [text] the first match ends, or null.
  int? find(String text) {
    final t = trigger;
    if (t == null) {
      final at = step.caseSensitive ? text.indexOf(step.text) : text.toLowerCase().indexOf(step.text.toLowerCase());
      return at < 0 ? null : at + step.text.length;
    }
    // The end of what came, as long as the pattern's checks let it be
    // matched against, with line ends as blanks (as an alert's line is), and
    // under the alerts' time budget: a pattern that takes too long on it
    // sits this piece out.
    final start = text.length > t.maxLine ? text.length - t.maxLine : 0;
    final tail = boundTriggerLine(text.substring(start), t.maxLine);
    final budget = TriggerWorkBudget();
    if (!budget.allows(t)) return null;
    final m = budget.run(t, () => t.regex.firstMatch(tail));
    if (m == null) return null;
    return start + m.end;
  }
}
