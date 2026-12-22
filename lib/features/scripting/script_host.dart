import 'dart:async';
import 'dart:convert';

import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/scripting/host_scope.dart' show ScopedHostDirectory, hostOutOfScope;
import 'package:zestssh/features/scripting/crt_layer.dart' show crtSpecialKeyTyped, parseSecureCrtConnectSpec;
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

/// The saved host a `crt.Session.Connect` ([spec]) opens, or why it opens none: the same in a dry run as in
/// a run. The host is opened as it is saved, so a user, a port or a protocol in [spec] that is not the
/// saved host's is refused, never left out; and so is a name more than one saved host has.
Future<ScriptHostInfo> resolveCrtConnect(ScriptHostDirectory hosts, String spec) async {
  final parsed = parseSecureCrtConnectSpec(spec);
  if (parsed.isRefused) throw ScriptCallError('refused', parsed.refusedReason!);
  const where = 'crt.Session.Connect';
  final wanted = parsed.savedSessionName ?? parsed.host;
  if (wanted == null || wanted.trim().isEmpty) {
    throw const ScriptCallError('bad_argument', '$where: name a saved host, with /S "Host name" or /SSH2 and its address.');
  }
  final low = wanted.trim().toLowerCase();
  bool named(ScriptHostInfo h) =>
      h.id == wanted || h.name.toLowerCase() == low || parsed.savedSessionName == null && h.address.toLowerCase() == low;
  final within = (await hosts.list()).where(named).toList();
  // What is wrong with the name or the switches is said first, of a host the script may not use too.
  final found = within.isEmpty && hosts is ScopedHostDirectory ? (await hosts.keptOut()).where(named).toList() : within;
  if (found.isEmpty) throw ScriptCallError('unknown_host', '$where: no saved host is named "$wanted".');
  bool as(ScriptHostInfo h) =>
      (parsed.protocol == null || parsed.protocol == h.protocol) &&
      (parsed.port == null || parsed.port == h.port) &&
      (parsed.username == null || parsed.username == h.user);
  final fitting = found.where(as).toList();
  if (fitting.length > 1) {
    throw ScriptCallError('ambiguous_host', '$where: ${fitting.length} saved hosts are named "$wanted"; give each a name of '
        'its own.');
  }
  if (fitting.isEmpty) {
    final h = found.first;
    final asked = [
      if (parsed.protocol != null && parsed.protocol != h.protocol) 'by ${parsed.protocol}',
      if (parsed.username != null && parsed.username != h.user) 'as ${parsed.username}',
      if (parsed.port != null && parsed.port != h.port) 'on port ${parsed.port}',
    ].join(' ');
    throw ScriptCallError('refused', '$where: "$wanted" is not saved to be opened $asked. ZestSSH opens a host as it is '
        'saved; change the saved host, or the script.');
  }
  if (within.isEmpty) {
    throw ScriptCallError('out_of_scope', '$where: "$wanted" is not among the hosts this script may use.');
  }
  return fitting.single;
}

/// What stands for the answer of a `crt.Dialog.Prompt` in a dry run, where nobody is asked: what a plan shows
/// typed is typed so only where the person answers that. For a password it is the mask the run shows and
/// keeps in its place, so that a plan shows where it is typed.
String crtDryPromptAnswer({required bool isPassword, String defaultValue = ''}) =>
    isPassword ? kScriptSecretMask : (defaultValue.isEmpty ? '(what you type)' : defaultValue);

/// What stands where a password a run typed, or was given, was printed back or is shown: the same for every
/// password, so that it says nothing of one (not its length either).
const kScriptSecretMask = '********';

/// [text] with each of [secrets] in it written as [mask], the longest first: one that holds another is masked
/// whole.
String maskScriptSecrets(String text, Iterable<String> secrets, {String mask = kScriptSecretMask}) {
  if (text.isEmpty || secrets.isEmpty) return text;
  return maskScriptTyped('', text, secrets, mask: mask).text;
}

