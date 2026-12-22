import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:zestssh/features/scripting/script_secrets.dart' show ScriptSecretOf;
import 'package:zestssh/features/command_history/command_capture.dart' show commandLooksSensitive;
import 'package:zestssh/features/scripting/host_scope.dart' show ScopedHostDirectory, hostOutOfScope;
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_approvals.dart';
import 'package:zestssh/features/scripting/script_host.dart';
export 'package:zestssh/features/scripting/script_host.dart' show kScriptSecretMask;
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/utils/command_text.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/type_name.dart';
import 'package:xterm/core.dart' show Terminal;

/// Opens a shell on a host for a script, signed in as the host is set up to sign in. The script
/// never sees what it signed in with: it gets the shell's text and nothing else.
///
/// The person's saved hosts are opened by SavedHostScriptConnector (saved_host_connector.dart),
/// through the app's own sign-in and its questions; tests give their own.
abstract interface class ScriptConnector {
  /// A connected shell on [host]. Throws where it cannot connect: a [ScriptConnectFailure] says
  /// why in words a script may read. [listen] is called with the shell before it connects, where
  /// the connector can: what the shell prints first (a notice before sign-in, the first prompt) is
  /// kept from there, where a listener that came once the shell was connected missed it. [ended]
  /// is true once the run is over: a question of the sign-in answered after that trusts nothing
  /// and stops it.
  Future<ShellService> connect(ScriptHostInfo host, {bool Function()? ended, void Function(ShellService shell)? listen});
}

/// Why a connector could not connect, as a script may read it: never what a server or a library
/// said (a hostile server could say back what it was sent).
class ScriptConnectFailure implements Exception, HasTypeName {
  const ScriptConnectFailure(this.code, this.reason, {this.zsCode});

  /// The error's code for the script: connect_failed.
  final String code;

  /// A word for the kind of failure (auth_failed, host_key_not_accepted, cancelled, timeout...).
  final String reason;

  /// The app's ZS code for the failure, where a terminal shows one for it (a security key that did
  /// not sign, an agent's pipe served by another account's program): the script's `zsCode`.
  final String? zsCode;

  @override
  String get typeName => 'ScriptConnectFailure';

  @override
  String toString() => 'ScriptConnectFailure($code, $reason)';
}

/// The most sessions one run may have open at once (those still connecting count).
const kScriptMaxSessions = 8;

/// The most sessions every script run may have open at once, together.
const kScriptMaxSessionsAcross = 16;

/// A character past ASCII (which a readline in the C locale may take for a key with Meta).
final _pastAscii = RegExp(r'[^\x00-\x7f]');

/// What is left of [text] after its last line end (the line a shell is still being typed): whole,
/// as a line longer than [kScriptLineMax] is refused before it is typed ([scriptLineAfter]).
String afterLastEnter(String text) {
  final at = text.lastIndexOf(RegExp(r'[\r\n]'));
  return at < 0 ? text : text.substring(at + 1);
}

/// How much of a session's last line a question about a saved password shows as the prompt it is
/// typed at (its end, where it is longer).
const kScriptPromptShown = 512;

/// How much of what a session printed is kept as plain text (the rest, the oldest, is let go):
/// at least this much, and up to a quarter more before what is past it is let go of.
const kScriptSessionKept = 1 << 20;

/// The most text one answer to a regular expression's wait (session.next) gives at a time, from where it
/// looks: the layer asks again for what follows (a security review: each answer copied
/// all that was kept, up to a megabyte and more, on the app's own thread).
const kScriptWaitTextMax = 64 << 10;

/// The places of one run's sessions (those still connecting count): the zest.* and the crt.* calls of
/// a run share them, so that neither gets a second [kScriptMaxSessions].
class ScriptSessionSlots {
  var _used = 0;
}

/// Opens a session on [host] for a run, as every session of a script is opened: SSH hosts only, asked
/// about where it must be ([ScriptApprovals.allowOpen]), within [kScriptMaxSessions] for the run
/// ([slots]) and [kScriptMaxSessionsAcross] for every run, its failure said as a
/// [ScriptConnectFailure] says it, and nothing left open where the run ends meanwhile ([ended]).
/// [text] keeps what it prints.
Future<ScriptSessionText> openScriptSession(
  ScriptCall call,
  ScriptHostInfo host, {
  required ScriptConnector connector,
  required ScriptSessionSlots slots,
  required bool Function() ended,
  required ScriptSessionText Function() text,
  ScriptApprovals? approvals,
  ScriptCallNote? note,
}) async {
  note
    ?..hostId = host.id
    ..hostName = host.name;
  if (host.protocol != 'ssh') {
    throw ScriptCallError('not_supported', '${call.signature}: ${host.name} is a ${host.protocol} host; SSH only for now.');
  }
  final gate = approvals;
  if (gate != null) {
    final verdict = await gate.allowOpen(hostId: host.id, hostName: host.name, hostAddress: host.address, note: note);
    if (ended()) throw const ScriptCallError('closed', 'The run has ended.');
    if (verdict == ScriptAllow.notInPlan) {
      throw ScriptCallError('not_in_plan', '${call.signature}: the plan you approved sends nothing; nothing was opened.');
    }
    if (verdict == ScriptAllow.no) {
      throw ScriptCallError('refused', '${call.signature}: not allowed to open ${host.name}; nothing was opened.');
    }
  }
  if (slots._used >= kScriptMaxSessions) {
    throw ScriptCallError('failed', '${call.signature}: a run may have $kScriptMaxSessions sessions open at once.');
  }
  if (SshScriptHost._across >= kScriptMaxSessionsAcross) {
    throw ScriptCallError(
        'busy', '${call.signature}: scripts have $kScriptMaxSessionsAcross sessions open at once already.');
  }
  // Its place is taken before it connects: opens at once (Promise.all) each count, here and
  // across every run. It is given back when the session closes, however that comes.
  slots._used++;
  SshScriptHost._across++;
  final kept = text()
    ..onClosed = () {
      slots._used--;
      SshScriptHost._across--;
    };
  try {
    final shell = await connector.connect(host, ended: ended, listen: kept.attach);
    kept.attach(shell);
  } catch (e) {
    // What listened to it before it connected lets go of it.
    await kept.close();
    if (e is ScriptConnectFailure) {
      throw ScriptCallError(e.code, '${call.signature}: could not connect to ${host.name} (${e.reason}).',
          zsCode: e.zsCode);
    }
    // Its kind, never its text (a server's words, a library's).
    throw ScriptCallError('connect_failed', '${call.signature}: could not connect to ${host.name} (${errorKind(e)}).');
  }
  if (ended()) {
    // The run ended while it connected: nothing is left open.
    await kept.close();
    throw const ScriptCallError('closed', 'The run has ended.');
  }
  return kept;
}

/// The most a run may note with zest.log (UTF-16 code units, together).
const kScriptRecordKept = 256 << 10;

/// What a script's calls do on real SSH sessions, headless: no terminal on screen, no tab, no
/// page. Each session is a shell of the app's own SSH service (ShellService) that [connector]
/// opens; what it prints is kept as plain text (escape sequences taken out, line ends as \n) for
/// waitFor, read and run. A regular expression is never matched here: the API layer matches it in
/// the script's sandbox, where the engine can stop it, over the text session.next gives it. Every
/// session a run opened is closed when the run ends ([runEnded]), however it ends; from Stop on
/// ([stop]) nothing more is done.
///
/// With [approvals], what send and run would type is asked about where it must be (the dangerous
/// command check, or every command): a No fails the call with code refused and types nothing.
/// Each call's [ScriptCallNote] gets the host it was for, what it typed once that is known to be
/// safe to keep ([ScriptSessionText] keeps it only where the shell echoed it back), a zest.log
/// line and zest.fail's message.
class SshScriptHost implements ScriptHost {
  SshScriptHost(
      {required this.hosts,
      required this.connector,
      this.approvals,
      this.byAiApp = false,
      this.secrets,
      ScriptSessionSlots? slots})
      : _slots = slots ?? ScriptSessionSlots();

  /// The places of the run's sessions, shared with its crt.* sessions.
  final ScriptSessionSlots _slots;

  /// Where zest.secret's passwords come from (by name); none: a run types none.
  final ScriptSecretOf? secrets;

  /// The passwords this run typed, or its person gave it (crt.Dialog.Prompt): what any of its sessions prints
  /// back, a question, the plan and the record have each masked. The run's crt.* sessions share it
  /// (CrtScriptHost).
  final typedSecrets = <String>{};

