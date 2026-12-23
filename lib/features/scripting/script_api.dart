import 'dart:convert';

import 'package:zestssh/utils/type_name.dart';

/// ZestSSH's scripting API (5.0, step 1): every call a script can make, in ONE table.
///
/// The JavaScript a script sees ([scriptApiLayer]: `zest.hosts.list(...)`, a session's
/// `send`/`waitFor`/...), the plain-text reference (tool/scripting/api-reference.md, written by
/// test/features/scripting/script_api_reference_test.dart from [scriptApiReference]) and, later,
/// the MCP server's tools and the automation API all come from [kScriptApi]: the surface is this
/// table and nothing else. A script reaches the app only through the engine's one bridge
/// function (packages/zest_native/rust/src/script), which the layer below wraps; the runner
/// (script_runner.dart) checks every call against this table before a host sees it.
///
/// Nothing here is reachable in the app yet: no page, menu, setting or string uses it.

/// The kind of a parameter's value.
enum ScriptParamType {
  /// Text (a JavaScript string).
  string,

  /// A whole number (a JavaScript number with no fraction).
  integer,

  /// Text to find as it is, or a regular expression (a JavaScript RegExp): the layer sends
  /// `{"text": ...}` or `{"regex": source, "flags": flags}`.
  pattern,

  /// A boolean (true or false).
  boolean,
}

/// One parameter of a call.
class ScriptParam {
  const ScriptParam(
    this.name,
    this.type,
    this.about, {
    this.required = true,
    this.positional = true,
    this.min,
    this.max,
    this.maxLength,
    this.tsType,
    this.oneOf,
  });

  final String name;
  final ScriptParamType type;

  /// Its type in zest.d.ts where [type] does not say it all (send's text, which may be a secret).
  final String? tsType;

  /// The only values it may have, where it has a closed set (JSON Schema's enum).
  final List<String>? oneOf;

  /// Its type in zest.d.ts ([scriptApiDeclarations]).
  String get typeScript =>
      tsType ??
      switch (type) {
        ScriptParamType.string => oneOf == null ? 'string' : oneOf!.map((v) => "'$v'").join(' | '),
        ScriptParamType.integer => 'number',
        ScriptParamType.pattern => 'string | RegExp',
        ScriptParamType.boolean => 'boolean',
      };

  /// One sentence on what it is.
  final String about;
  final bool required;

  /// Passed in order (`f(a, b)`); otherwise in the options object, the call's last argument
  /// (`f(a, {timeoutMs: 5000})`).
  final bool positional;

  /// For an integer: its least and greatest value.
  final int? min;
  final int? max;

  /// For text: its greatest length, in characters.
  final int? maxLength;

  /// It as JSON Schema writes it (an MCP tool's inputSchema): its kind, its bounds and [about].
  Map<String, Object?> get jsonSchema => {
        'type': switch (type) {
          ScriptParamType.integer => 'integer',
          ScriptParamType.boolean => 'boolean',
          ScriptParamType.string || ScriptParamType.pattern => 'string',
        },
        'minimum': ?min,
        'maximum': ?max,
        'maxLength': ?maxLength,
        'enum': ?oneOf,
        'description': about,
      };
}

/// Where a call is in the JavaScript a script sees.
enum ScriptCallKind {
  /// A function of `zest` (or of one of its namespaces): `zest.sleep(ms)`, `zest.hosts.list()`.
  function,

  /// A function that resolves to a session object (`zest.session.open(hostId)`), whose methods
  /// are the [sessionMethod] calls.
  opensSession,

  /// A method of the session object `zest.session.open` gives: `session.send(text)`. Its call
  /// carries the session's id as the argument `session`.
  sessionMethod,

  /// A function of `zest` the layer answers itself, with no call to the app: `zest.secret(name)`.
  layerFunction,

  /// A function that tells the app and then throws, so the script ends there:
  /// `zest.fail(message)`.
  throws,

  /// A call the API layer itself makes for a session's method, never on `zest`: what a regular
  /// expression's wait needs, matched in the sandbox (session.next, session.take). It carries the
  /// session's id as a method's call does.
  sessionLayer,
}

/// The scripting API's version (5.0, step 5.6): what a script says it was written for, on a line
/// `// zest-api: N` among its first lines ([scriptApiVersionOf]); a script that says none is of version
/// 1. Every version the app has shipped keeps working: each call says the version it came in
/// ([ScriptCall.since]), a script of an earlier version is refused it (code newer_api, naming the version),
/// and a call a later version changes or removes keeps its old answer for the versions before. A script
/// of a version this app does not know yet does not run: it needs a newer ZestSSH.
const kScriptApiVersion = 1;

/// The most lines from the top a script's version is looked for in.
const kScriptApiVersionLines = 20;

/// The version [source] says it was written for: 1 where it says none, null where its line says
/// something that is not a version (a whole number from 1).
int? scriptApiVersionOf(String source) {
  final line = RegExp(r'^\s*(?://|#)\s*zest-api\s*:\s*(\S*)\s*$');
  for (final text in source.split('\n').take(kScriptApiVersionLines)) {
    final m = line.firstMatch(text.replaceAll('\r', ''));
    if (m == null) continue;
    final v = int.tryParse(m.group(1)!);
    return v != null && v >= 1 ? v : null;
  }
  return 1;
}

/// One call of the API.
class ScriptCall {
  const ScriptCall({
    required this.name,
    required this.kind,
    required this.params,
    required this.returns,
    required this.about,
    required this.readsOnly,
    required this.sendsToServer,
    required this.needsYes,
    this.since = 1,
    this.tsReturns = '',
  });

  /// The API version it came in ([kScriptApiVersion]).
  final int since;

  /// What it gives, as TypeScript (zest.d.ts, [scriptApiDeclarations]): what the promise resolves to,
  /// or the value itself for a call that returns at once. Every call a script makes has one.
  final String tsReturns;

  /// The call's name on the bridge, and where it is in JavaScript: `hosts.list` is
  /// `zest.hosts.list`; a session method's is `session.<method>`.
  final String name;
  final ScriptCallKind kind;
  final List<ScriptParam> params;

  /// What the call's promise resolves to, in a sentence (with its JSON shape).
  final String returns;

  /// One sentence on what it does.
  final String about;

  /// It changes nothing anywhere (reads, waits, writes the run's own record).
  final bool readsOnly;

  /// It sends something to a server (a sign-in, typed text, a command).
  final bool sendsToServer;

  /// It may need the person's yes before it does anything: what it sends can change a server. A
  /// run's plan (its dry run, which lists these) is asked about before it runs; what send and run
  /// would type is asked about again where the dangerous command check flags it, or before every
  /// command where the run asks so (script_approvals.dart).
  final bool needsYes;

  /// The method's or the function's own name in JavaScript (`list`, `send`, `sleep`).
  String get member => name.split('.').last;