/// What is typed ([text]) after what the line holds already ([pending]), as it is shown, planned and recorded:
/// each of [secrets] in the two together written as [mask]. One typed in pieces, some of it in [pending] and the
/// rest in [text], is masked in both, so that they never show it side by side.
({String pending, String text}) maskScriptTyped(String pending, String text, Iterable<String> secrets,
    {String mask = kScriptSecretMask}) {
  final longestFirst = [
    for (final s in secrets)
      if (s.isNotEmpty) s,
  ]..sort((a, b) => b.length.compareTo(a.length));
  if (longestFirst.isEmpty) return (pending: pending, text: text);
  final line = pending + text;
  final before = StringBuffer();
  final typed = StringBuffer();
  var from = 0;
  void plain(int to) {
    final split = pending.length.clamp(from, to);
    before.write(line.substring(from, split));
    typed.write(line.substring(split, to));
  }

  // Where each is next, from where the last one masked ended: looked for again only once that is behind
  // (each looked for anew at every one masked made a text with a password on every line take time as its
  // square, on the app's own thread).
  final next = [for (final s in longestFirst) line.indexOf(s)];
  while (from < line.length) {
    var at = -1;
    var length = 0;
    for (var k = 0; k < longestFirst.length; k++) {
      var found = next[k];
      if (found >= 0 && found < from) found = next[k] = line.indexOf(longestFirst[k], from);
      if (found >= 0 && (at < 0 || found < at)) {
        at = found;
        length = longestFirst[k].length;
      }
    }
    if (at < 0) break;
    plain(at);
    if (at < pending.length) before.write(mask);
    if (at + length > pending.length) typed.write(mask);
    from = at + length;
  }
  plain(line.length);
  return (pending: '$before', text: '$typed');
}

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
  DryRunScriptHost(this.hosts, {this.attachedHost, this.attachedAllowed});

  final ScriptHostDirectory hosts;

  /// The host of the session on screen the script was started on, where it was, and whether the script may
  /// use it (its scope).
  final ScriptHostInfo? attachedHost;
  final Future<bool> Function()? attachedAllowed;

  /// The script asked the person something (crt.Dialog): what it does next can depend on the answer, which
  /// the dry run does not have.
  var asksPerson = false;

  /// The crt sessions whose screen was read, each listed once.
  final _screenRead = <String>{};

  /// What each crt session was sent since its last wait, and how its waits went, so that a loop on a
  /// device's prompts ends as it does with a device ([_waitAgain]).
  final _sentSince = <String, StringBuffer>{};
  final _waits = <String, ({String sent, int times})>{};

  /// How many times in a row the same wait came after the same text sent (0 the first time): a loop that
  /// pages (--More--, then a space) waits for the same words after the same space until the device is done.
  int _waitAgain(String session, String what) {
    final sent = '${_sentSince.remove(session) ?? ''}';
    final key = jsonEncode([session, what]);
    final before = _waits[key];
    final times = before != null && before.sent == sent ? before.times + 1 : 0;
    _waits[key] = (sent: sent, times: times);
    return times;
  }

  /// After this many times the same single wait does not find its text, once.
  static const _kWaitsFound = 4;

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
    if (session == 'dry_tab1' && attachedAllowed != null && !await attachedAllowed!()) {
      throw ScriptCallError(
          'out_of_scope', '${call.signature}: ${attachedHost?.name} is not among the hosts this script may use.');
    }
    // What the run refuses of a line, refused here too, before it is listed: the plan shows only
    // what a run may type.
    int? lineAfter;
    if (call.name == 'session.send' ||
        call.name == 'session.run' ||
        call.name == 'crt.screen.send' ||
        call.name == 'crt.screen.sendSpecial') {
      final text = call.name == 'crt.screen.sendSpecial'
          ? crtSpecialKeyTyped(arguments['name'] as String)
          : arguments[call.name == 'session.run' ? 'command' : 'text'] as String;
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
        final found = await resolveCrtConnect(hosts, arguments['spec'] as String);
        if (found.protocol != 'ssh') {
          throw ScriptCallError('not_supported', '${call.signature}: ${found.name} is a ${found.protocol} host; SSH only for now.');
        }
        final id = 'dry_crt_${_sessions.length + 1}';
        _sessions[id] = found;
        _hostIds[id] = found.id;
        step(on: found);
        return {
          'session': id,
          'hostname': found.name,
          'port': found.port,
          'username': found.user ?? '',
          'connected': true,
          'path': found.name,
        };
      case 'crt.session.disconnect' when session == 'dry_tab1':
        throw ScriptCallError('refused', crtNotOurs(call));
      case 'crt.session.disconnect' || 'crt.screen.clear' || 'crt.quit' || 'crt.sleep' || 'crt.clipboard.set':
        step();
        return null;
      case 'crt.session.info':
        return {
          'connected': true,
          'hostname': host?.name ?? '',
          'port': host?.port ?? 22,
          'username': host?.user ?? '',
          'logging': false,
          'logFileName': '',
          'path': host?.name ?? '',
          'remoteAddress': host?.address ?? '',
        };
      case 'crt.screen.send' || 'crt.screen.sendSpecial':
        step(on: host);
        _pending[session!] = lineAfter!;
        (_sentSince[session] ??= StringBuffer()).write(arguments['text'] ?? arguments['name']);
        return null;
      case 'crt.screen.waitForString':
        step(on: host);
        final missed = _missedNow(session!, arguments, '${arguments['text']}');
        return {'matched': !missed, 'timedOut': missed};
      case 'crt.screen.waitForStrings':
        step(on: host);
        final index = _indexNow(session!, arguments);
        return {'index': index, 'match': '', 'timedOut': index == 0};
      case 'crt.screen.readString':
        step(on: host);
        final index = _indexNow(session!, arguments);
        return {'text': '', 'matchIndex': index, 'timedOut': index == 0};
      case 'crt.screen.waitForCursor':
        return true;
      case 'crt.screen.get':
        if (_screenRead.add(session!)) step(on: host);
        return '';
      case 'crt.dialog.prompt':
        asksPerson = true;
        return crtDryPromptAnswer(
            isPassword: (arguments['isPassword'] as bool?) ?? false, defaultValue: (arguments['defaultValue'] as String?) ?? '');
      case 'crt.dialog.fileOpenDialog':
        throw ScriptCallError('not_supported', '${call.signature}: scripts are given no files yet.');
      case 'crt.clipboard.get' || 'crt.session.setLogFileName':
        return '';
      case 'crt.screen.info':
        if (_screenRead.add(session!)) step(on: host);
        return {'rows': 24, 'columns': 80, 'currentRow': 1, 'currentColumn': 1};
      case 'crt.dialog.messageBox':
        final buttons = (arguments['buttons'] as int?) ?? 0;
        final refused = crtMessageBoxRefused(buttons);
        if (refused != null) throw ScriptCallError('not_supported', '${call.signature}: $refused');
        asksPerson = true;
        return crtDryButton(buttons);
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

  /// Which of the strings of [arguments] a wait finds: the first, and the next each time a loop comes back
  /// with the same wait after the same text sent.
  int _indexNow(String session, Map<String, Object?> arguments) {
    final decoded = jsonDecode(arguments['patternsJson'] as String);
    final count = decoded is List ? decoded.length : 1;
    if (count <= 1) return _missedNow(session, arguments, '${arguments['patternsJson']}') ? 0 : 1;
    return _waitAgain(session, '${arguments['patternsJson']}') % count + 1;
  }

  /// Whether a wait with a timeout for the same text, after the same text sent, comes to nothing this time.
  bool _missedNow(String session, Map<String, Object?> arguments, String what) {
    final times = _waitAgain(session, what);
    return ((arguments['timeoutMs'] as int?) ?? 0) > 0 && times > 0 && times % _kWaitsFound == 0;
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

/// Why a script may not close the session on screen it was started on.
String crtNotOurs(ScriptCall call) => '${call.signature}: this session was open before the script started, so the script '
    'may not close it.';

/// How many buttons each number of a `crt.Dialog.MessageBox`'s low digit puts up, from 0 (OK) to 5 (Retry and
/// Cancel).
const _kCrtButtonCounts = [1, 2, 3, 3, 2, 2];

/// Which of a `crt.Dialog.MessageBox`'s buttons Enter answers, from 0: the first, or the one 256 or 512 asks for.
int crtDefaultButton(int buttons) => (buttons >> 8) & 0xf;

/// Why a `crt.Dialog.MessageBox` of [buttons] cannot be shown as it asks to be, or null where it can: buttons
/// there are none of, an icon there is none of, Enter on a button it does not have, or anything else asked for.
/// It is refused, never shown as another box than the script asked for.
String? crtMessageBoxRefused(int buttons) {
  final kind = buttons & 0xf;
  if (buttons < 0 || kind >= _kCrtButtonCounts.length) return 'there are no buttons for the number $buttons.';
  if ((buttons & 0xf0) > 0x40) {
    return 'there is no icon for the number $buttons (16, 32, 48 and 64 are the icons).';
  }
  if (buttons > 0xfff) {
    return 'the number $buttons asks for more than buttons, an icon and a default button, which is not supported.';
  }
  final byDefault = crtDefaultButton(buttons);
  final count = _kCrtButtonCounts[kind];
  if (byDefault >= count) {
    return 'the number $buttons makes button ${byDefault + 1} the default, and the box has $count.';
  }
  return null;
}

/// The button a dry run takes of a `crt.Dialog.MessageBox` of [buttons], where nobody is asked: the one that goes
/// on (OK, Yes, Ignore), and Cancel where the other is Retry, which would ask again for ever.
int crtDryButton(int buttons) => switch (buttons & 0xf) { 2 => 5, 3 || 4 => 6, 5 => 2, _ => 1 };

/// The most steps a dry run lists.
const kDryRunSteps = 10000;

/// The most of one text a dry run's step keeps, and of all of them.
const kDryRunStepKept = 4096;
const kDryRunKept = 4 << 20;

/// The longest a dry run's sleeps wait, together (its whole run has [kScriptDryRunTimeout]).
const kDryRunSleepBudget = Duration(seconds: 10);