  final ScriptHostDirectory hosts;
  final ScriptConnector connector;
  final ScriptApprovals? approvals;

  /// An AI app started the run (MCP's run_script, 5.0, step 5): what send types is held to what
  /// run_command types, its line ends aside ([_hiddenInSend]).
  final bool byAiApp;

  final _sessions = <String, ScriptSessionText>{};
  var _opened = 0;
  var _ended = false;
  final _sleeps = <Completer<void>>{};

  /// How much zest.log has noted (in the run's record), against [kScriptRecordKept].
  var _recorded = 0;

  /// The sessions open now (for tests: none once a run ended).
  int get openSessions => _sessions.length;

  @override
  Future<Object?> call(ScriptCall call, Map<String, Object?> arguments, [ScriptCallNote? note]) async {
    if (_ended) throw const ScriptCallError('closed', 'The run has ended.');
    switch (call.name) {
      case 'hosts.list':
        return listScriptHosts(hosts, arguments);
      case 'session.open':
        return _open(call, arguments['hostId'] as String, note);
      case 'session.send':
        final text = arguments['text'] as String;
        if (byAiApp) {
          // Refused before it is asked about, as MCP's run_command refuses it.
          final hidden = _hiddenInSend(text);
          if (hidden != null) throw ScriptCallError('bad_argument', '${call.signature}: $hidden');
        }
        _roomInRecord(call, note);
        return _inTurn(call, arguments, note, (s) async {
          // A line is checked and shown whole, so it is never longer than a question can show.
          _lineFits(call, s.pendingLine, text);
          // Checked with what this session's line holds already, read in its turn: a command typed in
          // pieces is the whole line when its Enter comes.
          final hidden = await _allowed(call, arguments, note, s, text, runs: false);
          // As a keyboard types it: one Enter for each line end, however the text ends its lines.
          final typed = CommandText.typed(text);
          if (hidden) {
            s.secretTyped();
            note?.notKept = ScriptNotKept.looksSecret;
          } else {
            s.typed(typed, note);
          }
          s.pendingLine = afterLastEnter(s.pendingLine + text);
          final bytes = utf8.encode(typed);
          s.shell.write(Uint8List.fromList(bytes));
          return {'sent': bytes.length};
        });
      case 'session.sendSecret':
        // The password is looked up and typed here: the engine never holds it (a security review).
        final name = arguments['name'] as String;
        // Never in a run an AI app started, and refused before it is looked up: what the host prints back
        // goes to the app, and a host (or a command run before it) can print the password in a form no
        // mask finds, hex or base64 (a security review).
        if (byAiApp) {
          throw ScriptCallError('blocked', '${call.signature}: a run an AI app started types no saved password '
              '(what the host prints back goes to the app). The person runs this script from Scripts in ZestSSH.');
        }
        _roomInRecord(call, note);
        // Its turn is taken as it is called, as a send's is: what is typed goes in the order it was asked.
        return _inTurn(call, arguments, note, (s) async {
          // A password answers a prompt, on a line of its own: never typed after text the script put
          // on the line (it would run with it at the Enter), and only where the session shows a
          // prompt, which the question about it shows.
          final prompt = _promptFor(call, s);
          await _allowedSecret(call, arguments, note, s, name, prompt);
          // Looked up only once it may be typed: whether a name has a password saved is not told to a
          // script nobody allowed to type it.
          final value = await secrets?.call(name);
          if (value == null) {
            throw ScriptCallError('no_secret', '${call.signature}: no password is saved in ZestSSH under that name '
                "(a key of yours, by its name, with its password saved); nothing was typed.");
          }
          // (Stopped, closed or out of scope while it was looked up.)
          await _stillOpen(call, arguments, note, s);
          // Looked at again, with nothing awaited between this and the typing: the prompt is the one
          // the question showed (a prompt that gave up while it was asked is a shell's by now).
          if (s.promptLine != prompt) {
            throw ScriptCallError('not_at_prompt', '${call.signature}: the session printed more while it was asked '
                'about, so its prompt is not the one the question showed; nothing was typed.');
          }
          // Masked before it is typed, and the line it is typed on is not kept at all, so that its echo
          // is never read, however it comes back.
          typedSecrets.add(value);
          s.secretTyped();
          note?.keepSent('(the secret $name)');
          s.pendingLine = '';
          // As a keyboard types it, then its Enter.
          s.shell.write(Uint8List.fromList(utf8.encode(CommandText.entered(value))));
          return {'typed': true};
        });
      case 'session.waitFor':
        final s = await _scoped(call, arguments, note);
        final timeout = Duration(milliseconds: (arguments['timeoutMs'] as int?) ?? 30000);
        final pattern = arguments['pattern'] as ScriptPattern;
        // A regular expression: the text so far, for the layer to match in the sandbox.
        if (pattern.text == null) return s.pendingFromMark();
        final found = await s.waitForText(pattern.text!, timeout, call.signature);
        // (What came while it waited is given only where the host is still the run's.)
        await _scoped(call, arguments, note);
        return found;
      case 'session.next':
        final s = await _scoped(call, arguments, note);
        final text = await s.next(arguments['after'] as int?, Duration(milliseconds: (arguments['timeoutMs'] as int?) ?? 0));
        await _scoped(call, arguments, note);
        return text;
      case 'session.take':
        (await _scoped(call, arguments, note)).take(arguments['to'] as int);
        return null;
      case 'session.read':
        return (await _scoped(call, arguments, note)).lastLines((arguments['lines'] as int?) ?? 50);
      case 'session.run':
        final command = arguments['command'] as String;
        // Refused before it is asked about: a question about a command that is not one line.
        final refused = _notOneLine(command);
        if (refused != null) throw ScriptCallError('bad_argument', '${call.signature}: $refused');
        _roomInRecord(call, note);
        final timeout = Duration(milliseconds: (arguments['timeoutMs'] as int?) ?? 60000);
        final running = await _inTurn(call, arguments, note, (s) async {
          if (!s.bracketedPaste && _pastAscii.hasMatch(command)) {
            throw ScriptCallError('not_ascii', '${call.signature}: this shell takes no bracketed paste, so a character '
                'past ASCII could be typed as another (a readline in the C locale reads its bytes as keys); '
                'run it where the shell takes a paste, or send it.');
          }
          _lineFits(call, s.pendingLine, command);
          final hidden = await _allowed(call, arguments, note, s, command, runs: true);
          if (hidden) {
            note?.notKept = ScriptNotKept.looksSecret;
            // Its echo has a single quote in a password as run types one, inside the quotes of its line.
            typedSecrets.addAll([
              for (final secret in typedSecrets.toList())
                if (secret.contains("'")) secret.replaceAll("'", r"'\''"),
            ]);
          }
          // run types its line before it waits for anything: the turn ends with the typing, and the
          // next write in this session goes while the command's output is awaited.
          final output = s.run(command, timeout, call.signature, note: hidden ? null : note);
          unawaited(output.then<void>((_) {}, onError: (Object _) {}));
          return (output,);
        });
        final ran = await running.$1;
        // Its output only where the host is still the run's once it ended.
        await _scoped(call, arguments, note);
        return ran;
      case 'session.close':
        // A session closed already (by the script, or by its host and then the script) is no error.
        final s = _sessions.remove(arguments['session']);
        note
          ?..hostId = s?.host?.id
          ..hostName = s?.host?.name;
        await s?.close();
        return null;
      case 'sleep':
        final slept = Completer<void>();
        _sleeps.add(slept);
        final timer = Timer(Duration(milliseconds: arguments['ms'] as int), () {
          if (!slept.isCompleted) slept.complete();
        });
        try {
          await slept.future;
        } finally {
          timer.cancel();
          _sleeps.remove(slept);
        }
        return null;
      case 'log':
        final text = arguments['text'] as String;
        if (_recorded + text.length > kScriptRecordKept) {
          throw ScriptCallError('limit', '${call.signature}: the record holds $kScriptRecordKept characters at most.');
        }
        _recorded += text.length;
        note?.text = maskScriptSecrets(text, typedSecrets);
        return null;
      case 'fail':
        note?.text = maskScriptSecrets(arguments['message'] as String, typedSecrets);
        return null;
    }
    throw ScriptCallError('not_supported', '${call.signature}: not in this step.');
  }