  /// The namespace of `zest` it is in (`hosts`, `session`), or null for `zest` itself.
  String? get namespace => name.contains('.') ? name.split('.').first : null;

  /// It is a session's: its call carries the session's id (`session`).
  bool get onSession => kind == ScriptCallKind.sessionMethod || kind == ScriptCallKind.sessionLayer;

  /// A script can make it (it is on `zest`, or a session's method): the layer's own are not.
  bool get forScripts => kind != ScriptCallKind.sessionLayer;

  /// How a script writes it, for the reference: `zest.hosts.list({ query })`,
  /// `session.waitFor(textOrRegex, { timeoutMs })`.
  String get signature {
    final positional = [for (final p in params) if (p.positional) p.required ? p.name : '${p.name}?'];
    final options = [for (final p in params) if (!p.positional) p.name];
    final args = [...positional, if (options.isNotEmpty) '{ ${options.join(', ')} }'];
    final receiver = onSession ? 'session' : (namespace == null ? 'zest' : 'zest.$namespace');
    return '$receiver.$member(${args.join(', ')})';
  }
}

/// Every call a script can make. Keep it small: a call that is not needed to connect, type, wait
/// and read belongs to a later step.
const List<ScriptCall> kScriptApi = [
  ScriptCall(
    name: 'hosts.list',
    tsReturns: 'ZestHost[]',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('query', ScriptParamType.string,
          'Only hosts whose name, address, group or tags hold this text (any case).',
          required: false, positional: false),
    ],
    returns: 'An array of hosts: [{ id, name, address, port, user, protocol, group, tags }]; user and group may '
        'be null. Never a password, a key or a passphrase.',
    about: "The person's own hosts (Personal), as the MCP server's list_hosts gives them; a team's hosts are not "
        'offered yet.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'session.open',
    tsReturns: 'ZestSession',
    kind: ScriptCallKind.opensSession,
    params: [
      ScriptParam('hostId', ScriptParamType.string, 'The id of one of the hosts zest.hosts.list gives.'),
    ],
    returns: 'A session object: { id, host: { id, name } } with the methods send, waitFor, read, run and close.',
    about: 'Connects to the host and opens a shell there, signed in as the app signs in to it (its key or password, '
        "the jump hosts on the way); a host's key that is new or changed, or a password that is not saved, is asked "
        'of the person. The script never gets the credentials. SSH hosts only for now.',
    readsOnly: false,
    sendsToServer: true,
    // It signs in, as the person would: what a run's approval covers (MCP asks before opening a
    // session for the same reason).
    needsYes: true,
  ),
  ScriptCall(
    name: 'session.send',
    tsReturns: '{ sent: number } | { typed: true }',
    kind: ScriptCallKind.sessionMethod,
    params: [
      ScriptParam('text', ScriptParamType.string,
          'What to type: an answer to a prompt (a command is run with run). Each line end in it is one Enter, '
          'and none is added at the end (end the text with "\\n" for one).',
          maxLength: kScriptTypedMax,
          tsType: 'string | ZestSecret'),
    ],
    returns: '{ sent }: how many bytes were sent; { typed: true } for a zest.secret.',
    about: "Types text into the session; or, given zest.secret('name'), the password saved in ZestSSH under that "
        'name, then Enter. A line (what is sent between two Enters) may be $kScriptTypedMax characters at most: a '
        'send that would make it longer is refused with code limit, in a dry run too.',
    readsOnly: false,
    sendsToServer: true,
    needsYes: true,
  ),
  // A security review: a script needs no password written in it. send(zest.secret(name))
  // comes here: the app looks the password up and types it, so the engine never holds it.
  ScriptCall(
    name: 'secret',
    tsReturns: 'ZestSecret',
    kind: ScriptCallKind.layerFunction,
    params: [
      ScriptParam('name', ScriptParamType.string,
          "The name of a password saved in ZestSSH: a sign-in (a key) of yours with its password saved, by its name.",
          maxLength: kScriptSecretNameMax),
    ],
    returns: 'A secret for session.send to type. It holds the name, never the password, and is never text.',
    about: "Names a password saved in ZestSSH, so that the script holds none: send(zest.secret('db')) types it, "
        'then Enter. It is typed only at a prompt the session shows, on a line that holds nothing sent and not '
        'entered yet: wait for the prompt first (waitFor), or the send is refused with code not_at_prompt. The '
        'person is asked the first time each run types it at that prompt, and the question shows the prompt; '
        'whether a name has a password saved is told (code no_secret) only after their yes. The script is given '
        'nothing of the line it is typed on: ******** stands there, up to the line\'s end, whatever the host '
        'printed. Wherever the host prints the password later, a read, a run\'s output and a waitFor are given '
        '******** in its place, so that no wait finds it or a part of it (a host can still print it in another '
        'form). A run an AI app started types none: the call is refused (blocked).',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'session.sendSecret',
    kind: ScriptCallKind.sessionLayer,
    params: [ScriptParam('name', ScriptParamType.string, "The secret's name.", maxLength: kScriptSecretNameMax)],
    returns: '{ typed: true }.',
    about: 'Types the password saved in ZestSSH under name, then Enter (session.send of a zest.secret).',
    readsOnly: false,
    sendsToServer: true,
    needsYes: true,
  ),
  ScriptCall(
    name: 'session.waitFor',
    tsReturns: '{ match: string; groups: (string | null)[]; text: string }',
    kind: ScriptCallKind.sessionMethod,
    params: [
      ScriptParam('pattern', ScriptParamType.pattern,
          r'Text to find as it is, or a regular expression (/[$#] $/m), in what the session prints.'),
      ScriptParam('timeoutMs', ScriptParamType.integer,
          'How long to wait before the call fails with code "timeout" (default 30000).',
          required: false, positional: false, min: 1, max: 3600000),
    ],
    returns: '{ match, groups, text }: the text that matched, its regular expression groups, and everything printed '
        'from where the last waitFor or run stopped up to the end of the match.',
    about: 'Waits until the session prints text that matches, across however many pieces it arrives in; looks only '
        'at what came after the last waitFor or run, as plain text (no colours, line ends as \\n). On a timeout '
        'the session stays usable and nothing is taken from what it printed. A regular expression is matched in the '
        "script's own sandbox (under its limits and Stop); waits and runs on one session take their turns.",
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'session.read',
    tsReturns: 'string',
    kind: ScriptCallKind.sessionMethod,
    params: [
      ScriptParam('lines', ScriptParamType.integer, 'How many of the last lines to give (default 50).',
          required: false, positional: false, min: 1, max: 2000),
    ],
    returns: 'Text: the last lines the session printed, as plain text.',
    about: 'Reads what the session printed last, without waiting and without moving where waitFor looks from.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'session.run',
    tsReturns: '{ output: string; exitCode: number }',
    kind: ScriptCallKind.sessionMethod,
    params: [
      ScriptParam('command', ScriptParamType.string, 'One line of shell, without its Enter.',
          maxLength: kScriptTypedMax),
      ScriptParam('timeoutMs', ScriptParamType.integer,
          'How long to wait for the command to end before the call fails with code "timeout" (default 60000).',
          required: false, positional: false, min: 1, max: 3600000),
    ],
    returns: '{ output, exitCode }: what the command printed (without the line typed) and its exit status.',
    about: 'Types the command and Enter and waits for it to end. Needs a POSIX shell at a prompt (bash, zsh, sh): '
        'elsewhere use send and waitFor. A command with a character past ASCII is typed as a paste where the '
        'shell takes one (bash and zsh do at their prompt); where it does not, it is refused with code not_ascii, '
        'since a shell in the C locale can read such a character as other keys.',
    readsOnly: false,
    sendsToServer: true,
    needsYes: true,
  ),
  ScriptCall(
    name: 'session.close',
    tsReturns: 'null',
    kind: ScriptCallKind.sessionMethod,
    params: [],
    returns: 'null.',
    about: 'Closes the session. Every session a run opened is closed when the run ends, however it ends.',
    readsOnly: false,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'session.next',
    kind: ScriptCallKind.sessionLayer,
    params: [
      ScriptParam('after', ScriptParamType.integer,
          'Where the text the layer has ends, as an offset in all the session printed; none for the text from where '
          'waits look from.',
          required: false, positional: false, min: 0),
      ScriptParam('timeoutMs', ScriptParamType.integer, 'How long to wait for more (default: not at all).',
          required: false, positional: false, min: 0, max: 3600000),
    ],
    returns: '{ at, text, closed }: the text printed from [at] on, and whether the session has closed.',
    about: "The layer's own, for a regular expression's wait: the text printed after a place, once there is some.",
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'session.take',
    kind: ScriptCallKind.sessionLayer,
    params: [
      ScriptParam('to', ScriptParamType.integer, 'Where the match ended, as an offset in all the session printed.',
          min: 0),
    ],
    returns: 'null.',
    about: "The layer's own: where waits look from moves to the end of what a regular expression matched.",
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'sleep',
    tsReturns: 'null',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('ms', ScriptParamType.integer, 'How long to wait, in milliseconds.', min: 0, max: 3600000),
    ],
    returns: 'null, once the time has passed.',
    about: "Waits; the run's own time limit still holds.",
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'log',
    tsReturns: 'null',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('text', ScriptParamType.string, 'What to note.'),
    ],
    returns: 'null.',
    about: "Notes a line in the run's record, which the person reads afterwards (console.log goes to the run's "
        'output instead).',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'fail',
    tsReturns: 'never',
    kind: ScriptCallKind.throws,
    params: [
      ScriptParam('message', ScriptParamType.string, 'Why the script stops.'),
    ],
    returns: 'Never returns: it throws a ZestFailure with the message, which ends the run as failed unless the '
        'script catches it.',
    about: "Ends the run as failed, with the message in the run's record.",
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
];

