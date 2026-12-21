import 'dart:async';
import 'dart:convert';

import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/scripting/host_scope.dart' show hostOutOfScope;
import 'package:zestssh/features/scripting/crt_layer.dart' show parseSecureCrtConnectSpec;
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/utils/command_text.dart';

/// What answers a script's calls (5.0, step 1). The runner (script_runner.dart) checks each call
/// against the table (script_api.dart) and hands it here; three hosts answer: [FakeScriptHost]
/// (tests), [DryRunScriptHost] (opens nothing, sends nothing, lists what would have been done)
/// and SshScriptHost (ssh_script_host.dart: real SSH sessions, headless). None is wired to the
/// terminals on screen or to any page yet.
abstract interface class ScriptHost {
  /// Answers [call] with [arguments] as checkScriptArguments gave them. What it returns goes back
  /// to the script as JSON; a [ScriptCallError] rejects the script's promise with its code and
  /// message. Any other error is said as "the call failed" and its type, never its text. [note]
  /// is the call's entry in the run's record (script_record.dart), where the run keeps one: the
  /// host fills in what only it knows (the host the call was for, what it typed).
  Future<Object?> call(ScriptCall call, Map<String, Object?> arguments, [ScriptCallNote? note]);

  /// The run is being stopped (Stop, or its time is up): from now on nothing more is done for it,
  /// not even what a call already being answered would have done next. Said at once, before the
  /// engine's end comes ([runEnded]).
  void stop();

  /// The run ended, however it ended (finished, failed, stopped, out of time): let go of all it
  /// opened. Calls still waiting are abandoned.
  Future<void> runEnded();
}

/// Optional interface implemented by hosts (such as `CrtScriptHost`) that collect secrets during
/// a run and must mask them from all script output, errors, and saved run records.
abstract interface class ScriptRedactingHost {
  String redactText(String text);
}

/// A host as a script sees it: what the MCP server's list_hosts gives, never a password, a key, a
/// passphrase, a note, a start-up command or an environment value.
class ScriptHostInfo {
  const ScriptHostInfo({
    required this.id,
    required this.name,
    required this.address,
    required this.port,
    required this.protocol,
    this.user,
    this.group,
    this.groupId,
    this.tags = const [],
  });

  final String id;
  final String name;
  final String address;
  final int port;
  final String protocol;
  final String? user;
  final String? group;

  /// Its group's id, for a scope of groups (HostScope); not in what a script reads.
  final String? groupId;
  final List<String> tags;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'address': address,
        'port': port,
        'user': user,
        'protocol': protocol,
        'group': group,
        'tags': tags,
      };

  /// Whether [query] (lower case) is in its name, address, group or tags.
  bool matches(String query) => [name, address, group ?? '', ...tags].join(' ').toLowerCase().contains(query);
}

/// Where the hosts a script may use come from.
abstract interface class ScriptHostDirectory {
  Future<List<ScriptHostInfo>> list();
}

/// The person's own hosts (Personal, the Tree's database), read as the MCP server reads them
/// (McpTools._listHosts): a team's hosts are not offered, as MCP has it, until their rules come.
class TreeScriptHosts implements ScriptHostDirectory {
  TreeScriptHosts(this.db);

  final AppDatabase db;

  @override
  Future<List<ScriptHostInfo>> list() async {
    final hosts = await db.connectionsDao.watchAllWithDetails().first;
    final tags = await db.connectionTagsDao.getAllAssignments();
    return [
      for (final h in hosts)
        ScriptHostInfo(
          id: h.connection.id,
          name: h.connection.label,
          address: h.connection.host,
          port: h.connection.port,
          protocol: h.connection.protocol,
          user: h.signInUser,
          group: h.group?.name,
          groupId: h.connection.groupId,
          tags: tags[h.connection.id] ?? const [],
        ),
    ];
  }
}

/// The hosts.list call over a [ScriptHostDirectory], for every host that has one.
Future<List<Map<String, Object?>>> listScriptHosts(ScriptHostDirectory hosts, Map<String, Object?> arguments) async {
  final query = (arguments['query'] as String?)?.trim().toLowerCase();
  return [
    for (final h in await hosts.list())
      if (query == null || query.isEmpty || h.matches(query)) h.toJson(),
  ];
}

/// A host of scripted answers, for tests: [answers] by call name (a call with none fails with
/// not_supported); it keeps every call it was given, in order.
class FakeScriptHost implements ScriptHost {
  FakeScriptHost([Map<String, FutureOr<Object?> Function(Map<String, Object?> arguments)>? answers])
      : answers = answers ?? {};