  Future<Object?> _open(ScriptCall call, String hostId, ScriptCallNote? note) async {
    final host = (await hosts.list()).where((h) => h.id == hostId).firstOrNull;
    // Stopped while the hosts were read: nothing is signed in to (no question of a sign-in asked).
    if (_ended) throw const ScriptCallError('closed', 'The run has ended.');
    if (host == null) {
      // A host there is, kept out by the run's scope (5.0, step 5.4): said as that, asked about never.
      if (await hostOutOfScope(hosts, hostId)) {
        throw ScriptCallError('out_of_scope', '${call.signature}: that host is not among the hosts this run may use.');
      }
      throw ScriptCallError('unknown_host', '${call.signature}: no host has that id.');
    }
    final text = await openScriptSession(call, host,
        connector: connector,
        slots: _slots,
        ended: () => _ended,
        text: () => ScriptSessionText(host: host, secrets: typedSecrets),
        approvals: approvals,
        note: note);
    final shell = text.shell;
    shell.resize(512, 50);
    final id = 's${++_opened}';
    _sessions[id] = text;
    return {
      'session': id,
      'host': {'id': host.id, 'name': host.name},
    };
  }

  ScriptSessionText _session(ScriptCall call, Map<String, Object?> arguments, ScriptCallNote? note) {
    final s = _sessions[arguments['session']];
    if (s == null) throw ScriptCallError('unknown_session', '${call.signature}: no such session (closed?).');
    note
      ?..hostId = s.host?.id
      ..hostName = s.host?.name;
    return s;
  }

  /// The session of a call, where its host is still among the hosts the run may use (5.0, step
  /// 5.4: its scope, and an AI app's around it, read again at every call): a host the scope no
  /// longer lets in has its session closed, and the call is refused (out_of_scope). Every call on a
  /// session but its close looks, before it does anything, after a question and after a wait.
  Future<ScriptSessionText> _scoped(ScriptCall call, Map<String, Object?> arguments, ScriptCallNote? note) async {
    final s = _session(call, arguments, note);
    final dir = hosts;
    final host = s.host;
    if (dir is! ScopedHostDirectory || host == null) return s;
    final allowed = (await dir.list()).any((h) => h.id == host.id);
    if (_ended) throw const ScriptCallError('closed', 'The run has ended.');
    if (!allowed) {
      final id = arguments['session'];
      if (identical(_sessions[id], s)) _sessions.remove(id);
      await s.close();
      throw ScriptCallError('out_of_scope', '${call.signature}: ${host.name} is no longer among the hosts this run may '
          'use; its session was closed.');
    }
    // (Closed while the hosts were read.)
    return _session(call, arguments, note);
  }

  /// Runs [write] in the turn of the session of [arguments] for what is typed into it: one send, run
  /// or saved password at a time, from reading what its line holds, through the question about it,
  /// to its typing, so that a question never shows a line another write changed meanwhile. Calls on
  /// other sessions go on meanwhile. Its turn come, the run still going, the session open and its
  /// host in scope are looked at again.
  Future<T> _inTurn<T>(ScriptCall call, Map<String, Object?> arguments, ScriptCallNote? note,
      Future<T> Function(ScriptSessionText s) write) {
    final s = _session(call, arguments, note);
    return s.inWriteTurn(() async {
      await _stillOpen(call, arguments, note, s);
      return write(s);
    });
  }

  /// [s] after a wait (its turn, a question): refused where the run ended, the session was closed
  /// (by the script, or by its host) or its host left the run's scope.
  Future<void> _stillOpen(ScriptCall call, Map<String, Object?> arguments, ScriptCallNote? note, ScriptSessionText s) async {
    if (_ended) throw const ScriptCallError('closed', 'The run has ended.');
    final now = await _scoped(call, arguments, note);
    if (!identical(now, s)) throw ScriptCallError('unknown_session', '${call.signature}: no such session (closed?).');
    if (s._closed) throw ScriptCallError('closed', '${call.signature}: the session closed; nothing was typed.');
  }

  /// Once what a send or a run would type into [s] is allowed: asked about where it must be, with what
  /// the line of [s] holds already. True where it has a password of the run in it: checked as it is, and
  /// shown with its mask. A No, a plan that sent nothing, or a
  /// run that ended (or a session closed, or its host out of scope) while it was asked, types
  /// nothing.
  Future<bool> _allowed(
    ScriptCall call,
    Map<String, Object?> arguments,
    ScriptCallNote? note,
    ScriptSessionText s,
    String text, {
    required bool runs,
  }) async {
    final shown = maskScriptTyped(s.pendingLine, text, typedSecrets);
    final hidden = shown.text != text;
    final gate = approvals;
    if (gate == null) return hidden;
    final name = s.host?.name ?? '';
    final verdict = await gate.allow(
        hostId: s.host?.id ?? '',
        hostName: name,
        hostAddress: s.host?.address ?? '',
        text: shown.text,
        checkText: shown.pending + shown.text,
        exact: (line: s.pendingLine + text, text: text),
        runs: runs,
        note: note);
    if (_ended) throw const ScriptCallError('closed', 'The run has ended.');
    if (verdict == ScriptAllow.notInPlan) {
      throw ScriptCallError('not_in_plan', '${call.signature}: the plan you approved sends nothing; nothing was typed.');
    }
    if (verdict == ScriptAllow.no) {
      throw ScriptCallError('refused', '${call.signature}: not allowed on $name; nothing was typed.');
    }
    // Closed, or its host taken out of the run's hosts, while it was asked about.
    await _stillOpen(call, arguments, note, s);
    return hidden;
  }

  /// Refuses (code limit) what would make the line a session is being typed longer than
  /// [kScriptLineMax]: the dangerous command check and a question read the whole line, never its end
  /// alone.
  void _lineFits(ScriptCall call, String pending, String text) {
    if (scriptLineAfter(pending.length, text) == null) {
      throw ScriptCallError('limit', '${call.signature}: ${scriptLineTooLong(pending.length, text)}');
    }
  }

  /// The prompt a saved password would be typed at in [s] now: refused (code not_at_prompt) where the
  /// line holds text sent and not entered yet, or where the session shows no prompt.
  String _promptFor(ScriptCall call, ScriptSessionText s) {
    if (s.pendingLine.isNotEmpty) {
      throw ScriptCallError('not_at_prompt', '${call.signature}: the line holds text that was sent and not entered '
          'yet, and a saved password is typed only on a line of its own; nothing was typed. Send its Enter first, '
          'then wait for the prompt.');
    }
    final prompt = s.promptLine;
    if (prompt.trim().isEmpty) {
      throw ScriptCallError('not_at_prompt', '${call.signature}: the session shows no prompt, and a saved password '
          'is typed only at one; nothing was typed. Wait for the prompt first (waitFor).');
    }
    return prompt;
  }

  /// Once a secret's typing into [s] at [prompt] is allowed (asked the first time each run types it
  /// at that prompt).
  Future<void> _allowedSecret(ScriptCall call, Map<String, Object?> arguments, ScriptCallNote? note,
      ScriptSessionText s, String name, String prompt) async {
    final gate = approvals;
    if (gate == null) return;
    final host = s.host?.name ?? '';
    final verdict = await gate.allowSecret(
        hostId: s.host?.id ?? '', hostName: host, hostAddress: s.host?.address ?? '', name: name, prompt: prompt, note: note);
    if (_ended) throw const ScriptCallError('closed', 'The run has ended.');
    if (verdict == ScriptAllow.notInPlan) {
      throw ScriptCallError('not_in_plan', '${call.signature}: the plan you approved sends nothing; nothing was typed.');
    }
    if (verdict == ScriptAllow.no) {
      throw ScriptCallError('refused', '${call.signature}: not allowed on $host; nothing was typed.');
    }
    await _stillOpen(call, arguments, note, s);
  }

  /// The run's record keeps no more of what is typed: nothing more is typed (code limit).
  void _roomInRecord(ScriptCall call, ScriptCallNote? note) {
    if (note?.recordFull ?? false) {
      throw ScriptCallError('limit', "${call.signature}: the run's record keeps $kScriptRecordSentKept characters "
          'of what is typed at most.');
    }
  }

  /// The sessions of every run open now (for tests).
  @visibleForTesting
  static int get openAcross => _across;
  static var _across = 0;

  @override
  void stop() {
    _ended = true;
    // A question waiting is answered No.
    approvals?.stop();
    for (final s in _sleeps.toList()) {
      if (!s.isCompleted) s.completeError(const ScriptCallError('closed', 'The run has ended.'));
    }
    // Abort any blocking wait/read/run on open sessions immediately, before runEnded() closes them.
    for (final s in _sessions.values.toList()) {
      s.abortWaits();
    }
  }