/// The longest text send types and run runs (as MCP's run_command takes): a longer text is a
/// paste, which is not this API's to do.
const kScriptTypedMax = 4096;

/// When an MCP tool asks the person before it does anything (mcp_requests.dart, askMcp): what
/// McpTools does for it, which no AI app can turn off.
enum ScriptMcpAsks {
  /// Never: it reads the person's host list or what is open, nothing on a server.
  never,

  /// Once for each session and AI app: a terminal shows what it scrolled past, secrets too.
  onceASession,

  /// Once for each host and AI app, until ZestSSH locks, AI apps are turned off or that app is removed:
  /// opening one runs its
  /// start-up command and port forwards.
  onceAHost,

  /// Every time, for that exact command: it types what an AI app wrote.
  everyTime,

  /// Every run (5.0, step 5): its plan on the person's device, which only their Run starts, then
  /// every command and the first session on each host as the run reaches them. It runs one of the
  /// person's own scripts, which an AI app chose and did not write.
  planThenEveryCall,

  /// Once for each script and AI app, until ZestSSH locks, AI apps are turned off or that app is
  /// removed (5.0, step 5); an edit of the script asks again: a
  /// script's text is the person's own code.
  onceAScript,
}

/// A tool of the MCP server (5.0, step 4): one of [kScriptApi]'s calls as an AI app gets it ([call]:
/// on the terminals the person sees, by their session id, where a script has sessions of its own),
/// or, where [call] is null, what only the app has (the terminals open on screen, the person's
/// scripts and their runs). McpTools' list is made from [kMcpTools] and nothing else: names,
/// titles, descriptions, parameters, and which ask the person.
class ScriptMcpTool {
  const ScriptMcpTool({
    required this.name,
    required this.title,
    required this.call,
    required this.about,
    required this.params,
    required this.asks,
    required this.reachesHosts,
    this.idempotent = false,
    this.appReadsOnly,
  });

  /// Its name for an AI app (snake case, as MCP's tools are named).
  final String name;
  final String title;

  /// The API call it is ([kScriptApi]'s name), or null for one only the app has.
  final String? call;

  /// What it does, as an AI app reads it.
  final String about;

  /// Its arguments, under their names for an AI app.
  final List<ScriptParam> params;
  final ScriptMcpAsks asks;

  /// Asked twice, it answers the same.
  final bool idempotent;

  /// It works with the person's hosts themselves (signs in to one, types or runs something there, or
  /// gives back what a host printed), where the others read or write only what ZestSSH keeps on this
  /// computer. MCP's openWorldHint: an AI app can tell the tools whose results come from outside.
  final bool reachesHosts;

  /// For a tool only the app has ([call] null): whether it reads only, where whether it asks does not
  /// say (read_script asks and reads only; propose_script asks nothing and writes a draft).
  final bool? appReadsOnly;

  /// The call it is.
  ScriptCall? get apiCall => call == null ? null : kScriptApiByName[call];

  /// It changes nothing anywhere: its call reads only (one the app alone has reads what is open, or
  /// the person's scripts, where it asks nothing).
  bool get readsOnly => apiCall?.readsOnly ?? appReadsOnly ?? asks == ScriptMcpAsks.never;

  /// It types what an AI app wrote, or runs a script: asked every time.
  bool get destructive => asks == ScriptMcpAsks.everyTime || asks == ScriptMcpAsks.planThenEveryCall;

  /// Its arguments as JSON Schema writes them.
  Map<String, Object?> get inputSchema => {
        'type': 'object',
        if (params.isNotEmpty) 'properties': {for (final p in params) p.name: p.jsonSchema},
        if (params.any((p) => p.required)) 'required': [for (final p in params) if (p.required) p.name],
        'additionalProperties': false,
      };
}

