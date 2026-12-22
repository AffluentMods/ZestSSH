import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:zestssh/features/scripting/crt_layer.dart';
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_language.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/services/dangerous_command_service.dart';

/// What a script will do, as its dry run found it (5.0, step 2): what the person reads before
/// saying Run or Cancel (script_dialogs.dart, showScriptPlan), and what the run is then held to
/// ([ScriptPlan.holds]): a host it opens and a step it types that the plan did not show are asked
/// about when the script reaches them.

/// Something the script types: text it sends, or a command it runs.
class ScriptPlanStep {
  const ScriptPlanStep({
    required this.hostName,
    required this.text,
    required this.runs,
    this.hostId = '',
    this.hostAddress = '',
    this.before = '',
    this.flagged = false,
    this.editingKeys = false,
    this.secret = false,
  });

  /// The host it is typed on (empty where the dry run could not tell), its id and its address.
  final String hostName;
  final String hostId;
  final String hostAddress;

  /// The host as the plan shows it: its name with its address ([scriptHostShown]).
  String get hostShown => scriptHostShown(hostName, hostAddress);

  /// What its host's line held already when the plan reached it (sent before, and not entered
  /// yet): the shell runs it with this step's text at the Enter.
  final String before;

  /// As the script gives it: send's text (each line end an Enter) or run's command.
  final String text;
  final bool runs;

  /// The dangerous command check flags it, read with what its line held already ([before]), as a
  /// run reads it (or it was not checked: past the plan's budget for the check, a step is taken as
  /// flagged): it is asked about again when the script reaches it.
  final bool flagged;

  /// Text sent with editing keys or other control characters in it ([kScriptEditingKeys]): a run
  /// that asks about what is flagged asks about it too (ScriptApprovals), and a workflow's plan
  /// lists it with what is flagged (5.0, step 5).
  final bool editingKeys;

  /// It types a password saved in ZestSSH (zest.secret): [text] is its name, never the password.
  /// Asked about the first time a run reaches it, as a flagged step is.
  final bool secret;

  /// This step as a mark ([scriptStepMark]).
  String get mark => scriptStepMark(hostId, text, runs: runs, secret: secret);

  /// This step as the mark a tick of a workflow's plan keeps ("Let these run when nobody is there"):
  /// the step with what its line held before it, so that the tick lets the line run that the plan
  /// showed, never the step's own text after another start.
  String get tickMark => scriptStepMark(hostId, '$before$text', runs: runs, secret: secret);
}

/// A step as a mark: its host, sent or run, and its text as the script gives it (the first 128 bits
/// of a SHA-256). A workflow's Script step keeps the marks of the plan its person approved, and with
/// nobody there a run sends only those (a security review: a command as written is
/// not knowable before a run, so the steps are what is held to).
String scriptStepMark(String hostId, String text, {required bool runs, bool secret = false}) =>
    sha256.convert(utf8.encode(jsonEncode([hostId, secret ? 'secret' : (runs ? 'run' : 'send'), text]))).toString().substring(0, 32);

/// Editing keys and the control characters other than Enter: an arrow, a delete, Ctrl+U, and Tab, which
/// a shell completes with, so that what runs is not what was sent (a security review:
/// send('sudo shu\t now\n') ran shutdown now unflagged, with nobody there too). And any character past
/// ASCII, which a readline in the C locale reads as Meta keys (a later security pass: a character
/// past ASCII between the letters of shutdown still ran it, its bytes two keys with nothing to do), as
/// run() refuses it.
final kScriptEditingKeys = RegExp(r'[\x00-\x09\x0b\x0c\x0e-\x1f\x7f-\uffff]');

/// A script's plan.
class ScriptPlan {
  const ScriptPlan({
    required this.hosts,
    required this.steps,
    required this.sendsAnything,
    this.hostIds = const [],
    this.endedEarly,
    this.askEveryCommand = false,
    this.lines,
    this.asksPerson = false,
  });