  @override
  Future<void> runEnded() async {
    stop();
    final all = _sessions.values.toList();
    _sessions.clear();
    await Future.wait([for (final s in all) s.close()]);
  }
}

/// How many lines a crt.* session's own screen keeps, those scrolled away included (it reads its rows
/// alone, so few).
const kScriptScreenKept = 1000;

/// What a terminal on screen shows when a script starts on its session: its size, the text of its rows
/// and its cursor's place (rows and columns from 1).
class ScriptScreen {
  const ScriptScreen(
      {required this.rows, required this.columns, required this.lines, required this.cursorRow, required this.cursorColumn});

  /// What [terminal] shows now.
  factory ScriptScreen.of(Terminal terminal) {
    final buffer = terminal.buffer;
    return ScriptScreen(
      rows: terminal.viewHeight,
      columns: terminal.viewWidth,
      lines: [for (var r = 0; r < terminal.viewHeight; r++) buffer.lines[buffer.scrollBack + r].getText()],
      cursorRow: buffer.cursorY + 1,
      cursorColumn: buffer.cursorX + 1,
    );
  }

  final int rows;
  final int columns;
  final List<String> lines;
  final int cursorRow;
  final int cursorColumn;
}

/// What one session printed, as plain text, and the waits on it. Its text is kept in pieces (one
/// for each piece of output, joined only when a call reads it), and a wait looks only at what
/// came after it last looked: a session that prints a lot costs as much as it prints.
class ScriptSessionText {
  ScriptSessionText({this.host, Set<String>? secrets, this.keepReturns = false, bool withScreen = false})
      : _screen = withScreen ? (Terminal(maxLines: kScriptScreenKept)..resize(80, 24)) : null,
        _secrets = secrets ?? const {},
        _kept = _Kept(secrets ?? const {}),
        _rawKept = _Kept(secrets ?? const {});

  /// Its line ends are kept as they came (a carriage return and a line feed), as the crt.* calls wait for
  /// them; otherwise each is one line feed.
  final bool keepReturns;

  /// The session's screen, for the crt.* calls that read it by row and column: what is printed drawn as
  /// a terminal draws it (nothing on it answers the host). Null for a zest.* session.
  final Terminal? _screen;

  /// The passwords the run typed (zest.secret), in any of its sessions.
  final Set<String> _secrets;

  /// A saved password was typed and the line it was typed on has not ended yet: nothing the session
  /// prints is kept until its line feed comes ([secretTyped]).
  var _echoHidden = false;

  /// Text printed and not kept yet, as it may be the start of a typed password (the rest of it still
  /// to come): kept, masked or as it is, once what follows tells.
  var _held = '';

  /// The host it is a session of.
  final ScriptHostInfo? host;

  ShellService? _shell;
  ByteConversionSink? _bytes;
  StreamSubscription<Uint8List>? _sub;
  StreamSubscription<bool>? _stateSub;

  ShellService get shell => _shell!;

  /// Starts keeping what [shell] prints (once: a second call changes nothing). Called before the
  /// shell connects where the connector can, so nothing it prints first is missed.
  void attach(ShellService shell) {
    if (_shell != null) return;
    _shell = shell;
    _bytes = utf8.decoder.startChunkedConversion(_Collect(_strip));
    _sub = shell.stdout.listen((chunk) => _bytes!.add(chunk), onDone: _closedByHost, onError: (_) => _closedByHost());
    _stateSub = shell.connectionState.listen((up) {
      if (!up) _closedByHost();
    });
  }

  final _Kept _kept;
  final _Kept _rawKept;

  /// Where waitFor and run look from (an offset in everything printed).
  var _mark = 0;
  var _rawMark = 0;
  var _closed = false;
  var _aborted = false;

  /// Optional live output listener (used by continuous `crt.Session.Log(true)`).
  void Function(String chunk)? onOutputChunk;

  /// The screen's size (24 rows of 80 where the session has none).
  int get screenRows => _screen?.viewHeight ?? 24;
  int get screenColumns => _screen?.viewWidth ?? 80;

  /// The screen has [rows] rows of [cols] columns from now on.
  void resizeScreen(int rows, int cols) {
    final screen = _screen;
    final r = rows.clamp(1, 500);
    final c = cols.clamp(1, 512);
    if (screen == null || screen.viewHeight == r && screen.viewWidth == c) return;
    screen.resize(c, r);
  }

  /// The screen starts as [seen]: what is on the screen of the terminal the session is of, with its
  /// cursor where it is there.
  void seedScreen(ScriptScreen seen) {
    final screen = _screen;
    if (screen == null) return;
    resizeScreen(seen.rows, seen.columns);
    screen
      ..write(seen.lines.take(screen.viewHeight).map((l) => l.replaceAll(_control, ' ')).join('\r\n'))
      ..write('\x1b[${seen.cursorRow};${seen.cursorColumn}H');
  }

  static final _control = RegExp(r'[\x00-\x1f\x7f-\x9f]');

  /// Whether the session is still open and not aborted.
  bool get isOpen => !_closed && !_aborted;

  /// Unblocks any active wait immediately (called on run Stop/timeout before close).
  void abortWaits() {
    _aborted = true;
    for (final w in _watching.toList()) {
      w.closed();
    }
  }

  /// Moves the wait mark to the current end of output (used when crt.Screen.Synchronous is false
  /// or crt.Screen.Clear() is called).
  void advanceMarkToEnd() {
    _mark = _end;
    _rawMark = _rawKept.end;
  }

  static String _asciiLower(String s) {
    final codes = s.codeUnits;
    var changed = false;
    final out = List<int>.filled(codes.length, 0);
    for (var i = 0; i < codes.length; i++) {
      final c = codes[i];
      if (c >= 0x41 && c <= 0x5A) {
        out[i] = c + 32;
        changed = true;
      } else {
        out[i] = c;
      }
    }
    return changed ? String.fromCharCodes(out) : s;
  }

  /// Waits for any string in [needles] (1-based index returned) in output after the mark.
  ///
  /// When [synchronous] is false, starts scanning from the current end of output rather than
  /// earlier buffered text. When [ignoreCase] is true, matches ASCII case-insensitively without
  /// shifting UTF-16 offsets. When [ignoreEscape] is false, scans raw terminal output preserving
  /// ANSI escape sequences. When [failOnDisconnect] is true, a closed session throws
  /// `ScriptCallError('__zest_session_lost', ...)` so the script terminates immediately.
  Future<Map<String, Object?>> waitForAny(
    List<String> needles, {
    Duration? timeout,
    bool ignoreCase = false,
    bool synchronous = true,
    bool ignoreEscape = true,
    bool failOnDisconnect = false,
  }) async {
    if (_aborted) throw const ScriptCallError('stopped', 'The run has stopped.');
    if (_busy) throw const ScriptCallError('busy', 'This session is waiting for something already.');
    if (needles.isEmpty) {
      if (_closed && failOnDisconnect) {
        throw const ScriptCallError('__zest_session_lost', 'The session disconnected.');
      }
      return {
        'matched': false,
        'index': 0,
        'match': '',
        'before': '',
        'text': '',
        'timedOut': false,
        'closed': _closed,
      };
    }
    _busy = true;
    try {
      final buf = ignoreEscape ? _kept : _rawKept;
      if (!synchronous) {
        if (ignoreEscape) {
          _mark = _end;
        } else {
          _rawMark = _rawKept.end;
        }
      }
      final startMark = max(ignoreEscape ? _mark : _rawMark, buf.base);
      final normalizedNeedles = [
        for (final n in needles) ignoreCase ? _asciiLower(n) : n,
      ];
      final deadline = timeout == null ? null : DateTime.now().add(timeout);

      // Helper to scan the range [startMark, buf.end) for the earliest match among needles.
      ({int index, int matchStart, int matchEnd, String rawText})? scan() {
        final raw = buf.range(startMark, buf.end);
        if (raw.isEmpty) return null;
        final haystack = ignoreCase ? _asciiLower(raw) : raw;
        int? bestEnd;
        int? bestStart;
        var bestIdx = 0;
        for (var i = 0; i < normalizedNeedles.length; i++) {
          final needle = normalizedNeedles[i];
          if (needle.isEmpty) continue;
          final pos = haystack.indexOf(needle);
          if (pos < 0) continue;
          final endPos = pos + needle.length;
          // Earliest ending match wins; tie breaks by lowest 1-based index (SecureCRT order).
          if (bestEnd == null || endPos < bestEnd || (endPos == bestEnd && (i + 1) < bestIdx)) {
            bestEnd = endPos;
            bestStart = pos;
            bestIdx = i + 1;
          }
        }
        if (bestEnd == null) return null;
        return (index: bestIdx, matchStart: bestStart!, matchEnd: bestEnd, rawText: raw);
      }

      for (;;) {
        if (_aborted) throw const ScriptCallError('stopped', 'The run has stopped.');
        final hit = scan();
        if (hit != null) {
          final before = hit.rawText.substring(0, hit.matchStart);
          final matchedText = hit.rawText.substring(hit.matchStart, hit.matchEnd);
          final fullText = hit.rawText.substring(0, hit.matchEnd);
          if (ignoreEscape) {
            _mark = max(_mark, startMark + hit.matchEnd);
            _rawMark = _rawKept.end;
          } else {
            _rawMark = max(_rawMark, startMark + hit.matchEnd);
            _mark = _end;
          }
          return {
            'matched': true,
            'index': hit.index,
            'match': matchedText,
            'before': before,
            'text': fullText,
            'timedOut': false,
            'closed': false,
          };
        }
        if (_closed) {
          if (failOnDisconnect) {
            throw const ScriptCallError('__zest_session_lost', 'The session disconnected.');
          }
          final raw = buf.range(startMark, buf.end);
          return {
            'matched': false,
            'index': 0,
            'match': '',
            'before': raw,
            'text': raw,
            'timedOut': false,
            'closed': true,
          };
        }
        if (deadline != null) {
          final left = deadline.difference(DateTime.now());
          if (left <= Duration.zero) {
            final raw = buf.range(startMark, buf.end);
            return {
              'matched': false,
              'index': 0,
              'match': '',
              'before': raw,
              'text': raw,
              'timedOut': true,
              'closed': false,
            };
          }
          final w = _Watch.any();
          _watching.add(w);
          try {
            await w.done.timeout(left, onTimeout: () {});
          } finally {
            _watching.remove(w);
          }
        } else {
          final w = _Watch.any();
          _watching.add(w);
          try {
            await w.done;
          } finally {
            _watching.remove(w);
          }
        }
      }
    } finally {
      _busy = false;
    }
  }

