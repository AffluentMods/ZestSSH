/// ZestSSH for the person's own AI (4.1 preview): the MCP server's switch,
/// port and token, the server itself while it runs, and the tools it offers.
///
/// What an AI app may do, and what the person decides:
///
/// * See the hosts of the person's own (Personal) list: names, addresses,
///   users, groups and tags. Never a password, a key, a note, a start-up
///   command or anything a team keeps: a team's hosts are the team's, and
///   the preview offers none of them (a team's rules, its watched vaults and
///   its session logs were made for people at the keyboard).
/// * See the sessions open on those hosts, and open one: the person allows
///   it once for each host until ZestSSH locks, or AI apps are turned off or
///   get a new token (opening runs the host's start-up command and starts its
///   port forwards), and the session opens
///   in ZestSSH as one the person opened would, asking them what it would ask
///   them (a host key, a password).
/// * Read what a session's terminal shows: the person allows it once for
///   each session, in ZestSSH's own window.
/// * Run a command: typed into the session's terminal, where the person sees
///   it, only once they allowed that very command, every time, in ZestSSH's
///   own window (an AI app could not be trusted to ask for them). The
///   dangerous command check runs on it first and its finding is shown.
///
/// Everything an AI app did is kept in the activity list (the automation
/// history of the person's Tree), without what the hosts printed.
///
/// The server runs only on a computer (Windows, macOS, Linux), only with
/// Squeezed (or a team seat, which has the full app), only while the switch
/// is on and the database open, and answers nothing while ZestSSH is locked:
/// locking takes back every question and what was allowed for reading.
/// A plan that ends stops it; the switch is kept for when it comes back.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'package:xterm/xterm.dart' show BufferLine, Terminal;
import 'package:zestssh/database/daos/connections_dao.dart' show ConnectionWithDetails;
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/mcp_server.dart';
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/features/terminal/terminal_reader.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/dangerous_command_service.dart';
import 'package:zestssh/utils/command_text.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/platform_utils.dart';

// ── Settings ─────────────────────────────────────────────────────────

/// Whether AI apps may use ZestSSH on this computer. Off until turned on.
final mcpEnabledProvider = NotifierProvider<McpEnabledNotifier, bool>(McpEnabledNotifier.new);

class McpEnabledNotifier extends Notifier<bool> {
  @override
  bool build() => ref.read(settingsServiceProvider).mcpEnabled;

  Future<void> set(bool value) async {
    state = value;
    await ref.read(settingsServiceProvider).setMcpEnabled(value);
  }
}

/// The port the server listens on.
final mcpPortProvider = NotifierProvider<McpPortNotifier, int>(McpPortNotifier.new);

class McpPortNotifier extends Notifier<int> {
  @override
  int build() => ref.read(settingsServiceProvider).mcpPort;

  Future<void> set(int port) async {
    state = port;
    await ref.read(settingsServiceProvider).setMcpPort(port);
  }
}

/// Ports a person may pick: above the ones a system keeps for itself.
bool mcpPortIsValid(int port) => port >= 1024 && port <= 65535;

/// Where the token is kept: this computer's keychain.
const kMcpTokenKey = 'mcp_token';

/// The token AI apps send, made the first time it is asked for.
final mcpTokenProvider = AsyncNotifierProvider<McpTokenNotifier, String>(McpTokenNotifier.new);

class McpTokenNotifier extends AsyncNotifier<String> {
  @override
  Future<String> build() async {
    final storage = ref.read(secureStorageProvider);
    final kept = await storage.read(key: kMcpTokenKey);
    if (kept != null && kept.startsWith('zmcp_')) return kept;
    final made = newMcpToken();
    await storage.write(key: kMcpTokenKey, value: made);
    return made;
  }

  /// A new token: every AI app set up with the old one stops working.
  Future<void> renew() async {
    final made = newMcpToken();
    await ref.read(secureStorageProvider).write(key: kMcpTokenKey, value: made);
    state = AsyncData(made);
  }
}

