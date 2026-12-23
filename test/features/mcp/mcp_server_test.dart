import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show Hmac, sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_server.dart';
import 'package:zestssh/features/mcp/mcp_tokens.dart';

import 'mcp_test_support.dart';

/// Who may reach ZestSSH's MCP server (4.1): this computer only (127.0.0.1),
/// only with the token of an AI app the person added (5.0, a token per app:
/// the token says which app calls), and never a web page (an Origin of
/// another site, a Host that is not this computer's loopback, a cross-site
/// fetch). A body that is slow to come and requests past the limit are not
/// held.
void main() {
  const token = 'zmcp_test-token-123';
  const tokenB = 'zmcp_another-app-456';
  // The person's AI apps as they are now: the server asks at every request.
  var apps = <McpAppToken>[];
  // The plan as it is now (Squeezed or a team seat: every app; else the free plan's one): asked at
  // every request too.
  var squeezed = true;
  final used = <String>[];
  late McpServer server;
  late HttpClient client;

  setUp(() async {
    apps = [appToken(kTokenA, token)];
    squeezed = true;
    used.clear();
    server = McpServer(
      protocol: McpProtocol(
        serverName: 'ZestSSH',
        serverVersion: '4.1.0',
        instructions: '',
        tools: () => [
          McpTool(
            name: 'who',
            title: 'Who',
            description: 'Says who called.',
            inputSchema: const {'type': 'object'},
            run: (_, caller) async => McpToolResult('${caller.tokenId}|${caller.label}|${caller.name}'),
          ),
        ],
      ),
      tokens: () => apps,
      everyApp: () => squeezed,
      onUsed: (app) => used.add(app.id),
      port: 0,
    );
    await server.start();
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await server.stop();
  });

  Future<(int, String)> send({
    String method = 'POST',
    String path = '/mcp',
    String? auth = 'Bearer $token',
    Map<String, String> headers = const {},
    String body = '{"jsonrpc":"2.0","id":1,"method":"ping"}',
  }) async {
    final req = await client.openUrl(method, Uri.parse('http://127.0.0.1:${server.boundPort}$path'));
    if (auth != null) req.headers.set(HttpHeaders.authorizationHeader, auth);
    headers.forEach(req.headers.set);
    req.headers.contentType = ContentType.json;
    req.write(body);
    final res = await req.close();
    return (res.statusCode, await res.transform(utf8.decoder).join());
  }

  test('listens on 127.0.0.1 only', () async {
    expect(server.isRunning, isTrue);
    final others = await NetworkInterface.list(type: InternetAddressType.IPv4);
    for (final address in [for (final i in others) ...i.addresses]) {
      if (address.isLoopback) continue;
      await expectLater(Socket.connect(address, server.boundPort!, timeout: const Duration(seconds: 2)),
          throwsA(isA<SocketException>()));
    }
  });

  test('with the token: served', () async {
    final (status, body) = await send();
    expect(status, 200);
    expect(jsonDecode(body)['result'], {});
  });

  /// What the tool `who` says of a call with [auth] that names itself [name]: the status, and the
  /// caller the tool was handed (its token's id, the person's label for it, the name it gave).
  Future<(int, String?)> who(String auth, {String name = 'Claude Code'}) async {
    final (status, body) = await send(
      auth: auth,
      headers: {'mcp-protocol-version': kMcpStatelessVersion, 'mcp-method': 'tools/call', 'mcp-name': 'who'},
      body: jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'who',
          'arguments': <String, Object?>{},
          '_meta': {
            'io.modelcontextprotocol/protocolVersion': kMcpStatelessVersion,
            'io.modelcontextprotocol/clientCapabilities': <String, Object?>{},
            'io.modelcontextprotocol/clientInfo': {'name': name},
          },
        },
      }),
    );
    if (status != 200) return (status, null);
    return (status, (((jsonDecode(body) as Map)['result'] as Map)['content'] as List).first['text'] as String);
  }

  test('an app is its token: the call is told which token it came with and the person\'s name for it, whatever '
      'the app calls itself', () async {
    apps = [appToken(kTokenA, token), appToken(kTokenB, tokenB, label: 'Cursor on this PC')];
    expect(await who('Bearer $token'), (200, '$kTokenA|Claude Code|Claude Code'));
    // The other app, giving the first one's name: still the other app.
    expect(await who('Bearer $tokenB'), (200, '$kTokenB|Cursor on this PC|Claude Code'));
    expect(used, [kTokenA, kTokenB]);
  });

  test('a removed app\'s token is refused (401) at its next call and the other still works; one added is served: '
      'no restart', () async {
    apps = [appToken(kTokenA, token), appToken(kTokenB, tokenB, label: 'Cursor')];
    expect((await who('Bearer $token')).$1, 200);
    expect((await who('Bearer $tokenB')).$1, 200);
    apps = [apps.last];
    expect((await who('Bearer $token')).$1, 401);
    expect((await who('Bearer $tokenB')).$1, 200);
    const tokenC = 'zmcp_a-third-app-789';
    expect((await who('Bearer $tokenC')).$1, 401);
    apps = [...apps, appToken('cccccccccccccccc', tokenC, label: 'Codex')];
    expect(await who('Bearer $tokenC'), (200, 'cccccccccccccccc|Codex|Claude Code'));
    expect(used, [kTokenA, kTokenB, kTokenB, 'cccccccccccccccc'], reason: 'a refused request used no token');
    expect(server.isRunning, isTrue);
  });

  test('the free plan has one AI app, the first: its token is served; another app\'s token is refused (403) with '
      'why, never as a wrong token, and its call is not run', () async {
    apps = [appToken(kTokenA, token), appToken(kTokenB, tokenB, label: 'Cursor on this PC')];
    squeezed = false;
    expect(await who('Bearer $token'), (200, '$kTokenA|Claude Code|Claude Code'));
    final refused = await send(
      auth: 'Bearer $tokenB',
      headers: {'mcp-protocol-version': kMcpStatelessVersion, 'mcp-method': 'tools/call', 'mcp-name': 'who'},
      body: jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {'name': 'who', 'arguments': <String, Object?>{}},
      }),
    );
    expect(refused.$1, 403);
    final error = (jsonDecode(refused.$2) as Map)['error'] as Map;
    expect(error['message'], kMcpNeedsSqueezedMessage);
    expect(
        kMcpNeedsSqueezedMessage,
        allOf(contains('free ZestSSH plan has one AI app'), contains('ZestSSH Squeezed'), contains('Nothing was done'),
            isNot(contains('web page')), isNot(contains('Unauthorized'))));
    expect(refused.$2, isNot(contains('Claude Code')), reason: 'which app the free one is, is not said');
    expect(refused.$2, isNot(contains('Cursor')));
    expect(used, [kTokenA], reason: 'the refused app\'s call was not run and its token not counted as used');
    // A token that is nobody's is still a wrong token.
    expect((await who('Bearer zmcp_nobody')).$1, 401);
    // What refuses a web page comes first, as on any plan.
    expect((await send(auth: 'Bearer $tokenB', headers: {'origin': 'https://evil.example'})).$1, 403);
  });

  test('the plan is asked at every request: one that starts or ends changes the answer with no restart; with the '
      'first app removed the next oldest is the free plan\'s', () async {
    apps = [appToken(kTokenA, token), appToken(kTokenB, tokenB, label: 'Cursor')];
    squeezed = false;
    expect((await who('Bearer $tokenB')).$1, 403);
    squeezed = true;
    expect(await who('Bearer $tokenB'), (200, '$kTokenB|Cursor|Claude Code'));
    expect((await who('Bearer $token')).$1, 200);
    squeezed = false;
    expect((await who('Bearer $tokenB')).$1, 403);
    expect((await who('Bearer $token')).$1, 200);
    // The first app removed: the second is the oldest now.
    apps = [apps.last];
    expect((await who('Bearer $token')).$1, 401);
    expect((await who('Bearer $tokenB')).$1, 200);
    expect(server.isRunning, isTrue);
  });

  test('with no AI app added, nothing is served', () async {
    apps = [];
    expect((await send()).$1, 401);
    expect((await send(auth: 'Bearer ')).$1, 401);
    expect(used, isEmpty);
  });

  test('no token, a wrong one, or one cut short: 401', () async {
    expect((await send(auth: null)).$1, 401);
    expect((await send(auth: 'Bearer nope')).$1, 401);
    expect((await send(auth: 'Bearer zmcp_test-token-12')).$1, 401);
    expect((await send(auth: 'Basic $token')).$1, 401);
  });

  test('a refusal says why in a JSON-RPC error, which the SDKs show (a wrong token: where the current one is)', () async {
    String why((int, String) answer) => ((jsonDecode(answer.$2) as Map)['error'] as Map)['message'] as String;
    final wrong = await send(auth: 'Bearer zmcp_old-token');
    expect(wrong.$1, 401);
    expect(why(wrong), allOf(contains('token'), contains('Settings > AI > MCP server')));
    expect(wrong.$2, isNot(contains(token)));
    expect(why(await send(headers: {'origin': 'https://evil.example'})), contains('never a web page'));
    expect(why(await send(path: '/')), contains('/mcp'));
  });

  test('a web page cannot use it: another Origin, a rebound Host, a cross-site fetch', () async {
    expect((await send(headers: {'origin': 'https://evil.example'})).$1, 403);
    expect((await send(headers: {'origin': 'null'})).$1, 403);
    expect((await send(headers: {'host': 'evil.example:80'})).$1, 403);
    expect((await send(headers: {'sec-fetch-site': 'cross-site'})).$1, 403);
    expect((await send(headers: {'origin': 'http://localhost:3000'})).$1, 200);
  });

  test('other paths: 404; a body over 1 MB: 413', () async {
    expect((await send(path: '/')).$1, 404);
    expect((await send(path: '/mcpx')).$1, 404);
    expect((await send(body: 'x' * (kMcpMaxBody + 1))).$1, 413);
  });

  test('the checks of Host, Origin and the token', () {
    expect(mcpHostIsLocal('127.0.0.1:47390'), isTrue);
    expect(mcpHostIsLocal('localhost'), isTrue);
    expect(mcpHostIsLocal('[::1]:80'), isTrue);
    expect(mcpHostIsLocal('127.0.0.1.evil.example'), isFalse);
    expect(mcpHostIsLocal(null), isFalse);
    expect(mcpOriginIsLocal(null), isTrue);
    expect(mcpOriginIsLocal('http://127.0.0.1:8080'), isTrue);
    expect(mcpOriginIsLocal('file://'), isFalse);
    expect(mcpTokenOf('bearer $token', apps)?.id, kTokenA);
    expect(mcpTokenOf('Bearer ${token}x', apps), isNull);
    expect(mcpTokenOf('Bearer anything', const []), isNull);
    expect(newMcpToken(), startsWith('zmcp_'));
    expect(newMcpToken(), isNot(newMcpToken()));
    expect(newMcpToken().length, greaterThan(40));
  });

  /// What a raw connection that sends [request] gets back, as text (empty
  /// where the server closed it without an answer), or null where nothing
  /// came in [wait].
  Future<String?> raw(int port, String request, {Duration wait = const Duration(seconds: 5)}) async {
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
    socket.write(request);
    await socket.flush();
    try {
      return await utf8.decoder.bind(socket).join().timeout(wait);
    } on Exception {
      return null;
    } finally {
      socket.destroy();
    }
  }

  test('a body that does not all arrive in time: 408, and the connection closed', () async {
    final slow = McpServer(
      protocol: McpProtocol(serverName: 'x', serverVersion: 'x', instructions: '', tools: () => const []),
      tokens: () => apps,
      everyApp: () => true,
      port: 0,
      bodyTimeout: const Duration(milliseconds: 300),
    );
    await slow.start();
    addTearDown(slow.stop);
    // Ten bytes of the hundred it says: before, it waited for the rest for
    // as long as the client kept the connection.
    for (final auth in ['Bearer $token', 'Bearer wrong']) {
      final answer = await raw(
        slow.boundPort!,
        'POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: $auth\r\nContent-Length: 100\r\n\r\n{"jsonrpc"',
      );
      expect(answer, startsWith('HTTP/1.1 408'), reason: auth);
    }
  });

  test('at most so many requests at once: the next is refused with 503', () async {
    final release = Completer<void>();
    final waiting = McpServer(
      protocol: McpProtocol(
        serverName: 'x',
        serverVersion: 'x',
        instructions: '',
        tools: () => [
          McpTool(
            name: 'wait',
            title: 'Wait',
            description: '',
            inputSchema: const {'type': 'object'},
            run: (_, _) async {
              await release.future;
              return const McpToolResult('done');
            },
          ),
        ],
      ),
      tokens: () => apps,
      everyApp: () => true,
      port: 0,
      maxRequests: 2,
    );
    await waiting.start();
    addTearDown(waiting.stop);
    Future<int> call() async {
      final c = HttpClient();
      try {
        final req = await c.postUrl(Uri.parse('http://127.0.0.1:${waiting.boundPort}/mcp'));
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode({
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/call',
          'params': {'name': 'wait', 'arguments': <String, Object?>{}},
        }));
        final res = await req.close();
        await res.drain<void>();
        return res.statusCode;
      } finally {
        c.close(force: true);
      }
    }

    final first = call();
    final second = call();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await call(), 503);
    release.complete();
    expect(await first, 200);
    expect(await second, 200);
    expect(await call(), 200, reason: 'served again once the others are done');
  });

  test('a request that is refused takes none of the places: the person\'s apps are served while requests with no '
      'token hang, and past a few of those the next is refused at once', () async {
    final held = McpServer(
      protocol: McpProtocol(serverName: 'x', serverVersion: 'x', instructions: '', tools: () => const []),
      tokens: () => apps,
      everyApp: () => true,
      port: 0,
      maxRequests: 2,
      bodyTimeout: const Duration(seconds: 4),
    );
    await held.start();
    addTearDown(held.stop);
    // Requests that say a body is coming and send none: no token, a wrong one, another path.
    final hanging = <Socket>[];
    addTearDown(() {
      for (final s in hanging) {
        s.destroy();
      }
    });
    for (final head in ['POST /mcp', 'POST /mcp', 'POST /other']) {
      final s = await Socket.connect(InternetAddress.loopbackIPv4, held.boundPort!);
      s.write('$head HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer wrong\r\nContent-Length: 100000\r\n\r\n');
      await s.flush();
      hanging.add(s);
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final c = HttpClient();
    addTearDown(() => c.close(force: true));
    final req = await c.postUrl(Uri.parse('http://127.0.0.1:${held.boundPort}/mcp'));
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    req.headers.contentType = ContentType.json;
    req.write('{"jsonrpc":"2.0","id":1,"method":"ping"}');
    final res = await req.close();
    await res.drain<void>();
    expect(res.statusCode, 200, reason: 'an app with its token is served whatever the others do');
    // More refused requests than are waited for: answered at once, the connection closed.
    final watch = Stopwatch()..start();
    final answer = await raw(
      held.boundPort!,
      'POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 100000\r\n\r\n',
      wait: const Duration(seconds: 3),
    );
    expect(answer, startsWith('HTTP/1.1 401'));
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)), reason: 'its body is not waited for');
  });

  test('the proof that this is ZestSSH, asked with no token: an HMAC of the nonce and the port under each kept '
      'hash, which a program without them cannot give; never to a web page; a nonce not of its shape refused',
      () async {
    apps = [appToken(kTokenA, token), appToken(kTokenB, tokenB)];
    final nonce = 'ab' * 32;
    Future<(int, Map<String, Object?>?)> prove(String query, {Map<String, String> headers = const {}}) async {
      final req = await client.getUrl(Uri.parse('http://127.0.0.1:${server.boundPort}$kMcpProofPath?$query'));
      headers.forEach(req.headers.set);
      final res = await req.close();
      final text = await res.transform(utf8.decoder).join();
      return (res.statusCode, res.statusCode == 200 ? jsonDecode(text) as Map<String, Object?> : null);
    }

    final (status, json) = await prove('nonce=$nonce');
    expect(status, 200);
    String expected(String forToken) => Hmac(sha256, utf8.encode(mcpTokenHash(forToken)))
        .convert(utf8.encode('$kMcpProofLabel\n127.0.0.1:${server.boundPort}\n$nonce'))
        .toString();
    expect(json!['proofs'], unorderedEquals([expected(token), expected(tokenB)]));
    expect(json['proofs'], isNot(contains(expected('zmcp_a-guess'))));
    expect(used, isEmpty, reason: 'no token came: no app called');

    expect((await prove('nonce=$nonce', headers: {'origin': 'https://example.com'})).$1, 403);
    expect((await prove('nonce=$nonce', headers: {'host': 'example.com'})).$1, 403);
    expect((await prove('nonce=short')).$1, 400);
    expect((await prove('')).$1, 400);
    final (post, _) = await send(path: kMcpProofPath, auth: null);
    expect(post, 405);
  });

  test('ZestSSH\'s own bridge (tool/mcpb) takes this server\'s proof, and only then sends its token', () async {
    final node = Platform.isWindows ? 'node.exe' : 'node';
    try {
      await Process.run(node, ['--version']);
    } on ProcessException {
      markTestSkipped('Node is not installed: the bridge is tested in tool/mcpb/test/bridge_proof_test.mjs');
      return;
    }
    final bridge = await Process.start(node, ['tool/mcpb/bundle/server/index.js'],
        environment: {'ZESTSSH_TOKEN': token, 'ZESTSSH_PORT': '${server.boundPort}'});
    addTearDown(bridge.kill);
    unawaited(bridge.stderr.drain<void>());
    final lines = bridge.stdout.transform(utf8.decoder).transform(const LineSplitter());
    bridge.stdin.writeln(jsonEncode({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': {'name': 'who', 'arguments': <String, Object?>{}},
    }));
    await bridge.stdin.flush();
    final reply = jsonDecode(await lines.first.timeout(const Duration(seconds: 15))) as Map<String, Object?>;
    final text = (((reply['result'] as Map)['content'] as List).first as Map)['text'];
    expect(text, startsWith('$kTokenA|'), reason: 'the bridge proved this server and was served with its token');
    expect(used, [kTokenA]);
  });

  test('a port in use: start throws, so Settings can say so', () async {
    final other = McpServer(
      protocol: McpProtocol(serverName: 'x', serverVersion: 'x', instructions: '', tools: () => const []),
      tokens: () => apps,
      everyApp: () => true,
      port: server.boundPort!,
    );
    await expectLater(other.start(), throwsA(isA<SocketException>()));
  });
}