  final Map<String, FutureOr<Object?> Function(Map<String, Object?> arguments)> answers;

  /// (call name, arguments), in the order they came.
  final calls = <(String, Map<String, Object?>)>[];
  var ended = 0;
  var stopped = 0;

  @override
  Future<Object?> call(ScriptCall call, Map<String, Object?> arguments, [ScriptCallNote? note]) async {
    calls.add((call.name, arguments));
    final answer = answers[call.name];
    if (answer == null) throw ScriptCallError('not_supported', '${call.signature}: this host does not answer it.');
    return answer(arguments);
  }

  @override
  void stop() => stopped++;

  @override
  Future<void> runEnded() async => ended++;
}

/// The longest line a script types: what it sends between two Enters, and a run's command with what
/// its line held before. A send or a run that would make a longer one is refused (code limit), in a
/// dry run as in a run: the dangerous command check and every question read a line whole, and the
/// plan composes the same lines the run types.
const kScriptLineMax = kScriptTypedMax;

final _lineEndTyped = RegExp(r'[\r\n]');

/// How many characters a session's line holds once [text] is typed after the [pending] it held (0
/// where the text ends with an Enter), or null where a line would be longer than [kScriptLineMax].
int? scriptLineAfter(int pending, String text) {
  final first = text.indexOf(_lineEndTyped);
  if (pending + (first < 0 ? text.length : first) > kScriptLineMax) return null;
  if (first < 0) return pending + text.length;
  return text.length - text.lastIndexOf(_lineEndTyped) - 1;
}

/// Why [text] cannot be typed after the [pending] characters a line holds ([scriptLineAfter] gave
/// null), as a script's author reads it.
String scriptLineTooLong(int pending, String text) {
  final first = text.indexOf(_lineEndTyped);
  final length = pending + (first < 0 ? text.length : first);
  return 'the line would be $length characters long, with the $pending sent before on it and not entered yet; a '
      'line may be $kScriptLineMax at most. Send its Enter first.';
}

/// A host as a plan and a question show it: its name with its address, so that two hosts of one
/// name read as two.
String scriptHostShown(String name, String address) =>
    address.isEmpty || address == name ? name : (name.isEmpty ? address : '$name ($address)');

/// One thing a dry run would have done.
class DryRunStep {
  const DryRunStep(this.call, {this.hostId, this.hostName, this.hostAddress, this.detail = const {}});

  /// The call's name in the table (session.run, sleep...).
  final String call;

  /// The host it was for, where it was for one.
  final String? hostId;
  final String? hostName;
  final String? hostAddress;

  /// Its arguments (without the session's id): the text that would have been typed, the command,
  /// what would have been waited for.
  final Map<String, Object?> detail;

  Map<String, Object?> toJson() => {
        'call': call,
        if (hostId != null) 'host_id': hostId,
        if (hostName != null) 'host_name': hostName,
        if (detail.isNotEmpty) 'detail': detail,
      };

  @override
  String toString() => jsonEncode(toJson());
}

/// The dry run: opens nothing and sends nothing, and keeps the list of what the script would have
/// done, in order, with the host each step was for ([steps]). It reads the host list (that
/// changes nothing) and answers every other call with a stand-in that looks as a real answer does:
/// a session that is not one, waits that find what they wait for at once, commands that print
/// nothing and end with 0, sleeps that wait (up to [kDryRunSleepBudget] in all). A script that
/// branches on what a server prints can take another path in a dry run than in a real one: the
/// real run is held to the plan, and asks about what the plan did not show. It lists
/// [kDryRunSteps] steps and [kDryRunKept] characters of them at most: a call past them is refused
/// with code limit.
class DryRunScriptHost implements ScriptHost {
  DryRunScriptHost(this.hosts, {this.attachedHost});

  final ScriptHostDirectory hosts;
  final ScriptHostInfo? attachedHost;
  final steps = <DryRunStep>[];
  final _sessions = <String, ScriptHostInfo?>{};
  final _hostIds = <String, String>{};

  /// How many characters each session's line holds, sent and not entered yet (as the run keeps it:
  /// SshScriptHost's pendingLine).
  final _pending = <String, int>{};

  /// How much text the steps hold (against [kDryRunKept]), and how long its sleeps have waited
  /// (against [kDryRunSleepBudget]).
  var _kept = 0;
  var _slept = Duration.zero;
  final _sleeps = <Completer<void>>{};