/// Every tool the MCP server offers an AI app.
const List<ScriptMcpTool> kMcpTools = [
  ScriptMcpTool(
    name: 'list_hosts',
    title: 'List hosts',
    call: 'hosts.list',
    about: "Lists the SSH hosts in the person's own ZestSSH host list: id, name, address, port, user, protocol, "
        'group, tags, and whether a session is open. Optionally filtered by text in the name, address, group or '
        'tags. Never returns passwords or keys.',
    params: [
      ScriptParam('query', ScriptParamType.string, 'Only hosts whose name, address, group or tags contain this text.',
          required: false),
    ],
    asks: ScriptMcpAsks.never,
    reachesHosts: false,
    idempotent: true,
  ),
  ScriptMcpTool(
    name: 'list_sessions',
    title: 'List open sessions',
    call: null,
    about: "Lists the terminal sessions open in ZestSSH on the person's own hosts: session id, host id, host name, "
        'status (connecting, connected, disconnected, error) and when it started.',
    params: [],
    asks: ScriptMcpAsks.never,
    reachesHosts: false,
    idempotent: true,
  ),
  ScriptMcpTool(
    name: 'open_session',
    title: 'Open a session',
    call: 'session.open',
    about: 'Opens a terminal session to a host (by its id from list_hosts) in ZestSSH, where the person can see it, '
        'or returns the session already open to it. The person allows opening each host once for this AI app, '
        'until ZestSSH locks, AI apps are turned off or the person removes this app (no answer in 2 minutes is no). '
        'Waits up to 30 seconds for it to connect; ZestSSH may '
        'ask the person something first (a host key, a password).',
    params: [
      ScriptParam('host_id', ScriptParamType.string, "The host's id, from list_hosts."),
    ],
    asks: ScriptMcpAsks.onceAHost,
    reachesHosts: true,
  ),
  ScriptMcpTool(
    name: 'read_output',
    title: "Read a session's output",
    call: 'session.read',
    about: "Returns the last lines a session's terminal shows, scrollback included. The person is asked once per "
        'session to allow it.',
    params: [
      ScriptParam('session_id', ScriptParamType.string, "The session's id, from list_sessions or open_session."),
      ScriptParam('lines', ScriptParamType.integer, 'How many lines (default 100).', required: false, min: 1, max: 2000),
    ],
    asks: ScriptMcpAsks.onceASession,
    reachesHosts: true,
  ),
  ScriptMcpTool(
    name: 'run_command',
    title: 'Run a command',
    call: 'session.run',
    about: "Types one command line into a session's terminal and returns what it printed. The person must allow "
        'this exact command in ZestSSH first, every time; a refusal or no answer in 2 minutes means nothing was '
        'typed. Waits for the output to settle, up to wait_seconds. The person approves the exact text and cannot '
        r'see what $NAME or $(...) become on the host, so send literal values, and read a value first with a '
        'command of its own.',
    params: [
      ScriptParam('session_id', ScriptParamType.string, "The session's id."),
      ScriptParam('command', ScriptParamType.string, 'One command line, no line breaks.'),
      ScriptParam('wait_seconds', ScriptParamType.integer, 'How long to wait for output (default 10).',
          required: false, min: 0, max: 120),
    ],
    asks: ScriptMcpAsks.everyTime,
    reachesHosts: true,
  ),
  // 5.0, step 5: the person's scripts, chosen by an AI app and run as the person runs them.
  ScriptMcpTool(
    name: 'list_scripts',
    title: 'List scripts',
    call: null,
    about: 'Lists the scripts the person keeps in ZestSSH: id, name, description, its language (javascript or '
        "typescript), the hosts or group each says it is for, and how its last run on this computer ended. Never "
        "returns a script's text. Optionally filtered by text in the name or description.",
    params: [
      ScriptParam('query', ScriptParamType.string, 'Only scripts whose name or description contain this text.',
          required: false),
    ],
    asks: ScriptMcpAsks.never,
    reachesHosts: false,
    idempotent: true,
  ),
  ScriptMcpTool(
    name: 'run_script',
    title: 'Run a script',
    call: null,
    about: "Runs one of the person's scripts (by its id from list_scripts) on their own hosts and returns what it "
        'printed and how it ended (never the value its last line gave). ZestSSH first shows the person its plan (the '
        'hosts it opens and what it types, '
        'from a dry run that sends nothing), and only their Run starts it: nothing you send can approve it. While '
        'it runs, the person is asked before the first session on each host and before every command; a No, or no '
        'answer in 2 minutes, refuses that one. The run ends after 5 minutes at most. Needs ZestSSH Squeezed.',
    params: [
      ScriptParam('script_id', ScriptParamType.string, "The script's id, from list_scripts."),
    ],
    asks: ScriptMcpAsks.planThenEveryCall,
    reachesHosts: true,
  ),
  ScriptMcpTool(
    name: 'read_script',
    title: 'Read a script',
    call: null,
    about: "Returns the whole text of one of the person's scripts (by its id from list_scripts), as it is, and its "
        'language (javascript or typescript): nothing in it is masked. The person is asked to allow it once per '
        'script, and again after it is edited.',
    params: [
      ScriptParam('script_id', ScriptParamType.string, "The script's id, from list_scripts."),
    ],
    asks: ScriptMcpAsks.onceAScript,
    reachesHosts: false,
    appReadsOnly: true,
  ),
  ScriptMcpTool(
    name: 'propose_script',
    title: 'Propose a script',
    call: null,
    about: "Leaves a script you wrote in the person's ZestSSH as a draft, marked as yours. A draft never runs: "
        'the person looks at it and saves it in Scripts, or deletes it, and only a saved script can be run '
        '(run_script, its plan shown to them first). The script is JavaScript, or TypeScript (language: '
        'typescript): types only, taken out before it runs, nothing compiled, so no enum, no namespace with code, no '
        "parameter properties, no import = require or export =, no decorators and no JSX; the API's types are "
        'zest.d.ts in the scripting reference. It has the '
        "global zest (the scripting reference in ZestSSH's documentation). Write no password in it: zest.secret('name') "
        'types one the person saved in ZestSSH, in a run the person starts (a run you start with run_script types none).',
    params: [
      ScriptParam('name', ScriptParamType.string, 'What the script is called.', maxLength: 255),
      ScriptParam('source', ScriptParamType.string, 'The script, in its language.'),
      ScriptParam('language', ScriptParamType.string,
          'javascript (the default) or typescript. A TypeScript script carries the line '
          '"// zest-language: typescript" near its top, which ZestSSH adds where it is not there.',
          required: false, oneOf: ['javascript', 'typescript']),
      ScriptParam('description', ScriptParamType.string, 'What it does, in a sentence or two.',
          required: false, maxLength: 2000),
    ],
    asks: ScriptMcpAsks.never,
    reachesHosts: false,
    appReadsOnly: false,
  ),
];

/// [kScriptApi] by name.
final Map<String, ScriptCall> kScriptApiByName = {for (final c in kScriptApi) c.name: c};

