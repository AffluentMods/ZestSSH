/// ZestSSH for the person's own AI (4.1 preview): the MCP server's switch
/// and port, the server itself while it runs, and the tools it offers. (The
/// AI apps' tokens, one for each since 5.0, are mcp_tokens.dart's.)
///
/// What an AI app may do, and what the person decides:
///
/// * See the hosts of the person's own (Personal) list: names, addresses,
///   users, groups and tags. Never a password, a key, a note, a start-up
///   command or anything a team keeps: a team's hosts are the team's, and
///   the preview offers none of them (a team's rules, its watched vaults and
///   its session logs were made for people at the keyboard).
/// * See the sessions open on those hosts, and open one: the person allows
///   it once for each host and app until ZestSSH locks, AI apps are turned
///   off or that app is removed (opening runs the host's start-up command and
///   starts its port forwards), and the session opens
///   in ZestSSH as one the person opened would, asking them what it would ask
///   them (a host key, a password).
/// * Read what a session's terminal shows: the person allows it once for
///   each session, in ZestSSH's own window.
/// * Run a command: typed into the session's terminal, where the person sees
///   it, only once they allowed that very command, every time, in ZestSSH's
///   own window (an AI app could not be trusted to ask for them). The
///   dangerous command check runs on it first and its finding is shown.
/// * Run one of the person's own scripts (5.0, step 5): its plan is shown on
///   their device every run and only their Run starts it; then every host it
///   opens and every command it types is asked about, as for any run an AI
///   app starts. The AI app sees a script's name and description, never its
///   text.
///
/// Everything an AI app did is kept in the activity list (the automation
/// history of the person's Tree), without what the hosts printed.
///
/// The server runs only on a computer (Windows, macOS, Linux), only while the
/// switch is on and the database open, and answers nothing while ZestSSH is
/// locked: locking takes back every question and what was allowed for
/// reading.
///
/// It runs on every plan. The free plan has one AI app ([kMcpFreeApps]): the
/// first of the kept list, the oldest ([mcpFreeApps]). More than one is
/// Squeezed's (or a team seat's, which has the full app): on the free plan a
/// request with another app's token is refused with why, and no second app
/// is added. The plan is asked at every request, so one that ends or starts
/// counts from the next request, with no restart; one that ends also ends
/// the calls still running of the apps it no longer has, and forgets what
/// they were allowed. Scripts through an AI app stay Squeezed's on their own
/// ([McpTools._needsSqueezed]).
library;

import 'package:zestssh/features/activity/activity_log.dart';
import 'package:zestssh/features/scripting/saved_scripts.dart' show scriptSourceMark;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/widgets.dart' show BuildContext;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'package:xterm/xterm.dart' show BufferLine, Terminal;
import 'package:zestssh/database/daos/connections_dao.dart' show ConnectionWithDetails;
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_in_app_mode.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/mcp_scopes.dart';
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/features/mcp/mcp_server.dart';
import 'package:zestssh/features/mcp/mcp_tokens.dart';
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/features/scripting/saved_scripts.dart' show kScriptDescriptionMax, kScriptDraftsKept, kScriptNameMax, scriptSourceFits;
import 'package:zestssh/features/scripting/script_api.dart' show ScriptMcpTool, kMcpTools, kScriptApiVersion;
import 'package:zestssh/features/scripting/script_approvals.dart' show ScriptCommandQuestion;
import 'package:zestssh/features/scripting/script_language.dart';
import 'package:zestssh/features/scripting/script_record.dart' show ScriptStarter;
import 'package:zestssh/features/scripting/script_runner.dart' show ScriptRunStatus;
import 'package:zestssh/features/scripting/script_runs.dart' show ScriptRunOutcome;
import 'package:zestssh/features/scripting/script_service.dart' show ScriptsNeedSqueezed, runKeptScript, scriptMeantFor;
import 'package:zestssh/features/scripting/widgets/script_run_panel.dart';
import 'package:zestssh/features/terminal/terminal_reader.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/router/router.dart' show routerProvider;
import 'package:zestssh/services/dangerous_command_service.dart';
import 'package:zestssh/utils/command_text.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/platform_utils.dart';

// ── Settings ─────────────────────────────────────────────────────────

/// Why an AI app's call was not done, kept with its activity entry: the person made the app read only.
const kMcpReadOnlyRefused = 'read_only';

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

