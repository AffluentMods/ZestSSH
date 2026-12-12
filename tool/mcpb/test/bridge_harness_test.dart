// Drives the ZestSSH bridge (tool/mcpb/bundle/server/index.js) end to end: an MCP client (the
// official TypeScript SDK, bridge_client.mjs) starts the bridge over stdio, and the bridge reaches
// ZestSSH's MCP server on 127.0.0.1. Not part of the app's test suite (it needs Node and the SDK
// installed in tool/mcpb): see tool/mcpb/README.md.
//
//   flutter test --no-pub tool/mcpb/test/bridge_harness_test.dart
//
// 1. The app's server as Settings runs it (mcpServerProvider: the real McpServer, McpProtocol and
//    McpTools, an in-memory database with made-up hosts), stopped and started again while the
//    bridge runs, as turning AI apps off and on (or quitting and opening ZestSSH) does.
// 2. A stand-in server (the real McpServer and McpProtocol with one tool) that starts only after
//    the bridge: the bridge finds it and tells the client the tool list changed.
//
// Each client's report is written to build/mcpb_bridge/report.json.
//
// (Outside test/, the analyzer counts the test doubles' setMockInitialValues as used outside a test.)
// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/mcp_server.dart';
import 'package:zestssh/features/mcp/mcp_scopes.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/mcp/mcp_tokens.dart';
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';

const _client = 'tool/mcpb/test/bridge_client.mjs';

class _Plan extends StateNotifier<bool> implements ProStatusNotifier {
  _Plan(super.squeezed);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<int> _freePort() async {
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = s.port;
  await s.close();
  return port;
}

/// Runs bridge_client.mjs in [mode], answering each `@@<what>` line it prints with what [onAsk]
/// returns ('ok' when done), and returns its report.
Future<Map<String, Object?>> _drive(String mode, int port, String token, Future<String> Function(String what) onAsk) async {
  final process = await Process.start('node', [_client, mode, '$port', token]);
  final err = StringBuffer();
  process.stderr.transform(utf8.decoder).listen(err.write);
  Map<String, Object?>? report;
  await for (final line in process.stdout.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.startsWith('@@')) {
      final reply = await onAsk(line.substring(2));
      process.stdin.writeln(reply);
      await process.stdin.flush();
    } else if (line.startsWith('{')) {
      report = jsonDecode(line) as Map<String, Object?>;
    }
  }
  await process.exitCode.timeout(const Duration(seconds: 10));
  if (report == null) return {'ok': false, 'stderr': err.toString()};
  if (err.isNotEmpty) report['stderr'] = err.toString();
  return report;
}

