import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart' show triggerPatternError, triggerPatternRefused;
import 'package:zestssh/features/triggers/trigger_pattern_check.dart' show kTriggerMaxPatternChars;
import 'package:zestssh/models/enums.dart' show ConnectionProtocol;
import 'package:zestssh/utils/hidden_characters.dart' show visibleCharacter, visibleCommand;

/// Logon actions (5.0, as SecureCRT's): what a host's session does as it
/// connects, and again as it connects again. An ordered list of steps, each
/// a wait for something the host prints (text or a regular expression, with
/// a timeout) or a send (text, a saved password by its name, or Enter). It
/// covers an enable password, a console's menu and a Telnet login.
///
/// It is a tiny script of the 5.0 engine's own calls, one step to a call
/// ([LogonActions.asScript]: `session.waitFor`, `session.send`,
/// `zest.secret`), kept as data so that it can be shown, checked and edited
/// step by step, and run against the live terminal the person is looking at
/// (lib/features/logon_actions/logon_run.dart) under the engine's approval
/// model: on the device where it was written it runs without a question; one
/// that arrived (sync, an import, a restore, a team's record) is asked about
/// once per device before it first runs there, and again after any change
/// ([logonActionsTrustKey], [LogonActions.fingerprint]).
///
/// Kept as JSON in the host's `logon_actions` column (schema 60): null on a
/// host that never had any, so every host travels exactly as it did before
/// the column; `{"v":1,"steps":[]}` once they were taken away, so that the
/// change travels to the host's other devices.
///
/// A saved password is named, never held: the step keeps the name of one of
/// the person's own sign-ins whose password is saved, and the app reads it as
/// the step types it ([ActiveSessionsNotifier.typeSecret]), so it reaches the
/// host and nothing else of ours. Over Telnet, which carries what is typed
/// unencrypted, a saved password is typed only where the host's own tick says
/// it may be ([LogonActions.passwordsOverTelnet]).

/// What a step does.
enum LogonStepKind {
  /// Waits until the host prints a text or a match of a regular expression.
  wait,

  /// Types text, as the person would, then Enter where asked.
  send,

  /// Types a saved password by its name, then Enter where asked.
  password,

  /// Presses Enter.
  enter,
}

/// The most steps one host has.
const int kLogonMaxSteps = 50;

/// The most characters of a text sent, or of a text or a pattern waited for.
const int kLogonMaxText = 1024;

/// The most characters of a saved password's name.
const int kLogonMaxName = 255;

/// The longest a wait waits, in seconds (an hour).
const int kLogonMaxTimeout = 3600;

/// A wait's timeout where none is set, in seconds.
const int kLogonDefaultTimeout = 30;

/// One step of a host's logon actions.
@immutable
class LogonStep {
  const LogonStep._({
    required this.kind,
    this.text = '',
    this.regex = false,
    this.caseSensitive = true,
    this.timeoutSeconds = kLogonDefaultTimeout,
    this.enter = false,
  });

  /// Waits for [text] (as it is, or a regular expression where [regex]) for
  /// at most [timeoutSeconds].
  const LogonStep.wait(String text,
      {bool regex = false, bool caseSensitive = true, int timeoutSeconds = kLogonDefaultTimeout})
      : this._(
            kind: LogonStepKind.wait,
            text: text,
            regex: regex,
            caseSensitive: caseSensitive,
            timeoutSeconds: timeoutSeconds);

  /// Types [text], then Enter where [enter].
  const LogonStep.send(String text, {bool enter = true}) : this._(kind: LogonStepKind.send, text: text, enter: enter);

  /// Types the saved password of the sign-in called [name], then Enter where
  /// [enter].
  const LogonStep.password(String name, {bool enter = true})
      : this._(kind: LogonStepKind.password, text: name, enter: enter);

  /// Presses Enter.
  const LogonStep.enter() : this._(kind: LogonStepKind.enter, enter: true);

  final LogonStepKind kind;

  /// What is waited for ([LogonStepKind.wait]), typed ([LogonStepKind.send]),
  /// or the saved password's name ([LogonStepKind.password]); empty for Enter.
  final String text;

