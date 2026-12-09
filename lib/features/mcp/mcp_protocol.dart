/// The Model Context Protocol, as ZestSSH's own MCP server speaks it (4.1):
/// JSON-RPC over HTTP, one JSON answer to each request, tools only.
///
/// Two revisions of the protocol are served, as AI apps speak either:
///
/// * 2026-07-28, which has no handshake: every request carries its version
///   and what the client can do in `params._meta`, and its method (and a
///   tool call's name) in headers as well. `server/discover` says what this
///   server is.
/// * 2025-11-25 and the revisions before it back to 2025-03-26: `initialize`,
///   then `notifications/initialized`, then requests that carry the agreed
///   version in the `MCP-Protocol-Version` header.
///
/// Nothing here touches the network or the app: [McpProtocol.handle] takes a
/// request's method, headers and body and answers with a status, headers and
/// a body, so that every rule of the protocol is tested without a socket.
/// Who may call (a token, where a request comes from) is the server's
/// ([McpServer]); which token a request came with is handed in, and is who
/// the caller is.
library;

import 'dart:async';
import 'dart:convert';

import 'package:zestssh/utils/type_name.dart';

/// The revision with no handshake.
const kMcpStatelessVersion = '2026-07-28';

/// The revisions served, newest first.
const kMcpVersions = [kMcpStatelessVersion, '2025-11-25', '2025-06-18', '2025-03-26'];

/// The revisions that start with `initialize`.
const kMcpHandshakeVersions = ['2025-11-25', '2025-06-18', '2025-03-26'];

const _metaVersion = 'io.modelcontextprotocol/protocolVersion';
const _metaCapabilities = 'io.modelcontextprotocol/clientCapabilities';
const _metaClientInfo = 'io.modelcontextprotocol/clientInfo';
const _metaServerInfo = 'io.modelcontextprotocol/serverInfo';

/// JSON-RPC and MCP error codes.
abstract final class McpError {
  static const parse = -32700;
  static const invalidRequest = -32600;
  static const methodNotFound = -32601;
  static const invalidParams = -32602;
  static const internal = -32603;
  static const headerMismatch = -32020;
  static const unsupportedVersion = -32022;
}

/// Who is calling. An AI app is its token (5.0, a token per app): [tokenId]
/// is what its hosts, what it was allowed and its activity go by, and [label]
/// what the person called that token. The name and version the client gave
/// of itself are shown after the label and never trusted for anything: an AI
/// app says what it likes.
class McpCaller {
  const McpCaller({
    this.name,
    this.version,
    this.tokenId,
    this.label,
    this.cancelled,
    this.arrivedAt,
    this.inApp = false,
  });

  /// ZestSSH's own AI (lib/features/ai/), which calls these tools in the app, with no transport:
  /// the same handlers, questions, scopes and activity log as any AI app, under its own name.
  const McpCaller.inApp({this.cancelled, this.arrivedAt})
      : name = kInAppAiName,
        version = null,
        tokenId = null,
        label = null,
        inApp = true;

  final String? name;
  final String? version;

  /// The id of the token its request came with (McpAppToken.id). Null: none
  /// (the in-app AI, which has its own key; anything else with none reaches
  /// no host and keeps no approval).
  final String? tokenId;

  /// What the person called that token.
  final String? label;

  /// The in-app AI ([McpCaller.inApp]): never a client of the server, whatever name a client gives.
  final bool inApp;

  /// Completes when the AI app gives up on the tool call this caller makes
  /// (in the 2025 revisions it says so with `notifications/cancelled`, as
  /// the SDKs do after their own time limit, a minute by default), so that
  /// a question still waiting for the person is taken back. Null: there is
  /// no way to know.
  final Future<void>? cancelled;

  /// When the tool call's request reached the server: a question it asks
  /// has its time counted from here, not from when its turn on screen came,
  /// so questions waiting behind others cannot pile up for ever. Null: from
  /// when it is asked.
  final DateTime? arrivedAt;