/// The endpoint for [port].
String mcpUrl(int port) => 'http://127.0.0.1:$port$kMcpPath';

// ── The server while it runs ─────────────────────────────────────────

sealed class McpStatus {
  const McpStatus();
}

/// Not running: the switch is off, the database closed, or not a computer.
class McpOff extends McpStatus {
  const McpOff();
}

class McpStarting extends McpStatus {
  const McpStarting();
}

class McpListening extends McpStatus {
  const McpListening(this.port);
  final int port;
}

/// Could not listen on [port]: [inUse] when another program has it.
class McpFailed extends McpStatus {
  const McpFailed(this.port, {required this.inUse});
  final int port;
  final bool inUse;
}

/// The server: started and stopped as the switch, the port, the token and
/// the database change. The app's root keeps it alive.
final mcpServerProvider = NotifierProvider<McpServerController, McpStatus>(McpServerController.new);

class McpServerController extends Notifier<McpStatus> {
  @override
  McpStatus build() {
    final enabled = ref.watch(mcpEnabledProvider);
    final port = ref.watch(mcpPortProvider);
    final dbReady = ref.watch(dbReadyProvider);
    final squeezed = ref.watch(isProProvider);
    if (!isDesktopPlatform || !enabled || !dbReady || !squeezed) return const McpOff();
    // Watched only now: the token is made the first time it is needed (AI
    // apps turned on, or Settings showing it), never kept for a person who
    // has not turned AI apps on.
    final value = ref.watch(mcpTokenProvider).valueOrNull;
    if (value == null) return const McpStarting();

    // These tools are this server's, and the server this token's: a new
    // token, AI apps turned off or the plan ending make new ones, so what the
    // person allowed under the old token is asked again.
    final tools = McpTools(ref);
    ref.onDispose(tools.close);
    final server = McpServer(
      protocol: McpProtocol(
        serverName: 'ZestSSH',
        serverVersion: ref.read(appVersionProvider).valueOrNull ?? '4.1',
        instructions: kMcpInstructions,
        tools: tools.all,
      ),
      token: value,
      port: port,
    );
    var disposed = false;
    ref.onDispose(() {
      disposed = true;
      unawaited(server.stop());
    });
    // A PIN lock alone leaves the database open, so the server keeps
    // running while ZestSSH is locked; every call still running ends (its
    // question is taken back), and calls that come answer that it is locked.
    ref.listen<bool>(isAppLockedProvider, (_, locked) {
      if (locked) server.protocol.cancelAll();
    });
    unawaited(() async {
      try {
        await server.start();
        if (!disposed) state = McpListening(port);
      } on SocketException catch (e) {
        AppLogger.warning('MCP server could not listen on $port: ${e.osError?.errorCode}');
        if (!disposed) state = McpFailed(port, inUse: true);
      } catch (e) {
        AppLogger.warning('MCP server did not start: ${errorKind(e)}');
        if (!disposed) state = McpFailed(port, inUse: false);
      }
    }());
    return const McpStarting();
  }
}

/// What the server tells an AI app about itself.
const kMcpInstructions =
    'ZestSSH is the SSH client of the person you work for. These tools reach the hosts in their own (Personal) '
    'host list and the terminal sessions open in ZestSSH on this computer. Start with list_hosts or list_sessions. '
    'open_session opens a host in ZestSSH, where the person can see it, once they allow opening that host. '
    'read_output needs the person to allow '
    'reading each session once; run_command types one command into a session and needs the person to allow that '
    'command, every time, in ZestSSH\'s window, so say what you are about to run and why. Passwords and keys are '
    'never given out. Team hosts are not offered.';

// ── The tools ────────────────────────────────────────────────────────

/// Unicode's invisible format characters (category Cf): direction marks
/// and overrides, zero-width characters.
final _formatCharacter = RegExp(r'\p{Cf}', unicode: true);