/// Why a call was refused or failed, as the script's promise is rejected with it (an Error named
/// ZestError with [code] and [message]). The message is written by ZestSSH, never a server's or
/// a library's text, so it can hold no password, key, passphrase or token.
class ScriptCallError implements Exception, HasTypeName {
  const ScriptCallError(this.code, this.message, {this.zsCode});

  @override
  String get typeName => 'ScriptCallError';

  /// A stable word a script can test: unknown_call, bad_argument, unknown_host, unknown_session,
  /// not_supported, closed, timeout, connect_failed, busy, limit, stopped, blocked, refused,
  /// not_in_plan, not_ascii, failed.
  final String code;
  final String message;

  /// The app's own ZS code for the situation, where it has one (the one a terminal shows for the
  /// same failure: docs/ERROR-CODES.md), beside [code]: the script's error's `zsCode`.
  final String? zsCode;

  Map<String, String> toJson() => {'code': code, 'message': message, 'zsCode': ?zsCode};

  @override
  String toString() => 'ScriptCallError($code): $message';
}

/// [arguments] of [call] as the table says they must be: unknown names refused, required ones
/// present, each of its type and range. A session method's `session` (the id) is checked too.
/// Throws [ScriptCallError] with code bad_argument.
Map<String, Object?> checkScriptArguments(ScriptCall call, Map<String, Object?> arguments) {
  final out = <String, Object?>{};
  final known = {for (final p in call.params) p.name, if (call.onSession) 'session'};
  for (final name in arguments.keys) {
    if (!known.contains(name)) throw ScriptCallError('bad_argument', '${call.signature}: no argument "$name".');
  }
  if (call.onSession) {
    final s = arguments['session'];
    if (s is! String || s.isEmpty) throw ScriptCallError('bad_argument', '${call.signature}: not a session.');
    out['session'] = s;
  }
  for (final p in call.params) {
    final v = arguments[p.name];
    if (v == null) {
      if (p.required) throw ScriptCallError('bad_argument', '${call.signature}: ${p.name} is needed.');
      continue;
    }
    switch (p.type) {
      case ScriptParamType.string:
        if (v is! String) throw ScriptCallError('bad_argument', '${call.signature}: ${p.name} must be text.');
        if (p.maxLength != null && v.length > p.maxLength!) {
          throw ScriptCallError('bad_argument', '${call.signature}: ${p.name} may be ${p.maxLength} characters at most.');
        }
        out[p.name] = v;
      case ScriptParamType.integer:
        final n = v is int ? v : (v is double && v == v.truncateToDouble() && v.isFinite ? v.toInt() : null);
        if (n == null) throw ScriptCallError('bad_argument', '${call.signature}: ${p.name} must be a whole number.');
        if ((p.min != null && n < p.min!) || (p.max != null && n > p.max!)) {
          throw ScriptCallError('bad_argument', '${call.signature}: ${p.name} must be from ${p.min} to ${p.max}.');
        }
        out[p.name] = n;
      case ScriptParamType.pattern:
        out[p.name] = ScriptPattern.fromJson(v, call.signature);
      case ScriptParamType.boolean:
        if (v is! bool) throw ScriptCallError('bad_argument', '${call.signature}: ${p.name} must be true or false.');
        out[p.name] = v;
    }
  }
  return out;
}

/// What waitFor looks for: text as it is, or a regular expression with JavaScript's flags. A
/// regular expression is never run here (Dart could not stop one that backtracks for ever, and the
/// app would stand still): the API layer matches it in the script's sandbox, and the app is only
/// told what it is (for the dry run's list and the record).
class ScriptPattern {
  const ScriptPattern.text(String this.text)
      : source = null,
        flags = '';
  const ScriptPattern.regex(String this.source, this.flags) : text = null;

  final String? text;
  final String? source;
  final String flags;

  static ScriptPattern fromJson(Object? v, String where) {
    if (v is Map) {
      final text = v['text'];
      final regex = v['regex'];
      if (text is String && regex == null) {
        if (text.isEmpty) throw ScriptCallError('bad_argument', '$where: the text to wait for is empty.');
        return ScriptPattern.text(text);
      }
      if (regex is String && text == null) {
        final flags = v['flags'];
        if (flags is! String? || !RegExp(r'^[dgimsuvy]*$').hasMatch(flags ?? '')) {
          throw ScriptCallError('bad_argument', "$where: the flags must be JavaScript's.");
        }
        return ScriptPattern.regex(regex, flags ?? '');
      }
    }
    throw ScriptCallError('bad_argument', '$where: wait for text or a regular expression.');
  }

  /// For a dry run's list and the record: how the script wrote it.
  String get shown => text != null ? jsonEncode(text) : '/$source/$flags';
}

/// The JavaScript API layer, generated from [kScriptApi]: the body of a function whose parameter
/// `__zestCall(name, argumentJson)` is the engine's bridge (it returns a promise of the app's
/// answer). It defines the frozen global `zest` and nothing else; the bridge stays inside it. Its
/// own helpers' names begin with two underscores, which no parameter of the table may.
///
/// What it uses of the language (JSON.stringify, Object.freeze, RegExp and its exec, a promise's
/// then...) is taken when it is set up, before the script runs: a script that changes those
/// changes nothing in it. Waits and runs on one session take their turns (each looks from where
/// the one before it stopped), and a regular expression's wait is matched here, in the sandbox.
/// The longest name of a secret (zest.secret).
const kScriptSecretNameMax = 255;