  /// This caller for one tool call, which [cancelled] ends.
  McpCaller during(Future<void>? cancelled, {DateTime? arrivedAt}) => McpCaller(
      name: name,
      version: version,
      tokenId: tokenId,
      label: label,
      cancelled: cancelled,
      arrivedAt: arrivedAt,
      inApp: inApp);

  /// What the client said it is, cut short; null where it said nothing.
  String? get givenName {
    final n = name?.trim();
    if (n == null || n.isEmpty) return null;
    // Control characters, and invisible format ones (direction overrides,
    // zero-width characters) that could make the name read as another.
    final clean = n.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f]|\p{Cf}', unicode: true), '');
    if (clean.trim().isEmpty) return null;
    return clean.length > 60 ? '${clean.substring(0, 60)}...' : clean;
  }

  /// The name to show the person: their own label for the app's token, with
  /// what the client said it is after it; with no label, what the client
  /// said; null where there is neither.
  ///
  /// A client of the server that would be shown as the in-app AI is called is shown as another app:
  /// its questions and its activity are never taken for the in-app AI's.
  String? get shownName {
    if (inApp) return kInAppAiName;
    final given = givenName;
    final own = label?.trim();
    final shown = own == null || own.isEmpty ? given : (given == null ? own : '$own ($given)');
    if (shown == null) return null;
    if (shown.trim().toLowerCase() == kInAppAiName.toLowerCase()) return '$shown (another app)';
    return shown;
  }

  /// The caller a client's `clientInfo` ([info]) says it is, with the token
  /// its request came with.
  static McpCaller fromInfo(Object? info, {String? tokenId, String? label}) {
    if (info is! Map) return McpCaller(tokenId: tokenId, label: label);
    final name = info['title'] is String ? info['title'] as String : info['name'];
    return McpCaller(
      name: name is String ? name : null,
      version: info['version'] is String ? info['version'] as String : null,
      tokenId: tokenId,
      label: label,
    );
  }
}

/// The name the in-app AI is shown under: in its questions, its host scope and the activity log.
const kInAppAiName = 'ZestSSH AI';

/// What a tool gave back: [text] for the model to read, [structured] as the
/// same in JSON where the tool has some, and [isError] where it could not do
/// what it was asked (the model reads why and may try otherwise).
class McpToolResult {
  const McpToolResult(this.text, {this.structured, this.isError = false});

  const McpToolResult.error(this.text)
      : structured = null,
        isError = true;

  final String text;
  final Object? structured;
  final bool isError;
}

/// One tool an AI app may call.
class McpTool {
  const McpTool({
    required this.name,
    required this.title,
    required this.description,
    required this.inputSchema,
    required this.run,
    this.readOnly = false,
    this.destructive = false,
    this.idempotent = false,
    this.openWorld = true,
  });

  final String name;
  final String title;
  final String description;
  final Map<String, Object?> inputSchema;
  final bool readOnly;
  final bool destructive;
  final bool idempotent;

  /// It reaches past ZestSSH, to hosts (other computers), or gives back what they printed. False for
  /// a tool that works only with what ZestSSH keeps on this computer.
  final bool openWorld;
  final Future<McpToolResult> Function(Map<String, Object?> arguments, McpCaller caller) run;

  Map<String, Object?> toJson() => {
        'name': name,
        'title': title,
        'description': description,
        'inputSchema': inputSchema,
        'annotations': {
          'title': title,
          'readOnlyHint': readOnly,
          'destructiveHint': destructive,
          'idempotentHint': idempotent,
          'openWorldHint': openWorld,
        },
      };
}

/// An answer: [status], [body] (null for none) and [headers].
class McpResponse {
  const McpResponse(this.status, {this.body, this.headers = const {}});

  final int status;
  final String? body;
  final Map<String, String> headers;

  /// The body as JSON, for tests.
  Map<String, Object?>? get json => body == null ? null : jsonDecode(body!) as Map<String, Object?>;
}