/// Any spacing but the plain space: a tab, a line break, the line and
/// paragraph separators (U+2028, U+2029), the no-break and wide spaces, and
/// the rest of Unicode's separators. A command of one line laid out as
/// thousands of empty ones showed only its start in the question, with what
/// it went on to run scrolled out of sight (found in a review).
///
/// A tab is refused too. Typed at a prompt it is completion, so what would
/// run is whatever the shell completed, not what the person read; and no
/// command needs one (a tab that is part of a word is written `$'\t'`).
final _otherSpace = RegExp(r'(?! )[\s\p{Z}]', unicode: true);

/// Protocols a session can be opened for and typed into: those with a
/// terminal and an encrypted connection.
const _openable = {'ssh', 'mosh', 'et'};

/// How many lines of the end of the terminal [McpTools] looks at to tell
/// whether a command's output has settled.
const _tailLines = 64;

class McpTools {
  McpTools(this._ref) {
    // Locked: what is being asked is taken back, nothing allowed before
    // still counts, and every call answers that ZestSSH is locked.
    _ref.listen<bool>(isAppLockedProvider, (_, locked) {
      if (locked) _halt();
    });
    // A session that ends takes what was allowed for it along.
    _ref.listen<Map<String, SessionState>>(activeSessionsProvider, (_, sessions) {
      _readable.removeWhere((id, _) {
        final status = sessions[id]?.status;
        return status == null || status == SessionStatus.disconnected || status == SessionStatus.error;
      });
    });
  }

  final Ref _ref;

  /// Sessions whose terminal the person let an AI app read: for each session
  /// id, the apps it was allowed for, by the name each gave. These tools
  /// last as long as one token (see [McpServerController]), so an approval
  /// is for that token too.
  final _readable = <String, Set<String>>{};

  /// The hosts an AI app was let open a session to: the host's id and the
  /// name the app gave, a line apart. Like [_readable], until ZestSSH locks,
  /// AI apps get a new token or are turned off.
  final _openAllowed = <String>{};

  /// Ends when ZestSSH locks or these tools are put away ([_halt]): every
  /// question asked under it is taken back, and an answer to one asked under
  /// an older one does nothing.
  Completer<void> _epoch = Completer<void>();

  /// The server these tools were made for has stopped.
  bool _closed = false;

  /// The server stopped (AI apps turned off, a new token, the plan ended).
  void close() {
    _closed = true;
    _halt();
  }

  void _halt() {
    _readable.clear();
    _openAllowed.clear();
    final ended = _epoch;
    _epoch = Completer<void>();
    if (!ended.isCompleted) ended.complete();
  }

  static String _app(McpCaller caller) => caller.name ?? '';