/// Not started: the AI apps' tokens could not be read from the keychain
/// ([code], the kind of failure).
class McpTokensUnread extends McpStatus {
  const McpTokensUnread(this.code);
  final String code;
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

/// The server: started and stopped as the switch, the port and the database
/// change. The app's root keeps it alive. The AI apps' tokens are read at
/// every request: adding or removing one does not restart it.
final mcpServerProvider = NotifierProvider<McpServerController, McpStatus>(McpServerController.new);

class McpServerController extends Notifier<McpStatus> {
  @override
  McpStatus build() {
    final enabled = ref.watch(mcpEnabledProvider);
    final port = ref.watch(mcpPortProvider);
    final dbReady = ref.watch(dbReadyProvider);
    // On every plan: which apps the plan has is asked at each request (McpServer.everyApp), never
    // here, so the plan changing does not start the server again.
    if (!isDesktopPlatform || !enabled || !dbReady) return const McpOff();
    // Watched only now: the tokens are read the first time they are needed
    // (AI apps turned on, or Settings showing them), never for a person who
    // has not turned AI apps on. Only whether they are read: one added,
    // removed or used does not start the server again.
    // Read (true), not to be read (false: the keychain refused; Retry in
    // Settings reads them again), or being read (null).
    final read = ref.watch(mcpTokensProvider
        .select((tokens) => tokens.hasValue ? true : (tokens.hasError && !tokens.isLoading ? false : null)));
    if (read == false) {
      final error = ref.read(mcpTokensProvider).error;
      return McpTokensUnread(error == null ? 'Exception' : errorKind(error));
    }
    if (read == null) return const McpStarting();

    // These tools are this server's: AI apps turned off make new ones, so
    // what the person allowed before is asked again. (A plan that ends
    // forgets it for the apps the free plan does not have: below.)
    final tools = McpTools(ref);
    ref.onDispose(tools.close);
    final server = McpServer(
      protocol: McpProtocol(
        serverName: 'ZestSSH',
        serverVersion: ref.read(appVersionProvider).valueOrNull ?? '4.1',
        instructions: kMcpInstructions,
        tools: tools.all,
        toolsFor: tools.forCaller,
        apiVersion: kScriptApiVersion,
      ),
      tokens: () => ref.read(mcpTokensProvider).valueOrNull ?? const [],
      everyApp: () => ref.read(isProProvider),
      onUsed: (token) => ref.read(mcpTokensProvider.notifier).used(token.id, DateTime.now()),
      port: port,
    );
    // An app the person removed: its next request is refused (the server
    // reads the tokens at each one), its calls still running end with their
    // questions taken back, and what it was allowed is forgotten. The other
    // apps go on.
    ref.listen<AsyncValue<List<McpAppToken>>>(mcpTokensProvider, (before, now) {
      final kept = {for (final t in now.valueOrNull ?? const <McpAppToken>[]) t.id};
      for (final t in before?.valueOrNull ?? const <McpAppToken>[]) {
        if (kept.contains(t.id)) continue;
        server.protocol.cancelToken(t.id);
        tools.forget(t.id);
      }
    });
    // The plan ended: the apps the free plan does not have are refused from their next request (the
    // server asks the plan at each one); as for a removed app, their calls still running end with
    // their questions taken back, and what they were allowed is forgotten, so it is asked again
    // when the plan is back. The free plan's own app goes on.
    ref.listen<bool>(isProProvider, (_, squeezed) {
      if (squeezed) return;
      final kept = ref.read(mcpTokensProvider).valueOrNull ?? const <McpAppToken>[];
      for (final t in kept) {
        if (mcpAppWorks(t.id, kept, everyApp: false)) continue;
        server.protocol.cancelToken(t.id);
        tools.forget(t.id);
      }
    });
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
    'command, every time, in ZestSSH\'s window, so say what you are about to run and why. list_scripts and '
    'run_script run one of the person\'s own scripts: they see its plan and start it, then allow each host and '
    'command. read_script gives a script\'s whole text, once the person allows it for that text (anything written in '
    'it, a password too: nothing is masked); propose_script leaves a script you wrote as a draft, which never runs '
    'until the person saves it. Scripts are JavaScript or TypeScript (types only, taken out before a run). The '
    'person chooses which of their hosts each AI app may use: a host outside that is '
    'never listed and is refused (out_of_scope). Saved passwords and keys are never given out. Team hosts are not '
    'offered.';

/// [t], one of [kMcpTools], as the server offers it (its name, title, description, arguments and
/// hints), answered by [run].
McpTool mcpToolOf(ScriptMcpTool t, Future<McpToolResult> Function(Map<String, Object?> args, McpCaller caller) run) =>
    McpTool(
      name: t.name,
      title: t.title,
      description: t.about,
      inputSchema: t.inputSchema,
      readOnly: t.readsOnly,
      destructive: t.destructive,
      idempotent: t.idempotent,
      openWorld: t.reachesHosts,
      run: run,
    );

/// Where a script run an AI app started shows its panel (the app's navigator, as its questions are
/// shown: answerMcpRequests); null where nothing is on screen.
final mcpNavigatorProvider = Provider<BuildContext? Function()>(
    (ref) => () => ref.read(routerProvider).routerDelegate.navigatorKey.currentContext);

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

/// Protocols a session can be opened for, read and typed into: those with a
/// terminal and an encrypted connection. A telnet or serial session, or a
/// shell of this computer, that the person has open is not offered
/// ([McpTools._ownSession]): what is typed there would cross the network in
/// the clear, or run on the person's own computer.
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
  /// id, the apps it was allowed for, each by its token ([_who]): never by
  /// the name an app gives, which another app can give too.
  final _readable = <String, Set<String>>{};

  /// The hosts an AI app was let open a session to: the host's id and the
  /// app ([_who]), a line apart. Like [_readable], until ZestSSH locks, AI
  /// apps are turned off or that app is removed ([forget]).
  final _openAllowed = <String>{};

  /// The scripts an AI app was let read: the script's id, its text's mark and the app ([_who]), a
  /// line apart. Like [_readable], until ZestSSH locks, AI apps are turned off or that app is removed.
  final _scriptsReadable = <String>{};

  /// Made anew when ZestSSH locks or these tools are put away ([_halt]): an
  /// answer to a question asked under an older one does nothing.
  Object _epoch = Object();

  /// The calls under way that [_halt] ends (their questions are taken back,
  /// their waits stop): one for each, made by [_untilHalt] and taken off when
  /// its call is over. (They all listened to one future that lived until the
  /// next lock, which so kept every question ever asked, a command or a whole
  /// script plan with it, for as long as ZestSSH stayed unlocked.)
  final _underWay = <Completer<void>>{};

  /// How many calls [_halt] would end now.
  @visibleForTesting
  int get callsUnderWay => _underWay.length;

  /// Completes at the next [_halt], for one call: taken off [_underWay] when
  /// the call is over.
  Completer<void> _untilHalt() {
    final halted = Completer<void>();
    _underWay.add(halted);
    return halted;
  }

  /// The server these tools were made for has stopped.
  bool _closed = false;

  /// The server stopped (AI apps turned off, the plan ended).
  void close() {
    _closed = true;
    _halt();
  }

  /// The person removed the AI app with the token [tokenId]: what it was
  /// allowed is forgotten (a token made later is another app, asked anew).
  void forget(String tokenId) {
    final who = mcpTokenScopeKey(tokenId);
    for (final apps in _readable.values) {
      apps.remove(who);
    }
    _openAllowed.removeWhere((key) => key.endsWith('\n$who'));
    _scriptsReadable.removeWhere((key) => key.endsWith('\n$who'));
  }

  void _halt() {
    _readable.clear();
    _openAllowed.clear();
    _scriptsReadable.clear();
    _epoch = Object();
    final ended = _underWay.toList();
    _underWay.clear();
    for (final halted in ended) {
      if (!halted.isCompleted) halted.complete();
    }
  }

  /// Who [caller] is, for what it was allowed: its token, or the in-app AI
  /// (under a key no token has: an app that calls itself what the in-app AI
  /// is called shared the in-app AI's approvals while they went by name).
  /// Null for a caller with neither, which none that comes through the
  /// server is: nothing allowed is kept for it (what it is allowed is never
  /// written down, so it is asked every time).
  static String? _who(McpCaller caller) => mcpScopeKey(caller);

  /// Whether [caller]'s token is no longer one of the person's AI apps: they
  /// removed it while its call was running.
  bool _removed(McpCaller caller) {
    final id = caller.tokenId;
    // (Not read here for the first time: the server has read them before
    // any call of a token comes.)
    if (id == null || !_ref.exists(mcpTokensProvider)) return false;
    final tokens = _ref.read(mcpTokensProvider).valueOrNull;
    return tokens != null && !tokens.any((t) => t.id == id);
  }

  /// The tools that ask the person (their activity's approval is that question).
  static const _asks = {'mcp_open_session', 'mcp_read_output', 'mcp_run_command', 'mcp_run_script', 'mcp_read_script'};

  /// What answers each tool of [kMcpTools], by its name.
  late final Map<String, Future<McpToolResult> Function(Map<String, Object?> args, McpCaller caller)> _runs = {
    'list_hosts': _listHosts,
    'list_sessions': _listSessions,
    'open_session': _openSession,
    'read_output': _readOutput,
    'run_command': _runCommand,
    'list_scripts': _listScripts,
    'run_script': _runScript,
    'read_script': _readScript,
    'propose_script': _proposeScript,
  };

  /// The tools, as the API's table has them (kMcpTools, script_api.dart: 5.0, step 4): their names,
  /// titles, descriptions, arguments and hints; each answered here, with the questions its row says
  /// it asks.
  /// A tool that changes something refuses an app that is read only ([_refusedReadOnly]) at the
  /// call itself, whatever list the app was given.
  List<McpTool> all() => [
        for (final t in kMcpTools)
          mcpToolOf(
              t,
              t.readsOnly
                  ? _runs[t.name]!
                  : (args, caller) async =>
                      _readOnly(caller) ? _refusedReadOnly(t.name, args, caller) : _runs[t.name]!(args, caller)),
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
  /// server still runs (these tools not put away), the app was not removed,
  /// ZestSSH did not lock (not even to be unlocked again) and is not locked.
  /// A question a lock or a stop took back closes by itself, but the person
  /// could have clicked in the same moment.
  ///
  /// [reads]: the question is for a read an app that is read only may still make; any other is
  /// refused where the person made the app read only while it was up.
  Future<McpToolResult?> _ask(McpRequest request, McpCaller caller, String refused, {bool reads = false}) async {
    final epoch = _epoch;
    final halted = _untilHalt();
    final bool allowed;
    try {
      allowed = await askMcp(
        _ref.read,
        request,
        cancelled: Future.any([halted.future, if (caller.cancelled != null) caller.cancelled!]),
      );
    } on McpQuestionsWaiting {
      return const McpToolResult.error('The person has questions from AI apps waiting already, so nothing was asked. '
          'Try again once they have answered those.');
    } finally {
      _underWay.remove(halted);
    }
    if (!allowed) return McpToolResult.error(refused);
    if (_closed || !identical(epoch, _epoch)) {
      return const McpToolResult.error('ZestSSH locked, or AI apps were turned off, while the person was being '
          'asked. Nothing was done.');
    }
    if (_removed(caller)) {
      return const McpToolResult.error('This AI app was removed in ZestSSH while the person was being asked. Nothing '
          'was done.');
    }
    if (!reads && _readOnly(caller)) {
      return const McpToolResult.error('read_only: the person made this AI app read only in ZestSSH while they were '
          'being asked. Nothing was done.');
    }
    final why = _blocked();
    if (why != null) return McpToolResult.error(why);
    return null;
  }

  // ── Read only (5.1.0) ──

  /// Whether [caller] is ZestSSH AI let read its hosts' terminals without asking (5.4,
  /// [AiPermissionMode.readsOnItsOwn]). Never another AI app.
  bool _readsOnItsOwn(McpCaller caller) =>
      caller.inApp && _ref.read(aiPermissionModeProvider) == AiPermissionMode.readsOnItsOwn;

  /// Whether the person made [caller]'s app read only (McpAppToken.readOnly), read at every call and
  /// again after every question, as its hosts are. ZestSSH AI has no token: its own choice decides (5.4).
  bool _readOnly(McpCaller caller) {
    // ZestSSH AI has no token: it is read only where the person chose "Only read, never change" (5.4).
    if (caller.inApp) return _ref.read(aiPermissionModeProvider) == AiPermissionMode.readOnly;
    final id = caller.tokenId;
    if (id == null || !_ref.exists(mcpTokensProvider)) return false;
    final tokens = _ref.read(mcpTokensProvider).valueOrNull;
    return tokens?.any((t) => t.id == id && t.readOnly) ?? false;
  }

  /// The tools [caller] is offered: every one, or for an app that is read only those that change
  /// nothing.
  List<McpTool> forCaller(McpCaller caller) {
    final tools = all();
    return _readOnly(caller) ? [for (final t in tools) if (t.readOnly) t] : tools;
  }

  /// A tool that changes something, called by an app that is read only: refused before anything is
  /// asked or done, and kept in the activity log as the tools' other refusals are, with what it was
  /// for (the command and its session's host, the host, the script) and why ([kMcpReadOnlyRefused]),
  /// so What AI apps did names it (5.2).
  Future<McpToolResult> _refusedReadOnly(String tool, Map<String, Object?> args, McpCaller caller) async {
    var connectionId = '';
    var detail = '';
    try {
      switch (tool) {
        case 'open_session':
          connectionId = args['host_id'] as String? ?? '';
        case 'run_command':
          detail = args['command'] as String? ?? '';
          final id = args['session_id'];
          if (id is String) connectionId = (await _ownSession(id))?.connectionId ?? '';
        case 'run_script':
          final id = args['script_id'];
          if (id is String) detail = (await _tree.scriptsDao.getById(id))?.name ?? '';
        case 'propose_script':
          detail = (args['name'] as String? ?? '').trim();
      }
    } catch (_) {
      // (Arguments of the wrong kind, or ZestSSH locked meanwhile: kept without what it was for.)
    }
    _log('mcp_$tool', caller, connectionId: connectionId, command: detail, success: false, reason: kMcpReadOnlyRefused);
    if (caller.inApp) {
      return const McpToolResult.error('read_only: the person chose "Only read, never change" for ZestSSH AI (at the top '
          'of its panel): you may list hosts, sessions and scripts and read what the person allows, and never open a '
          'session, type a command, run a script or leave a draft. Nothing was asked or done. If a change is needed, '
          'say what you would run and why, and let the person run it or change that choice.');
    }
    return McpToolResult.error('read_only: the person made ${caller.shownName ?? 'this AI app'} read only in '
        'ZestSSH (Settings > AI > MCP server): it may list hosts, sessions and scripts and read what the person allows, '
        'and never opens a session, types a command, runs a script or leaves a draft. Nothing was asked or done.');
  }

  AppDatabase get _tree => _ref.read(treeDatabaseProvider);

  Future<List<ConnectionWithDetails>> _hosts() => _tree.connectionsDao.watchAllWithDetails().first;

  ActiveSessionsNotifier get _sessions => _ref.read(activeSessionsProvider.notifier);

  /// The session [id], where it is a terminal of a host in the person's
  /// Tree, working in the Tree (not a team's session), over one of the
  /// protocols a session is opened for ([_openable]).
  Future<({SessionState state, String connectionId})?> _ownSession(String id, {Map<String, String>? treeHosts}) async {
    final found = await _treeSession(id, treeHosts: treeHosts);
    if (found == null || !_openable.contains(found.protocol)) return null;
    return (state: found.state, connectionId: found.connectionId);
  }

  /// The session [id] with its host's protocol, where it is a terminal of a
  /// host in the person's Tree, working in the Tree: whatever its protocol.
  Future<({SessionState state, String connectionId, String protocol})?> _treeSession(String id,
      {Map<String, String>? treeHosts}) async {
    final state = _ref.read(activeSessionsProvider)[id];
    final connId = state?.connectionId;
    if (state == null || connId == null) return null;
    if (_sessions.spaceOfConnection(connId) is OrchardSpace) return null;
    if (_sessions.isFilesOnly(id) || _sessions.isScreen(id)) return null;
    final protocol = (treeHosts ?? await _treeHostProtocols())[connId];
    if (protocol == null) return null;
    return (state: state, connectionId: connId, protocol: protocol);
  }

  /// The hosts of the person's Tree: each one's protocol, by its id.
  Future<Map<String, String>> _treeHostProtocols() async =>
      {for (final c in await _tree.connectionsDao.getAll()) c.id: c.protocol};

  /// What a call for the session [id] is answered where [_ownSession] gives none: that there is no
  /// such session; or, for a session of a host [caller] may use that is not over one of [_openable],
  /// that such a session is not read or typed into (an app that may not use the host learns nothing
  /// of it).
  Future<McpToolResult> _noSession(String id, McpCaller caller) async {
    final found = await _treeSession(id);
    if (found != null && !_openable.contains(found.protocol) && await _inScope(caller, found.connectionId)) {
      return McpToolResult.error('${found.state.connectionLabel} is a ${found.protocol} session; only SSH, Mosh and '
          'Eternal Terminal sessions are read or typed into from here. Nothing was asked or done. The person can use '
          'it in ZestSSH.');
    }
    return McpToolResult.error('No terminal session $id on the person\'s own hosts (list_sessions).');
  }

  // ── Scopes (5.0, step 5.4) ──

  /// The hosts [caller] may reach, as the person set them for it (none until they did), read at every
  /// call and again after every question: a change is the next call's, a call already waiting included.
  HostScope _scope(McpCaller caller) => _ref.read(mcpScopesProvider.notifier).ofCaller(caller);

  Future<bool> _inScope(McpCaller caller, String hostId) async {
    final scope = _scope(caller);
    if (scope.kind == HostScopeKind.all) return true;
    final c = await _tree.connectionsDao.getById(hostId);
    return c != null && scope.allows(c.id, c.groupId);
  }

  /// The refusal of [action] for a host out of [caller]'s scope, kept in the activity log as every
  /// other refusal of the tools is: before the person is asked, and after, where the scope changed
  /// while they were.
  McpToolResult _outOfScope(McpCaller caller, String hostName,
      {required String action, required String connectionId, String command = ''}) {
    _log(action, caller, connectionId: connectionId, command: command, success: false);
    return McpToolResult(
      'out_of_scope: $hostName is not among the hosts the person lets ${caller.shownName ?? 'this app'} use. They '
      'choose them in ZestSSH, Settings > AI > MCP server. Nothing was asked or done.',
      // The in-app AI's card offers to let it use the host, one press of the person's (5.2); for it
      // alone: this never leaves the app (another app widens its hosts in the hosts choice).
      structured: caller.inApp ? {'out_of_scope_host': connectionId, 'out_of_scope_name': hostName} : null,
      isError: true,
    );
  }

  void _log(String action, McpCaller caller,
      {String connectionId = '', String command = '', required bool success, String reason = ''}) {
    try {
      final dao = _tree.automationHistoryDao;
      unawaited(dao.insert(AutomationHistoryCompanion(
        id: Value(const Uuid().v4()),
        timestamp: Value(DateTime.now()),
        action: Value(action),
        connectionId: Value(connectionId),
        // As the activity log keeps it: on one line, cut, and not at all where it looks like it
        // carries a secret (a password after -p, a token in a header).
        command: Value(activityDetail(command) ?? ''),
        snippetName: Value(caller.shownName ?? 'AI app'),
        success: Value(success),
        // Why it was not done, where that is worth saying ([kMcpReadOnlyRefused]); what a host printed
        // is never kept, so this column holds nothing else for an AI app.
        stderr: Value(reason),
        elapsedMs: const Value(0),
      )).then((_) => dao.trim(500)).catchError((Object e) {
        // (A database closed meanwhile, as ZestSSH locks.)
        AppLogger.warning('MCP: the activity was not kept (${errorKind(e)})');
      }));
    } catch (e) {
      AppLogger.warning('MCP: the activity was not kept (${errorKind(e)})');
    }
    // The one activity log (5.0, step 5.7): an AI app's, the approval its question, where it asks;
    // after the history above, which is queued first.
    unawaited(logActivity(
      _tree,
      actor: ActivityActor.aiApp,
      actorName: caller.shownName,
      hostId: connectionId,
      action: action.replaceFirst('mcp_', ''),
      command: command,
      approval: _asks.contains(action) ? (success ? ActivityApproval.asked : ActivityApproval.none) : null,
      outcome: success ? 'ok' : 'refused',
    ));
  }

  // ── list_hosts ──

  Future<McpToolResult> _listHosts(Map<String, Object?> args, McpCaller caller) async {
    final why = _blocked();
    if (why != null) return McpToolResult.error(why);
    final query = args.optionalString('query')?.trim().toLowerCase();
    final scope = _scope(caller);
    final hosts = await _hosts();
    final tags = await _tree.connectionTagsDao.getAllAssignments();
    final open = {
      for (final s in _ref.read(activeSessionsProvider).values)
        if (s.connectionId != null && s.status != SessionStatus.disconnected) s.connectionId!,
    };
    final out = <Map<String, Object?>>[];
    for (final h in hosts) {
      final c = h.connection;
      // Never offered where it is out of the app's scope.
      if (!scope.allows(c.id, c.groupId)) continue;
      final hostTags = tags[c.id] ?? const <String>[];
      final entry = <String, Object?>{
        'id': c.id,
        'name': c.label,
        'address': c.host,
        'port': c.port,
        'user': h.signInUser,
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
    final text = scope.kind == HostScopeKind.none
        ? 'The person has not chosen any hosts for ${caller.shownName ?? 'this app'} yet. They choose them in ZestSSH, '
            'Settings > AI > MCP server.'
        : out.isEmpty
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
    final treeHosts = await _treeHostProtocols();
    for (final MapEntry(key: id, value: s) in _ref.read(activeSessionsProvider).entries) {
      if (await _ownSession(id, treeHosts: treeHosts) == null) continue;
      if (!await _inScope(caller, s.connectionId!)) continue;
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
    if (!_scope(caller).allows(c.id, c.groupId)) {
      return _outOfScope(caller, c.label, action: 'mcp_open_session', connectionId: c.id);
    }
    if (!_openable.contains(c.protocol)) {
      _log('mcp_open_session', caller, connectionId: c.id, success: false);
      return McpToolResult.error('${c.label} is a ${c.protocol} host; only SSH, Mosh and Eternal Terminal hosts can be '
          'opened from here. The person can open it in ZestSSH.');
    }
    // Opening a host runs what the person set to run as it opens (its
    // start-up command, the port forwards that start by themselves), so the
    // person agrees first, once for each host and app until ZestSSH locks,
    // AI apps are turned off or the app is removed. A session already open
    // is only handed back: nothing runs.
    if (_openTerminalOf(c.id) == null) {
      final who = _who(caller);
      final key = '${c.id}\n$who';
      if (!_openAllowed.contains(key)) {
        final refusal = await _ask(McpOpenRequest(caller: caller, hostName: c.label, connectionId: c.id), caller,
            'The person did not allow opening a session to ${c.label}.');
        if (refusal != null) {
          _log('mcp_open_session', caller, connectionId: c.id, success: false);
          return refusal;
        }
        if (!await _inScope(caller, c.id)) {
          return _outOfScope(caller, c.label, action: 'mcp_open_session', connectionId: c.id);
        }
        if (who != null) _openAllowed.add(key);
      }
    }
    final id = _sessions.startSession(c, space: const TreeSpace());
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
    if (own == null) return _noSession(id, caller);
    if (!await _inScope(caller, own.connectionId)) {
      return _outOfScope(caller, own.state.connectionLabel, action: 'mcp_read_output', connectionId: own.connectionId);
    }
    final who = _who(caller);
    // (ZestSSH AI let read on its own, 5.4: a session of a host in its scope is read without asking.)
    if (!(_readable[id]?.contains(who) ?? false) && !_readsOnItsOwn(caller)) {
      final refusal = await _ask(McpReadRequest(caller: caller, hostName: own.state.connectionLabel, connectionId: own.connectionId), caller,
          'The person did not allow reading this session.',
          reads: true);
      if (refusal != null) {
        _log('mcp_read_output', caller, connectionId: own.connectionId, success: false);
        return refusal;
      }
      // (Unless the session ended, or its host left the app's scope, meanwhile:
      // a yes is kept only for a session still open on a host still in scope.)
      final status = _ref.read(activeSessionsProvider)[id]?.status;
      if (status == null || status == SessionStatus.disconnected || status == SessionStatus.error) {
        return const McpToolResult.error('The session ended.');
      }
      if (!await _inScope(caller, own.connectionId)) {
        return _outOfScope(caller, own.state.connectionLabel, action: 'mcp_read_output', connectionId: own.connectionId);
      }
      if (who != null) _readable.putIfAbsent(id, () => <String>{}).add(who);
    }
    final terminal = _ref.read(activeSessionsProvider)[id]?.session?.terminal;
    if (terminal == null) return const McpToolResult.error('The session has no terminal yet (still connecting).');
    final text = _capped(TerminalText.all(terminal, last: lines).join('\n'));
    _log('mcp_read_output', caller, connectionId: own.connectionId, success: true);
    return McpToolResult(text.isEmpty ? '(the terminal is empty)' : text);
  }

  // ── run_command ──

  Future<McpToolResult> _runCommand(Map<String, Object?> args, McpCaller caller) async {
    final halted = _untilHalt();
    try {
      return await _runCommandUntil(halted.future, args, caller);
    } finally {
      _underWay.remove(halted);
    }
  }

  Future<McpToolResult> _runCommandUntil(Future<void> halted, Map<String, Object?> args, McpCaller caller) async {
    final why = _blocked();
    if (why != null) return McpToolResult.error(why);
    // What the whole call is under, its output's wait included: a lock, AI apps turned off, the app
    // removed, its hosts changed or the app giving up end it, and what the command printed is not
    // given then.
    final epoch = _epoch;
    var gaveUp = false;
    final over = Future.any([halted, if (caller.cancelled != null) caller.cancelled!.then((_) => gaveUp = true)]);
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
    if (own == null) return _noSession(id, caller);
    if (own.state.status != SessionStatus.connected) {
      return McpToolResult.error('The session is ${own.state.status.name}, not connected.');
    }
    if (!await _inScope(caller, own.connectionId)) {
      return _outOfScope(caller, own.state.connectionLabel,
          action: 'mcp_run_command', connectionId: own.connectionId, command: command);
    }
    // The command is typed after whatever the session's line holds, and run with it at its Enter:
    // the person is asked about it only where that line holds nothing and no full-screen program
    // has the screen, and it is typed only where nothing at all was typed there meanwhile.
    final line = _sessions.shellLineOf(id);
    final busy = _lineNotClear(line);
    if (busy != null) {
      _log('mcp_run_command', caller, connectionId: own.connectionId, command: command, success: false);
      return busy;
    }
    final dangers = [for (final m in DangerousCommandService.checkFilled(command)) m.pattern];
    final refusal = await _ask(
      McpRunRequest(
        caller: caller,
        hostName: own.state.connectionLabel,
        command: command,
        dangers: dangers,
        connectionId: own.connectionId,
      ),
      caller,
      'The person did not allow this command. Nothing was typed.',
    );
    if (refusal != null) {
      _log('mcp_run_command', caller, connectionId: own.connectionId, command: command, success: false);
      return refusal;
    }
    // The scope changed while the person was asked: nothing is typed.
    if (!await _inScope(caller, own.connectionId)) {
      return _outOfScope(caller, own.state.connectionLabel,
          action: 'mcp_run_command', connectionId: own.connectionId, command: command);
    }
    final terminal = _ref.read(activeSessionsProvider)[id]?.session?.terminal;
    if (terminal == null) return const McpToolResult.error('The session has gone.');
    // Looked at again, with nothing awaited between this and the typing.
    final now = _sessions.shellLineOf(id);
    final changed = _lineNotClear(now) ??
        (now!.stamp == line!.stamp
            ? null
            : const McpToolResult.error('Something was typed into the session while the person was asked, so its '
                'command line may not be the one they allowed the command onto. Nothing was typed. Call run_command '
                'again.'));
    if (changed != null) {
      _log('mcp_run_command', caller, connectionId: own.connectionId, command: command, success: false);
      return changed;
    }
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
    // own question. Only while the app may still have it: the wait ends as
    // its access does, and its access is looked at again before anything is
    // given.
    final host = own.state.connectionLabel;
    await _quiet(terminal, Duration(seconds: waitSeconds),
        over: over, goesOn: () async => _accessEnded(epoch, caller, gaveUp) == null && await _inScope(caller, own.connectionId));
    final ended = _accessEnded(epoch, caller, gaveUp) ??
        (await _inScope(caller, own.connectionId)
            ? null
            : McpToolResult.error('out_of_scope: the person took $host out of the hosts this app may use while the '
                'command ran. The command was typed; what it printed is not given.'));
    if (ended != null) return ended;
    final text = _capped(_printedSince(terminal, mark).join('\n'));
    return McpToolResult(text.isEmpty ? '(nothing printed yet)' : text);
  }

  /// Why a command [caller] had typed under [epoch] has its output withheld, or null where the app
  /// may still have it: ZestSSH locked (even to be unlocked again), AI apps were turned off, the
  /// app was removed, or it gave up on its call ([gaveUp]).
  McpToolResult? _accessEnded(Object epoch, McpCaller caller, bool gaveUp) {
    if (_closed || !identical(epoch, _epoch) || _blocked() != null) {
      return const McpToolResult.error('ZestSSH locked, or AI apps were turned off, while the command ran. The command '
          'was typed; what it printed is not given.');
    }
    if (_removed(caller)) {
      return const McpToolResult.error('This AI app was removed in ZestSSH while the command ran. The command was '
          'typed; what it printed is not given.');
    }
    if (gaveUp) {
      return const McpToolResult.error('The call was cancelled while the command ran. The command was typed; what it '
          'printed is not given.');
    }
    return null;
  }

  /// Why a command cannot be typed onto the session's [line] (ActiveSessionsNotifier.shellLineOf)
  /// now, or null where it can: a full-screen program (an editor, a pager, tmux) would take it as
  /// its own keys, and text typed on the line and not entered yet would run with it. Nothing of
  /// what the line holds is said: the AI app may not have been let read the session.
  static McpToolResult? _lineNotClear(({bool clear, bool fullScreen, int stamp})? line) {
    if (line == null) return const McpToolResult.error('The session has gone.');
    if (line.fullScreen) {
      return const McpToolResult.error('The session is in a full-screen program (an editor, a pager, tmux or the '
          'like), which would take the command as its own keys. Nothing was asked or typed. Ask the person to leave '
          'it, then try again.');
    }
    if (!line.clear) {
      return const McpToolResult.error("The session's command line holds something typed and not entered yet, which "
          'would run together with the command. Nothing was asked or typed. Ask the person to finish or clear that '
          'line in ZestSSH (Enter, or Ctrl+C), then try again.');
    }
    return null;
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
  /// first changed, or [limit] went by; at once when [over] completes, or
  /// when [goesOn] (asked at every look) says no.
  Future<void> _quiet(Terminal terminal, Duration limit, {Future<void>? over, Future<bool> Function()? goesOn}) async {
    if (limit == Duration.zero) return;
    var ended = false;
    unawaited(over?.then((_) => ended = true));
    final end = DateTime.now().add(limit);
    var last = _tail(terminal);
    var stillSince = DateTime.now();
    var changed = false;
    while (DateTime.now().isBefore(end)) {
      final tick = Future<void>.delayed(const Duration(milliseconds: 200));
      await (over == null ? tick : Future.any([tick, over]));
      if (ended || (goesOn != null && !await goesOn())) return;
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

  // ── list_scripts ──

  /// Why the person's scripts cannot be listed or run: they are Squeezed's, on their own (the free
  /// plan's AI app is served, and has every tool but these).
  String? _needsSqueezed() => _ref.read(isProProvider)
      ? null
      : "Scripts need ZestSSH Squeezed, which this person's plan does not have now. Nothing was run.";

  Future<McpToolResult> _listScripts(Map<String, Object?> args, McpCaller caller) async {
    final why = _blocked() ?? _needsSqueezed();
    if (why != null) return McpToolResult.error(why);
    final query = args.optionalString('query')?.trim().toLowerCase();
    final scripts = [...await _tree.scriptsDao.getAll()]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final out = <Map<String, Object?>>[];
    for (final s in scripts) {
      if (query != null && query.isNotEmpty && !'${s.name} ${s.description ?? ''}'.toLowerCase().contains(query)) {
        continue;
      }
      out.add({
        'id': s.id,
        'name': s.name,
        'description': s.description,
        'language': (scriptLanguageOf(s.source) ?? ScriptLanguage.javascript).id,
        // (Only what the app's scope holds: the name of a host it may not use is never given it.)
        'meant_for': await scriptMeantFor(_tree, s, within: _scope(caller)),
        'last_run': s.lastEndedAs == null
            ? null
            : {'ended_as': s.lastEndedAs, 'at': s.lastRunAt?.toUtc().toIso8601String()},
      });
    }
    _log('mcp_list_scripts', caller, success: true);
    final text = out.isEmpty
        ? 'No scripts${query == null || query.isEmpty ? '' : ' match "$query"'}.'
        : out.map((s) {
            final about = s['description'] == null ? '' : ': ${s['description']}';
            final language = s['language'] == ScriptLanguage.typescript.id ? ', TypeScript' : '';
            final meant = (s['meant_for'] as List).isEmpty ? '' : ' (for ${(s['meant_for'] as List).join(', ')})';
            final last = s['last_run'] == null ? '' : ', last run ${(s['last_run'] as Map)['ended_as']}';
            return '- ${s['name']} (id ${s['id']}$language)$about$meant$last';
          }).join('\n');
    return McpToolResult(text, structured: {'scripts': out});
  }

  // ── run_script ──

  /// Runs one of the person's scripts as any run an AI app starts (ScriptStarter.aiApp): its plan
  /// put to the person in the line of AI apps' questions ([_ask]: the queue's cap, the 2 minutes
  /// from the call's arrival, taken back by a lock, a stop or the app giving up), which only their
  /// Run answers; then before the first session on each host and before every command, each a
  /// question of its own in that line ([_askDuringRun]). On the person's own hosts only
  /// (scriptHostsProvider, signed in as the app signs in), with its output in a panel on screen
  /// where there is one, and stopped when the call ends unanswered, ZestSSH locks or AI apps stop.
  Future<McpToolResult> _runScript(Map<String, Object?> args, McpCaller caller) async {
    final halted = _untilHalt();
    try {
      return await _runScriptUntil(halted.future, args, caller);
    } finally {
      _underWay.remove(halted);
    }
  }

  Future<McpToolResult> _runScriptUntil(Future<void> halted, Map<String, Object?> args, McpCaller caller) async {
    final why = _blocked() ?? _needsSqueezed();
    if (why != null) return McpToolResult.error(why);
    final id = args.requireString('script_id');
    final script = await _tree.scriptsDao.getById(id);
    if (script == null) return McpToolResult.error('No script with id $id in the person\'s scripts (list_scripts).');
    final epoch = _epoch;
    final over = Future.any([halted, if (caller.cancelled != null) caller.cancelled!]);
    final meantFor = await scriptMeantFor(_tree, script);
    final panel = ScriptRunPanelController(name: script.name);
    String? notRun;
    final ScriptRunOutcome outcome;
    try {
      outcome = await runKeptScript(
        _ref.read,
        script,
        startedBy: ScriptStarter.aiApp,
        // The app's scope around the script's own, read at every call of the run.
        outerScope: () => _scope(caller),
        approvePlan: (plan, takenBack) async {
          final request = McpScriptPlanRequest(caller: caller, scriptName: script.name, plan: plan, meantFor: meantFor);
          unawaited(takenBack.then((_) => request.reply(false)));
          final refusal = await _ask(request, caller, 'The person did not run the script. Nothing was opened or typed.');
          notRun = refusal?.text;
          return refusal == null;
        },
        ask: (question) => _askDuringRun(question, caller, epoch, over),
        onOutput: panel.add,
        onRunStarted: (record, stop) {
          unawaited(over.then((_) => stop()));
          panel.start(record, stop);
          final context = _ref.read(mcpNavigatorProvider)();
          if (context != null && context.mounted) unawaited(showScriptRunPanel(context, panel));
        },
      );
    } on ScriptsNeedSqueezed {
      return McpToolResult.error(_needsSqueezed() ?? 'Scripts need ZestSSH Squeezed. Nothing was run.');
    }
    panel.end(outcome.record);
    final result = outcome.result;
    final endedAs = outcome.record.endedAs ?? 'error';
    _log('mcp_run_script', caller, command: script.name, success: result?.status == ScriptRunStatus.ok);
    if (result == null) {
      return McpToolResult.error(notRun ?? 'ZestSSH is locked on this computer, so the script did not run.');
    }
    final printed = _capped(result.output.join('\n'));
    final error = result.error;
    final text = StringBuffer('${script.name} ended: $endedAs.');
    if (error != null) text.write(' ${error.name}: ${error.message}${error.line == null ? '' : ' (line ${error.line})'}');
    text.write(printed.isEmpty ? '\n(it printed nothing)' : '\nWhat it printed:\n$printed');
    return McpToolResult(
      text.toString(),
      structured: {
        'script_id': script.id,
        'ended_as': endedAs,
        // What it printed, not the value it ended with: that is whatever its last line gave, which a
        // script seldom means to hand anyone (a security review).
        if (error != null) 'error': {'name': error.name, 'message': error.message, 'line': error.line},
        'output': printed,
        'output_cut': result.outputCut,
      },
      isError: result.status != ScriptRunStatus.ok,
    );
  }

  /// A question of a run an AI app started, put to the person as the AI app's other questions are
  /// ([askMcp]): its 2 minutes from when it is asked (the run reaches it later than the call came),
  /// taken back by a lock, a stop or the app giving up ([over]). A yes counts only where ZestSSH
  /// did not lock and these tools were not put away meanwhile.
  Future<bool> _askDuringRun(ScriptCommandQuestion question, McpCaller caller, Object epoch, Future<void> over) async {
    final request = McpScriptQuestionRequest(
      caller: caller.during(caller.cancelled, arrivedAt: DateTime.now()),
      question: question,
    );
    // The run took the question back (Stop, its end, its own 2 minutes).
    unawaited(question.answer.then((_) => request.reply(false)));
    final bool yes;
    try {
      yes = await askMcp(_ref.read, request, cancelled: over);
    } on McpQuestionsWaiting {
      return false;
    }
    return yes &&
        !_closed &&
        identical(epoch, _epoch) &&
        _blocked() == null &&
        !_removed(caller) &&
        !_readOnly(caller);
  }

  // ── read_script ──

  /// One of the person's scripts, its whole text as it is, once they allowed it for that app and that
  /// text (a security review: a scrub cannot be made reliable on code, so
  /// nothing is masked and nothing is promised; the question says the whole text goes, passwords
  /// too; an edit asks again).
  Future<McpToolResult> _readScript(Map<String, Object?> args, McpCaller caller) async {
    final why = _blocked() ?? _needsSqueezed();
    if (why != null) return McpToolResult.error(why);
    final id = args.requireString('script_id');
    final script = await _tree.scriptsDao.getById(id);
    if (script == null) return McpToolResult.error('No script with id $id in the person\'s scripts (list_scripts).');
    final mark = scriptSourceMark(script.source);
    final who = _who(caller);
    final key = '$id\n$mark\n$who';
    if (!_scriptsReadable.contains(key)) {
      final refusal = await _ask(McpReadScriptRequest(caller: caller, scriptName: script.name), caller,
          'The person did not allow reading this script.',
          reads: true);
      if (refusal != null) {
        _log('mcp_read_script', caller, command: script.name, success: false);
        return refusal;
      }
      if (who != null) _scriptsReadable.add(key);
    }
    // Read again: what was allowed is that text, which an edit meanwhile is not.
    final now = await _tree.scriptsDao.getById(id);
    if (now == null) return const McpToolResult.error('The script was deleted meanwhile.');
    if (scriptSourceMark(now.source) != mark) {
      return const McpToolResult.error('The script was edited while the person was asked: call read_script again, '
          'and they are asked about the new text.');
    }
    _log('mcp_read_script', caller, command: now.name, success: true);
    // Its language is its "// zest-language:" line; one this ZestSSH does not know is said as written.
    final language = scriptLanguageOf(now.source)?.id ?? scriptLanguageWords(now.source) ?? 'javascript';
    return McpToolResult(
      '${now.name} (id ${now.id}, $language), its whole text:\n${now.source}',
      structured: {'script_id': now.id, 'name': now.name, 'language': language, 'source': now.source},
    );
  }

  // ── propose_script ──

  /// What an AI app wrote, left as a draft in Scripts marked as its own: it never runs, and is no
  /// kept script until the person saves it in the editor. Nothing is asked: nothing happens.
  Future<McpToolResult> _proposeScript(Map<String, Object?> args, McpCaller caller) async {
    final why = _blocked() ?? _needsSqueezed();
    if (why != null) return McpToolResult.error(why);
    final name = args.requireString('name').trim();
    var source = args.requireString('source');
    // Its language (5.0): what the call says, else what its "// zest-language:" line says, else
    // JavaScript; MCP propose_script accepts javascript and typescript only (matching kMcpTools).
    const mcpAllowed = {ScriptLanguage.javascript, ScriptLanguage.typescript};
    final said = args.optionalString('language');
    final asked = said == null ? null : ScriptLanguage.byId(said);
    if (said != null && (asked == null || !mcpAllowed.contains(asked))) {
      return const McpToolResult.error('language is javascript or typescript. Nothing was kept.');
    }
    final written = scriptLanguageOf(source);
    if (written == null || !mcpAllowed.contains(written)) {
      return McpToolResult.error('Its "// zest-language:" line says "${scriptLanguageWords(source)}"; ZestSSH runs '
          'javascript and typescript. Nothing was kept.');
    }
    if (asked != null && asked != written && scriptLanguageWords(source) != null) {
      return McpToolResult.error('language says ${asked.id}, and its "// zest-language:" line says ${written.id}: '
          'make them the same. Nothing was kept.');
    }
    final language = asked ?? written;
    source = withScriptLanguage(source, language);
    final description = args.optionalString('description')?.trim();
    if (name.length > kScriptNameMax) return McpToolResult.error('The name is longer than $kScriptNameMax characters.');
    if (_otherSpace.hasMatch(name) || _formatCharacter.hasMatch(name) || name.runes.any((r) => r < 0x20 || r == 0x7f)) {
      return const McpToolResult.error('The name has a line break, a tab, an unusual space or an invisible character; '
          'give it a plain one.');
    }
    if (!scriptSourceFits(source)) {
      return const McpToolResult.error('The script is empty, or longer than ZestSSH takes (1 MB of UTF-8).');
    }
    // What the person reads before saving it: no character that shows nothing or turns the text's
    // direction, so that it cannot read one way and run another (a security review).
    if (_formatCharacter.hasMatch(source) || (description != null && _formatCharacter.hasMatch(description))) {
      return const McpToolResult.error('The script or its description has an invisible or a text-direction character '
          '(a Unicode format character, such as U+202E or U+200B); write it without them. Nothing was kept.');
    }
    final dao = _tree.scriptsDao;
    final id = const Uuid().v4();
    final app = caller.shownName ?? 'AI app';
    final kept = await dao.insertDraftWithin(max: kScriptDraftsKept, ScriptDraftsCompanion.insert(
      id: id,
      name: name,
      source: source,
      description: Value(description == null || description.isEmpty
          ? null
          : (description.length > kScriptDescriptionMax ? description.substring(0, kScriptDescriptionMax) : description)),
      proposedBy: app,
      createdAt: DateTime.now(),
    ));
    if (!kept) {
      return const McpToolResult.error('The person has $kScriptDraftsKept drafts from AI apps to look at already. '
          'Ask them to save or delete some first. Nothing was kept.');
    }
    _log('mcp_propose_script', caller, command: name, success: true);
    return McpToolResult(
      'Kept as a draft in ZestSSH\'s Scripts (${language.label}), marked as written by $app (draft id $id). It does not '
      'run, and is not one of the person\'s scripts until they look at it and save it there; then run_script can run '
      'it, its plan shown to them first.',
      structured: {'draft_id': id, 'language': language.id},
    );
  }

  /// At most 64 KB of text, the end of it kept.
  static String _capped(String text) {
    const max = 64 * 1024;
    if (text.length <= max) return text;
    return '(earlier output cut)\n${text.substring(text.length - max)}';
  }
}