  /// [steps] of a dry run ([DryRunScriptHost.steps]) as a plan. [result] is how the dry run ended:
  /// one that did not end well stopped where its list stops. [checkDangers]: the dangerous
  /// command check is on, and marks what it flags, within [checkBudget] (it runs where the plan
  /// is shown): past it, a step that holds anything is marked flagged unchecked.
  factory ScriptPlan.of(
    List<DryRunStep> steps,
    ScriptRunResult result, {
    bool checkDangers = true,
    bool askEveryCommand = false,
    Duration checkBudget = kScriptPlanCheckBudget,
    bool asksPerson = false,
  }) {
    final hosts = <String>[];
    final hostIds = <String>[];
    final typed = <ScriptPlanStep>[];
    var sends = false;
    final clock = Stopwatch()..start();
    // The address of each host opened (a step on its session has the id alone), and what each
    // host's line holds as the steps go, as a run keeps it.
    final addresses = <String, String>{};
    final names = <String, String>{};
    final pending = <String, String>{};
    for (final step in steps) {
      final call = kScriptApiByName[step.call] ?? kCrtCompatCallsByName[step.call];
      if (call?.sendsToServer ?? false) sends = true;
      final id = step.hostId ?? '';
      final name = step.hostName ?? names[id] ?? '';
      final address = step.hostAddress ?? addresses[id] ?? '';
      // The session on screen the script was started on: it uses it without opening it.
      if (step.call.startsWith('crt.') && step.call != 'crt.session.connect' && id.isNotEmpty && !hostIds.contains(id)) {
        hostIds.add(id);
        hosts.add(scriptHostShown(name, address));
        addresses[id] = address;
        names[id] = name;
      }
      switch (step.call) {
        case 'session.open' || 'crt.session.connect':
          // By its id: two hosts of one name are two hosts, each shown with its address.
          if (step.hostId != null && !hostIds.contains(id)) {
            hostIds.add(id);
            hosts.add(scriptHostShown(name, address));
            addresses[id] = address;
            names[id] = name;
          }
        case 'session.send' || 'session.run' || 'crt.screen.send' || 'crt.screen.sendSpecial':
          final runs = step.call == 'session.run';
          final text = step.call == 'crt.screen.sendSpecial'
              ? crtSpecialKeyTyped('${step.detail['name'] ?? ''}')
              : '${step.detail[step.call == 'session.run' ? 'command' : 'text'] ?? ''}';
          final before = pending[id] ?? '';
          // A text the dry run kept cut (past kDryRunStepKept) is not shown whole: it is asked
          // about when reached, as a flagged one is (a security review).
          final cut = text.length > kDryRunStepKept && text.endsWith(' [cut]');
          // Read with what the line holds already, as the run reads it when it asks.
          final flagged = cut ||
              checkDangers &&
                  (clock.elapsed >= checkBudget
                      ? text.trim().isNotEmpty
                      : DangerousCommandService.checkFilled('$before$text').isNotEmpty);
          typed.add(ScriptPlanStep(
              hostName: name,
              hostId: id,
              hostAddress: address,
              before: before,
              text: text,
              runs: runs,
              flagged: flagged,
              editingKeys: !runs && kScriptEditingKeys.hasMatch(text)));
          pending[id] = runs ? '' : '$before$text'.split(_lineEnd).last;
        case 'session.sendSecret':
          typed.add(ScriptPlanStep(
              hostName: name,
              hostId: id,
              hostAddress: address,
              text: '${step.detail['name'] ?? ''}',
              runs: false,
              secret: true));
          pending[id] = '';
      }
    }
    return ScriptPlan(
      hosts: hosts,
      hostIds: hostIds,
      steps: typed,
      lines: scriptPlanLines(typed),
      sendsAnything: sends,
      endedEarly: result.status == ScriptRunStatus.ok ? null : (result.error?.toString() ?? result.status.name),
      askEveryCommand: askEveryCommand,
      asksPerson: asksPerson,
    );
  }

  /// The script asks its person something while it runs (crt.Dialog), and what it types next can depend on
  /// the answer: what the plan did not show is asked about, even where the plan sends nothing.
  final bool asksPerson;

  /// The hosts it connects to, in the order it opens them: each as the plan shows it (its name with
  /// its address, [scriptHostShown]), one for each id in [hostIds], so that two hosts of one name
  /// are two.
  final List<String> hosts;
  final List<String> hostIds;

  /// What it types and runs, in order.
  final List<ScriptPlanStep> steps;