  List<McpTool> all() => [
        McpTool(
          name: 'list_hosts',
          title: 'List hosts',
          description: 'Lists the SSH hosts in the person\'s own ZestSSH host list: id, name, address, port, user, '
              'protocol, group, tags, and whether a session is open. Optionally filtered by text in the name, '
              'address, group or tags. Never returns passwords or keys.',
          inputSchema: const {
            'type': 'object',
            'properties': {
              'query': {'type': 'string', 'description': 'Only hosts whose name, address, group or tags contain this text.'},
            },
            'additionalProperties': false,
          },
          readOnly: true,
          idempotent: true,
          run: _listHosts,
        ),
        McpTool(
          name: 'list_sessions',
          title: 'List open sessions',
          description: 'Lists the terminal sessions open in ZestSSH on the person\'s own hosts: session id, host id, '
              'host name, status (connecting, connected, disconnected, error) and when it started.',
          inputSchema: const {'type': 'object', 'additionalProperties': false},
          readOnly: true,
          idempotent: true,
          run: _listSessions,
        ),
        McpTool(
          name: 'open_session',
          title: 'Open a session',
          description: 'Opens a terminal session to a host (by its id from list_hosts) in ZestSSH, where the person '
              'can see it, or returns the session already open to it. The person allows opening each host once '
              'until ZestSSH locks or the token changes (no answer in 2 minutes is no). Waits up to 30 seconds for it to connect; '
              'ZestSSH may ask the person something first (a host key, a password).',
          inputSchema: const {
            'type': 'object',
            'properties': {
              'host_id': {'type': 'string', 'description': 'The host\'s id, from list_hosts.'},
            },
            'required': ['host_id'],
            'additionalProperties': false,
          },
          run: _openSession,
        ),
        McpTool(
          name: 'read_output',
          title: 'Read a session\'s output',
          description: 'Returns the last lines a session\'s terminal shows, scrollback included. The person is asked '
              'once per session to allow it.',
          inputSchema: const {
            'type': 'object',
            'properties': {
              'session_id': {'type': 'string', 'description': 'The session\'s id, from list_sessions or open_session.'},
              'lines': {'type': 'integer', 'minimum': 1, 'maximum': 2000, 'description': 'How many lines (default 100).'},
            },
            'required': ['session_id'],
            'additionalProperties': false,
          },
          readOnly: true,
          run: _readOutput,
        ),
        McpTool(
          name: 'run_command',
          title: 'Run a command',
          description: 'Types one command line into a session\'s terminal and returns what it printed. The person '
              'must allow this exact command in ZestSSH first, every time; a refusal or no answer in 2 minutes '
              'means nothing was typed. Waits for the output to settle, up to wait_seconds.',
          inputSchema: const {
            'type': 'object',
            'properties': {
              'session_id': {'type': 'string', 'description': 'The session\'s id.'},
              'command': {'type': 'string', 'description': 'One command line, no line breaks.'},
              'wait_seconds': {
                'type': 'integer',
                'minimum': 0,
                'maximum': 120,
                'description': 'How long to wait for output (default 10).',
              },
            },
            'required': ['session_id', 'command'],
            'additionalProperties': false,
          },
          destructive: true,
          run: _runCommand,
        ),
      ];

  // ── Shared ──

  /// Why nothing can be done now, or null.
  String? _blocked() {
    if (!_ref.read(dbReadyProvider) || _ref.read(isAppLockedProvider)) {
      return 'ZestSSH is locked on this computer. Ask the person to unlock it, then try again.';
    }
    return null;
  }

  /// Puts [request] to the person: null once they allowed it, else what to
  /// answer ([refused] for a no).
  ///
  /// A yes counts only where nothing changed while the question was up: the
  /// server still runs with the same token (these tools not put away),
  /// ZestSSH did not lock (not even to be unlocked again) and is not locked.
  /// A question a lock or a stop took back closes by itself, but the person
  /// could have clicked in the same moment.
  Future<McpToolResult?> _ask(McpRequest request, McpCaller caller, String refused) async {
    final epoch = _epoch;
    final bool allowed;
    try {
      allowed = await askMcp(
        _ref.read,
        request,
        cancelled: Future.any([epoch.future, if (caller.cancelled != null) caller.cancelled!]),
      );
    } on McpQuestionsWaiting {
      return const McpToolResult.error('The person has questions from AI apps waiting already, so nothing was asked. '
          'Try again once they have answered those.');
    }
    if (!allowed) return McpToolResult.error(refused);
    if (_closed || !identical(epoch, _epoch)) {
      return const McpToolResult.error('ZestSSH locked, or AI apps were turned off or given a new token, while the '
          'person was being asked. Nothing was done.');
    }
    final why = _blocked();
    if (why != null) return McpToolResult.error(why);
    return null;
  }

  AppDatabase get _tree => _ref.read(treeDatabaseProvider);

  Future<List<ConnectionWithDetails>> _hosts() => _tree.connectionsDao.watchAllWithDetails().first;

  ActiveSessionsNotifier get _sessions => _ref.read(activeSessionsProvider.notifier);