/// The protocol: what to answer each request.
class McpProtocol {
  McpProtocol({
    required this.serverName,
    required this.serverVersion,
    required this.instructions,
    required List<McpTool> Function() tools,
    List<McpTool> Function(McpCaller caller)? toolsFor,
    this.apiVersion,
  })  : _tools = tools,
        _toolsFor = toolsFor;

  final String serverName;
  final String serverVersion;

  /// The version of the API its tools are (5.0, step 5.6), named in its server info where given.
  final int? apiVersion;

  Map<String, Object?> get _serverInfo =>
      {'name': serverName, 'version': serverVersion, if (apiVersion != null) 'zestsshApiVersion': apiVersion};
  final String instructions;
  final List<McpTool> Function() _tools;

  /// The tools a caller is listed (an app that is read only is offered fewer); null: all of them. A
  /// call is still looked up among all ([_tools]), so a tool left off the list is refused by the tool
  /// itself, saying why, rather than answered as unknown.
  final List<McpTool> Function(McpCaller caller)? _toolsFor;

  List<McpTool> _listed(McpCaller caller) => _toolsFor?.call(caller) ?? _tools();

  /// Callers that came through `initialize` (2025 revisions), by the session
  /// id given them, so a later tool call can say what the app called itself.
  /// Only for showing that name, and only to the token that gave it: a
  /// request with no session id, an unknown one or another token's is served
  /// the same, with no name. Who the caller is comes from its own request's
  /// token every time. The last [_maxSessions] are kept.
  final _sessions = <String, McpCaller>{};
  static const _maxSessions = 32;
  int _sessionCount = 0;

  /// Tool calls still running, each under a number of its own, with the
  /// session id the client sent, the request's id (what a cancellation
  /// names), the token it came with and what ends it. Not keyed by those: a
  /// client of the 2026-07-28 revision sends no session id, so two such
  /// clients that both number their requests from 1 had one call stand in
  /// for the other, and cancelling all of them missed one.
  final _calls = <int, ({String? session, String id, String? token, Completer<void> cancelled})>{};
  int _callCount = 0;

  /// Ends every tool call still running, as if each client cancelled it: the
  /// server stopped (AI apps turned off, the plan ended) or ZestSSH locked,
  /// so a question still waiting for the person is taken back and nothing it
  /// asked about happens. (An app the person removed has its own calls ended
  /// alone: [cancelToken].)
  void cancelAll() {
    final calls = [..._calls.values];
    _calls.clear();
    for (final c in calls) {
      if (!c.cancelled.isCompleted) c.cancelled.complete();
    }
  }

  /// Ends every tool call still running that came with the token [tokenId]:
  /// the person removed that app, so a question of its still waiting is
  /// taken back and nothing it asked about happens. The other apps' calls
  /// go on.
  void cancelToken(String tokenId) {
    final ended = [
      for (final MapEntry(:key, :value) in _calls.entries)
        if (value.token == tokenId) key,
    ];
    for (final key in ended) {
      final c = _calls.remove(key)!.cancelled;
      if (!c.isCompleted) c.complete();
    }
  }

  /// Ends the calls of [session] (none: a client that sends no session id)
  /// numbered [requestId] that came with the token [tokenId]: an app ends
  /// its own calls, never another app's. Where two clients with one token
  /// and no session id both have a call of that number, both end: taking
  /// back a question too many is safe, leaving one up that its app gave up
  /// on is not.
  void _cancel(String? session, Object requestId, String? tokenId) {
    final id = jsonEncode(requestId);
    final ended = [
      for (final MapEntry(:key, :value) in _calls.entries)
        if (value.session == session && value.id == id && value.token == tokenId) key,
    ];
    for (final key in ended) {
      final c = _calls.remove(key)!.cancelled;
      if (!c.isCompleted) c.complete();
    }
  }