void _print(String name, Map<String, Object?> report) {
  stdout.writeln('$name: ${report['ok'] == true ? 'every step as expected' : 'FAILED'}');
  for (final s in (report['steps'] as List? ?? const [])) {
    final step = s as Map;
    stdout.writeln('  ${step['ok'] == true ? 'ok  ' : 'FAIL'} ${step['name']}'
        '${step['ok'] == true ? '' : ': ${jsonEncode(step)}'}');
  }
  for (final l in (report['bridgeLog'] as List? ?? const [])) {
    stdout.writeln('  bridge> $l');
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final reports = <String, Object?>{};

  tearDownAll(() {
    final out = File('build/mcpb_bridge/report.json');
    out.parent.createSync(recursive: true);
    out.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(reports));
    stdout.writeln('Report: ${out.absolute.path}');
  });

  test("the bridge with the app's own MCP server, stopped and started again", () async {
    final port = await _freePort();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'mcp_port': port});
    final prefs = await SharedPreferences.getInstance();
    final tree = AppDatabase.forTesting(NativeDatabase.memory());
    final container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-me', email: 'me@example.com')),
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Plan(true)),
      mcpNavigatorProvider.overrideWithValue(() => null),
    ]);
    addTearDown(() async {
      container.dispose();
      await tree.close();
    });
    container.read(databaseSessionProvider.notifier).seed(tree);
    final at = DateTime(2026, 11, 1);
    for (final (id, label, host) in const [('h1', 'web-01', '10.50.0.11'), ('h2', 'db-01', '10.50.0.21')]) {
      await tree.into(tree.connections).insert(
          ConnectionsCompanion.insert(id: id, label: label, host: host, createdAt: at, updatedAt: at)
              .copyWith(protocol: const Value('ssh')));
    }

    // The questions the person is asked: each one seen, and each one taken back (null again).
    final questions = <String>[];
    container.listen<McpRequest?>(mcpRequestProvider, (_, request) {
      questions.add(request == null ? 'taken back' : 'asked ${request.runtimeType}');
    });

    final sub = container.listen(mcpServerProvider, (_, _) {}, fireImmediately: true);
    addTearDown(sub.close);
    Future<void> listening() async {
      for (var i = 0; i < 200 && container.read(mcpServerProvider) is! McpListening; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(container.read(mcpServerProvider), isA<McpListening>());
    }

    await container.read(mcpEnabledProvider.notifier).set(true);
    await listening();
    // The person added the bridge as an AI app (its token is who it is, 5.0) and let it see all
    // their hosts.
    final added = (await container.read(mcpTokensProvider.notifier).add('Bridge test'))!;
    final token = added.token;
    await container.read(mcpScopesProvider.notifier).set(mcpTokenScopeKey(added.app.id), const HostScope.all());

    final report = await _drive('app', port, token, (what) async {
      switch (what) {
        case 'stop':
          await container.read(mcpEnabledProvider.notifier).set(false);
          for (var i = 0; i < 100 && container.read(mcpServerProvider) is! McpOff; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          // (The socket closes as the server stops.)
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return 'ok';
        case 'start':
          await container.read(mcpEnabledProvider.notifier).set(true);
          await listening();
          return 'ok';
        case 'expect-question':
          questions.clear();
          return 'ok';
        case 'question-taken-back':
          for (var i = 0; i < 100 && !(questions.isNotEmpty && questions.last == 'taken back'); i++) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
          final ok = questions.length >= 2 && questions.first.startsWith('asked') && questions.last == 'taken back';
          return ok ? 'ok' : 'no: ${questions.join(', ')}';
      }
      return 'unknown';
    });
    reports['app'] = report;
    _print('app', report);
    expect(report['ok'], isTrue, reason: const JsonEncoder.withIndent('  ').convert(report));

    // The 2.x client, which can speak the 2026-07-28 revision to the bridge as well.
    final modern = await _drive('modern', port, token, (what) async => 'unknown');
    reports['modern'] = modern;
    _print('modern', modern);
    expect(modern['ok'], isTrue, reason: const JsonEncoder.withIndent('  ').convert(modern));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('the bridge started before a server, which then starts with other tools', () async {
    final port = await _freePort();
    const token = 'zmcp_bridge-standin-token';
    McpServer? server;
    addTearDown(() async => server?.stop());
    final report = await _drive('standin', port, token, (what) async {
      if (what == 'stop') {
        await server?.stop();
        server = null;
        return 'ok';
      }
      if (what != 'start') return 'unknown';
      server = McpServer(
        protocol: McpProtocol(
          serverName: 'ZestSSH',
          serverVersion: '0.0.0-standin',
          instructions: 'A stand-in.',
          tools: () => [
            McpTool(
              name: 'echo',
              title: 'Echo',
              description: 'Says the text back.',
              inputSchema: const {
                'type': 'object',
                'properties': {
                  'text': {'type': 'string'},
                },
                'required': ['text'],
                'additionalProperties': false,
              },
              readOnly: true,
              openWorld: false,
              run: (args, caller) async => McpToolResult('echo: ${args.requireString('text')}'),
            ),
          ],
        ),
        everyApp: () => true,
        tokens: () => [
          McpAppToken(
              id: '00000000000000bb', label: 'Stand-in', hash: mcpTokenHash(token), createdAt: DateTime.utc(2026, 11, 25)),
        ],
        port: port,
      );
      await server!.start();
      return 'ok';
    });
    reports['standin'] = report;
    _print('standin', report);
    expect(report['ok'], isTrue, reason: const JsonEncoder.withIndent('  ').convert(report));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