  /// A wait's [text] is a regular expression (matched as the alert rules
  /// match theirs, under their checks).
  final bool regex;

  /// A wait tells upper and lower case apart.
  final bool caseSensitive;

  /// How long a wait waits, in seconds.
  final int timeoutSeconds;

  /// A send or a password is followed by Enter.
  final bool enter;

  LogonStep copyWith({
    LogonStepKind? kind,
    String? text,
    bool? regex,
    bool? caseSensitive,
    int? timeoutSeconds,
    bool? enter,
  }) =>
      LogonStep._(
        kind: kind ?? this.kind,
        text: text ?? this.text,
        regex: regex ?? this.regex,
        caseSensitive: caseSensitive ?? this.caseSensitive,
        timeoutSeconds: timeoutSeconds ?? this.timeoutSeconds,
        enter: kind == LogonStepKind.enter ? true : (enter ?? this.enter),
      );

  Map<String, Object?> toJson() => switch (kind) {
        LogonStepKind.wait => {
            'kind': 'wait',
            'text': text,
            if (regex) 'regex': true,
            if (!caseSensitive) 'caseSensitive': false,
            'timeout': timeoutSeconds,
          },
        LogonStepKind.send => {'kind': 'send', 'text': text, if (enter) 'enter': true},
        LogonStepKind.password => {'kind': 'password', 'name': text, if (enter) 'enter': true},
        LogonStepKind.enter => {'kind': 'enter'},
      };

  /// What [v] says as a step, or null where it is none this version can run
  /// as it was meant (a kind it does not know, a value out of bounds, a text
  /// with a hidden character): the whole list is then not kept, since a
  /// step left out would send what follows it into the wrong prompt.
  static LogonStep? fromJson(Object? v) {
    if (v is! Map) return null;
    switch (v['kind']) {
      case 'wait':
        final text = v['text'];
        final timeout = v['timeout'] ?? kLogonDefaultTimeout;
        if (text is! String || timeout is! int) return null;
        final step = LogonStep.wait(text,
            regex: v['regex'] == true, caseSensitive: v['caseSensitive'] != false, timeoutSeconds: timeout);
        return step.problem == null || step.problem == LogonStepProblem.patternRefused ? step : null;
      case 'send':
        final text = v['text'];
        if (text is! String) return null;
        final step = LogonStep.send(text, enter: v['enter'] == true);
        return step.problem == null ? step : null;
      case 'password':
        final name = v['name'];
        if (name is! String) return null;
        final step = LogonStep.password(name, enter: v['enter'] == true);
        return step.problem == null ? step : null;
      case 'enter':
        return const LogonStep.enter();
    }
    return null;
  }