  /// Answers one HTTP request to the endpoint. [headers] have lower case
  /// names. [newSessionId] makes the id given to a client that initializes.
  /// [arrivedAt] is when the request reached the server (now where not
  /// given). [tokenId] and [tokenLabel] are the token the request came with
  /// (the server found it among the person's AI apps) and what the person
  /// called it: who the caller is.
  Future<McpResponse> handle(
    String method,
    Map<String, String> headers,
    String body, {
    required String Function() newSessionId,
    DateTime? arrivedAt,
    String? tokenId,
    String? tokenLabel,
  }) async {
    final arrived = arrivedAt ?? DateTime.now();
    if (method == 'GET' || method == 'DELETE') {
      return const McpResponse(405, headers: {'allow': 'POST'});
    }
    if (method != 'POST') return const McpResponse(405, headers: {'allow': 'POST'});

    final Object? message;
    try {
      message = jsonDecode(body);
    } on FormatException {
      return _error(400, null, McpError.parse, 'Parse error');
    }
    if (message is List) {
      return _error(400, null, McpError.invalidRequest, 'Batches are not supported');
    }
    if (message is! Map<String, Object?> || message['jsonrpc'] != '2.0') {
      return _error(400, null, McpError.invalidRequest, 'Not a JSON-RPC 2.0 message');
    }
    final rpcMethod = message['method'];
    final hasId = message.containsKey('id');
    final id = message['id'];

    // A response or a notification from the client: nothing to answer.
    if (rpcMethod == null) {
      if (message.containsKey('result') || message.containsKey('error')) return const McpResponse(202);
      return _error(400, null, McpError.invalidRequest, 'No method');
    }
    if (rpcMethod is! String) return _error(400, null, McpError.invalidRequest, 'The method is not a string');
    if (!hasId) {
      // The client gave up on a request (its own time limit, or its person
      // stopped it): a call of the same session with that id is ended.
      if (rpcMethod == 'notifications/cancelled') {
        final params = message['params'];
        final requestId = params is Map ? params['requestId'] : null;
        if (requestId is String || requestId is num) _cancel(headers['mcp-session-id'], requestId!, tokenId);
      }
      return const McpResponse(202);
    }
    if (id == null || (id is! String && id is! num)) {
      return _error(400, null, McpError.invalidRequest, 'A request id must be a string or a number');
    }

    final params = message['params'];
    if (params != null && params is! Map<String, Object?>) {
      return _error(400, id, McpError.invalidParams, 'params must be an object');
    }
    final p = (params as Map<String, Object?>?) ?? const <String, Object?>{};
    final meta = p['_meta'];
    final modern = meta is Map && meta.containsKey(_metaVersion);

    if (modern) return _handleStateless(rpcMethod, id, p, meta, headers, arrived, tokenId, tokenLabel);
    return _handleHandshake(rpcMethod, id, p, headers, newSessionId, arrived, tokenId, tokenLabel);
  }

  // ── 2026-07-28 ────────────────────────────────────────────────────