  /// It sends anything at all to a server (a sign-in counts).
  final bool sendsAnything;

  /// Where the dry run did not end well: its error as the script's author reads it.
  final String? endedEarly;

  /// Every command is asked about before it is sent.
  final bool askEveryCommand;

  bool get anyFlagged => steps.any((s) => s.flagged);

  /// The lines the shell runs, by host: each Enter-ended line the shown steps make, the text before it
  /// on the same line included ([scriptPlanLines]). Null for a plan not made from a dry run (a test's).
  final Map<String, Set<String>>? lines;

  /// Whether every one of [completed] (lines a send or a run ends with an Enter, what the session's
  /// line held before included) is a line the plan showed on [hostId] (a
  /// security review: fragments it showed, typed in another order, made a line it never did).
  bool holdsLines(String hostId, List<String> completed) {
    final shown = lines;
    if (shown == null) return true;
    final own = shown[hostId] ?? const <String>{};
    return completed.every(own.contains);
  }

  /// The steps the plan shows its person, each whole: the first [kScriptPlanShown], and every one
  /// asked about when reached wherever it comes. What a run is held to: a step past them, which the
  /// plan only counts, is asked about when the script reaches it (a
  /// security review: the approval covered steps nobody was shown).
  List<ScriptPlanStep> get shown => [
        for (final (i, s) in steps.indexed)
          if (i < kScriptPlanShown || s.flagged || s.editingKeys || s.secret) s,
      ];

  /// What a run with nobody there refuses unless its person let it run (5.0, step 5): the steps the
  /// dangerous command check flags, and text sent with editing keys in it, which a run asks about.
  List<ScriptPlanStep> get askedWhenReached => [for (final s in steps) if (s.flagged || s.editingKeys || s.secret) s];

  /// This plan as a mark (SHA-256) of the hosts it opens, as a set (5.0, a design decision:
  /// the hosts are the boundary). With the script's text (ScriptStepApproval.source: its commands
  /// as written), it is what a workflow's Script step is held to. What its commands expand to is
  /// not part of it: the same text types another date or time each run.
  String get mark => sha256.convert(utf8.encode(jsonEncode([...{...hostIds}]..sort()))).toString();

  /// This plan as a mark (SHA-256) of what it types, in order, on each host: every line as the
  /// shell gets it (what is sent up to each Enter, a run's command with what its line held), each
  /// saved password by its name, and what is left on a line with no Enter. A workflow's Script step
  /// keeps the mark of the plan its person approved (ScriptStepApproval.sequence), and a later run
  /// whose plan types anything else, leaves a piece out or types its pieces in another order does
  /// not run until they look at the plan again, unless they said its commands change from run to
  /// run. (A set of the steps' marks, which this replaces, let approved pieces make a line nobody
  /// approved.)
  String get sequenceMark {
    final typed = <String, List<List<String>>>{};
    final pending = <String, String>{};
    for (final s in steps) {
      final on = typed[s.hostId] ??= [];
      final before = pending[s.hostId] ?? '';
      if (s.secret) {
        on.add(['secret', s.text]);
        pending[s.hostId] = '';
      } else if (s.runs) {
        on.add(['run', '$before${s.text}']);
        pending[s.hostId] = '';
      } else {
        final parts = '$before${s.text}'.split(_lineEnd);
        for (final line in parts.take(parts.length - 1)) {
          on.add(['line', line]);
        }
        pending[s.hostId] = parts.last;
      }
    }
    for (final MapEntry(:key, :value) in pending.entries) {
      if (value.isNotEmpty) typed[key]!.add(['rest', value]);
    }
    final ids = typed.keys.toList()..sort();
    return sha256.convert(utf8.encode(jsonEncode([for (final id in ids) [id, typed[id]]]))).toString();
  }

  /// Whether the run may open [hostId] without a question: the plan opened it.
  bool opens(String hostId) => hostIds.contains(hostId);

  /// Whether the run may type [text] on [hostId] without a question for being off the plan: the plan
  /// showed that very step (the same host, the same text, sent or run as it was).
  bool holds(String hostId, String text, {required bool runs}) =>
      shown.any((s) => !s.secret && s.runs == runs && s.hostId == hostId && s.text == text);

