/// ZestSSH's MCP server on this computer (4.1): an HTTP endpoint on
/// 127.0.0.1 that AI apps the person runs here (Claude Code, Claude Desktop,
/// Cursor, VS Code and others) call to use ZestSSH's tools.
///
/// Who may call:
///
/// * Only this computer: the server listens on 127.0.0.1 alone, never on a
///   network.
/// * Only a caller with a token the person made for an AI app (5.0, a token
///   per app): `Authorization: Bearer <token>`, hashed and compared in
///   constant time with each kept hash ([mcpTokenOf]). The token it is says
///   who the caller is; one the person removed is refused at its next
///   request.
/// * On the free plan, only the AI apps it has ([mcpFreeApps]): the token of
///   another of the person's apps is known and refused (403, with why), and
///   nothing of its request is read as a call.
/// * Not a web page: a browser's request names a page in `Origin` (or says
///   it is cross-site), and a page that reached 127.0.0.1 through its own
///   name (DNS rebinding) sends that name as `Host`; both are refused (403).
///
/// One thing is answered with no token: the proof that ZestSSH answers on
/// this port ([kMcpProofPath]), which ZestSSH's bridge asks for before it
/// sends its token, so that a program of another account listening on the
/// port while ZestSSH is closed is never given it.
///
/// The protocol itself is [McpProtocol]'s.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show Hmac, sha256;
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_tokens.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/logger.dart';

/// The endpoint's path: `http://127.0.0.1:<port>/mcp`.
const kMcpPath = '/mcp';

/// Where a program asks, with no token, for proof that ZestSSH answers on this port
/// (`GET /mcp/proof?nonce=<hex>`): ZestSSH's own bridge asks before it sends its token.
const kMcpProofPath = '/mcp/proof';

/// What the proof is an HMAC of, before the address and the nonce. Changed if the proof ever is.
const kMcpProofLabel = 'zestssh-mcp-proof-1';

/// What an AI app that the free plan does not have is told (403): one of the person's apps, with a
/// token that is right. Which app the free plan's one is, is not said to a caller.
const kMcpNeedsSqueezedMessage =
    'Forbidden: the free ZestSSH plan has one AI app, and this is another one. The token of this app is right: it '
    'works again with ZestSSH Squeezed (in ZestSSH, Settings > Plan), or once the other AI app is removed in '
    'Settings > AI > MCP server. Nothing was done.';

/// The largest request body read.
const kMcpMaxBody = 1024 * 1024;

/// How long a request's body may take to arrive. An app on this computer
/// sends its few kilobytes at once; one that sends a byte now and then would
/// otherwise hold its place among [kMcpMaxRequests] for as long as it liked.
const kMcpBodyTimeout = Duration(seconds: 10);

/// How many requests are served at once; more are refused with 503. A tool
/// call can wait minutes for the person, so a few are expected, never many.
const kMcpMaxRequests = 16;

class McpServer {
  McpServer({
    required this.protocol,
    required this.tokens,
    required this.everyApp,
    required this.port,
    this.onUsed,
    this.bodyTimeout = kMcpBodyTimeout,
    this.maxRequests = kMcpMaxRequests,
    Future<HttpServer> Function(Object address, int port)? bind,
  }) : _bind = bind ?? ((address, port) => HttpServer.bind(address, port));

  final McpProtocol protocol;

  /// The AI apps' tokens as they are now, asked at every request: one the
  /// person removed a moment ago is refused, one they added is served, with
  /// no restart.
  final List<McpAppToken> Function() tokens;

  /// Whether the plan lets every AI app call (Squeezed or a team seat), asked at every request like
  /// [tokens]: a plan that ends or starts counts from the next request, with no restart. Where it
  /// does not, only the apps of [mcpFreeApps] are served.
  final bool Function() everyApp;

  /// Told the token each request that passed came with.
  final void Function(McpAppToken token)? onUsed;
  final int port;
  final Duration bodyTimeout;
  final int maxRequests;
  final Future<HttpServer> Function(Object address, int port) _bind;

  HttpServer? _server;

  /// Requests being served now: those of the person's AI apps (a token that is one of theirs).
  int _serving = 0;

  /// Refused requests whose body is being read before they are answered.
  int _refusing = 0;