  Future<McpResponse> _handleStateless(
    String method,
    Object id,
    Map<String, Object?> params,
    Map<dynamic, dynamic> meta,
    Map<String, String> headers,
    DateTime arrived,
    String? tokenId,
    String? tokenLabel,
  ) async {
    final version = meta[_metaVersion];
    if (version is! String) {
      return _error(400, id, McpError.invalidParams, 'The protocol version must be a string');
    }
    if (version != kMcpStatelessVersion) {
      // An older revision named in _meta, or one this server does not know.
      return _error(400, id, McpError.unsupportedVersion, 'Unsupported protocol version',
          data: {'supported': kMcpVersions, 'requested': version});
    }
    if (meta[_metaCapabilities] is! Map) {
      return _error(400, id, McpError.invalidParams, 'Missing $_metaCapabilities');
    }
    if (headers['mcp-protocol-version'] != version) {
      return _error(400, id, McpError.headerMismatch, 'MCP-Protocol-Version does not match the request');
    }
    if (headers['mcp-method'] != method) {
      return _error(400, id, McpError.headerMismatch, 'Mcp-Method does not match the request');
    }
    if (method == 'tools/call') {
      final name = params['name'];
      if (name is! String || _decodeHeaderName(headers['mcp-name']) != name) {
        return _error(400, id, McpError.headerMismatch, 'Mcp-Name does not match the request');
      }
    }
    final caller = McpCaller.fromInfo(meta[_metaClientInfo], tokenId: tokenId, label: tokenLabel);

    switch (method) {
      case 'server/discover':
        return _result(id, {
          'resultType': 'complete',
          'supportedVersions': kMcpVersions,
          'capabilities': {'tools': <String, Object?>{}},
          'ttlMs': 60000,
          'cacheScope': 'private',
          'instructions': instructions,
          '_meta': {
            _metaServerInfo: _serverInfo,
          },
        });
      case 'tools/list':
        return _result(id, {
          'resultType': 'complete',
          'tools': [for (final t in _listed(caller)) t.toJson()],
          'ttlMs': 60000,
          'cacheScope': 'private',
        });
      case 'tools/call':
        return _call(id, params, caller, headers['mcp-session-id'], arrived, stateless: true);
      default:
        return _error(404, id, McpError.methodNotFound, 'Method not found: $method');
    }
  }

  /// A header value that is `=?base64?...?=` is the name in base64 (a name
  /// that is not plain ASCII).
  static String? _decodeHeaderName(String? value) {
    if (value == null) return null;
    final m = RegExp(r'^=\?base64\?(.*)\?=$').firstMatch(value);
    if (m == null) return value;
    try {
      return utf8.decode(base64.decode(m.group(1)!));
    } on FormatException {
      return null;
    }
  }

  // ── 2025 revisions (initialize) ───────────────────────────────────

  Future<McpResponse> _handleHandshake(
    String method,
    Object id,
    Map<String, Object?> params,
    Map<String, String> headers,
    String Function() newSessionId,
    DateTime arrived,
    String? tokenId,
    String? tokenLabel,
  ) async {
    if (method == 'initialize') {
      final asked = params['protocolVersion'];
      if (asked is! String) {
        return _error(400, id, McpError.invalidParams, 'protocolVersion is missing');
      }
      // The version asked for where served, else the newest one with a
      // handshake (the client decides whether it can go on).
      final agreed = kMcpHandshakeVersions.contains(asked) ? asked : kMcpHandshakeVersions.first;
      final sessionId = newSessionId();
      _sessions[sessionId] = McpCaller.fromInfo(params['clientInfo'], tokenId: tokenId);
      if (++_sessionCount > _maxSessions) _sessions.remove(_sessions.keys.first);
      return _result(
        id,
        {
          'protocolVersion': agreed,
          'capabilities': {'tools': <String, Object?>{}},
          'serverInfo': _serverInfo,
          'instructions': instructions,
        },
        headers: {'mcp-session-id': sessionId},
      );
    }

    // After initialize: the header names the agreed version (none: the
    // oldest, 2025-03-26, which had no header).
    final version = headers['mcp-protocol-version'];
    if (version != null && !kMcpHandshakeVersions.contains(version)) {
      return _error(400, id, McpError.invalidRequest, 'Unsupported MCP-Protocol-Version: $version',
          data: {'supported': kMcpVersions, 'requested': version});
    }
    // What the session's app called itself, where this request's token is
    // the one that started the session: another app that sends that session's
    // id is not shown under its name.
    final session = _sessions[headers['mcp-session-id']];
    final named = session != null && session.tokenId == tokenId ? session : null;
    final caller = McpCaller(name: named?.name, version: named?.version, tokenId: tokenId, label: tokenLabel);

    switch (method) {
      case 'ping':
        return _result(id, const <String, Object?>{});
      case 'tools/list':
        return _result(id, {
          'tools': [for (final t in _listed(caller)) t.toJson()],
        });
      case 'tools/call':
        return _call(id, params, caller, headers['mcp-session-id'], arrived, stateless: false);
      default:
        return _error(200, id, McpError.methodNotFound, 'Method not found: $method');
    }
  }