  /// Whether the plan showed that very secret typed on [hostId] (zest.secret, by its [name]).
  bool holdsSecret(String hostId, String name) => shown.any((s) => s.secret && s.hostId == hostId && s.text == name);
}

/// A line end as typed: each is one Enter.
final _lineEnd = RegExp(r'\r\n?|\n');

/// The lines [steps] make on each host, in order: what is sent is added to its host's line, each Enter
/// ends one, and a run's command is a line of its own after what the line held; a secret ends the line
/// it is typed on. Only lines made of shown steps ([ScriptPlan.shown]) are kept. (In time as long as
/// the steps: a line is [kScriptLineMax] characters at most, which the dry run holds it to, so what
/// a line holds so far is never long.)
Map<String, Set<String>> scriptPlanLines(List<ScriptPlanStep> steps) {
  final lines = <String, Set<String>>{};
  final pending = <String, (String, bool)>{};
  for (final (i, s) in steps.indexed) {
    final shown = i < kScriptPlanShown || s.flagged || s.editingKeys || s.secret;
    final (before, beforeShown) = pending[s.hostId] ?? ('', true);
    if (s.secret) {
      pending[s.hostId] = ('', true);
    } else if (s.runs) {
      if (beforeShown && shown) (lines[s.hostId] ??= {}).add('$before${s.text}');
      pending[s.hostId] = ('', true);
    } else {
      final parts = '$before${s.text}'.split(_lineEnd);
      final whole = beforeShown && shown;
      for (final line in parts.take(parts.length - 1)) {
        if (whole) (lines[s.hostId] ??= {}).add(line);
      }
      pending[s.hostId] = (parts.last, parts.length > 1 ? shown : whole);
    }
  }
  return lines;
}

/// The lines a send or a run ends ([text] sent, or run where [runs]), with what the session's line held
/// before ([line]: that and [text]).
List<String> scriptCompletedLines(String line, String text, {required bool runs}) {
  if (runs) return [line];
  if (!_lineEnd.hasMatch(text)) return const [];
  final parts = line.split(_lineEnd);
  return parts.sublist(0, parts.length - 1);
}

/// The most steps a plan lists (and every one asked about when reached, past them); the rest are
/// counted, and asked about when reached ([ScriptPlan.shown]).
const kScriptPlanShown = 200;

/// How long a dry run may take: it waits for nothing but its sleeps (up to
/// [kDryRunSleepBudget] of them).
const kScriptDryRunTimeout = Duration(seconds: 30);

/// How long the plan's dangerous command check may take, where the plan is shown (the app's own
/// thread): past it, a step is marked flagged unchecked, and is asked about when reached.
const kScriptPlanCheckBudget = Duration(milliseconds: 250);

/// Dry-runs [source] against [hosts] (DryRunScriptHost: opens nothing, sends nothing) and gives its
/// plan. [started] gets the dry run as it starts, for whoever may stop it.
Future<ScriptPlan> planScript(
  String source,
  ScriptHostDirectory hosts, {
  ScriptRunner? runner,
  bool checkDangers = true,
  bool askEveryCommand = false,
  Duration timeout = kScriptDryRunTimeout,
  void Function(ScriptRun run)? started,
  ScriptHostInfo? attachedHost,
  Future<bool> Function()? attachedAllowed,
}) async {
  final dry = DryRunScriptHost(hosts, attachedHost: attachedHost, attachedAllowed: attachedAllowed);
  final lang = scriptLanguageOf(source) ?? ScriptLanguage.javascript;
  final usesCrt = lang == ScriptLanguage.python || lang == ScriptLanguage.jscript || source.contains('crt.');
  final run = (runner ?? ScriptRunner()).start(
    source,
    dry,
    timeout: timeout,
    extraPrelude: (usesCrt && lang != ScriptLanguage.python && lang != ScriptLanguage.jscript)
        ? crtApiLayer(includeJScript: false)
        : null,
    extraCalls: usesCrt ? kCrtCompatCallsByName : null,
  );
  started?.call(run);
  final result = await run.done;
  return ScriptPlan.of(dry.steps, result,
      checkDangers: checkDangers, askEveryCommand: askEveryCommand, asksPerson: dry.asksPerson);
}