  /// Waits until cursor movement (new output) occurs up to [timeout].
  Future<bool> waitForCursor(Duration timeout, {bool failOnDisconnect = false}) async {
    if (_aborted) throw const ScriptCallError('stopped', 'The run has stopped.');
    if (_closed) {
      if (failOnDisconnect) {
        throw const ScriptCallError('__zest_session_lost', 'The session disconnected.');
      }
      return false;
    }
    final w = _Watch.any();
    _watching.add(w);
    final beforeEnd = _end;
    try {
      await w.done.timeout(timeout, onTimeout: () {});
    } finally {
      _watching.remove(w);
    }
    if (_aborted) throw const ScriptCallError('stopped', 'The run has stopped.');
    if (_closed && failOnDisconnect && _end == beforeEnd) {
      throw const ScriptCallError('__zest_session_lost', 'The session disconnected.');
    }
    return _end > beforeEnd;
  }

  /// The characters of the screen between two corners (from 1; a column 0 is the first), row after row
  /// with [lineEnds] after each but the last, or nothing between them. A cell with nothing in it is a
  /// space.
  String getScreenRect(int row1, int col1, int row2, int col2, {String lineEnds = ''}) {
    final screen = _screen;
    if (screen == null) return '';
    final r1 = row1.clamp(1, screenRows);
    final r2 = row2.clamp(r1, screenRows);
    final c1 = col1.clamp(1, screenColumns);
    final c2 = col2.clamp(c1, screenColumns);
    final buffer = screen.buffer;
    return [
      for (var r = r1; r <= r2; r++) buffer.lines[buffer.scrollBack + r - 1].getText(c1 - 1, c2).padRight(c2 - c1 + 1),
    ].join(lineEnds);
  }

  /// The row and the column of the screen's cursor (from 1).
  int get currentRow => (_screen?.buffer.cursorY ?? 0) + 1;
  int get currentColumn => (_screen?.buffer.cursorX ?? 0) + 1;

  /// What waits for text to come: each is given each new piece, with where it starts.
  final _watching = <_Watch>{};

  /// A wait or a run going on this session (the API layer does one at a time; a second is
  /// refused, never let to move the first one's place).
  var _busy = false;

  // The escape sequence being read across chunks, and how long it is so far.
  var _escape = _Escape.none;
  var _escapeLength = 0;
  var _lastWasReturn = false;

  /// A control sequence's parameters, as far as they are read (only so much as tells ?2004).
  final _csi = StringBuffer();

  /// The shell said it takes a bracketed paste (ESC [ ? 2004 h, as readline does at its prompt)
  /// and has not said otherwise since: run() types its line inside the paste's markers.
  var bracketedPaste = false;

  /// What send has typed into this session since its last Enter (the line the shell is being
  /// typed, as far as it can be known: what editing keys did to it is not), checked with what is
  /// typed next.
  var pendingLine = '';

  /// Called once, when the session closes.
  void Function()? onClosed;

  /// The end of the last write waiting or going on ([inWriteTurn]).
  Future<void> _writes = Future<void>.value();

  /// Runs [write] once every write before it on this session is over: what is typed into a session
  /// goes one at a time (SshScriptHost's send, run and saved password), each from reading what the
  /// line holds to its typing.
  Future<T> inWriteTurn<T>(Future<T> Function() write) async {
    final before = _writes;
    final mine = Completer<void>();
    _writes = mine.future;
    try {
      await before;
      return await write();
    } finally {
      mine.complete();
    }
  }

  int get _end => _kept.end;

  void _strip(String chunk) {
    final out = StringBuffer();
    // What the crt.* calls read with its escape sequences, and what their screen draws: without the line a
    // password was typed on.
    final raw = _screen == null ? null : StringBuffer();
    for (final rune in chunk.runes) {
      if (raw != null && !_echoHidden) raw.writeCharCode(rune);
      if (_escape != _Escape.none && ++_escapeLength > _kMaxEscape) {
        // An escape sequence that never ends (an OSC with no terminator) swallowed everything
        // after it: past this length it is taken to have ended.
        _escape = _Escape.none;
      }
      switch (_escape) {
        case _Escape.none:
          if (rune == 0x1b) {
            _escape = _Escape.start;
            _escapeLength = 0;
          } else if (_echoHidden) {
            // The line a saved password was typed on: nothing of it is kept, whatever pieces its echo
            // comes in, whatever stands between its characters, and however often a line editor draws
            // it again after a carriage return. Its line feed ends it (not the line feed of a line end
            // whose carriage return came before the password was typed).
            if (rune == 0x0a && !_lastWasReturn) {
              _echoHidden = false;
              if (keepReturns) out.writeCharCode(0x0d);
              out.writeCharCode(0x0a);
              raw?.write('\r\n');
            }
          } else if (rune == 0x0d) {
            out.writeCharCode(keepReturns ? 0x0d : 0x0a);
            _lastWasReturn = true;
            continue;
          } else if (rune == 0x0a) {
            if (keepReturns || !_lastWasReturn) out.writeCharCode(0x0a);
          } else if (rune == 0x09 || rune >= 0x20 && rune != 0x7f && !(rune >= 0x80 && rune < 0xa0)) {
            out.writeCharCode(rune);
          }
        case _Escape.start:
          _escape = switch (rune) {
            0x5b => _Escape.csi, // [
            0x5d || 0x50 || 0x5f || 0x5e || 0x58 => _Escape.string, // ] P _ ^ X: until BEL or ST
            0x28 || 0x29 || 0x2a || 0x2b || 0x23 || 0x25 => _Escape.oneMore, // charset, line size
            _ => _Escape.none,
          };
          _csi.clear();
        case _Escape.csi:
          if (rune >= 0x40 && rune <= 0x7e) {
            _escape = _Escape.none;
            if ((rune == 0x68 || rune == 0x6c) && _csi.toString() == '?2004') bracketedPaste = rune == 0x68;
          } else if (_csi.length < 16) {
            _csi.writeCharCode(rune);
          }
        case _Escape.string:
          if (rune == 0x07) {
            _escape = _Escape.none;
          } else if (rune == 0x1b) {
            _escape = _Escape.stringEsc;
          }
        case _Escape.stringEsc:
          _escape = rune == 0x5c ? _Escape.none : _Escape.string;
        case _Escape.oneMore:
          _escape = _Escape.none;
      }
      _lastWasReturn = false;
    }
    if (raw != null && raw.isNotEmpty) {
      final piece = _secrets.isEmpty ? raw.toString() : maskScriptSecrets(raw.toString(), _secrets);
      _rawKept.add(piece);
      _screen!.write(piece);
    }
    if (out.isEmpty) {
      for (final w in _watching.toList()) {
        w.seen('', _end);
      }
      return;
    }
    final piece = _secrets.isEmpty ? out.toString() : _masked(out.toString());
    if (piece.isNotEmpty) {
      _add(piece);
      onOutputChunk?.call(piece);
    }
  }