  // ── Both ──────────────────────────────────────────────────────────

  Future<McpResponse> _call(Object id, Map<String, Object?> params, McpCaller caller, String? session, DateTime arrived,
      {required bool stateless}) async {
    final name = params['name'];
    if (name is! String) return _error(stateless ? 400 : 200, id, McpError.invalidParams, 'name is missing');
    final tool = _tools().where((t) => t.name == name).firstOrNull;
    if (tool == null) return _error(stateless ? 400 : 200, id, McpError.invalidParams, 'Unknown tool: $name');
    final arguments = params['arguments'];
    if (arguments != null && arguments is! Map<String, Object?>) {
      return _toolResult(id, const McpToolResult.error('arguments must be an object'), stateless: stateless);
    }
    final key = ++_callCount;
    final cancelled = Completer<void>();
    _calls[key] = (session: session, id: jsonEncode(id), token: caller.tokenId, cancelled: cancelled);
    McpToolResult result;
    try {
      result = await runMcpTool(
          tool, (arguments as Map<String, Object?>?) ?? const {}, caller.during(cancelled.future, arrivedAt: arrived));
    } finally {
      _calls.remove(key);
    }
    return _toolResult(id, result, stateless: stateless);
  }

  McpResponse _toolResult(Object id, McpToolResult r, {required bool stateless}) => _result(id, {
        if (stateless) 'resultType': 'complete',
        'content': [
          {'type': 'text', 'text': r.text},
        ],
        if (r.structured != null) 'structuredContent': r.structured,
        if (r.isError) 'isError': true,
      });

  static McpResponse _result(Object id, Object result, {Map<String, String> headers = const {}}) => McpResponse(
        200,
        body: jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}),
        headers: {'content-type': 'application/json', ...headers},
      );

  static McpResponse _error(int status, Object? id, int code, String message, {Object? data}) => McpResponse(
        status,
        body: jsonEncode({
          'jsonrpc': '2.0',
          'id': ?id,
          'error': {'code': code, 'message': message, 'data': ?data},
        }),
        headers: const {'content-type': 'application/json'},
      );
}

/// Runs [tool] for [caller] with [arguments], with no transport: the server's tool calls and the
/// in-app AI's (lib/features/ai/ai_tools.dart) both come here. A wrong argument is answered with what
/// is wrong; anything else that fails inside the app is answered without its details.
Future<McpToolResult> runMcpTool(McpTool tool, Map<String, Object?> arguments, McpCaller caller) async {
  try {
    return await tool.run(arguments, caller);
  } on McpArgumentError catch (e) {
    return McpToolResult.error(e.message);
  } catch (e) {
    // What went wrong inside the app is not the model's to read in full.
    return const McpToolResult.error('ZestSSH could not do this. Nothing was sent to a host.');
  }
}

/// A tool's argument is missing or wrong: the model is told [message].
class McpArgumentError implements Exception, HasTypeName {
  const McpArgumentError(this.message);

  final String message;

  @override
  String get typeName => 'McpArgumentError';

  @override
  String toString() => 'McpArgumentError: $message';
}

/// Reads tool arguments, saying plainly which one is wrong.
extension McpArguments on Map<String, Object?> {
  String requireString(String key) {
    final v = this[key];
    if (v is! String || v.trim().isEmpty) throw McpArgumentError('$key is required (a string)');
    return v;
  }

  String? optionalString(String key) {
    final v = this[key];
    if (v == null) return null;
    if (v is! String) throw McpArgumentError('$key must be a string');
    return v;
  }

  int optionalInt(String key, {required int fallback, required int min, required int max}) {
    final v = this[key];
    if (v == null) return fallback;
    if (v is! num || v != v.roundToDouble()) throw McpArgumentError('$key must be a whole number');
    if (v < min || v > max) throw McpArgumentError('$key must be from $min to $max');
    return v.toInt();
  }
}