  /// The port listened on (the one asked for; port 0 in tests: the one given).
  int? get boundPort => _server?.port;

  bool get isRunning => _server != null;

  /// Starts listening. Throws a [SocketException] when the port is taken.
  Future<void> start() async {
    if (_server != null) return;
    final server = await _bind(InternetAddress.loopbackIPv4, port);
    server.autoCompress = false;
    server.idleTimeout = const Duration(seconds: 30);
    _server = server;
    server.listen((request) => unawaited(_handle(request)), onError: (Object e) {
      AppLogger.warning('MCP server: ${errorKind(e)}');
    });
    AppLogger.info('MCP server listening on 127.0.0.1:${server.port}');
  }

  /// Stops listening and ends the tool calls still running (their questions
  /// are taken back: what was turned off allows nothing more).
  Future<void> stop() async {
    final server = _server;
    _server = null;
    protocol.cancelAll();
    if (server == null) return;
    await server.close(force: true);
    AppLogger.info('MCP server stopped');
  }

  Future<void> _handle(HttpRequest request) async {
    final arrived = DateTime.now();
    final res = request.response;
    if (request.uri.path == kMcpProofPath) {
      await _prove(request);
      return;
    }
    // Who asks is looked at before a place is taken: a request that is refused (another path, a web
    // page, no token or a wrong one) never holds one of the places of the person's AI apps, so a
    // program with no token cannot keep them out.
    final refusal = _refusal(request);
    final kept = tokens();
    final token = refusal != null ? null : mcpTokenOf(request.headers.value(HttpHeaders.authorizationHeader), kept);
    if (refusal != null || token == null) {
      await _refuse(request, refusal ?? HttpStatus.unauthorized);
      return;
    }
    // One of the person's AI apps, but not one the free plan has: refused as such, never as a wrong
    // token (the app's setup is right, and a new token would change nothing). Like the refusals
    // above it takes no place and nothing of it is read as a call.
    if (!mcpAppWorks(token.id, kept, everyApp: everyApp())) {
      await _refuse(request, HttpStatus.forbidden, why: kMcpNeedsSqueezedMessage);
      return;
    }
    if (_serving >= maxRequests) {
      // Not read: the connection is closed after the answer instead.
      try {
        _discardBody(request);
        res.persistentConnection = false;
        res.statusCode = HttpStatus.serviceUnavailable;
        res.headers.set(HttpHeaders.retryAfterHeader, '5');
        await res.close();
      } catch (_) {}
      return;
    }
    _serving++;
    try {
      await _serve(request, arrived, token);
    } finally {
      _serving--;
    }
  }

  /// Answers [request] with the refusal [status]. Its body is read to its end first (for
  /// [bodyTimeout] at most), so that the answer reaches an app that is still sending; but only for
  /// [maxRequests] refusals at a time, counted apart from the requests served. Past that the answer
  /// goes at once and the connection is closed, body unread. [why] is said in place of the status's
  /// own words.
  Future<void> _refuse(HttpRequest request, int status, {String? why}) async {
    final res = request.response;
    try {
      if (_refusing >= maxRequests) {
        _discardBody(request);
        res.persistentConnection = false;
      } else {
        _refusing++;
        final _Body read;
        try {
          read = await _readBody(request, keep: false);
        } finally {
          _refusing--;
        }
        if (read.kind == _BodyKind.timedOut) {
          await _timedOut(res);
          return;
        }
      }
      if (status == HttpStatus.unauthorized) {
        res.headers.set(HttpHeaders.wwwAuthenticateHeader, 'Bearer realm="ZestSSH"');
      }
      res.statusCode = status;
      // Why, as a JSON-RPC error: the SDKs show its message (with no body
      // they said only "Server returned an error response"), so a person
      // whose AI app has a token that was removed learns where to get one.
      why ??= _refusalMessages[status];
      if (why != null) {
        res.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
        res.add(utf8.encode(jsonEncode({
          'jsonrpc': '2.0',
          'id': null,
          'error': {'code': McpError.invalidRequest, 'message': why},
        })));
      }
      await res.close();
    } catch (e) {
      AppLogger.warning('MCP server: a refusal failed (${errorKind(e)})');
      try {
        res.statusCode = HttpStatus.internalServerError;
        await res.close();
      } catch (_) {}
    }
  }