String scriptApiLayer() {
  String q(String s) => jsonEncode(s);
  String argsOf(ScriptCall c, {String? sessionId}) {
    final fields = <String>[
      if (sessionId != null) 'session: $sessionId',
      for (final p in c.params)
        if (p.positional)
          '${p.name}: ${p.type == ScriptParamType.pattern ? '__pattern(${p.name})' : p.name}'
        else
          '${p.name}: __opt(options).${p.name}',
    ];
    return '{ ${fields.join(', ')} }';
  }

  String paramsOf(ScriptCall c) {
    final names = [for (final p in c.params) if (p.positional) p.name];
    if (c.params.any((p) => !p.positional)) names.add('options');
    return names.join(', ');
  }

  final b = StringBuffer()..write(_kLayerStart);
  b
    ..writeln('const __session = (opened) => {')
    ..writeln('  const __id = opened.session;')
    ..writeln('  let __turn = __resolved;')
    ..writeln('  const __inTurn = (op) => { const __done = __then(__turn, op, op); __turn = __then(__done, __noop, __noop); return __done; };')
    ..writeln('  return __freeze({')
    ..writeln('    id: __id,')
    ..writeln('    host: __freeze({ id: opened.host && opened.host.id, name: opened.host && opened.host.name }),');
  for (final c in kScriptApi.where((c) => c.kind == ScriptCallKind.sessionMethod)) {
    final body = switch (c.name) {
      'session.waitFor' => '__inTurn(() => __wait(__id, ${paramsOf(c)}))',
      'session.run' => '__inTurn(() => __send(${q(c.name)}, ${argsOf(c, sessionId: '__id')}))',
      // A zest.secret is typed by the app, by its name: the script never holds the password.
      'session.send' => '__isSecret(${paramsOf(c)}) ? __send(\'session.sendSecret\', { session: __id, name: __secretName(${paramsOf(c)}) }) '
          ': __send(${q(c.name)}, ${argsOf(c, sessionId: '__id')})',
      _ => '__send(${q(c.name)}, ${argsOf(c, sessionId: '__id')})',
    };
    b.writeln('    ${c.member}: (${paramsOf(c)}) => $body,');
  }
  b
    ..writeln('  });')
    ..writeln('};');

  final namespaces = <String?, List<String>>{};
  for (final c in kScriptApi.where((c) => c.kind != ScriptCallKind.sessionMethod && c.forScripts)) {
    final body = switch (c.kind) {
      ScriptCallKind.function => '(${paramsOf(c)}) => __send(${q(c.name)}, ${argsOf(c)})',
      ScriptCallKind.opensSession =>
        'async (${paramsOf(c)}) => __session(await __send(${q(c.name)}, ${argsOf(c)}))',
      ScriptCallKind.throws =>
        '(${paramsOf(c)}) => { __then(__send(${q(c.name)}, ${argsOf(c)}), __noop, __noop); throw new ZestFailure(__String(${c.params.first.name})); }',
      ScriptCallKind.layerFunction => '(${paramsOf(c)}) => __secret(${c.params.first.name})',
      ScriptCallKind.sessionMethod || ScriptCallKind.sessionLayer => throw StateError('unreachable'),
    };
    (namespaces[c.namespace] ??= []).add('${c.member}: $body');
  }
  final members = <String>[
    for (final MapEntry(key: ns, value: list) in namespaces.entries)
      if (ns != null) '  $ns: __freeze({\n${list.map((m) => '    $m,').join('\n')}\n  })',
    for (final m in namespaces[null] ?? const <String>[]) '  $m',
  ];
  b
    ..writeln('globalThis.zest = __freeze({')
    ..writeln(members.map((m) => '$m,').join('\n'))
    ..writeln('});');
  return b.toString();
}

/// The layer's start: what it takes of the language before the script runs, and its helpers.
/// __wait is a session's waitFor: text is found by the app as it comes; a regular expression is
/// matched here, over the text session.next gives, and where it matched is told back
/// (session.take), so the next wait looks from there.
const _kLayerStart = r'''
'use strict';
const __call = __zestCall;
const __stringify = JSON.stringify;
const __freeze = Object.freeze;
const __String = String;
const __RegExp = RegExp;
const __Error = Error;
const __now = Date.now;
const __exec = Function.prototype.call.bind(RegExp.prototype.exec);
const __slice = Function.prototype.call.bind(String.prototype.slice);
const __then = Function.prototype.call.bind(Promise.prototype.then);
const __resolved = Promise.resolve();
const __noop = () => {};
const __send = (name, args) => __call(name, __stringify(args));
const __opt = (o) => (o === undefined || o === null ? {} : o);
const __pattern = (p) => (p instanceof __RegExp ? { regex: __String(p.source), flags: __String(p.flags) } : typeof p === 'string' ? { text: p } : p);
const __zestError = (code, message) => { const e = new __Error(message); e.name = 'ZestError'; e.code = code; return e; };
const __flagsFor = (flags) => { let out = ''; for (let i = 0; i < flags.length; i++) { const c = flags[i]; if (c !== 'g' && c !== 'y') out += c; } return out; };
// zest.secret(name): a mark that names a password saved in ZestSSH, never the password; it holds
// no text of its own (made into text, it throws), and only session.send knows it, by this map.
const __secretNames = new WeakMap();
const __mapSet = Function.prototype.call.bind(WeakMap.prototype.set);
const __mapGet = Function.prototype.call.bind(WeakMap.prototype.get);
const __mapHas = Function.prototype.call.bind(WeakMap.prototype.has);
const __secret = (name) => {
  if (typeof name !== 'string' || name.length === 0 || name.length > 255) {
    throw __zestError('bad_argument', 'zest.secret(name): the name of a password saved in ZestSSH.');
  }
  const s = __freeze({
    toString() { throw __zestError('secret', 'zest.secret(name) is typed by session.send, and is never text.'); },
  });
  __mapSet(__secretNames, s, name);
  return s;
};
const __isSecret = (x) => x !== null && typeof x === 'object' && __mapHas(__secretNames, x);
const __secretName = (x) => __mapGet(__secretNames, x);
class ZestFailure extends __Error {
  constructor(message) { super(message); this.name = 'ZestFailure'; }
}
const __wait = async (id, pattern, options) => {
  const timeoutMs = __opt(options).timeoutMs;
  const p = __pattern(pattern);
  const first = await __send('session.waitFor', { session: id, pattern: p, timeoutMs: timeoutMs });
  // A text wait's answer, or one that matched already (a session's answer to a regular expression
  // is the text so far: { at, text, closed }, never a match).
  if (p === null || typeof p !== 'object' || typeof p.regex !== 'string' || first === null || typeof first.match === 'string') return first;
  const re = new __RegExp(p.regex, __flagsFor(p.flags));
  const limit = typeof timeoutMs === 'number' ? timeoutMs : 30000;
  const deadline = __now() + limit;
  const where = 'session.waitFor(textOrRegex, { timeoutMs })';
  let at = first.at, text = first.text, closed = first.closed;
  for (;;) {
    const m = __exec(re, text);
    if (m !== null) {
      const end = m.index + m[0].length;
      if (end > 0) {
        await __send('session.take', { session: id, to: at + end });
        const groups = [];
        for (let i = 1; i < m.length; i++) groups[i - 1] = m[i] === undefined ? null : m[i];
        return { match: m[0], groups: groups, text: __slice(text, 0, end) };
      }
    }
    if (closed) throw __zestError('closed', where + ': the session closed before it printed that.');
    const left = deadline - __now();
    if (left <= 0) throw __zestError('timeout', where + ': not seen in ' + limit + ' ms.');
    const more = await __send('session.next', { session: id, after: at + text.length, timeoutMs: left });
    if (more.at === at + text.length) { text = text + more.text; } else { at = more.at; text = more.text; }
    closed = more.closed;
  }
};
''';

/// The plain-text reference (tool/scripting/api-reference.md), from [kScriptApi].
String scriptApiReference() => (StringBuffer()
      ..writeln('# ZestSSH scripting API (5.0, step 2)')
      ..writeln()
      ..writeln('Written from lib/features/scripting/script_api.dart by '
          'test/features/scripting/script_api_reference_test.dart: do not edit by hand. Not reachable in the app '
          'yet.')
      ..writeln()
      ..write(_scriptCallsReference()))
    .toString();