  /// Keeps [piece] and shows it to what waits: the one way text reaches a wait, a read or the
  /// record, so that none of them is given anything before its passwords are masked.
  void _add(String piece) {
    final at = _end;
    _kept.add(piece);
    if (_mark < _kept.base) _mark = _kept.base;
    for (final w in _watching.toList()) {
      w.seen(piece, at);
    }
    if (_typedNotes.isNotEmpty) {
      _typedNotes.removeWhere((t) {
        final over = t.seen(piece, at) != null;
        if (over) t.decide();
        return over;
      });
    }
  }

  /// [text] (after what is [_held]) with every password the run typed written as
  /// [kScriptSecretMask], whatever pieces it came in: an end of it that may be the start of one is
  /// held back until more text tells, never given as it is meanwhile. A wait is matched against
  /// this, so it cannot tell a right guess of a password's start from a wrong one.
  String _masked(String text) {
    final all = _held.isEmpty ? text : _held + text;
    _held = '';
    // The longest first: one that holds another is masked whole.
    final secrets = [
      for (final s in _secrets)
        if (s.isNotEmpty) s,
    ]..sort((a, b) => b.length.compareTo(a.length));
    if (secrets.isEmpty) return all;
    final firsts = {for (final s in secrets) s.codeUnitAt(0)};
    final out = StringBuffer();
    var from = 0;
    for (var i = 0; i < all.length; i++) {
      if (!firsts.contains(all.codeUnitAt(i))) continue;
      final left = all.length - i;
      String? whole;
      var unfinished = false;
      for (final s in secrets) {
        if (left < s.length) {
          if (s.startsWith(all.substring(i))) unfinished = true;
        } else if (whole == null && all.startsWith(s, i)) {
          whole = s;
        }
      }
      if (unfinished) {
        // (Before a shorter one that is whole here: the longer one's rest would show.)
        _held = all.substring(i);
        out.write(all.substring(from, i));
        return out.toString();
      }
      if (whole != null) {
        out
          ..write(all.substring(from, i))
          ..write(kScriptSecretMask);
        i += whole.length - 1;
        from = i + 1;
      }
    }
    out.write(all.substring(from));
    return out.toString();
  }

  /// A saved password is about to be typed into this session. From here to the next line feed the
  /// session prints, nothing is kept: the line a password is typed on is the one place it shows as
  /// typed, and its echo may come one character at a time, with control sequences between them, or
  /// drawn again by a line editor, which no search for the whole of it finds. A fixed mark stands
  /// there instead, put now, so that neither what it holds nor when it comes says anything.
  void secretTyped() {
    // (What was held as the start of one is not given as it came either.)
    _held = '';
    _echoHidden = true;
    _add(kScriptSecretMask);
  }

  /// What stands on the session's last line now (after its last line end): the prompt that what is
  /// typed next answers. Its last [kScriptPromptShown] characters where it is longer.
  String get promptLine {
    final text = _kept.range(max(_kept.base, _end - kScriptPromptShown), _end);
    return text.substring(text.lastIndexOf('\n') + 1);
  }

  // ── What the record keeps of what was typed ─────────────────────────────────────────────────

  /// What was typed and is not known yet to be safe to keep.
  final _typedNotes = <_Typed>[];

  /// [keys] are about to be typed (as typed: each line end an Enter) for the call [note] is of:
  /// the record keeps [keep] (the keys where null) once the shell has echoed every line of them
  /// back, as the command history keeps only what was echoed (CommandCapture: a password prompt
  /// echoes nothing), and never what looks like it carries a secret in its words
  /// (commandLooksSensitive). Of several lines, only those up to the first that did not come back
  /// as the very next line printed are kept (a password typed ahead, at a prompt the first line
  /// brought, never is). Until then the note's `sent` stays empty.
  void typed(String keys, ScriptCallNote? note, {String? keep}) {
    if (note == null) return;
    final kept = keep ?? keys.replaceAll('\r', '\n');
    if (commandLooksSensitive(kept)) {
      note.notKept = ScriptNotKept.looksSecret;
      return;
    }
    final lines = [
      for (final l in keys.split(RegExp(r'\r\n?|\n')))
        if (l.trim().isNotEmpty) l.trim(),
    ];
    if (lines.isEmpty) {
      // Only Enters (or nothing): there is nothing in it to keep out.
      note.keepSent(kept);
      return;
    }
    _typedNotes.add(_Typed(_end, lines, note, kept));
  }

  void _closedByHost() {
    if (_closed) return;
    _closed = true;
    for (final w in _watching.toList()) {
      w.closed();
    }
  }

  /// What was printed after where waits look from, and where that is (for the API layer, which
  /// matches a regular expression in the script's sandbox).
  Map<String, Object?> pendingFromMark() => _fromAt(max(_mark, _kept.base));

  /// What follows [from], [kScriptWaitTextMax] of it at most: `{at, text, closed}` (closed only where
  /// nothing is left after it).
  Map<String, Object?> _fromAt(int from) {
    final to = min(_end, from + kScriptWaitTextMax);
    return {'at': from, 'text': _kept.range(from, to), 'closed': _closed && to >= _end};
  }

  /// The text printed after [after] (an offset in everything printed), once there is some, or
  /// [timeout] went by, or the session closed: `{at, text, closed}`. Text let go of meanwhile is
  /// skipped ([at] is past [after] then). With no [after], what came after where waits look from.
  Future<Map<String, Object?>> next(int? after, Duration timeout) async {
    if (after == null) return pendingFromMark();
    if (_end <= after && !_closed && timeout > Duration.zero) {
      final w = _Watch.any();
      _watching.add(w);
      try {
        await w.done.timeout(timeout, onTimeout: () {});
      } finally {
        _watching.remove(w);
      }
    }
    return _fromAt(max(after, _kept.base));
  }

  /// Where waits look from moves to [to] (where the layer's regular expression matched), never
  /// back and never past what was printed.
  void take(int to) {
    _mark = max(_mark, min(to, _end));
  }

  /// Waits for [needle] in what came after the mark; on a match moves the mark to its end.
  Future<Map<String, Object?>> waitForText(String needle, Duration timeout, String where) async {
    if (_busy) throw ScriptCallError('busy', '$where: this session is waiting for something already.');
    _busy = true;
    try {
      final found = _Watch.find(needle);
      final from = max(_mark, _kept.base);
      found.seen(_kept.from(from), from);
      if (found.end == null) {
        if (_closed) throw ScriptCallError('closed', '$where: the session closed before it printed that.');
        _watching.add(found);
        try {
          await found.done.timeout(timeout, onTimeout: () {});
        } finally {
          _watching.remove(found);
        }
      }
      final end = found.end;
      if (end == null) {
        if (_closed) throw ScriptCallError('closed', '$where: the session closed before it printed that.');
        throw ScriptCallError('timeout', '$where: not seen in ${timeout.inMilliseconds} ms.');
      }
      final start = max(_mark, _kept.base);
      final text = _kept.range(start, end);
      _mark = max(_mark, end);
      return {'match': needle, 'groups': const <String>[], 'text': text};
    } finally {
      _busy = false;
    }
  }

  /// The last [lines] lines printed.
  String lastLines(int lines) {
    // From the end, as much as holds them: never all that is kept, for a few lines (review D7).
    var window = 4096;
    for (;;) {
      final from = max(_kept.base, _end - window);
      final text = _kept.range(from, _end);
      final all = text.split('\n');
      if (all.length > lines || from == _kept.base) return all.sublist(max(0, all.length - lines)).join('\n');
      window *= 4;
    }
  }