  Future<void> _serve(HttpRequest request, DateTime arrived, McpAppToken token) async {
    final res = request.response;
    try {
      final read = await _readBody(request, keep: true);
      if (read.kind == _BodyKind.timedOut) {
        await _timedOut(res);
        return;
      }
      final body = read.text;
      if (body == null) {
        res.statusCode = HttpStatus.requestEntityTooLarge;
        await res.close();
        return;
      }
      final headers = <String, String>{};
      request.headers.forEach((name, values) => headers[name.toLowerCase()] = values.join(','));
      onUsed?.call(token);
      final answer = await protocol.handle(request.method, headers, body,
          newSessionId: _newSessionId, arrivedAt: arrived, tokenId: token.id, tokenLabel: token.label);
      res.statusCode = answer.status;
      answer.headers.forEach(res.headers.set);
      res.headers.set('cache-control', 'no-store');
      if (answer.body != null) res.add(utf8.encode(answer.body!));
      await res.close();
    } catch (e) {
      AppLogger.warning('MCP server: a request failed (${errorKind(e)})');
      try {
        res.statusCode = HttpStatus.internalServerError;
        await res.close();
      } catch (_) {}
    }
  }

  /// Answers a request for proof that this is ZestSSH, asked with no token, at once (no body is
  /// read, no place taken): for each AI app's kept hash, HMAC-SHA-256 keyed by that hash over
  /// [kMcpProofLabel], the address listened on and the caller's nonce. A program that holds the token
  /// computes the same and sends its token only where one matches. Loopback ports are shared by every
  /// account of the computer, so a program of another account can listen on this port while ZestSSH
  /// is closed; it has no kept hash and cannot answer. The address is in the proof so that such a
  /// program cannot pass on the question to ZestSSH listening on another port. What comes back says
  /// nothing of a token: a hash is not the token, and an HMAC does not give its key.
  Future<void> _prove(HttpRequest request) async {
    final res = request.response;
    try {
      _discardBody(request);
      res.persistentConnection = false;
      final refusal = _refusal(request, path: kMcpProofPath);
      final nonce = request.uri.queryParameters['nonce'] ?? '';
      if (refusal != null) {
        res.statusCode = refusal;
      } else if (request.method != 'GET') {
        res.statusCode = HttpStatus.methodNotAllowed;
      } else if (!RegExp(r'^[0-9a-f]{32,128}$').hasMatch(nonce)) {
        res.statusCode = HttpStatus.badRequest;
      } else {
        final said = utf8.encode('$kMcpProofLabel\n127.0.0.1:${_server?.port ?? port}\n$nonce');
        res.statusCode = HttpStatus.ok;
        res.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
        res.headers.set('cache-control', 'no-store');
        res.add(utf8.encode(jsonEncode({
          'proofs': [for (final t in tokens()) Hmac(sha256, utf8.encode(t.hash)).convert(said).toString()],
        })));
      }
      await res.close();
    } catch (e) {
      AppLogger.warning('MCP server: a proof failed (${errorKind(e)})');
      try {
        res.statusCode = HttpStatus.internalServerError;
        await res.close();
      } catch (_) {}
    }
  }

  static const _refusalMessages = {
    HttpStatus.unauthorized: 'Unauthorized: this app\'s ZestSSH token is missing or wrong, or the app was removed in '
        'ZestSSH. In ZestSSH, Settings > AI > MCP server, add this AI app and give it the token shown there.',
    HttpStatus.forbidden: 'Forbidden: ZestSSH answers only apps on this computer that call 127.0.0.1 or localhost, '
        'never a web page.',
    HttpStatus.notFound: 'Not found: the endpoint is $kMcpPath.',
  };

  /// Why [request] is refused before its token is looked at (an HTTP
  /// status), or null.
  int? _refusal(HttpRequest request, {String path = kMcpPath}) {
    final at = request.uri.path;
    if (at != path && at != '$path/') return HttpStatus.notFound;
    if (!mcpHostIsLocal(request.headers.value(HttpHeaders.hostHeader))) return HttpStatus.forbidden;
    if (!mcpOriginIsLocal(request.headers.value('origin'))) return HttpStatus.forbidden;
    final site = request.headers.value('sec-fetch-site');
    if (site != null && site != 'none' && site != 'same-origin') return HttpStatus.forbidden;
    return null;
  }