  /// The session [id], where it is a terminal of a host in the person's
  /// Tree, working in the Tree (not a team's session).
  Future<({SessionState state, String connectionId})?> _ownSession(String id, {Set<String>? treeHosts}) async {
    final state = _ref.read(activeSessionsProvider)[id];
    final connId = state?.connectionId;
    if (state == null || connId == null) return null;
    if (_sessions.spaceOfConnection(connId) is OrchardSpace) return null;
    if (_sessions.isFilesOnly(id) || _sessions.isScreen(id)) return null;
    final own = treeHosts ?? await _treeHostIds();
    if (!own.contains(connId)) return null;
    return (state: state, connectionId: connId);
  }

  Future<Set<String>> _treeHostIds() async => {for (final c in await _tree.connectionsDao.getAll()) c.id};

  void _log(String action, McpCaller caller, {String connectionId = '', String command = '', required bool success}) {
    try {
      final dao = _tree.automationHistoryDao;
      unawaited(dao.insert(AutomationHistoryCompanion(
        id: Value(const Uuid().v4()),
        timestamp: Value(DateTime.now()),
        action: Value(action),
        connectionId: Value(connectionId),
        command: Value(command),
        snippetName: Value(caller.shownName ?? 'AI app'),
        success: Value(success),
        elapsedMs: const Value(0),
      )).then((_) => dao.trim(500)));
    } catch (e) {
      AppLogger.warning('MCP: the activity was not kept (${errorKind(e)})');
    }
  }

  // ── list_hosts ──

  Future<McpToolResult> _listHosts(Map<String, Object?> args, McpCaller caller) async {
    final why = _blocked();
    if (why != null) return McpToolResult.error(why);
    final query = args.optionalString('query')?.trim().toLowerCase();
    final hosts = await _hosts();
    final tags = await _tree.connectionTagsDao.getAllAssignments();
    final open = {
      for (final s in _ref.read(activeSessionsProvider).values)
        if (s.connectionId != null && s.status != SessionStatus.disconnected) s.connectionId!,
    };
    final out = <Map<String, Object?>>[];
    for (final h in hosts) {
      final c = h.connection;
      final hostTags = tags[c.id] ?? const <String>[];
      final entry = <String, Object?>{
        'id': c.id,
        'name': c.label,
        'address': c.host,
        'port': c.port,
        'user': h.identity?.username,
        'protocol': c.protocol,
        'group': h.group?.name,
        'tags': hostTags,
        'session_open': open.contains(c.id),
      };
      if (query != null && query.isNotEmpty) {
        final hay = [c.label, c.host, h.group?.name ?? '', ...hostTags].join(' ').toLowerCase();
        if (!hay.contains(query)) continue;
      }
      out.add(entry);
    }
    _log('mcp_list_hosts', caller, success: true);
    final text = out.isEmpty
        ? 'No hosts${query == null || query.isEmpty ? '' : ' match "$query"'}.'
        : out.map((h) {
            final user = h['user'] == null ? '' : '${h['user']}@';
            final group = h['group'] == null ? '' : ', group ${h['group']}';
            final tagText = (h['tags'] as List).isEmpty ? '' : ', tags ${(h['tags'] as List).join(', ')}';
            final openText = h['session_open'] == true ? ', session open' : '';
            return '- ${h['name']} (id ${h['id']}): $user${h['address']}:${h['port']} ${h['protocol']}$group$tagText$openText';
          }).join('\n');
    return McpToolResult(text, structured: {'hosts': out});
  }

  // ── list_sessions ──