  @override
  Future<Object?> call(ScriptCall call, Map<String, Object?> arguments, [ScriptCallNote? note]) async {
    if (steps.length >= kDryRunSteps) {
      throw ScriptCallError('limit', '${call.signature}: a dry run lists $kDryRunSteps steps at most.');
    }
    final session = arguments['session'] as String?;
    final host = session == null ? null : _sessions[session];
    if (session != null && !_sessions.containsKey(session)) {
      throw ScriptCallError('unknown_session', '${call.signature}: no such session.');
    }
    // What the run refuses of a line, refused here too, before it is listed: the plan shows only
    // what a run may type.
    int? lineAfter;
    if (call.name == 'session.send' || call.name == 'session.run') {
      final text = arguments[call.name == 'session.run' ? 'command' : 'text'] as String;
      final pending = _pending[session] ?? 0;
      lineAfter = scriptLineAfter(pending, text);
      if (lineAfter == null) {
        throw ScriptCallError('limit', '${call.signature}: ${scriptLineTooLong(pending, text)}');
      }
    } else if (call.name == 'session.sendSecret' && (_pending[session] ?? 0) > 0) {
      throw ScriptCallError('not_at_prompt', '${call.signature}: the line holds text that was sent and not entered '
          'yet, and a saved password is typed only on a line of its own; nothing was typed. Send its Enter first, '
          'then wait for the prompt.');
    }
    // Each step keeps [kDryRunStepKept] characters of a text at most (cut, and said cut), and all
    // of them [kDryRunKept].
    var size = 0;
    final detail = <String, Object?>{};
    for (final MapEntry(:key, :value) in arguments.entries) {
      if (key == 'session') continue;
      var kept = value is ScriptPattern ? value.shown : value;
      if (kept is String && kept.length > kDryRunStepKept) kept = '${kept.substring(0, kDryRunStepKept)} [cut]';
      if (kept is String) size += kept.length;
      detail[key] = kept;
    }
    if (_kept + size > kDryRunKept) {
      throw ScriptCallError('limit', '${call.signature}: a dry run keeps $kDryRunKept characters of steps at most.');
    }
    _kept += size;
    void step({ScriptHostInfo? on}) => steps.add(DryRunStep(call.name,
        hostId: on?.id ?? (session == null ? null : _hostIds[session]),
        hostName: on?.name,
        hostAddress: on?.address,
        detail: detail));
    // Each answer is as a real session's would look: nothing in it says that this is a dry run
    // (a script that could tell would show a plan and then do something else, which the run, held
    // to its plan, asks about all the same).
    switch (call.name) {
      case 'hosts.list':
        step();
        return listScriptHosts(hosts, arguments);
      case 'session.open':
        final id = arguments['hostId'] as String;
        final found = (await hosts.list()).where((h) => h.id == id).firstOrNull;
        if (found == null) {
          if (await hostOutOfScope(hosts, id)) {
            throw ScriptCallError('out_of_scope', '${call.signature}: that host is not among the hosts this run may use.');
          }
          throw ScriptCallError('unknown_host', '${call.signature}: no host has that id.');
        }
        final sessionId = 's${_sessions.length + 1}';
        _sessions[sessionId] = found;
        _hostIds[sessionId] = found.id;
        step(on: found);
        return {
          'session': sessionId,
          'host': {'id': found.id, 'name': found.name},
        };
      case 'session.send':
        step(on: host);
        _pending[session!] = lineAfter!;
        return {'sent': utf8.encode(CommandText.typed(arguments['text'] as String)).length};
      case 'session.sendSecret':
        // Listed by its name; answered as the real host answers (no length).
        step(on: host);
        return {'typed': true};
      case 'session.waitFor':
        step(on: host);
        // Text is "found"; a regular expression matches nothing it could know, with nothing before.
        final text = (arguments['pattern'] as ScriptPattern).text ?? '';
        return {'match': text, 'groups': <String>[], 'text': text};
      // The layer's own calls for a regular expression's wait: a dry run's wait matched at once
      // (above), so they are not made; answered as a session that has printed nothing more.
      case 'session.next':
        return {'at': 0, 'text': '', 'closed': false};
      case 'session.take':
        return null;
      case 'session.read':
        step(on: host);
        return '';
      case 'session.run':
        step(on: host);
        // (A run types its Enter.)
        _pending[session!] = 0;
        return {'output': '', 'exitCode': 0};
      case 'session.close':
        step(on: host);
        return null;
      case 'sleep':
        step();
        // It waits, as a real one does (the script's clock moves), as long as the dry run's own
        // time allows: past [kDryRunSleepBudget] in all, at once.
        final wait = Duration(milliseconds: arguments['ms'] as int);
        final left = kDryRunSleepBudget - _slept;
        final now = wait < left ? wait : left;
        if (now > Duration.zero) {
          _slept += now;
          final slept = Completer<void>();
          _sleeps.add(slept);
          final timer = Timer(now, () {
            if (!slept.isCompleted) slept.complete();
          });
          try {
            await slept.future;
          } finally {
            timer.cancel();
            _sleeps.remove(slept);
          }
        }
        return null;
      case 'log' || 'fail':
        step();
        return null;
      // SecureCRT crt.* and scoped fso.* dry-run stand-ins (never touch network or disk).
      case 'crt.init':
        final initialHost = attachedHost;
        if (initialHost != null) {
          _sessions.putIfAbsent('dry_tab1', () => initialHost);
          _hostIds.putIfAbsent('dry_tab1', () => initialHost.id);
          return {'session': 'dry_tab1', 'arguments': const <String>[], 'scriptFullName': '', 'version': '6.0.0 (ZestSSH)'};
        }
        return {'session': '', 'arguments': const <String>[], 'scriptFullName': '', 'version': '6.0.0 (ZestSSH)'};
      case 'crt.session.connect':
        final rawSpec = '${arguments['spec'] ?? ''}'.trim();
        final parsed = parseSecureCrtConnectSpec(rawSpec);
        final target = (parsed.savedSessionName ?? parsed.host ?? '').trim().toLowerCase();
        final all = await hosts.list();
        ScriptHostInfo? found;
        if (target.isNotEmpty) {
          for (final h in all) {
            if (h.id.toLowerCase() == target ||
                h.name.toLowerCase() == target ||
                h.address.toLowerCase() == target) {
              found = h;
              break;
            }
          }
          if (found == null && await hostOutOfScope(hosts, target)) {
            throw ScriptCallError(
              'out_of_scope',
              '${call.signature}: that host is not among the hosts this run may use.',
            );
          }
        }
        final id = 'dry_crt_${_sessions.length + 1}';
        _sessions[id] = found;
        if (found != null) {
          _hostIds[id] = found.id;
        }
        step(on: found);
        return {
          'session': id,
          'hostname': found?.address ?? parsed.host ?? 'dry-host',
          'port': found?.port ?? parsed.port ?? 22,
          'username': found?.user ?? parsed.username ?? '',
          'connected': true,
          'path': found?.name ?? parsed.savedSessionName ?? '',
        };
      case 'crt.session.disconnect' || 'crt.screen.clear' || 'crt.quit' || 'crt.sleep' || 'crt.clipboard.set':
        step();
        return null;
      case 'crt.session.info':
        return {'connected': true, 'hostname': '', 'port': 22, 'username': '', 'logging': false, 'logFileName': '', 'path': '', 'remoteAddress': ''};
      case 'crt.screen.send' || 'crt.screen.sendSpecial':
        step(on: host);
        return null;
      case 'crt.screen.waitForString':
        step(on: host);
        return {'matched': true, 'timedOut': false};
      case 'crt.screen.waitForStrings':
        step(on: host);
        return {'index': 1, 'match': '', 'timedOut': false};
      case 'crt.screen.readString':
        step(on: host);
        return {'text': '', 'matchIndex': 1, 'timedOut': false};
      case 'crt.screen.waitForCursor':
        return true;
      case 'crt.screen.get' || 'crt.clipboard.get' || 'crt.dialog.prompt' || 'crt.dialog.fileOpenDialog' || 'crt.session.setLogFileName':
        return '';
      case 'crt.screen.info':
        return {'rows': 24, 'columns': 80, 'currentRow': 1, 'currentColumn': 1};
      case 'crt.dialog.messageBox':
        return 1;
      case 'crt.session.log':
        return true;
      case 'fso.readText':
        return '';
      case 'fso.writeText':
        return 0;
      case 'fso.fileExists' || 'fso.folderExists':
        return false;
      case 'fso.createFolder' || 'fso.deleteFile':
        return null;
      case 'fso.listDirectory':
        return const <String>[];
    }
    throw ScriptCallError('not_supported', '${call.signature}: not in this step.');
  }

  @override
  void stop() {
    for (final s in _sleeps.toList()) {
      if (!s.isCompleted) s.complete();
    }
  }

  @override
  Future<void> runEnded() async => stop();
}

/// The most steps a dry run lists.
const kDryRunSteps = 10000;

/// The most of one text a dry run's step keeps, and of all of them.
const kDryRunStepKept = 4096;
const kDryRunKept = 4 << 20;

/// The longest a dry run's sleeps wait, together (its whole run has [kScriptDryRunTimeout]).
const kDryRunSleepBudget = Duration(seconds: 10);