  /// What is wrong with the step, or null where it can run. A regular
  /// expression the alert rules' checks would not run
  /// ([LogonStepProblem.patternRefused]) is kept where it arrives (the run
  /// stops on it and says so) and refused where it is typed.
  LogonStepProblem? get problem {
    switch (kind) {
      case LogonStepKind.wait:
        if (text.isEmpty) return LogonStepProblem.empty;
        if (text.length > (regex ? kTriggerMaxPatternChars : kLogonMaxText)) return LogonStepProblem.long;
        if (logonTextHidden(text)) return LogonStepProblem.hidden;
        if (timeoutSeconds < 1 || timeoutSeconds > kLogonMaxTimeout) return LogonStepProblem.timeout;
        if (regex) {
          if (triggerPatternError(text) != null) return LogonStepProblem.patternInvalid;
          if (triggerPatternRefused(text, caseSensitive: caseSensitive)) return LogonStepProblem.patternRefused;
        }
        return null;
      case LogonStepKind.send:
        if (text.isEmpty) return LogonStepProblem.empty;
        if (text.length > kLogonMaxText) return LogonStepProblem.long;
        if (logonTextHidden(text)) return LogonStepProblem.hidden;
        return null;
      case LogonStepKind.password:
        if (text.trim().isEmpty) return LogonStepProblem.empty;
        if (text.length > kLogonMaxName) return LogonStepProblem.long;
        if (logonTextHidden(text)) return LogonStepProblem.hidden;
        return null;
      case LogonStepKind.enter:
        return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is LogonStep &&
      other.kind == kind &&
      other.text == text &&
      other.regex == regex &&
      other.caseSensitive == caseSensitive &&
      other.timeoutSeconds == timeoutSeconds &&
      other.enter == enter;

  @override
  int get hashCode => Object.hash(kind, text, regex, caseSensitive, timeoutSeconds, enter);

  /// For logs: the kind alone, never what it waits for, types or names.
  @override
  String toString() => 'LogonStep(${kind.name})';
}

/// Why a step cannot run.
enum LogonStepProblem {
  /// Nothing to wait for, type or name.
  empty,

  /// Longer than a step holds.
  long,

  /// It holds a control character or one that hides or reorders text: a
  /// line break would be a key in the terminal, and the person could not see
  /// what is typed. Enter is a step, or a step's tick, of its own.
  hidden,

  /// A timeout out of 1 s to an hour.
  timeout,

  /// No regular expression.
  patternInvalid,

  /// A regular expression whose shape could hold up the app on a line of
  /// output (the alert rules' checks): it is not run.
  patternRefused,
}

/// Whether [text] holds a character that is not what it would look like on
/// screen: a control character (a tab and a line break too) or one that hides
/// or reorders text ([visibleCharacter]).
bool logonTextHidden(String text) {
  for (final rune in text.runes) {
    if (visibleCharacter(rune) != String.fromCharCode(rune)) return true;
  }
  return false;
}

/// A host's logon actions: its [steps] in order, and whether a saved password
/// may be typed over Telnet ([passwordsOverTelnet]).
@immutable
class LogonActions {
  const LogonActions({this.steps = const [], this.passwordsOverTelnet = false});

  static const empty = LogonActions();

  final List<LogonStep> steps;

  /// Whether a saved password may be typed into a Telnet session of the host:
  /// Telnet carries what is typed unencrypted, so anyone on the network
  /// between this device and the host can read it. Off unless the person
  /// ticks it for this host.
  final bool passwordsOverTelnet;

  bool get isEmpty => steps.isEmpty;

  /// Whether a step types a saved password.
  bool get typesPasswords => steps.any((s) => s.kind == LogonStepKind.password);

  LogonActions copyWith({List<LogonStep>? steps, bool? passwordsOverTelnet}) => LogonActions(
        steps: steps ?? this.steps,
        passwordsOverTelnet: passwordsOverTelnet ?? this.passwordsOverTelnet,
      );

  /// The JSON kept with the host.
  String encode() => jsonEncode({
        'v': 1,
        'steps': [for (final s in steps) s.toJson()],
        if (passwordsOverTelnet && typesPasswords) 'passwordsOverTelnet': true,
      });

  /// What [json] says, or null where it reads as no logon actions this
  /// version can run as meant: empty, damaged, of a later format, more steps
  /// than are kept, or any step that is not one ([LogonStep.fromJson]). An
  /// empty list (actions taken away) reads as [empty].
  static LogonActions? decode(String? json) {
    if (json == null || json.isEmpty) return null;
    try {
      final v = jsonDecode(json);
      if (v is! Map || v['v'] != 1) return null;
      final raw = v['steps'];
      if (raw is! List || raw.length > kLogonMaxSteps) return null;
      final steps = <LogonStep>[];
      for (final r in raw) {
        final step = LogonStep.fromJson(r);
        if (step == null) return null;
        steps.add(step);
      }
      return LogonActions(steps: List.unmodifiable(steps), passwordsOverTelnet: v['passwordsOverTelnet'] == true);
    } on FormatException {
      return null;
    }
  }

  /// A value from a synced blob, a restore or an import, as it may be kept:
  /// the JSON of what [decode] reads from it, or null.
  static String? sanitize(Object? value) => value is String ? decode(value)?.encode() : null;

  /// A value as a team's host may keep it: steps that wait, type text or
  /// press Enter. Never one that types a saved password: a team's record is
  /// written by whoever may edit the host, and a step naming a password
  /// would have every member's device type one of theirs (or the team's)
  /// into wherever the record says. Actions with such a step are not kept at
  /// all (left out, the steps after it would type into the password's
  /// prompt), nor is the Telnet tick.
  static String? forTeam(Object? value) {
    final a = value is String ? decode(value) : null;
    if (a == null || a.typesPasswords) return null;
    return a.copyWith(passwordsOverTelnet: false).encode();
  }

  /// What a host keeps after its form is saved with [chosen] where it had
  /// [before] (its column as it was): nothing while none were ever set and
  /// none are chosen, so a host that never had any travels as it did; an
  /// empty list once those it had are taken away, so that its other devices
  /// take them away too (a value missing from what syncs changes nothing).
  static String? toKeep(LogonActions chosen, String? before) {
    if (!chosen.isEmpty) return chosen.encode();
    if (before == null) return null;
    return empty.encode();
  }

  /// The first step that cannot run, by its index, with why; null where all
  /// can.
  ({int index, LogonStepProblem problem})? get firstProblem {
    for (final (i, s) in steps.indexed) {
      final p = s.problem;
      if (p != null) return (index: i, problem: p);
    }
    return null;
  }

  /// What stands for "these actions were agreed to run" on this device: any
  /// change to them (a step, its order, the Telnet tick) is another
  /// fingerprint, and is asked about again.
  String get fingerprint => sha256.convert(utf8.encode(jsonEncode(['zestssh-logon-actions-v1', encode()]))).toString();

  /// The same actions as a script of the 5.0 engine, for whoever reads them
  /// as one (the docs, the question before they first run): each step one
  /// call on the session.
  String asScript() {
    final out = StringBuffer()..writeln('// Logon actions, as a script: each step one call.');
    for (final s in steps) {
      switch (s.kind) {
        case LogonStepKind.wait:
          final pattern = s.regex ? '/${s.text.replaceAll('/', r'\/')}/${s.caseSensitive ? '' : 'i'}' : jsonEncode(s.text);
          out.writeln('await session.waitFor($pattern, { timeoutMs: ${s.timeoutSeconds * 1000} });');
        case LogonStepKind.send:
          out.writeln('await session.send(${jsonEncode(s.enter ? '${s.text}\n' : s.text)});');
        case LogonStepKind.password:
          out.writeln('await session.send(zest.secret(${jsonEncode(s.text)}));');
        case LogonStepKind.enter:
          out.writeln(r'await session.send("\n");');
      }
    }
    return out.toString();
  }

  /// A line for each step, every character shown as what it is
  /// ([visibleCommand]), for the question before they first run.
  List<String> visibleSteps(
          {required String Function(String text) wait,
          required String Function(String text) send,
          required String Function(String name) password,
          required String enter,
          required String andEnter}) =>
      [
        for (final s in steps)
          switch (s.kind) {
            LogonStepKind.wait => wait(visibleCommand(s.text)),
            LogonStepKind.send => '${send(visibleCommand(s.text))}${s.enter ? andEnter : ''}',
            LogonStepKind.password => '${password(visibleCommand(s.text))}${s.enter ? andEnter : ''}',
            LogonStepKind.enter => enter,
          },
      ];

  @override
  bool operator ==(Object other) =>
      other is LogonActions && other.passwordsOverTelnet == passwordsOverTelnet && listEquals(other.steps, steps);

  @override
  int get hashCode => Object.hash(passwordsOverTelnet, Object.hashAll(steps));

  /// For logs: how many steps, never what they hold.
  @override
  String toString() => 'LogonActions(${steps.length} steps)';
}

/// Whether a host of [protocol] (as stored) runs logon actions: the kinds
/// whose session is a terminal the app types into, signed in to by the host
/// itself: SSH, Telnet, and Serial (reached over SSH at its console server).
bool logonActionsFor(String? protocol) =>
    protocol == null ||
    protocol == ConnectionProtocol.ssh.name ||
    protocol == ConnectionProtocol.telnet.name ||
    protocol == ConnectionProtocol.serial.name;

/// The name a host's logon actions are agreed to under in `LocalProgramTrust`,
/// beside the host's own program and its proxy command: what runs as a
/// session starts is asked about the same way, before it first runs on a
/// device and again after it changes.
String logonActionsTrustKey(String hostId) => 'logon-actions:$hostId';