  /// Lets [request] be answered now, whatever of its body has come: what comes is thrown away. (An
  /// answer to a request nobody listens to is held back until its whole body was read, which a
  /// client that sends none of it would keep waiting for good.)
  static void _discardBody(HttpRequest request) {
    request.listen((_) {}, onError: (Object _) {}, cancelOnError: true);
  }

  /// A body that did not arrive in [bodyTimeout]: 408, and the connection
  /// closed (what is left of the body is not waited for).
  static Future<void> _timedOut(HttpResponse res) async {
    try {
      res.persistentConnection = false;
      res.statusCode = HttpStatus.requestTimeout;
      await res.close();
    } catch (_) {}
  }

  /// Reads the request's body to its end, in [bodyTimeout] at most: its text
  /// where [keep] ([_Body.tooLarge] past [kMcpMaxBody]), else read only so
  /// that the answer reaches the client.
  Future<_Body> _readBody(HttpRequest request, {required bool keep}) async {
    final bytes = BytesBuilder(copy: false);
    var tooLarge = request.contentLength > kMcpMaxBody;
    final done = Completer<_Body>();
    // (Not cancelled at its time: a request cancelled closes the connection
    // with no answer. The rest is thrown away as it comes, and the
    // connection closes after the answer.)
    final timer = Timer(bodyTimeout, () {
      if (done.isCompleted) return;
      bytes.clear();
      done.complete(_Body.timedOut);
    });
    request.listen(
      (chunk) {
        // (Read to its end all the same, so the answer reaches the client.)
        if (!keep || tooLarge || done.isCompleted) return;
        bytes.add(chunk);
        if (bytes.length > kMcpMaxBody) {
          tooLarge = true;
          bytes.clear();
        }
      },
      onDone: () {
        if (done.isCompleted) return;
        if (!keep) {
          done.complete(_Body.read);
        } else {
          done.complete(tooLarge ? _Body.tooLarge : _Body(utf8.decode(bytes.takeBytes(), allowMalformed: true)));
        }
      },
      onError: (Object e) {
        if (done.isCompleted) return;
        // A body that is kept failed the request; one read only to be
        // thrown away has nothing left to fail.
        keep ? done.completeError(e) : done.complete(_Body.read);
      },
      cancelOnError: true,
    );
    try {
      return await done.future;
    } finally {
      timer.cancel();
    }
  }

  static String _newSessionId() {
    final random = Random.secure();
    return List<int>.generate(16, (_) => random.nextInt(256)).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}

/// What reading a request's body came to: its [text], or one of the others.
class _Body {
  const _Body(this.text) : kind = _BodyKind.text;
  const _Body._(this.kind) : text = null;

  final String? text;
  final _BodyKind kind;

  /// Read to its end and not kept.
  static const read = _Body._(_BodyKind.read);

  /// Larger than [kMcpMaxBody].
  static const tooLarge = _Body._(_BodyKind.tooLarge);

  /// Not all there in time.
  static const timedOut = _Body._(_BodyKind.timedOut);
}

enum _BodyKind { text, read, tooLarge, timedOut }

/// Whether a request's `Host` names this computer's loopback (127.0.0.1,
/// localhost or [::1], any port). A page that reached 127.0.0.1 through a
/// name of its own (DNS rebinding) sends that name.
bool mcpHostIsLocal(String? host) {
  if (host == null) return false;
  final name = host.startsWith('[')
      ? host.substring(0, host.indexOf(']') + 1)
      : host.split(':').first;
  return const {'127.0.0.1', 'localhost', '[::1]'}.contains(name.toLowerCase());
}

/// Whether a request's `Origin` is absent (an app, not a page) or a page on
/// this computer's loopback.
bool mcpOriginIsLocal(String? origin) {
  if (origin == null) return true;
  final uri = Uri.tryParse(origin);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) return false;
  return const {'127.0.0.1', 'localhost', '::1'}.contains(uri.host.toLowerCase());
}

