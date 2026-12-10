import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/mcp_scopes.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/mcp/mcp_tokens.dart';
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/features/scripting/script_api.dart' show kMcpTools;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';

import 'mcp_test_support.dart';

/// The MCP server as Settings runs it (4.1): off until its switch is on,
/// then listening on the port set, answering an AI app that sends the
/// token of an AI app the person added (5.0, a token per app); off again
/// with the switch; a removed app's token is refused and the others go on.
class _Plan extends StateNotifier<bool> implements ProStatusNotifier {
  _Plan(super.squeezed);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('on the free plan it runs, off until its switch is on as on any plan', () async {
    final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = free.port;
    await free.close();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'mcp_port': port});
    final prefs = await SharedPreferences.getInstance();
    final tree = AppDatabase.forTesting(NativeDatabase.memory());
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Plan(false)),
    ]);
    addTearDown(() async {
      container.dispose();
      await tree.close();
    });
    container.read(databaseSessionProvider.notifier).seed(tree);
    final sub = container.listen(mcpServerProvider, (_, _) {}, fireImmediately: true);
    addTearDown(sub.close);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(container.read(mcpServerProvider), isA<McpOff>(), reason: 'the switch is off');
    await container.read(mcpEnabledProvider.notifier).set(true);
    for (var i = 0; i < 100 && container.read(mcpServerProvider) is! McpListening; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(container.read(mcpServerProvider), isA<McpListening>());
    await container.read(mcpEnabledProvider.notifier).set(false);
    expect(container.read(mcpServerProvider), isA<McpOff>());
  });

  test('the free plan has one AI app: the first app\'s tool call is answered, the second app is refused with why and '
      'nothing of it is asked, run or noted; the plan starting or ending counts from the next request with no '
      'restart, and ending takes back the question of an app it no longer has; with the first removed the second is '
      'the free plan\'s', () async {
    final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = free.port;
    await free.close();
    L10nGlobal.update(lookupAppLocalizations(const Locale('en')));
    // Two AI apps kept from a paid plan that ended, each with every host.
    const tokenA = 'zmcp_first-app', tokenB = 'zmcp_second-app';
    FlutterSecureStorage.setMockInitialValues({
      kMcpTokensKey: keptTokens([appToken(kTokenA, tokenA), appToken(kTokenB, tokenB, label: 'Cursor')]),
    });
    SharedPreferences.setMockInitialValues({
      'mcp_port': port,
      'mcp_enabled': true,
      kMcpScopesKey: '{"${mcpTokenScopeKey(kTokenA)}":{"kind":"all"},"${mcpTokenScopeKey(kTokenB)}":{"kind":"all"}}',
    });
    final prefs = await SharedPreferences.getInstance();
    final tree = AppDatabase.forTesting(NativeDatabase.memory());
    late _Plan plan;
    final container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-me', email: 'me@example.com')),
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => plan = _Plan(false)),
    ]);
    addTearDown(() async {
      container.dispose();
      await tree.close();
    });
    container.read(databaseSessionProvider.notifier).seed(tree);
    container.read(isAppLockedProvider.notifier).state = false;
    final at = DateTime(2026, 11, 1);
    await tree.into(tree.connections).insert(
        ConnectionsCompanion.insert(id: 'h1', label: 'web-01', host: '10.50.0.1', createdAt: at, updatedAt: at));
    final sub = container.listen(mcpServerProvider, (_, _) {}, fireImmediately: true);
    addTearDown(sub.close);
    for (var i = 0; i < 100 && container.read(mcpServerProvider) is! McpListening; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(container.read(mcpServerProvider), isA<McpListening>(), reason: 'it runs on the free plan');
    final states = <McpStatus>[];
    final watching = container.listen(mcpServerProvider, (_, s) => states.add(s));
    addTearDown(watching.close);
    McpRequest? question;
    final questions = container.listen<McpRequest?>(mcpRequestProvider, (_, r) => question = r ?? question);
    addTearDown(questions.close);

    /// A call of the tool [tool] with [token]: the status and the answer's text.
    Future<String> call(String token, String tool, [Map<String, Object?> arguments = const {}]) async {
      final client = HttpClient();
      try {
        final req = await client.postUrl(Uri.parse(mcpUrl(port)));
        req.headers
          ..set('authorization', 'Bearer $token')
          ..contentType = ContentType.json;
        req.write(jsonEncode({
          'jsonrpc': '2.0',
          'id': 7,
          'method': 'tools/call',
          'params': {'name': tool, 'arguments': arguments},
        }));
        final res = await req.close();
        return '${res.statusCode} ${await res.transform(utf8.decoder).join()}';
      } finally {
        client.close(force: true);
      }
    }

    Future<int> noted() async => (await tree.select(tree.automationHistory).get()).length;

    // The first app: a tool call, end to end.
    final listed = await call(tokenA, 'list_hosts');
    expect(listed, allOf(startsWith('200 '), contains('web-01'), isNot(contains('"isError":true'))));

    // The second: refused as an app the free plan does not have, and nothing of it is done.
    final notedBefore = await noted();
    final refused = await call(tokenB, 'open_session', {'host_id': 'h1'});
    expect(refused, startsWith('403 '));
    expect(refused, contains('free ZestSSH plan has one AI app'));
    expect(refused, contains('Nothing was done'));
    expect(refused, isNot(contains('Claude Code')), reason: 'the free app is not named to the caller');
    expect(refused, isNot(contains('web-01')));
    expect((await call(tokenB, 'list_hosts')), startsWith('403 '));
    expect(question, isNull, reason: 'nothing was asked');
    expect(container.read(activeSessionsProvider), isEmpty);
    expect(await noted(), notedBefore, reason: 'noted like a request with a wrong token: not at all');
    final apps = container.read(mcpTokensProvider).value!;
    expect(apps.last.lastUsedAt, isNull, reason: 'a refused request used no token');

    // Squeezed starts: the second app is served at its next request.
    plan.state = true;
    expect(await call(tokenB, 'list_hosts'), allOf(startsWith('200 '), contains('web-01')));

    // Its question is on screen when the plan ends: taken back, its call ends with nothing done, and
    // it is refused again; the first app goes on.
    final waiting = call(tokenB, 'open_session', {'host_id': 'h1'});
    for (var i = 0; i < 100 && question == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(question, isA<McpOpenRequest>());
    expect(question!.caller.tokenId, kTokenB);
    expect(question!.isOpen, isTrue);
    plan.state = false;
    final answered = await waiting.timeout(const Duration(seconds: 10));
    expect(question!.isOpen, isFalse, reason: 'taken back: nothing is left to allow');
    expect(answered, allOf(startsWith('200 '), contains('"isError":true')));
    expect(container.read(activeSessionsProvider), isEmpty);
    expect(await call(tokenB, 'list_hosts'), startsWith('403 '));
    expect(await call(tokenA, 'list_hosts'), startsWith('200 '));

    // The first app removed: the second is the oldest, so the free plan's.
    await container.read(mcpTokensProvider.notifier).remove(kTokenA);
    expect(await call(tokenA, 'list_hosts'), startsWith('401 '));
    expect(await call(tokenB, 'list_hosts'), allOf(startsWith('200 '), contains('web-01')));
    await expectLater(container.read(mcpTokensProvider.notifier).add('Codex'), throwsA(isA<McpAppsNeedSqueezed>()));

    expect(states, isEmpty, reason: 'the plan changing and an app removed never restarted the server');
    expect(container.read(mcpServerProvider), isA<McpListening>());
  });

  test('with AI apps off no token is made or kept', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    final tree = AppDatabase.forTesting(NativeDatabase.memory());
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Plan(true)),
    ]);
    addTearDown(() async {
      container.dispose();
      await tree.close();
    });
    container.read(databaseSessionProvider.notifier).seed(tree);
    final sub = container.listen(mcpServerProvider, (_, _) {}, fireImmediately: true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(container.read(mcpServerProvider), isA<McpOff>());
    expect(await const FlutterSecureStorage().readAll(), isEmpty, reason: 'no token, and no list of them');
    sub.close();
  });

  test('the switch starts and stops it; an AI app with the token lists the tools', () async {
    final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = free.port;
    await free.close();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'mcp_port': port});
    final prefs = await SharedPreferences.getInstance();
    final tree = AppDatabase.forTesting(NativeDatabase.memory());
    final container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-me', email: 'me@example.com')),
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Plan(true)),
    ]);
    addTearDown(() async {
      container.dispose();
      await tree.close();
    });
    container.read(databaseSessionProvider.notifier).seed(tree);
    final sub = container.listen(mcpServerProvider, (_, _) {}, fireImmediately: true);
    expect(container.read(mcpServerProvider), isA<McpOff>(), reason: 'off until turned on');

    await container.read(mcpEnabledProvider.notifier).set(true);
    expect(prefs.getBool('mcp_enabled'), isTrue);
    McpStatus status = const McpStarting();
    for (var i = 0; i < 100 && status is! McpListening; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      status = container.read(mcpServerProvider);
    }
    expect(status, isA<McpListening>());
    expect((status as McpListening).port, port);

    // A fresh install: it listens, and no token is served or made until the person adds an AI app.
    expect(await container.read(mcpTokensProvider.future), isEmpty);
    expect(await const FlutterSecureStorage().read(key: kMcpTokensKey), '[]');
    final added = (await container.read(mcpTokensProvider.notifier).add('Claude Code on this PC'))!;
    final token = added.token;
    expect(token, startsWith('zmcp_'));
    expect(await const FlutterSecureStorage().read(key: kMcpTokensKey), isNot(contains(token)),
        reason: 'its hash is kept, never the token');
    Future<int> listTools(String withToken) async {
      final client = HttpClient();
      try {
        final req = await client.postUrl(Uri.parse(mcpUrl(port)));
        req.headers
          ..set('authorization', 'Bearer $withToken')
          ..set('mcp-protocol-version', kMcpStatelessVersion)
          ..set('mcp-method', 'tools/list')
          ..contentType = ContentType.json;
        req.write(jsonEncode({
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
          'params': {
            '_meta': {
              'io.modelcontextprotocol/protocolVersion': kMcpStatelessVersion,
              'io.modelcontextprotocol/clientCapabilities': <String, Object?>{},
            },
          },
        }));
        final res = await req.close();
        final body = await res.transform(utf8.decoder).join();
        if (res.statusCode == 200) {
          expect(((jsonDecode(body)['result'] as Map)['tools'] as List).length, kMcpTools.length);
        }
        return res.statusCode;
      } finally {
        client.close(force: true);
      }
    }

    expect(await listTools('zmcp_not-one-of-them'), 401);
    expect(await listTools(token), 200);
    expect(container.read(mcpTokensProvider).value!.single.lastUsedAt, isNotNull, reason: 'its use is noted');

    // Another app is added and the first removed: the removed one is refused at its next call, the
    // other is served, and the server was never stopped for it.
    final states = <McpStatus>[];
    final watching = container.listen(mcpServerProvider, (_, s) => states.add(s));
    final other = (await container.read(mcpTokensProvider.notifier).add('Cursor'))!;
    expect(await listTools(other.token), 200);
    await container.read(mcpScopesProvider.notifier).set(mcpTokenScopeKey(added.app.id), const HostScope.all());
    await container.read(mcpTokensProvider.notifier).remove(added.app.id);
    expect(await listTools(token), 401);
    expect(await listTools(other.token), 200);
    expect(container.read(mcpScopesProvider), isNot(contains(mcpTokenScopeKey(added.app.id))),
        reason: 'the hosts chosen for a removed app are forgotten');
    expect(states, isEmpty, reason: 'adding and removing an app does not restart the server');
    watching.close();

    await container.read(mcpEnabledProvider.notifier).set(false);
    expect(container.read(mcpServerProvider), isA<McpOff>());
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await expectLater(Socket.connect(InternetAddress.loopbackIPv4, port), throwsA(isA<SocketException>()));
    sub.close();
  });

  test('after the update the token every AI app had goes on working, with every host any of their names could '
      'reach; a token added then starts with none', () async {
    final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = free.port;
    await free.close();
    L10nGlobal.update(lookupAppLocalizations(const Locale('en')));
    // As 4.x left it: one token, and hosts chosen by the names two apps gave.
    FlutterSecureStorage.setMockInitialValues({kMcpLegacyTokenKey: 'zmcp_from-before'});
    SharedPreferences.setMockInitialValues({
      'mcp_port': port,
      'mcp_enabled': true,
      kMcpScopesKey: '{"Claude Code":{"kind":"hosts","ids":["h1"]},"Cursor":{"kind":"hosts","ids":["h2"]}}',
    });
    final prefs = await SharedPreferences.getInstance();
    final tree = AppDatabase.forTesting(NativeDatabase.memory());
    final container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-me', email: 'me@example.com')),
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Plan(true)),
    ]);
    addTearDown(() async {
      container.dispose();
      await tree.close();
    });
    container.read(databaseSessionProvider.notifier).seed(tree);
    container.read(isAppLockedProvider.notifier).state = false;
    final at = DateTime(2026, 11, 1);
    for (final id in const ['h1', 'h2', 'h3']) {
      await tree.into(tree.connections).insert(
          ConnectionsCompanion.insert(id: id, label: id, host: '10.50.0.1', createdAt: at, updatedAt: at));
    }
    final sub = container.listen(mcpServerProvider, (_, _) {}, fireImmediately: true);
    addTearDown(sub.close);
    for (var i = 0; i < 100 && container.read(mcpServerProvider) is! McpListening; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(container.read(mcpServerProvider), isA<McpListening>());

    /// The hosts list_hosts gives a caller with [token] that calls itself [name]; null where refused.
    Future<List<String>?> hosts(String token, String name) async {
      final client = HttpClient();
      try {
        final req = await client.postUrl(Uri.parse(mcpUrl(port)));
        req.headers
          ..set('authorization', 'Bearer $token')
          ..set('mcp-protocol-version', kMcpStatelessVersion)
          ..set('mcp-method', 'tools/call')
          ..set('mcp-name', 'list_hosts')
          ..contentType = ContentType.json;
        req.write(jsonEncode({
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/call',
          'params': {
            'name': 'list_hosts',
            'arguments': <String, Object?>{},
            '_meta': {
              'io.modelcontextprotocol/protocolVersion': kMcpStatelessVersion,
              'io.modelcontextprotocol/clientCapabilities': <String, Object?>{},
              'io.modelcontextprotocol/clientInfo': {'name': name},
            },
          },
        }));
        final res = await req.close();
        final body = await res.transform(utf8.decoder).join();
        if (res.statusCode != 200) return null;
        final listed = ((jsonDecode(body)['result'] as Map)['structuredContent'] as Map)['hosts'] as List;
        return [for (final h in listed.cast<Map>()) h['id'] as String];
      } finally {
        client.close(force: true);
      }
    }

    // Whatever the app calls itself now: the hosts of both names, and no other.
    expect(await hosts('zmcp_from-before', 'Claude Code'), ['h1', 'h2']);
    expect(await hosts('zmcp_from-before', 'Somebody else'), ['h1', 'h2']);
    final before = container.read(mcpTokensProvider).value!.single;
    expect(before.fromBefore, isTrue);
    expect(await const FlutterSecureStorage().read(key: kMcpLegacyTokenKey), isNull);

    // An app removed while its question is on screen: the question is taken back, its call ends
    // with nothing done, and its token is refused from then on.
    final asking = (await container.read(mcpTokensProvider.notifier).add('Codex'))!;
    await container.read(mcpScopesProvider.notifier).set(mcpTokenScopeKey(asking.app.id), const HostScope.all());
    McpRequest? question;
    final questions = container.listen<McpRequest?>(mcpRequestProvider, (_, r) => question = r ?? question);
    Future<String> open(String token) async {
      final client = HttpClient();
      try {
        final req = await client.postUrl(Uri.parse(mcpUrl(port)));
        req.headers
          ..set('authorization', 'Bearer $token')
          ..contentType = ContentType.json;
        req.write(jsonEncode({
          'jsonrpc': '2.0',
          'id': 5,
          'method': 'tools/call',
          'params': {
            'name': 'open_session',
            'arguments': {'host_id': 'h3'},
          },
        }));
        final res = await req.close();
        return '${res.statusCode} ${await res.transform(utf8.decoder).join()}';
      } finally {
        client.close(force: true);
      }
    }

    final waiting = open(asking.token);
    for (var i = 0; i < 100 && question == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(question, isA<McpOpenRequest>());
    expect(question!.caller.tokenId, asking.app.id);
    expect(question!.isOpen, isTrue);
    await container.read(mcpTokensProvider.notifier).remove(asking.app.id);
    final answered = await waiting.timeout(const Duration(seconds: 10));
    expect(question!.isOpen, isFalse, reason: 'taken back: nothing is left to allow');
    expect(answered, allOf(startsWith('200 '), contains('"isError":true')));
    expect(container.read(activeSessionsProvider), isEmpty);
    expect(await open(asking.token), startsWith('401 '));
    expect(container.read(mcpServerProvider), isA<McpListening>());
    questions.close();

    // An app added now is another app: no host until chosen, even under a name that had some.
    final added = (await container.read(mcpTokensProvider.notifier).add('Cursor'))!;
    expect(await hosts(added.token, 'Cursor'), isEmpty);
    await container.read(mcpScopesProvider.notifier).set(mcpTokenScopeKey(added.app.id), HostScope.hosts(['h3']));
    expect(await hosts(added.token, 'Claude Code'), ['h3']);
    expect(await hosts('zmcp_from-before', 'Cursor'), ['h1', 'h2']);
  });

  test('a keychain that refuses the AI apps\' tokens: the status says so with its kind, never "Starting" for good, and '
      'Retry reads them again; an Add or a Remove it does not take changes nothing', () async {
    final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = free.port;
    await free.close();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'mcp_enabled': true, 'mcp_port': port});
    final prefs = await SharedPreferences.getInstance();
    final tree = AppDatabase.forTesting(NativeDatabase.memory());
    final keychain = RefusingKeychain()..refusing = true;
    final container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-me', email: 'me@example.com')),
      sharedPreferencesProvider.overrideWithValue(prefs),
      secureStorageProvider.overrideWithValue(keychain),
      isProProvider.overrideWith((ref) => _Plan(true)),
    ]);
    addTearDown(() async {
      container.dispose();
      await tree.close();
    });
    container.read(databaseSessionProvider.notifier).seed(tree);
    final sub = container.listen(mcpServerProvider, (_, _) {}, fireImmediately: true);
    Future<McpStatus> settled(bool Function(McpStatus) done) async {
      var status = container.read(mcpServerProvider);
      for (var i = 0; i < 100 && !done(status); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        status = container.read(mcpServerProvider);
      }
      return status;
    }

    final unread = await settled((s) => s is McpTokensUnread);
    expect(unread, isA<McpTokensUnread>(), reason: 'not "Starting" for as long as ZestSSH runs');
    expect((unread as McpTokensUnread).code, 'StateError');

    // Retry, with the keychain unlocked: the tokens are read and the server listens.
    keychain.refusing = false;
    container.invalidate(mcpTokensProvider);
    expect(await settled((s) => s is McpListening), isA<McpListening>());
    final tokens = container.read(mcpTokensProvider.notifier);
    final kept = (await tokens.add('Claude Code on this PC'))!.app;

    // The keychain refuses again: an Add says so and adds nothing; a Remove says so and the app stays,
    // as it will after the next start.
    keychain.refusing = true;
    await expectLater(tokens.add('Cursor'), throwsStateError);
    await expectLater(tokens.remove(kept.id), throwsStateError);
    expect([for (final t in container.read(mcpTokensProvider).value!) t.id], [kept.id]);
    keychain.refusing = false;
    expect(await const FlutterSecureStorage().read(key: kMcpTokensKey), contains(kept.id));
    sub.close();
  });
}