  /// Types [command] with a line the shell prints when it ends (its exit status in it), and
  /// waits for that line. The command is run by `eval`, in single quotes, so that nothing in it
  /// (a trailing `#`, `&` or `\`, a quote left open) can reach the marker's printf: a command that
  /// is no shell at all ends with the status 2. The line starts with a space (a shell whose
  /// history ignores such lines, HISTCONTROL with ignorespace, keeps it out), and its marker is
  /// short: `#`, a nonce of 8 and the status. [note] keeps the command (not the marker) as
  /// [typed] has it.
  Future<Map<String, Object?>> run(String command, Duration timeout, String where, {ScriptCallNote? note}) async {
    final refused = _notOneLine(command);
    if (refused != null) throw ScriptCallError('bad_argument', '$where: $refused');
    if (_busy) throw ScriptCallError('busy', '$where: this session is waiting for something already.');
    _busy = true;
    final nonce = List.generate(8, (_) => _random.nextInt(36).toRadixString(36)).join();
    final head = '\n#$nonce ';
    // Where the shell's echo of the line is (each time the nonce is printed: a shell that takes a
    // paste draws the line again, after a carriage return, before it runs it), and the marker's
    // start and its own line end: each kept by its place in everything printed, as the text comes
    // (the start of a long output may be let go of before its end).
    // (The nonce with what follows it in the line, which output that has only the nonce lacks.)
    final echo = _Watch.every('$nonce "\$?"');
    final marker = _Watch.find(head);
    final tail = _Watch.find('\n');
    try {
      // The line typed shows the format (%s), never the finished marker, so its echo cannot match.
      final quoted = command.replaceAll("'", r"'\''");
      final line = " eval '$quoted'; printf '\\n#%s %s\\n' $nonce \"\$?\"";
      final start = _end;
      _mark = start;
      _watching
        ..add(echo)
        ..add(marker);
      typed(CommandText.entered(line), note, keep: command);
      // Inside a bracketed paste where the shell takes one: its line editor then takes every byte
      // as text (a readline in the C locale reads a byte past ASCII as Meta and a key otherwise).
      // The line holds no control character (_notOneLine), so nothing in it can end the paste.
      pendingLine = '';
      shell.write(Uint8List.fromList(
          utf8.encode(bracketedPaste ? '\u001b[200~$line\u001b[201~\r' : CommandText.entered(line))));
      final deadline = DateTime.now().add(timeout);
      await _until(marker, deadline, where);
      final markerEnd = marker.end!;
      // Its status and its own line end, right after it (a line end before and after it, and
      // digits between: a marker the script could fake from the echo's nonce has neither).
      tail.seen(_kept.from(markerEnd), max(markerEnd, _kept.base));
      if (tail.end == null) {
        _watching.add(tail);
        await _until(tail, deadline, where);
      }
      final status = _kept.range(markerEnd, tail.end! - 1);
      final code = RegExp(r'^\d{1,3}$').hasMatch(status) ? int.parse(status) : null;
      if (code == null) throw ScriptCallError('failed', '$where: the shell printed no exit status.');
      final markerStart = markerEnd - head.length;
      // The output starts on the line after the last echo of the line (the last time it was
      // printed before the marker, found by its place as the text came); where the shell echoed
      // nothing, where it was typed.
      var outputStart = start;
      final ends = echo.ends!;
      final at = ends.lastIndexWhere((e) => e <= markerStart);
      if (at >= 0) outputStart = echo.lineEnds![at] ?? ends[at];
      var output = _kept.range(max(outputStart, _kept.base), markerStart);
      // A shell that redraws its line after Enter (bracketed paste ending) leaves empty lines first.
      while (output.startsWith('\n')) {
        output = output.substring(1);
      }
      // Its last line ends: dropped, as the shell's own command substitution drops them.
      while (output.endsWith('\n')) {
        output = output.substring(0, output.length - 1);
      }
      _mark = max(_mark, tail.end!);
      return {'output': output, 'exitCode': code};
    } finally {
      _watching
        ..remove(echo)
        ..remove(marker)
        ..remove(tail);
      _busy = false;
    }
  }

  /// Waits until [w] has seen what it waits for; the session closing or [deadline] passing first
  /// is an error.
  Future<void> _until(_Watch w, DateTime deadline, String where) async {
    while (w.end == null) {
      if (_closed) throw ScriptCallError('closed', '$where: the session closed before the command ended.');
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) throw ScriptCallError('timeout', '$where: the command did not end in time.');
      await w.done.timeout(left, onTimeout: () {});
    }
  }

  /// Stops listening to a session that is not the run's own (one on screen the run was started on): it
  /// goes on as it was, and nothing of the run reads it any more.
  Future<void> detach() async {
    abortWaits();
    _closed = true;
    onOutputChunk = null;
    for (final t in _typedNotes) {
      t
        ..last()
        ..decide();
    }
    _typedNotes.clear();
    await _sub?.cancel();
    await _stateSub?.cancel();
    try {
      _bytes?.close();
    } catch (_) {}
  }

  Future<void> close() async {
    // What was typed and not echoed back by now is decided: kept only where it was.
    for (final t in _typedNotes) {
      t
        ..last()
        ..decide();
    }
    _typedNotes.clear();
    final closed = onClosed;
    onClosed = null;
    closed?.call();
    _closedByHost();
    await _sub?.cancel();
    await _stateSub?.cancel();
    try {
      await _shell?.disconnect();
    } catch (_) {
      // Gone already.
    }
    try {
      _bytes?.close();
    } catch (_) {}
  }

  static final _random = Random.secure();
}

/// Why [command] is not one line run() may type, or null where it is: no line break, no control
/// character (Ctrl+U would erase what a question about it showed), no line or paragraph separator,
/// no space but the plain one, no invisible format character (as MCP's run_command has it).
String? _notOneLine(String command) {
  final space = RegExp(r'(?! )[\s\p{Z}]', unicode: true).firstMatch(command)?.group(0);
  if (space != null) {
    final code = space.runes.first.toRadixString(16).toUpperCase().padLeft(4, '0');
    return 'one line of shell with plain spaces (it has U+$code); send and waitFor take more.';
  }
  if (!CommandText.mayBeTyped(command)) return 'one line of shell, with no control character.';
  if (RegExp(r'\p{Cf}', unicode: true).hasMatch(command)) {
    return 'one line of shell, with no invisible format character (a direction mark, a zero-width one).';
  }
  return null;
}

/// Why [text] may not be sent in a run an AI app started, or null where it may: as MCP's
/// run_command has it, no tab (typed at a prompt it is completion: what runs is what the shell
/// completed), no space but the plain one, no line or paragraph separator, no invisible format
/// character. Its line ends, each an Enter, are send's to type; editing keys are asked about as in
/// any run (ScriptApprovals).
/// Shared AI-run hidden-character check reused by both [SshScriptHost] and [CrtScriptHost].
String? hiddenCharInScriptSend(String text) => _hiddenInSend(text);

String? _hiddenInSend(String text) {
  final space = RegExp(r'(?![ \r\n])[\s\p{Z}]', unicode: true).firstMatch(text)?.group(0);
  if (space != null) {
    final code = space.runes.first.toRadixString(16).toUpperCase().padLeft(4, '0');
    return 'a run an AI app started sends plain spaces and line ends only (this has U+$code).';
  }
  if (RegExp(r'\p{Cf}', unicode: true).hasMatch(text)) {
    return 'a run an AI app started sends no invisible format character (a direction mark, a zero-width one).';
  }
  return null;
}

/// The longest escape sequence read as one (an OSC or DCS that never ends is cut there).
const _kMaxEscape = 4096;

enum _Escape { none, start, csi, string, stringEsc, oneMore }

/// Keys typed whose echo is waited for, looked for as the output comes: the first line must come
/// back on the line it was typed on, after the point it was typed at (a prompt printed before it
/// is not its echo); each next one as the very next line printed after the one before (empty lines
/// aside). At the
/// first line that did not, the lines before it are kept and the rest is written as how long it
/// was (a password typed ahead, at a prompt the line before brought, never comes back as the next
/// line, and a later line that merely ends the same way is not its echo). A line is judged once it
/// is over (a line end printed after it), or when the session closes ([last]).
class _Typed {
  _Typed(this.at, this.lines, this.note, this.keep);

  /// Where they were typed, in everything printed.
  final int at;

  /// Their lines, each trimmed, the empty ones left out.
  final List<String> lines;
  final ScriptCallNote note;

  /// What the record keeps of them, once all came back.
  final String keep;