  Future<McpToolResult> _listSessions(Map<String, Object?> args, McpCaller caller) async {
    final why = _blocked();
    if (why != null) return McpToolResult.error(why);
    final out = <Map<String, Object?>>[];
    final treeHosts = await _treeHostIds();
    for (final MapEntry(key: id, value: s) in _ref.read(activeSessionsProvider).entries) {
      if (await _ownSession(id, treeHosts: treeHosts) == null) continue;
      out.add({
        'session_id': id,
        'host_id': s.connectionId,
        'host_name': s.connectionLabel,
        'status': s.status.name,
        'started_at': s.startedAt?.toUtc().toIso8601String(),
      });
    }
    _log('mcp_list_sessions', caller, success: true);
    final text = out.isEmpty
        ? 'No sessions are open on the person\'s own hosts.'
        : out.map((s) => '- ${s['host_name']} (session ${s['session_id']}): ${s['status']}').join('\n');
    return McpToolResult(text, structured: {'sessions': out});
  }

  // ── open_session ──

  Future<McpToolResult> _openSession(Map<String, Object?> args, McpCaller caller) async {
    final why = _blocked();
    if (why != null) return McpToolResult.error(why);
    final hostId = args.requireString('host_id');
    final host = (await _hosts()).where((h) => h.connection.id == hostId).firstOrNull;
    if (host == null) return McpToolResult.error('No host with id $hostId in the person\'s own host list.');
    final c = host.connection;
    if (!_openable.contains(c.protocol)) {
      _log('mcp_open_session', caller, connectionId: c.id, success: false);
      return McpToolResult.error('${c.label} is a ${c.protocol} host; only SSH, Mosh and Eternal Terminal hosts can be '
          'opened from here. The person can open it in ZestSSH.');
    }
    // Opening a host runs what the person set to run as it opens (its
    // start-up command, the port forwards that start by themselves), so the
    // person agrees first, once for each host and app until ZestSSH locks or
    // AI apps get a new token or are turned off. A session already open is
    // only handed back: nothing runs.
    if (_openTerminalOf(c.id) == null) {
      final key = '${c.id}\n${_app(caller)}';
      if (!_openAllowed.contains(key)) {
        final refusal = await _ask(McpOpenRequest(caller: caller, hostName: c.label), caller,
            'The person did not allow opening a session to ${c.label}.');
        if (refusal != null) {
          _log('mcp_open_session', caller, connectionId: c.id, success: false);
          return refusal;
        }
        _openAllowed.add(key);
      }
    }
    final id = _sessions.startSession(c, space: const TreeSpace());
    if (id == null) {
      _log('mcp_open_session', caller, connectionId: c.id, success: false);
      return const McpToolResult.error('ZestSSH has as many sessions open as the person\'s plan allows. '
          'Ask them to close one, or use a session already open (list_sessions).');
    }
    final status = await _settled(id, const Duration(seconds: 30));
    final ok = status == SessionStatus.connected;
    _log('mcp_open_session', caller, connectionId: c.id, success: ok);
    final s = _ref.read(activeSessionsProvider)[id];
    final text = switch (status) {
      SessionStatus.connected => 'Connected to ${c.label}. Session id: $id',
      SessionStatus.connecting =>
        'Still connecting to ${c.label} (ZestSSH may be asking the person something). Session id: $id',
      _ => 'Could not connect to ${c.label}${s?.errorMessage == null ? '' : ': ${s!.errorMessage}'}. Session id: $id',
    };
    return McpToolResult(text,
        structured: {'session_id': id, 'host_id': c.id, 'status': status?.name ?? 'disconnected'}, isError: !ok && status != SessionStatus.connecting);
  }

  /// The terminal session open (or opening) to the host [hostId] that
  /// [ActiveSessionsNotifier.startSession] would hand back rather than open
  /// another: the host's own terminal, as its own account, in the Tree.
  String? _openTerminalOf(String hostId) {
    if (_sessions.spaceOfConnection(hostId) is OrchardSpace) return null;
    for (final MapEntry(key: id, value: s) in _ref.read(activeSessionsProvider).entries) {
      if (s.connectionId != hostId) continue;
      if (s.status != SessionStatus.connected && s.status != SessionStatus.connecting) continue;
      if (_sessions.accountOf(id) != null || _sessions.isFilesOnly(id) || _sessions.isScreen(id)) continue;
      return id;
    }
    return null;
  }