/// The reference as the docs site gives it (docs/scripting/api-reference.md, 5.0 step 4): the calls
/// a script makes ([kScriptApi]) and the tools an AI app gets through the MCP server ([kMcpTools]),
/// both from this file's tables.
String scriptingDocsReference() {
  String yes(bool b) => b ? 'yes' : 'no';
  final b = StringBuffer()
    ..writeln('# ZestSSH scripting and AI apps: reference')
    ..writeln()
    ..writeln('<!-- Written from lib/features/scripting/script_api.dart by '
        'test/features/scripting/script_api_reference_test.dart: do not edit by hand. -->')
    ..writeln()
    ..writeln('ZestSSH 5.0 runs scripts: JavaScript that signs in to your saved hosts and types and runs '
        'commands there, each run shown to you as a plan first. The first part of this page is what a script '
        'can call; the second, the tools an AI app on your computer gets when you let it use ZestSSH.')
    ..writeln()
    ..writeln('This is version $kScriptApiVersion of the API. A script says the version it was written for on a line '
        '`// zest-api: N` among its first lines (none: version 1). Every version keeps working: a call of a later '
        'version than the script\'s is refused (code `newer_api`), and a script of a version this ZestSSH does not '
        'know yet does not run.')
    ..writeln()
    ..writeln('## Scripts')
    ..writeln()
    ..write(_scriptCallsReference(level: '###'))
    ..writeln('### TypeScript: zest.d.ts')
    ..writeln()
    ..writeln('The calls above as TypeScript declarations, for a script that says `// zest-language: typescript` and '
        'for the editor or AI app that writes it: keep it beside the script as zest.d.ts. The Scripts page gives it '
        'to copy, beside the language.')
    ..writeln()
    ..writeln('```ts')
    ..write(scriptApiDeclarations())
    ..writeln('```')
    ..writeln()
    ..writeln('## AI apps (MCP)')
    ..writeln()
    ..writeln('With Settings > AI > MCP server > "Let AI apps use ZestSSH" on, ZestSSH serves these tools over MCP, at '
        '127.0.0.1 on this computer only, to an AI app that sends its own access token: each AI app has a token '
        'of its own (Add an AI app), and Remove ends that app\'s access. The session tools work on the sessions '
        'you see, by their id; run_script runs one of your scripts, its plan shown to you first. What each app is '
        'allowed is kept only until ZestSSH locks, you turn AI apps off or you remove that app. A question nobody '
        'answers in 2 minutes is a No; at most 3 wait behind the one on screen.')
    ..writeln();
  for (final t in kMcpTools) {
    final asks = switch (t.asks) {
      ScriptMcpAsks.never => 'never',
      ScriptMcpAsks.onceASession => 'once for each session and AI app',
      ScriptMcpAsks.onceAHost => 'once for each host and AI app',
      ScriptMcpAsks.everyTime => 'every time, for that exact command',
      ScriptMcpAsks.planThenEveryCall =>
        'every run: its plan, which only your Run starts, then before the first session on each host and before '
            'every command',
      ScriptMcpAsks.onceAScript => 'once for each script and AI app',
    };
    b
      ..writeln('### `${t.name}`: ${t.title}')
      ..writeln()
      ..writeln(t.about)
      ..writeln();
    if (t.params.isNotEmpty) {
      for (final p in t.params) {
        b.writeln('- `${p.name}` (${_typeWords(p.type)}${p.required ? '' : ', optional'}${_rangeWords(p)}): ${p.about}');
      }
      b.writeln();
    }
    b
      ..writeln('Asks you: $asks. Reads only: ${yes(t.readsOnly)}.'
          '${t.call == null ? '' : ' As a script calls it: `${t.apiCall!.signature}`.'}')
      ..writeln();
  }
  return b.toString();
}

String _typeWords(ScriptParamType t) => switch (t) {
      ScriptParamType.string => 'text',
      ScriptParamType.integer => 'whole number',
      ScriptParamType.pattern => 'text or RegExp',
      ScriptParamType.boolean => 'true or false',
    };

String _rangeWords(ScriptParam p) => p.min != null || p.max != null
    ? ', ${p.min ?? '...'} to ${p.max ?? '...'}'
    : p.maxLength != null
        ? ', at most ${p.maxLength} characters'
        : '';