  /// How many of [lines] came back, in order.
  var _k = 0;

  /// The end of the line being read (only so much of it as its end can be judged by).
  final _line = StringBuffer();

  int get _need => lines[_k].length + 256;

  /// Looks at [piece], which starts at [start] in everything printed: true once it is known
  /// whether the lines came back (all of them, or up to one that did not), null while it is not.
  bool? seen(String piece, int start) {
    for (var i = max(0, at - start); i < piece.length; i++) {
      final c = piece.codeUnitAt(i);
      if (c != 0x0a) {
        _line.writeCharCode(c);
        if (_line.length > 2 * _need) {
          // Only the end of a long line is looked at.
          final end = _line.toString();
          _line
            ..clear()
            ..write(end.substring(end.length - _need));
        }
        continue;
      }
      final line = _line.toString().trimRight();
      _line.clear();
      // An empty line is nobody's echo, nor anything typed (bash prints one when it takes a line:
      // its bracketed paste turned off, and a carriage return).
      if (line.isEmpty) continue;
      // The very next line printed is this line's echo, or it has none.
      if (!line.endsWith(lines[_k]) || ++_k == lines.length) return true;
    }
    return null;
  }

  /// The session closes: the line not over yet counts, where it ends with the last line typed.
  void last() {
    if (_k == lines.length - 1 && _line.toString().trimRight().endsWith(lines[_k])) _k++;
  }

  /// Notes what came back.
  void decide() {
    if (_k == lines.length) {
      note.keepSent(keep);
      return;
    }
    note.notKept = ScriptNotKept.notEchoed;
    if (_k == 0) return;
    final rest = lines.sublist(_k).fold<int>(0, (n, l) => n + l.length);
    note.keepSent('${lines.sublist(0, _k).join('\n')}\n(not echoed: $rest characters)');
  }
}

/// What a session printed, kept in pieces: added to without copying what is there, joined when it
/// is read, and the oldest let go of past [kScriptSessionKept].
class _Kept {
  _Kept(this.secrets);

  /// The passwords the run typed (zest.secret). What a session prints after one was typed is masked
  /// before it is kept (ScriptSessionText._masked); this masks what was kept before then (text a host
  /// printed that a password typed later happens to be in), as it is read: each written as as many
  /// asterisks, so that offsets stay as they were.
  final Set<String> secrets;

  final _parts = <String>[];

  /// Where the first piece starts in everything printed, and how much is kept.
  var base = 0;
  var _length = 0;

  int get end => base + _length;

  void add(String piece) {
    _parts.add(piece);
    _length += piece.length;
    // Let go of in steps (a quarter of what is kept at a time), not for every piece: cutting the
    // start of a joined text copies it.
    if (_length <= kScriptSessionKept + (kScriptSessionKept >> 2)) {
      if (_parts.length > 512) _join();
      return;
    }
    while (_length > kScriptSessionKept) {
      final over = _length - kScriptSessionKept;
      final first = _parts.first;
      final dropped = min(over, first.length);
      if (first.length <= over) {
        _parts.removeAt(0);
      } else {
        _parts[0] = first.substring(over);
      }
      base += dropped;
      _length -= dropped;
    }
    if (_parts.length > 512) _join();
  }

  void _join() {
    final all = _parts.join();
    _parts
      ..clear()
      ..add(all);
  }

  /// What is kept from [from] (an offset in everything printed) on.
  String from(int from) => range(from, end);

  /// What is kept between [from] and [to] (offsets in everything printed), with [secrets] masked:
  /// read over a margin as long as the longest, so that a secret across [from] or [to] is masked too.
  String range(int from, int to) {
    if (secrets.isEmpty) return _range(from, to);
    final a = max(from, base);
    final b = min(to, end);
    if (b <= a) return '';
    final longest = secrets.fold<int>(0, (m, s) => max(m, s.length));
    final wa = max(a - longest + 1, base);
    final text = _range(wa, min(b + longest - 1, end));
    // Every place any of them is, found in the text as it was kept: masked one after the other, a
    // shorter one masked first broke up a longer one around it, whose rest then showed.
    final masked = List<bool>.filled(text.length, false);
    for (final s in secrets) {
      if (s.isEmpty) continue;
      for (var i = text.indexOf(s); i >= 0; i = text.indexOf(s, i + 1)) {
        masked.fillRange(i, i + s.length, true);
      }
    }
    final out = StringBuffer();
    final stop = a - wa + (b - a);
    var i = a - wa;
    while (i < stop) {
      var j = i;
      while (j < stop && masked[j] == masked[i]) {
        j++;
      }
      out.write(masked[i] ? '*' * (j - i) : text.substring(i, j));
      i = j;
    }
    return out.toString();
  }

  String _range(int from, int to) {
    final a = max(from, base) - base;
    final b = min(to, end) - base;
    if (b <= a) return '';
    // Only the pieces the range covers are copied (a wait that reads the newest text reads the
    // last piece or two, not all that is kept).
    final out = StringBuffer();
    var at = 0;
    for (final part in _parts) {
      final partEnd = at + part.length;
      if (partEnd > a && at < b) out.write(part.substring(max(a, at) - at, min(b, partEnd) - at));
      if (partEnd >= b) break;
      at = partEnd;
    }
    return out.toString();
  }
}

/// Something waited for in a session's text: new text at all ([_Watch.any]), or a piece of text
/// ([_Watch.find], searched as the text comes, Knuth, Morris and Pratt's way: in time as long as
/// the text, and never again over what it saw).
class _Watch {
  _Watch.any()
      : _needle = null,
        _fail = const [],
        ends = null,
        lineEnds = null;

  _Watch.find(String needle)
      : _needle = needle,
        _fail = _failure(needle),
        ends = null,
        lineEnds = null;

  /// Every match of [needle] (which holds no line end), never done: where each ends ([ends], the
  /// last [_kEveryKept]) and where the line it is on ends, once that is printed ([lineEnds]).
  _Watch.every(String needle)
      : _needle = needle,
        _fail = _failure(needle),
        ends = <int>[],
        lineEnds = <int?>[];

  final String? _needle;
  final List<int> _fail;

  /// Where each match ends, and the line it is on (just past its line end), for [_Watch.every].
  final List<int>? ends;
  final List<int?>? lineEnds;
  static const _kEveryKept = 16;
  var _matched = 0;
  var _done = Completer<void>();

  /// Where the first match ends, in everything printed, once seen.
  int? end;

  /// Completes when it has seen what it waits for, or the session closed (and again, for a wait
  /// that timed out and waits on, after the next of those).
  Future<void> get done {
    if (_done.isCompleted && end == null) _done = Completer<void>();
    return _done.future;
  }

  /// Looks at [piece], which starts at [at] in everything printed.
  void seen(String piece, int at) {
    if (end != null) return;
    final needle = _needle;
    if (needle == null) {
      if (piece.isNotEmpty && !_done.isCompleted) _done.complete();
      return;
    }
    final all = ends;
    final lines = lineEnds;
    for (var i = 0; i < piece.length; i++) {
      final c = piece.codeUnitAt(i);
      if (c == 0x0a && lines != null && lines.isNotEmpty && lines.last == null) lines.last = at + i + 1;
      while (_matched > 0 && needle.codeUnitAt(_matched) != c) {
        _matched = _fail[_matched - 1];
      }
      if (needle.codeUnitAt(_matched) == c) _matched++;
      if (_matched == needle.length) {
        if (all != null && lines != null) {
          all.add(at + i + 1);
          lines.add(null);
          if (all.length > _kEveryKept) {
            all.removeAt(0);
            lines.removeAt(0);
          }
          _matched = _fail[_matched - 1];
          continue;
        }
        end = at + i + 1;
        if (!_done.isCompleted) _done.complete();
        return;
      }
    }
  }

  void closed() {
    if (!_done.isCompleted) _done.complete();
  }

  static List<int> _failure(String needle) {
    final fail = List<int>.filled(needle.length, 0);
    var k = 0;
    for (var i = 1; i < needle.length; i++) {
      while (k > 0 && needle.codeUnitAt(i) != needle.codeUnitAt(k)) {
        k = fail[k - 1];
      }
      if (needle.codeUnitAt(i) == needle.codeUnitAt(k)) k++;
      fail[i] = k;
    }
    return fail;
  }
}

class _Collect implements Sink<String> {
  _Collect(this._onText);

  final void Function(String) _onText;

  @override
  void add(String data) => _onText(data);

  @override
  void close() {}
}