  /// The session's status once it is no longer connecting, or after [limit].
  Future<SessionStatus?> _settled(String id, Duration limit) async {
    final end = DateTime.now().add(limit);
    while (true) {
      final status = _ref.read(activeSessionsProvider)[id]?.status;
      if (status != SessionStatus.connecting || DateTime.now().isAfter(end)) return status;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }

  // ── read_output ──

  Future<McpToolResult> _readOutput(Map<String, Object?> args, McpCaller caller) async {
    final why = _blocked();
    if (why != null) return McpToolResult.error(why);
    final id = args.requireString('session_id');
    final lines = args.optionalInt('lines', fallback: 100, min: 1, max: 2000);
    final own = await _ownSession(id);
    if (own == null) return McpToolResult.error('No terminal session $id on the person\'s own hosts (list_sessions).');
    if (!(_readable[id]?.contains(_app(caller)) ?? false)) {
      final refusal = await _ask(McpReadRequest(caller: caller, hostName: own.state.connectionLabel), caller,
          'The person did not allow reading this session.');
      if (refusal != null) {
        _log('mcp_read_output', caller, connectionId: own.connectionId, success: false);
        return refusal;
      }
      // (Unless the session ended meanwhile: what was allowed for it ends
      // with it.)
      final status = _ref.read(activeSessionsProvider)[id]?.status;
      if (status == null || status == SessionStatus.disconnected || status == SessionStatus.error) {
        return const McpToolResult.error('The session ended.');
      }
      _readable.putIfAbsent(id, () => <String>{}).add(_app(caller));
    }
    final terminal = _ref.read(activeSessionsProvider)[id]?.session?.terminal;
    if (terminal == null) return const McpToolResult.error('The session has no terminal yet (still connecting).');
    final text = _capped(TerminalText.all(terminal, last: lines).join('\n'));
    _log('mcp_read_output', caller, connectionId: own.connectionId, success: true);
    return McpToolResult(text.isEmpty ? '(the terminal is empty)' : text);
  }

  // ── run_command ──

  Future<McpToolResult> _runCommand(Map<String, Object?> args, McpCaller caller) async {
    final why = _blocked();
    if (why != null) return McpToolResult.error(why);
    final id = args.requireString('session_id');
    final command = args.requireString('command');
    final waitSeconds = args.optionalInt('wait_seconds', fallback: 10, min: 0, max: 120);
    if (command.length > 4096) return const McpToolResult.error('The command is longer than 4096 characters.');
    final space = _otherSpace.firstMatch(command)?.group(0);
    if (space != null) {
      final code = space.runes.first.toRadixString(16).toUpperCase().padLeft(4, '0');
      return McpToolResult.error('The command has U+$code, a line break, tab or space other than the plain space; '
          'send one line with plain spaces between its words.');
    }
    if (!CommandText.mayBeTyped(command)) {
      return const McpToolResult.error('The command has a line break or another control character; send one line.');
    }
    // Invisible format characters (right-to-left overrides, zero-width
    // ones) could make the question show other text than what would run.
    if (_formatCharacter.hasMatch(command)) {
      return const McpToolResult.error('The command has an invisible format character (a direction mark or a '
          'zero-width character); send it without one.');
    }
    final own = await _ownSession(id);
    if (own == null) return McpToolResult.error('No terminal session $id on the person\'s own hosts (list_sessions).');
    if (own.state.status != SessionStatus.connected) {
      return McpToolResult.error('The session is ${own.state.status.name}, not connected.');
    }
    final dangers = [for (final m in DangerousCommandService.checkFilled(command)) m.pattern];
    final refusal = await _ask(
      McpRunRequest(caller: caller, hostName: own.state.connectionLabel, command: command, dangers: dangers),
      caller,
      'The person did not allow this command. Nothing was typed.',
    );
    if (refusal != null) {
      _log('mcp_run_command', caller, connectionId: own.connectionId, command: command, success: false);
      return refusal;
    }
    final terminal = _ref.read(activeSessionsProvider)[id]?.session?.terminal;
    if (terminal == null) return const McpToolResult.error('The session has gone.');
    // The line the command is typed on, which the terminal moves up as
    // lines come and drops once its scrollback is full: where it is
    // afterwards is where the command's output starts. (Counting lines
    // before and after found nothing once the scrollback was full: the count
    // stays the same.)
    final mark = terminal.buffer.lines[terminal.buffer.absoluteCursorY];
    final sent = _sessions.sendInput(id, Uint8List.fromList(utf8.encode(CommandText.entered(command))));
    _log('mcp_run_command', caller, connectionId: own.connectionId, command: command, success: sent);
    if (!sent) return const McpToolResult.error('The session has no shell to type into.');
    // What it printed is returned here, as the question says; reading the
    // rest of the session (its scrollback, what comes later) stays read_output's
    // own question.
    await _quiet(terminal, Duration(seconds: waitSeconds));
    final text = _capped(_printedSince(terminal, mark).join('\n'));
    return McpToolResult(text.isEmpty ? '(nothing printed yet)' : text);
  }

  /// The terminal's lines from [mark] on, a line the terminal folded to fit
  /// its width put back together. Where [mark] is gone (more came than the
  /// scrollback keeps, the screen was cleared, the terminal was resized, or a
  /// full-screen program's screen is up), the last 200 lines.
  static List<String> _printedSince(Terminal terminal, BufferLine mark) {
    final lines = terminal.buffer.lines;
    if (!mark.attached || !identical(mark.owner, lines)) return TerminalText.all(terminal, last: 200);
    final start = mark.index;
    final out = <String>[];
    for (var i = start; i < lines.length; i++) {
      final line = lines[i];
      final text = line.getText();
      if (i > start && line.isWrapped && out.isNotEmpty) {
        out[out.length - 1] = out.last + text;
      } else {
        out.add(text);
      }
    }
    for (var i = 0; i < out.length; i++) {
      out[i] = out[i].trimRight();
    }
    while (out.isNotEmpty && out.last.isEmpty) {
      out.removeLast();
    }
    return out;
  }

  /// What [_quiet] compares: the end of the terminal ([_tailLines] lines),
  /// where its cursor is, and which lines are its first and last (a line
  /// that comes when the scrollback is full drops the first, so output that
  /// repeats one line still counts as output). Not the whole scrollback:
  /// thousands of lines made into one string five times a second, for as
  /// long as two minutes.
  static String _tail(Terminal terminal) {
    final buffer = terminal.buffer;
    final lines = buffer.lines;
    final out = StringBuffer('${lines.length} ${buffer.cursorX} ${buffer.absoluteCursorY}');
    if (lines.length > 0) {
      out.write(' ${identityHashCode(lines[0])} ${identityHashCode(lines[lines.length - 1])}');
    }
    for (var i = lines.length > _tailLines ? lines.length - _tailLines : 0; i < lines.length; i++) {
      out
        ..write('\n')
        ..write(lines[i].getText());
    }
    return out.toString();
  }

  /// Waits until the terminal's text has not changed for a second after it
  /// first changed, or [limit] went by.
  Future<void> _quiet(Terminal terminal, Duration limit) async {
    if (limit == Duration.zero) return;
    final end = DateTime.now().add(limit);
    var last = _tail(terminal);
    var stillSince = DateTime.now();
    var changed = false;
    while (DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final now = _tail(terminal);
      if (now != last) {
        last = now;
        changed = true;
        stillSince = DateTime.now();
      } else if (changed && DateTime.now().difference(stillSince) >= const Duration(seconds: 1)) {
        return;
      }
    }
  }

  /// At most 64 KB of text, the end of it kept.
  static String _capped(String text) {
    const max = 64 * 1024;
    if (text.length <= max) return text;
    return '(earlier output cut)\n${text.substring(text.length - max)}';
  }
}