/// What [scriptApiReference] says after its title: the language, the errors, the limits, the
/// plan and the record, an example, and every call a script makes, each under a heading of [level].
String _scriptCallsReference({String level = '##'}) {
  String yes(bool b) => b ? 'yes' : 'no';
  final b = StringBuffer()
    ..writeln('A script is JavaScript (QuickJS-ng, ES2023 and later: promises, async and await, top-level await; '
        'strict mode). It gets the language and the global `zest` below, and nothing else: no file system, no '
        'network, no processes, no timers, no modules. `console.log` (and info, warn, error, debug) writes to '
        "the run's own output. The value of the script's last expression is the run's value.")
    ..writeln()
    ..writeln('A script may be TypeScript instead: it says so on a line `// zest-language: typescript` among its '
        'first lines (none: JavaScript). Its types are taken out before it runs, each turned into blanks, so every '
        'line and column of an error is where it was written; nothing is compiled. What TypeScript would have to '
        'write code for does not run, and the error says where: `enum`, a `namespace` that holds code, constructor '
        'parameter properties (`constructor(private x)`), `import x = require()`, `export =`, decorators, and '
        'JSX. The API\'s types are in zest.d.ts (written from this table, below in the documentation and in the '
        'app); a script needs no import of them.')
    ..writeln()
    ..writeln('Every call returns a promise (await it), except `zest.fail`, which throws, and `zest.secret`, which '
        'gives a secret for send at once. A call the app refuses '
        'or that fails rejects with an Error named `ZestError` that has a `code`: unknown_call, bad_argument, '
        'unknown_host, unknown_session, not_supported, closed, timeout, connect_failed, busy, limit, stopped, '
        "blocked, refused, not_in_plan, not_ascii, no_secret, not_at_prompt, secret, failed (or the app's ZS code where it has one for the "
        "situation). connect_failed's "
        'message names the kind of failure (auth_failed, host_key_not_accepted, cancelled, timeout, refused...), '
        'never what the server said; where a terminal shows one of the app\'s codes for the same failure (a '
        'security key that did not sign, for one), the error also has it as `zsCode` ("ZS-" and four digits, '
        "as in the app's list of error codes). No error, and no value, ever holds a password, a key, a "
        'passphrase or a token.')
    ..writeln()
    ..writeln('Limits of a run: 64 MB of memory, 1 MB of stack, the time limit the app gives it, Stop from '
        'outside; a script of at most 1 MB; 64 calls waiting at once; 256 KB of output. A run that goes past one '
        'ends with a result that says which, and where in the script.')
    ..writeln()
    ..writeln('Flags of each call: reads only (changes nothing anywhere), sends to a server, may need the '
        "person's yes (what it sends can change a server). A dry run opens nothing and sends nothing, and lists "
        'what the script would have done, in order, with the host of each. Its answers look as a real '
        "session's do: a wait finds its text at once, a command prints nothing and ends with 0, a sleep waits "
        '(10 seconds in all at most).')
    ..writeln()
    ..writeln("Before a run, the person reads its dry run's plan (the hosts it connects to, each with its "
        'address, what it types and '
        'runs, or that it sends nothing) and says Run or Cancel. The run is held to that plan: a host it opens, '
        'or a send or run it types, that the plan did not show is asked about, and where the plan sent nothing, '
        'whatever would send is refused with code not_in_plan. What send and run would type is asked about '
        'again where the dangerous command check flags it (with what the line holds already, from sends before '
        'its Enter), and so is a send that holds editing keys or other control characters; send is for '
        'answering prompts, run for commands. A run an AI app started asks before every command and before the '
        'first session on each host, and its caller cannot turn that off; a run the person started asks before '
        'every command where they asked for that. A No rejects that call with code refused, nothing is '
        'typed, and the script may go on; a question nobody answers in 2 minutes is a No. Stop, the end of the '
        'run and ZestSSH locking answer a waiting question No; a locked ZestSSH starts no run, and refuses every '
        'call of one with code blocked.')
    ..writeln()
    ..writeln("Every run keeps a record: when it started and ended, the script's SHA-256, each call in order with "
        'its host, what was typed (kept only where the shell echoed it back, so never a password typed at a '
        "prompt, and never what looks like it carries a secret), each answer's size and outcome, the questions "
        'asked and their answers, the zest.log lines, and how the run ended.')
    ..writeln()
    ..writeln('```js')
    ..writeln('const [web] = await zest.hosts.list({ query: "web" });')
    ..writeln('const s = await zest.session.open(web.id);')
    ..writeln(r'await s.waitFor(/[$#] $/m);')
    ..writeln('const { output, exitCode } = await s.run("uptime");')
    ..writeln('if (exitCode !== 0) zest.fail("uptime failed");')
    ..writeln('await s.close();')
    ..writeln('output.trim()')
    ..writeln('```')
    ..writeln();
  for (final c in kScriptApi.where((c) => c.forScripts)) {
    b
      ..writeln('$level `${c.signature}`')
      ..writeln()
      ..writeln(c.about)
      ..writeln();
    if (c.params.isNotEmpty) {
      for (final p in c.params) {
        b.writeln('- `${p.name}` (${_typeWords(p.type)}${p.required ? '' : ', optional'}${_rangeWords(p)}): ${p.about}');
      }
      b.writeln();
    }
    b
      ..writeln('Returns: ${c.returns}')
      ..writeln()
      ..writeln('Reads only: ${yes(c.readsOnly)}. Sends to a server: ${yes(c.sendsToServer)}. '
          "May need the person's yes: ${yes(c.needsYes)}. Since API version ${c.since}.")
      ..writeln();
  }
  return b.toString();
}

/// zest.d.ts (5.0): the scripting API as TypeScript declarations, written from [kScriptApi] (each
/// call's parameters, [ScriptCall.tsReturns] and what it does), so a TypeScript script, and the
/// editor or AI app that writes one, knows every call and what it gives. The app gives it to copy
/// on the Scripts page; test/features/scripting/script_api_reference_test.dart writes it to
/// docs/scripting/zest.d.ts, and test/features/scripting/script_typescript_test.dart runs it.
String scriptApiDeclarations() {
  String doc(String indent, String text) => '$indent/** ${text.replaceAll('*/', '*\\/')} */\n';
  String field(ScriptParam p) => '${p.name}${p.required ? '' : '?'}: ${p.typeScript}';
  String params(ScriptCall c) {
    final out = [for (final p in c.params.where((p) => p.positional)) field(p)];
    final options = c.params.where((p) => !p.positional).toList();
    if (options.isNotEmpty) {
      out.add('options${options.any((p) => p.required) ? '' : '?'}: { ${options.map(field).join('; ')} }');
    }
    return out.join(', ');
  }

  String returns(ScriptCall c) => switch (c.kind) {
        ScriptCallKind.layerFunction || ScriptCallKind.throws => c.tsReturns,
        _ => 'Promise<${c.tsReturns}>',
      };

  final b = StringBuffer()
    ..writeln('// zest.d.ts: the ZestSSH scripting API, version $kScriptApiVersion, as TypeScript declarations.')
    ..writeln('// Written from lib/features/scripting/script_api.dart by '
        'test/features/scripting/script_api_reference_test.dart: do not edit by hand.')
    ..writeln('// For a TypeScript script (a line "// zest-language: typescript" near its top) and the editor or AI app')
    ..writeln('// that writes one: keep this file beside the script. A script imports nothing: zest is a global.')
    ..writeln()
    ..write(_kDeclarationTypes)
    ..writeln('/** A shell on one of your hosts, as zest.session.open gives it. */')
    ..writeln('interface ZestSession {')
    ..writeln('  readonly id: string;')
    ..writeln('  readonly host: { readonly id: string; readonly name: string };');
  for (final c in kScriptApi.where((c) => c.kind == ScriptCallKind.sessionMethod)) {
    b
      ..write(doc('  ', c.about))
      ..writeln('  ${c.member}(${params(c)}): ${returns(c)};');
  }
  b
    ..writeln('}')
    ..writeln()
    ..writeln('/** The scripting API: the one global a script gets beside the language and console. */')
    ..writeln('declare const zest: {');
  final namespaces = <String?, List<ScriptCall>>{};
  for (final c in kScriptApi.where((c) => c.forScripts && c.kind != ScriptCallKind.sessionMethod)) {
    (namespaces[c.namespace] ??= []).add(c);
  }
  for (final MapEntry(key: ns, value: calls) in namespaces.entries) {
    final indent = ns == null ? '  ' : '    ';
    if (ns != null) b.writeln('  readonly $ns: {');
    for (final c in calls) {
      b
        ..write(doc(indent, c.about))
        ..writeln('$indent${c.member}(${params(c)}): ${returns(c)};');
    }
    if (ns != null) b.writeln('  };');
  }
  b.writeln('};');
  return b.toString();
}

/// The types zest.d.ts names beside the calls' own.
const _kDeclarationTypes = '''/** One of your own saved hosts, as zest.hosts.list gives it: never a password, a key or a passphrase. */
interface ZestHost {
  id: string;
  name: string;
  address: string;
  port: number;
  user: string | null;
  protocol: string;
  group: string | null;
  tags: string[];
}

/** A password saved in ZestSSH, by its name (zest.secret): session.send types it. It is never text. */
interface ZestSecret {
  readonly __zestSecret: never;
}

/** What a call the app refuses, or that fails, rejects with: code is one of the reference's. */
interface ZestError extends Error {
  name: 'ZestError';
  code: string;
  zsCode?: string;
}

''';
