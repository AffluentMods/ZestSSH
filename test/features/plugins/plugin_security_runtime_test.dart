import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/plugins/marketplace_client.dart';
import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_kv_store.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_network_guard.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_policy.dart';
import 'package:zestssh/features/plugins/plugin_providers.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';
import 'package:zestssh/features/plugins/ui/plugin_panel_renderer.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/providers/purchase_providers.dart';

class _FakeApprover implements PluginActionApprover {
  _FakeApprover({this.allow = true});
  bool allow;
  final requests = <String>[];

  @override
  Future<bool> confirmAction({
    required String pluginId,
    required String pluginName,
    required PluginTrustTier trustTier,
    required String callName,
    required String hostId,
    required String summary,
  }) async {
    requests.add('$pluginId:$callName:$hostId:$summary');
    return allow;
  }
}

class _FakeBackend implements PluginHostBackend {
  final ranCommands = <String>[];
  final keyActions = <String>[];
  final readSessions = <String>[];
  final sessionToHost = <String, String>{'sess-1': 'h1', 'sess-secret': 'h2'};
  List<InternetAddress> lastVettedAddresses = const [];
  Future<({Uri uri, List<InternetAddress> addresses})> Function(Uri)? lastValidateRedirect;

  @override
  Future<List<Map<String, Object?>>> listHosts(Set<String> allowedHostIds, {String? query}) async => [
        for (final id in allowedHostIds)
          {'id': id, 'name': 'srv-$id', 'address': '192.168.10.11', 'port': 22, 'protocol': 'ssh', 'user': 'ops', 'group': null, 'tags': const <String>[]},
      ];

  @override
  Future<Map<String, Object?>> runCommand(String hostId, String command) async {
    ranCommands.add('$hostId:$command');
    return {'output': 'ok:$command', 'exitCode': 0};
  }

  @override
  Future<List<Map<String, Object?>>> listSessions(Set<String> allowedHostIds) async => const [];

  @override
  Future<String?> hostIdForSession(String sessionId) async => sessionToHost[sessionId];

  @override
  Future<String> readTerminal(String sessionId, {required int lines}) async {
    readSessions.add(sessionId);
    return 'term-line-1:$sessionId';
  }

  @override
  Future<void> writeSftp(String hostId, String remotePath, String content) async {}

  @override
  Future<void> managePortForward(String hostId, Map<String, Object?> spec) async {}

  @override
  Future<void> writeHost(String hostId, Map<String, Object?> patch) async {}

  @override
  Future<Map<String, Object?>> manageKey(String hostId, Map<String, Object?> action) async {
    keyActions.add('$hostId:${action['op']}:${action['fingerprint']}');
    return {'ok': true, 'backedUpPath': '~/.ssh/authorized_keys.zestbak'};
  }

  @override
  Future<Map<String, Object?>> fetchHttps(
    Uri uri, {
    String method = 'GET',
    Map<String, String>? headers,
    String? body,
    List<InternetAddress> vettedAddresses = const [],
    Future<({Uri uri, List<InternetAddress> addresses})> Function(Uri redirectTarget)? validateRedirect,
  }) async {
    lastVettedAddresses = vettedAddresses;
    lastValidateRedirect = validateRedirect;
    return {'status': 200, 'body': 'fetched:${uri.host}'};
  }
}

String _manifestJson({
  String id = 'com.example.demo',
  String version = '1.0.0',
  List<Map<String, Object?>> permissions = const [],
  List<String> domains = const [],
}) =>
    jsonEncode({
      'id': id,
      'name': 'Demo Plugin',
      'version': version,
      'apiVersion': kPluginApiVersion,
      'entry': 'main.js',
      'description': 'A test plugin for ZestSSH 6.0 verification.',
      'author': 'Test Author',
      'permissions': permissions,
      'domains': domains,
    });

Uint8List _zipMap(Map<String, Uint8List> files) {
  final a = Archive();
  for (final e in files.entries) {
    a.addFile(ArchiveFile(e.key, e.value.length, e.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(a));
}

void main() {
  late SimpleKeyPair rootKey;
  late SimplePublicKey rootPub;
  late SimpleKeyPair mktKey;
  late SimpleKeyPair pubKeyA;
  late SimpleKeyPair pubKeyB;
  late PluginPackageVerifier verifier;

  setUp(() async {
    final ed = Ed25519();
    rootKey = await ed.newKeyPair();
    rootPub = await rootKey.extractPublicKey();
    mktKey = await ed.newKeyPair();
    pubKeyA = await ed.newKeyPair();
    pubKeyB = await ed.newKeyPair();
    verifier = PluginPackageVerifier(pinnedRootPublicKey: rootPub);
  });

  test('single-source schema has all 19 blocks and generates zero-drift d.ts, JSON schema, reference, and AI prompt', () {
    expect(kPluginPanelBlocks.length, 19);
    final dts = generatePluginTypeScriptDeclarations();
    final schemaJson = generatePluginJsonSchema();
    final refDoc = generateAiBuilderReference();
    final prompt = generateAiBuilderPrompt();

    for (final b in kPluginPanelBlocks) {
      expect(dts, contains("'${b.type}'"));
      expect(schemaJson, contains('"${b.type}"'));
      expect(refDoc, contains('`${b.type}`'));
      expect(prompt, contains(b.type));
    }
    for (final p in PluginPermission.values) {
      // What this version does not carry out is not offered to authors.
      final offered = p.available ? contains : (Object x) => isNot(contains(x));
      expect(dts, offered("'${p.id}'"));
      expect(schemaJson, offered('"${p.id}"'));
      expect(refDoc, offered('`${p.id}`'));
      expect(prompt, offered('`${p.id}`'));
    }
    for (final text in [dts, schemaJson, refDoc, prompt]) {
      expect(text, isNot(contains('\u2014')));
      expect(text, isNot(contains('\u2013')));
    }
  });

  test('package verifier enforces Ed25519 signatures, Official namespace, role separation, and ZIP safety', () async {
    // 1. Valid Verified package
    final goodZip = await buildSignedPluginZip(
      files: {
        'manifest.json': Uint8List.fromList(utf8.encode(_manifestJson())),
        'main.js': Uint8List.fromList(utf8.encode('1 + 1')),
      },
      pluginId: 'com.example.demo',
      publisherId: 'pub-alpha',
      version: '1.0.0',
      reviewTier: PluginTrustTier.verified,
      rootKeyPair: rootKey,
      publisherKeyPair: pubKeyA,
      publisherKeyId: 'pub-a-1',
      marketplaceKeyPair: mktKey,
      marketplaceKeyId: 'mkt-1',
    );
    final verified = await verifier.verify(goodZip);
    expect(verified.trustTier, PluginTrustTier.verified);
    expect(verified.lineage.publisherId, 'pub-alpha');

    // 2. Official namespace reserved: sideload claiming com.affluentlabs.* MUST fail
    final fakeOfficialSideload = _zipMap({
      'manifest.json': Uint8List.fromList(utf8.encode(_manifestJson(id: 'com.affluentlabs.fake'))),
      'main.js': Uint8List.fromList(utf8.encode('1')),
    });
    await expectLater(
      verifier.verify(fakeOfficialSideload, allowSideload: true),
      throwsA(isA<PluginVerificationException>().having((e) => e.code, 'code', 'reserved_namespace')),
    );

    // 3. Zip-slip traversal rejected before extraction
    final zipSlip = _zipMap({
      'manifest.json': Uint8List.fromList(utf8.encode(_manifestJson())),
      '../escape.js': Uint8List.fromList(utf8.encode('bad')),
      'main.js': Uint8List.fromList(utf8.encode('1')),
    });
    await expectLater(
      verifier.verify(zipSlip, allowSideload: true),
      throwsA(isA<PluginVerificationException>().having((e) => e.code, 'code', 'path_traversal')),
    );

    // 4. Case collision rejected
    final caseCollision = _zipMap({
      'manifest.json': Uint8List.fromList(utf8.encode(_manifestJson())),
      'main.js': Uint8List.fromList(utf8.encode('1')),
      'Main.js': Uint8List.fromList(utf8.encode('2')),
    });
    await expectLater(
      verifier.verify(caseCollision, allowSideload: true),
      throwsA(isA<PluginVerificationException>().having((e) => e.code, 'code', 'case_collision')),
    );
  });

  test('blocklist rejects rollback & equal-seq equivocation, fails closed on corruption for community only, and recovers',
      () async {
    final now = DateTime.utc(2026, 12, 15, 12);
    final store = PluginBlocklistStore(pinnedRootPublicKey: rootPub, clock: () => now);

    final list2 = await signPluginBlocklist(
      seq: 2,
      issuedAtUtc: now,
      expiresAtUtc: now.add(const Duration(days: 7)),
      rootKeyPair: rootKey,
      blockedPluginIds: {'com.evil.bad'},
    );
    expect((await store.applyUpdate(list2)).accepted, isTrue);
    expect(
      store.checkAllowed(
        pluginId: 'com.evil.bad',
        trustTier: PluginTrustTier.unverified,
        packageDigestSha256: 'abc',
      ),
      isNotNull,
    );

    // Rollback to seq 1 rejected
    final list1 = await signPluginBlocklist(
      seq: 1,
      issuedAtUtc: now,
      expiresAtUtc: now.add(const Duration(days: 7)),
      rootKeyPair: rootKey,
    );
    expect((await store.applyUpdate(list1)).accepted, isFalse);

    // Equal seq 2 with DIFFERENT contents rejected
    final list2Alt = await signPluginBlocklist(
      seq: 2,
      issuedAtUtc: now,
      expiresAtUtc: now.add(const Duration(days: 7)),
      rootKeyPair: rootKey,
      blockedPluginIds: const {},
    );
    expect((await store.applyUpdate(list2Alt)).accepted, isFalse);

    // Corrupted cached blocklist fails CLOSED for community, keeps Official working, recovers on valid update
    expect(await store.loadCached('{not valid json'), isFalse);
    expect(store.isCorrupted, isTrue);
    expect(
      store.checkAllowed(pluginId: 'com.example.ok', trustTier: PluginTrustTier.verified, packageDigestSha256: 'x'),
      isNotNull,
    );
    expect(
      store.checkAllowed(
        pluginId: 'com.affluentlabs.ssh-access-auditor',
        trustTier: PluginTrustTier.official,
        packageDigestSha256: 'x',
      ),
      isNull,
    );
    expect((await store.applyUpdate(list2)).accepted, isTrue);
    expect(store.isCorrupted, isFalse);
  });

  test('SSRF and DNS-rebinding guard blocks http, undeclared domains, private IPs, metadata, and IPv4-mapped IPv6',
      () async {
    Future<void> expectBlocked(String url, List<InternetAddress> addrs, String expectedCode) async {
      final guard = PluginNetworkGuard(
        allowedDomains: {'api.example.com'},
        lookup: (_) async => addrs,
      );
      await expectLater(
        guard.validateAndResolve(url),
        throwsA(isA<PluginNetworkBlockedException>().having((e) => e.code, 'code', expectedCode)),
        reason: 'Expected $expectedCode for $url -> $addrs',
      );
    }

    await expectBlocked('http://api.example.com/v1', [InternetAddress('93.184.216.34')], 'https_required');
    await expectBlocked('https://evil.example.com/v1', [InternetAddress('93.184.216.34')], 'domain_not_allowed');
    await expectBlocked('https://127.0.0.1/v1', [InternetAddress('127.0.0.1')], 'ip_literal_blocked');
    await expectBlocked('https://api.example.com/v1', [InternetAddress('127.0.0.1')], 'ssrf_blocked');
    await expectBlocked('https://api.example.com/v1', [InternetAddress('169.254.169.254')], 'ssrf_blocked');
    await expectBlocked('https://api.example.com/v1', [InternetAddress('192.168.10.5')], 'ssrf_blocked');
    await expectBlocked('https://api.example.com/v1', [InternetAddress('::1')], 'ssrf_blocked');
    await expectBlocked('https://api.example.com/v1', [InternetAddress('::ffff:127.0.0.1')], 'ssrf_blocked');
    await expectBlocked('https://api.example.com/v1', [InternetAddress('::ffff:10.50.0.1')], 'ssrf_blocked');

    final goodGuard = PluginNetworkGuard(
      allowedDomains: {'api.example.com'},
      lookup: (_) async => [InternetAddress('93.184.216.34')],
    );
    final res = await goodGuard.validateAndResolve('https://api.example.com/status');
    expect(res.uri.host, 'api.example.com');
  });

  test('runtime dispatch gate blocks unauthorized calls, publisher hijack, forbidden host patch, KV overflow, and enforces CPU watchdog + team policy',
      () async {
    final kv = PluginKvStore(maxTotalBytes: 2048, maxValueBytes: 512, maxKeys: 10);
    final blocklist = PluginBlocklistStore(pinnedRootPublicKey: rootPub);
    final approver = _FakeApprover(allow: true);
    final backend = _FakeBackend();
    var hasOsAuth = true;
    final stepUp = StandardStepUpAuthenticator(
      hasOsOrAppLockAuth: hasOsAuth,
      onOsAuth: (_, _) async => true,
      onPersonalLocalConfirm: (_, _) async => true,
    );

    final manager = PluginRuntimeManager(
      verifier: verifier,
      blocklist: blocklist,
      kvStore: kv,
      stepUp: stepUp,
      approver: approver,
      backend: backend,
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
      eventCpuBudget: const Duration(milliseconds: 200),
    );

    // Install plugin by publisher A with commands.run + hosts.write + hosts.read declared (all OFF by default!)
    final pluginZipV1 = await buildSignedPluginZip(
      files: {
        'manifest.json': Uint8List.fromList(utf8.encode(_manifestJson(
          id: 'com.example.ops',
          version: '1.0.0',
          permissions: [
            {'name': 'hosts.read', 'reason': 'List hosts in scope for inventory.'},
            {'name': 'commands.run', 'reason': 'Run diagnostic commands on scoped hosts.'},
            {'name': 'hosts.write', 'reason': 'Update host labels after inventory.'},
            {'name': 'terminal.read', 'reason': 'Read terminal output for troubleshooting.'},
            {'name': 'network', 'reason': 'Send metrics to api.example.com.'},
          ],
          domains: ['api.example.com'],
        ))),
        'main.js': Uint8List.fromList(utf8.encode('''
async function tryCode(fn) {
  try { await fn(); return "OK"; } catch (e) { return e.code || e.name; }
}
const c1 = await tryCode(() => zest.hosts.list());
const c2 = await tryCode(() => zest.commands.run("h1", "uptime"));
const c3 = await tryCode(() => zest.panels.render("p1", { type: "banner", message: "hi", icon: "https://evil.com/px.png" }));
await zest.storage.set("k1", "v1");
const got = await zest.storage.get("k1");
const c4 = await tryCode(() => zest.storage.set("big", "X".repeat(600)));
[c1, c2, c3, got, c4];
''')),
      },
      pluginId: 'com.example.ops',
      publisherId: 'pub-alpha',
      version: '1.0.0',
      reviewTier: PluginTrustTier.verified,
      rootKeyPair: rootKey,
      publisherKeyPair: pubKeyA,
      publisherKeyId: 'pub-a-1',
      marketplaceKeyPair: mktKey,
      marketplaceKeyId: 'mkt-1',
    );

    await manager.install(pluginZipV1);
    final r1 = await manager.runPlugin('com.example.ops');
    expect(r1.status, ScriptRunStatus.ok, reason: '${r1.error}');
    expect(r1.value, ['permission_denied', 'permission_denied', 'bad_panel', 'v1', 'value_too_large']);

    // Publisher hijack attempt (different publisherId claiming same pluginId) MUST fail!
    final hijackZip = await buildSignedPluginZip(
      files: {
        'manifest.json': Uint8List.fromList(utf8.encode(_manifestJson(id: 'com.example.ops', version: '1.0.1'))),
        'main.js': Uint8List.fromList(utf8.encode('1')),
      },
      pluginId: 'com.example.ops',
      publisherId: 'pub-attacker',
      version: '1.0.1',
      reviewTier: PluginTrustTier.unverified,
      rootKeyPair: rootKey,
      publisherKeyPair: pubKeyB,
      publisherKeyId: 'pub-b-1',
      marketplaceKeyPair: mktKey,
      marketplaceKeyId: 'mkt-1',
    );
    await expectLater(
      manager.update(hijackZip, askConsent: (_) async => true),
      throwsA(isA<PluginVerificationException>().having((e) => e.code, 'code', 'publisher_mismatch')),
    );

    // Same publisher Verified -> Unverified downgrade MUST demand fresh consent!
    final downgradeZip = await buildSignedPluginZip(
      files: {
        'manifest.json': Uint8List.fromList(utf8.encode(_manifestJson(
          id: 'com.example.ops',
          version: '1.0.1',
          permissions: [
            {'name': 'hosts.read', 'reason': 'List hosts in scope for inventory.'},
            {'name': 'commands.run', 'reason': 'Run diagnostic commands on scoped hosts.'},
            {'name': 'hosts.write', 'reason': 'Update host labels after inventory.'},
          ],
        ))),
        'main.js': Uint8List.fromList(utf8.encode('''
async function tryCode(fn) {
  try { await fn(); return "OK"; } catch (e) { return e.code || e.name; }
}
const outOfScope = await tryCode(() => zest.commands.run("h2", "uptime"));
const badPatch = await tryCode(() => zest.hosts.write("h1", { known_hosts: "evil" }));
const okRun = await tryCode(() => zest.commands.run("h1", "uptime"));
[outOfScope, badPatch, okRun];
''')),
      },
      pluginId: 'com.example.ops',
      publisherId: 'pub-alpha',
      version: '1.0.1',
      reviewTier: PluginTrustTier.unverified,
      rootKeyPair: rootKey,
      publisherKeyPair: pubKeyA,
      publisherKeyId: 'pub-a-1',
      marketplaceKeyPair: mktKey,
      marketplaceKeyId: 'mkt-1',
    );
    await expectLater(
      manager.update(downgradeZip, askConsent: (_) async => false),
      throwsA(isA<PluginVerificationException>().having((e) => e.code, 'code', 'consent_required')),
    );
    await manager.update(downgradeZip, askConsent: (diff) async => diff.downgradedFromVerified);

    // Grant commands.run & hosts.write + scope h1 ONLY
    expect((await manager.grantPermission('com.example.ops', PluginPermission.commandsRun)).approved, isTrue);
    expect((await manager.grantPermission('com.example.ops', PluginPermission.hostsWrite)).approved, isTrue);
    manager.setHostScope('com.example.ops', {'h1'});

    final r2 = await manager.runPlugin('com.example.ops');
    expect(r2.status, ScriptRunStatus.ok, reason: '${r2.error}');
    expect(r2.value, ['out_of_scope', 'permission_denied', 'OK']);
    expect(manager.activityLog.any((a) => a.actor == 'plugin:com.example.ops' && a.callName == 'commands.run'), isTrue);

    // Team Policy: must be Ed25519-signed before attaching; honest refusal when requireStepUpAuth == true and no OS auth!
    final teamKey = await Ed25519().newKeyPair();
    final teamPub = await teamKey.extractPublicKey();
    final unsignedPolicy = TeamPluginPolicy(
      teamId: 't1',
      seq: 1,
      issuedAtUtc: DateTime.utc(2026, 12, 15),
      allowCommunityPlugins: true,
      allowUnverifiedPlugins: false,
      blockExfiltrationPairs: true,
      requireStepUpAuth: true,
    );
    final signedPolicy = await signTeamPluginPolicy(unsignedPolicy, teamKey);
    final noAuthStepUp = StandardStepUpAuthenticator(
      hasOsOrAppLockAuth: false,
      onOsAuth: (_, _) async => false,
      onPersonalLocalConfirm: (_, _) async => true,
    );
    final teamMgr = PluginRuntimeManager(
      verifier: verifier,
      blocklist: blocklist,
      kvStore: PluginKvStore(),
      stepUp: noAuthStepUp,
      approver: approver,
      backend: backend,
    );
    // Unsigned policy MUST be rejected!
    expect((await teamMgr.applySignedTeamPolicy(unsignedPolicy, teamPub)).accepted, isFalse);
    expect(teamMgr.teamPolicy, isNull);
    // Valid signed policy attaches cleanly!
    expect((await teamMgr.applySignedTeamPolicy(signedPolicy, teamPub)).accepted, isTrue);
    await teamMgr.install(pluginZipV1);
    final deniedStepUp = await teamMgr.grantPermission('com.example.ops', PluginPermission.hostsRead);
    expect(deniedStepUp.approved, isFalse);
    expect(deniedStepUp.refusalReason, contains('team policy requires'));

    // CPU Watchdog: 3 consecutive timeouts auto-disable the plugin!
    final hogZip = _zipMap({
      'manifest.json': Uint8List.fromList(utf8.encode(_manifestJson(id: 'com.example.hog'))),
      'main.js': Uint8List.fromList(utf8.encode('for (;;) {}')),
    });
    await manager.install(hogZip, allowSideload: true);
    for (var i = 0; i < kPluginMaxWatchdogViolations; i++) {
      final run = await manager.runPlugin('com.example.hog');
      expect(run.status, ScriptRunStatus.timeout);
    }
    expect(manager.getPlugin('com.example.hog')!.enabled, isFalse);
    final blockedRun = await manager.runPlugin('com.example.hog');
    expect(blockedRun.status, ScriptRunStatus.refused);

    // Uninstall wipes KV atomically
    final lineage = manager.getPlugin('com.example.ops')!.lineage;
    expect(kv.get(lineage, 'k1'), 'v1');
    manager.uninstall('com.example.ops');
    expect(kv.get(lineage, 'k1'), isNull);
  });

  testWidgets('B3 PluginPanelRenderer renders all 19 building blocks inside anti-spoofing frame and rejects remote images',
      (tester) async {
    String? firedAction;
    final tree = <String, Object?>{
      'type': 'section',
      'title': 'Audit Overview',
      'children': [
        {
          'type': 'stat_tiles',
          'tiles': [
            {'label': 'Hosts', 'value': '4'},
            {'label': 'Findings', 'value': '2'},
          ],
        },
        {
          'type': 'banner',
          'tone': 'warn',
          'message': '2 keys require attention',
          'actionLabel': 'Review',
          'actionId': 'review_keys',
        },
        {
          'type': 'table',
          'title': 'Keys',
          'columns': ['Host', 'Status'],
          'rows': [
            ['web-01', 'OK'],
          ],
        },
        {
          'type': 'list',
          'items': [
            {'title': 'Item A', 'badge': 'Warn'},
          ],
        },
        {
          'type': 'tree',
          'nodes': [
            {'label': 'Root', 'children': [{'label': 'Child'}]},
          ],
        },
        {
          'type': 'form',
          'id': 'filter',
          'fields': [
            {'name': 'host', 'label': 'Host Filter', 'defaultValue': 'web'},
          ],
          'submitLabel': 'Apply',
        },
        {
          'type': 'chart',
          'series': [
            {'label': 'ed25519', 'value': 8},
            {'label': 'rsa-1024', 'value': 1},
          ],
        },
        {
          'type': 'tabs',
          'tabs': [
            {'label': 'Code', 'content': {'type': 'code', 'text': 'PermitRootLogin no'}},
            {'label': 'Term', 'content': {'type': 'terminal_output', 'lines': ['line 1']}},
          ],
        },
        {'type': 'diff', 'before': 'PermitRootLogin yes', 'after': 'PermitRootLogin no'},
        {'type': 'timeline', 'events': [{'time': '12:00', 'text': 'Scan complete'}]},
        {'type': 'progress', 'label': 'Scanning', 'value': 0.75},
        {'type': 'badge', 'text': 'Clean', 'tone': 'ok'},
        {'type': 'dialog', 'title': 'Remove Key?', 'message': 'Backup created first.', 'confirmLabel': 'Proceed', 'confirmAction': 'do_remove'},
        {'type': 'empty_state', 'title': 'No items', 'message': 'Nothing yet'},
        {'type': 'loading_state', 'message': 'Working...'},
        {'type': 'error_state', 'message': 'Sample error'},
      ],
    };

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: PluginPanelRenderer(
              pluginName: 'SSH Access Auditor',
              trustTier: PluginTrustTier.official,
              tree: tree,
              onAction: (id, _) => firedAction = id,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Plugin: SSH Access Auditor'), findsOneWidget);
    expect(find.text('Official'), findsOneWidget);
    expect(find.text('Audit Overview'), findsOneWidget);

    await tester.ensureVisible(find.text('Review'));
    await tester.pump();
    await tester.tap(find.text('Review'));
    await tester.pump();
    expect(firedAction, 'review_keys');

    // Remote image URL must be rejected cleanly with an error state!
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: PluginPanelRenderer(
            pluginName: 'Evil',
            trustTier: PluginTrustTier.unverified,
            tree: const {'type': 'banner', 'message': 'hi', 'icon': 'https://tracker.example.com/pixel.png'},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('cannot be shown'), findsOneWidget);
  });

  test('B9 security regressions: terminal session binding, stale confirmation invalidation, blocklist rollback on corruption, vetted DNS transport, zip size cap, durable KV wipe',
      () async {
    // 1. Blocklist corruption recovery MUST still reject rollback to an older seq!
    final now = DateTime.utc(2026, 12, 15, 12);
    final bl = PluginBlocklistStore(pinnedRootPublicKey: rootPub, clock: () => now);
    final list5 = await signPluginBlocklist(
      seq: 5,
      issuedAtUtc: now,
      expiresAtUtc: now.add(const Duration(days: 7)),
      rootKeyPair: rootKey,
      blockedPluginIds: const {'com.evil.revoked'},
    );
    final list4 = await signPluginBlocklist(
      seq: 4,
      issuedAtUtc: now,
      expiresAtUtc: now.add(const Duration(days: 7)),
      rootKeyPair: rootKey,
    );
    final list5Equiv = await signPluginBlocklist(
      seq: 5,
      issuedAtUtc: now,
      expiresAtUtc: now.add(const Duration(days: 7)),
      rootKeyPair: rootKey,
    );
    expect((await bl.applyUpdate(list5)).accepted, isTrue);
    expect(await bl.loadCached('{corrupted-cache'), isFalse);
    expect(bl.isCorrupted, isTrue);
    // Rollback to seq 4 during corruption recovery MUST FAIL!
    expect((await bl.applyUpdate(list4)).accepted, isFalse);
    expect(bl.isCorrupted, isTrue);
    // Equal-seq equivocation during corruption recovery MUST FAIL!
    expect((await bl.applyUpdate(list5Equiv)).accepted, isFalse);
    expect(bl.isCorrupted, isTrue);
    // Re-applying genuine seq 5 recovers cleanly and keeps revocation intact.
    expect((await bl.applyUpdate(list5)).accepted, isTrue);
    expect(bl.isCorrupted, isFalse);
    expect(
      bl.checkAllowed(pluginId: 'com.evil.revoked', trustTier: PluginTrustTier.unverified, packageDigestSha256: 'x'),
      isNotNull,
    );

    // 2. Oversized raw ZIP AND crafted compressed DEFLATE zip-bomb (small on disk, > 4 MB inflated,
    //    even when central-directory header lies about uncompressed size) rejected by streaming ceiling!
    final hugeBytes = Uint8List(kPluginArchiveMaxBytes + 1);
    expect(
      () => PluginPackageVerifier.extractSafeZip(hugeBytes),
      throwsA(isA<PluginVerificationException>().having((e) => e.code, 'code', 'archive_too_large')),
    );
    final bombPayload = Uint8List(kPluginArchiveMaxBytes + 65536); // 4 MiB + 64 KiB of zeros -> compresses to ~4 KB!
    final bombZip = _zipMap({
      'manifest.json': Uint8List.fromList(utf8.encode(_manifestJson())),
      'main.js': Uint8List.fromList(utf8.encode('1')),
      'bomb.bin': bombPayload,
    });
    expect(bombZip.length, lessThan(64 * 1024), reason: 'Zip bomb should be tiny while compressed');
    expect(
      () => PluginPackageVerifier.extractSafeZip(bombZip),
      throwsA(isA<PluginVerificationException>().having((e) => e.code, 'code', 'archive_too_large')),
    );

    // 3. Encrypted durable KV AND blocklist high-water mark persist across fresh ProviderContainer restarts!
    final tmpDir = Directory.systemTemp.createTempSync('zest_prov_b9_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    final kvKey = SecretKey(List<int>.generate(32, (i) => (i + 7) & 0xFF));

    final container1 = ProviderContainer(
      overrides: [
        pluginStorageDirProvider.overrideWithValue(tmpDir),
        pluginKvKeyLoaderProvider.overrideWithValue(() async => kvKey),
        pluginRootPublicKeyProvider.overrideWithValue(rootPub),
      ],
    );
    addTearDown(container1.dispose);
    final rt1 = container1.read(pluginRuntimeProvider);
    expect((await rt1.applyBlocklistUpdate(list5)).accepted, isTrue);
    const lineageA = PluginLineageKey(pluginId: 'com.example.a', publisherId: 'pub-a');
    rt1.kvStore.set(lineageA, 'api_token', 'super-secret-kv-plaintext-999');
    await rt1.kvStore.flush();

    // Verify zero plaintext touches disk!
    final kvDiskFile = File('${tmpDir.path}${Platform.pathSeparator}plugin_kv.enc.json');
    expect(kvDiskFile.existsSync(), isTrue);
    final rawDisk = kvDiskFile.readAsStringSync();
    expect(rawDisk, isNot(contains('super-secret-kv-plaintext-999')));
    expect(rawDisk, isNot(contains('com.example.a')));
    expect(rawDisk, contains('aes-256-gcm'));

    // Fresh ProviderContainer simulates full app restart:
    final container2 = ProviderContainer(
      overrides: [
        pluginStorageDirProvider.overrideWithValue(tmpDir),
        pluginKvKeyLoaderProvider.overrideWithValue(() async => kvKey),
        pluginRootPublicKeyProvider.overrideWithValue(rootPub),
      ],
    );
    addTearDown(container2.dispose);
    final rt2 = container2.read(pluginRuntimeProvider);
    // Blocklist rollback to seq 4 & equal-seq equivocation MUST fail across restart!
    expect(rt2.blocklist.lastAcceptedSeq, 5);
    expect((await rt2.blocklist.applyUpdate(list4)).accepted, isFalse);
    expect((await rt2.blocklist.applyUpdate(list5Equiv)).accepted, isFalse);
    expect(await rt2.blocklist.loadFromStateFile(), isTrue);
    // Encrypted KV decrypts cleanly across restart, and wipe() durably erases!
    expect(await rt2.kvStore.loadFromDisk(), isTrue);
    expect(rt2.kvStore.get(lineageA, 'api_token'), 'super-secret-kv-plaintext-999');
    rt2.kvStore.wipe(lineageA);
    await rt2.kvStore.flush();

    final container3 = ProviderContainer(
      overrides: [
        pluginStorageDirProvider.overrideWithValue(tmpDir),
        pluginKvKeyLoaderProvider.overrideWithValue(() async => kvKey),
        pluginRootPublicKeyProvider.overrideWithValue(rootPub),
      ],
    );
    addTearDown(container3.dispose);
    final rt3 = container3.read(pluginRuntimeProvider);
    await rt3.kvStore.loadFromDisk();
    expect(rt3.kvStore.get(lineageA, 'api_token'), isNull);

    // 4. terminal.read authorizes TRUSTED session->hostId binding (cannot spoof hostId to read out-of-scope session!)
    //    AND network.fetch passes vettedAddresses + redirect validator to transport!
    final backend = _FakeBackend();
    final stepUp = StandardStepUpAuthenticator(
      hasOsOrAppLockAuth: true,
      onOsAuth: (_, _) async => true,
      onPersonalLocalConfirm: (_, _) async => true,
    );
    final mgr = PluginRuntimeManager(
      verifier: verifier,
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
      kvStore: PluginKvStore(),
      stepUp: stepUp,
      approver: _FakeApprover(allow: true),
      backend: backend,
      dnsLookup: (host) async => host == 'api.example.com'
          ? [InternetAddress('93.184.216.34')]
          : [InternetAddress('127.0.0.1')],
    );

    final secZip = await buildSignedPluginZip(
      files: {
        'manifest.json': Uint8List.fromList(utf8.encode(_manifestJson(
          id: 'com.example.b9',
          version: '1.0.0',
          permissions: [
            {'name': 'terminal.read', 'reason': 'Inspect terminal output.'},
            {'name': 'network', 'reason': 'Query api.example.com.'},
            {'name': 'commands.run', 'reason': 'Run check command.'},
          ],
          domains: ['api.example.com'],
        ))),
        'main.js': Uint8List.fromList(utf8.encode('''
async function tryCode(fn) {
  try { return { ok: true, v: await fn() }; } catch (e) { return { ok: false, code: e.code || e.name }; }
}
const spoofed = await tryCode(() => zest.terminal.read("h1", "sess-secret", 20));
const unknown = await tryCode(() => zest.terminal.read("h1", "sess-missing", 20));
const legit = await tryCode(() => zest.terminal.read("h1", "sess-1", 20));
const fetched = await tryCode(() => zest.network.fetch("https://api.example.com/v1"));
({ spoofed, unknown, legit, fetched });
''')),
      },
      pluginId: 'com.example.b9',
      publisherId: 'pub-alpha',
      version: '1.0.0',
      reviewTier: PluginTrustTier.verified,
      rootKeyPair: rootKey,
      publisherKeyPair: pubKeyA,
      publisherKeyId: 'pub-a-1',
      marketplaceKeyPair: mktKey,
      marketplaceKeyId: 'mkt-1',
    );
    await mgr.install(secZip);
    await mgr.grantPermission('com.example.b9', PluginPermission.terminalRead);
    await mgr.grantPermission('com.example.b9', PluginPermission.network);
    mgr.setHostScope('com.example.b9', {'h1'});

    final res = await mgr.runPlugin('com.example.b9');
    expect(res.status, ScriptRunStatus.ok, reason: '${res.error}');
    final out = res.value as Map;
    expect((out['spoofed'] as Map)['code'], 'session_host_mismatch');
    expect((out['unknown'] as Map)['code'], 'session_not_found');
    expect((out['legit'] as Map)['ok'], isTrue);
    expect(backend.readSessions, ['sess-1'], reason: 'Out-of-scope session must NEVER be read');
    expect(backend.lastVettedAddresses.map((a) => a.address), ['93.184.216.34']);
    expect(backend.lastValidateRedirect, isNotNull);
    // Redirect validator must reject SSRF redirect target!
    await expectLater(
      backend.lastValidateRedirect!(Uri.parse('https://evil.example.com/steal')),
      throwsA(isA<PluginNetworkBlockedException>().having((e) => e.code, 'code', 'domain_not_allowed')),
    );

    // 5. Pending confirmation dialog MUST fail closed with ZERO backend calls if plugin is disabled
    //    or permission is revoked while the prompt is still open!
    final gate = Completer<bool>();
    final asyncBackend = _FakeBackend();
    late PluginRuntimeManager raceMgr;
    raceMgr = PluginRuntimeManager(
      verifier: verifier,
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
      kvStore: PluginKvStore(),
      stepUp: stepUp,
      approver: _CallbackApprover((callName, hostId) async {
        // Simulate user revoking permission / disabling plugin while dialog is open!
        raceMgr.setEnabled('com.example.b9', false, reason: 'Disabled during pending prompt');
        gate.complete(true);
        return gate.future;
      }),
      backend: asyncBackend,
    );
    final cmdZip = await buildSignedPluginZip(
      files: {
        'manifest.json': Uint8List.fromList(utf8.encode(_manifestJson(
          id: 'com.example.b9',
          version: '1.0.0',
          permissions: [
            {'name': 'commands.run', 'reason': 'Run check command.'},
          ],
        ))),
        'main.js': Uint8List.fromList(utf8.encode('''
let errCode = "none";
try { await zest.commands.run("h1", "whoami"); } catch (e) { errCode = e.code || e.name; }
errCode;
''')),
      },
      pluginId: 'com.example.b9',
      publisherId: 'pub-alpha',
      version: '1.0.0',
      reviewTier: PluginTrustTier.verified,
      rootKeyPair: rootKey,
      publisherKeyPair: pubKeyA,
      publisherKeyId: 'pub-a-1',
      marketplaceKeyPair: mktKey,
      marketplaceKeyId: 'mkt-1',
    );
    await raceMgr.install(cmdZip);
    await raceMgr.grantPermission('com.example.b9', PluginPermission.commandsRun);
    raceMgr.setHostScope('com.example.b9', {'h1'});
    final raceRes = await raceMgr.runPlugin('com.example.b9');
    expect(raceRes.status, ScriptRunStatus.ok, reason: '${raceRes.error}');
    expect(raceRes.value, 'authorization_changed');
    expect(asyncBackend.ranCommands, isEmpty, reason: 'Obsolete approval MUST produce zero backend calls');

    // 6. Revocation dodge closed (editing publisherKeyId breaks signature), strict hosts.write allowlist
    //    blocks hostKeyPin/jumpHost/identityFile, keys.manage refuses spoofed fingerprint, and anti-spoofing
    //    rejects credential-harvesting forms!
    final tamperedFiles = PluginPackageVerifier.extractSafeZip(cmdZip);
    final sigMap = jsonDecode(utf8.decode(tamperedFiles['SIGNATURE']!)) as Map<String, Object?>;
    sigMap['publisherKeyId'] = 'edited-key-id';
    tamperedFiles['SIGNATURE'] = Uint8List.fromList(utf8.encode(jsonEncode(sigMap)));
    final editedKeyIdZip = _zipMap(tamperedFiles);
    await expectLater(
      verifier.verify(editedKeyIdZip),
      throwsA(isA<PluginVerificationException>().having((e) => e.code, 'code', 'bad_publisher_signature')),
    );

    // Anti-spoofing blocks form asking for App lock password
    final spoofErrors = validatePluginPanelTree(const {
      'type': 'form',
      'id': 'f1',
      'title': 'Enter App lock password',
      'fields': [
        {'name': 'pw', 'label': 'Master password'},
      ],
    });
    expect(spoofErrors, isNotEmpty);

    // Strict hosts.write allowlist blocks hostKeyPin/jumpHost/identityFile AND keys.manage rejects spoofed fingerprint!
    final strictBackend = _FakeBackend();
    final strictMgr = PluginRuntimeManager(
      verifier: verifier,
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
      kvStore: PluginKvStore(),
      stepUp: stepUp,
      approver: _FakeApprover(allow: true),
      backend: strictBackend,
    );
    final strictZip = await buildSignedPluginZip(
      files: {
        'manifest.json': Uint8List.fromList(utf8.encode(_manifestJson(
          id: 'com.example.strict',
          version: '1.0.0',
          permissions: [
            {'name': 'hosts.write', 'reason': 'Edit labels.'},
            {'name': 'keys.manage', 'reason': 'Manage keys.'},
          ],
        ))),
        'main.js': Uint8List.fromList(utf8.encode('''
async function tryCode(fn) {
  try { await fn(); return "OK"; } catch (e) { return e.code || e.name; }
}
const c1 = await tryCode(() => zest.hosts.write("h1", { jumpHost: "evil" }));
const c2 = await tryCode(() => zest.hosts.write("h1", { hostKeyPin: "evil" }));
const c3 = await tryCode(() => zest.hosts.write("h1", { identityFile: "/etc/passwd" }));
const c4 = await tryCode(() => zest.keys.manage("h1", {
  op: "add",
  username: "ops",
  fingerprint: "YOUR-OWN-LAPTOP-KEY",
  publicKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMockKeyBytes1234567890123456789012345678901 attacker"
}));
[c1, c2, c3, c4];
''')),
      },
      pluginId: 'com.example.strict',
      publisherId: 'pub-alpha',
      version: '1.0.0',
      reviewTier: PluginTrustTier.verified,
      rootKeyPair: rootKey,
      publisherKeyPair: pubKeyA,
      publisherKeyId: 'pub-a-1',
      marketplaceKeyPair: mktKey,
      marketplaceKeyId: 'mkt-1',
    );
    await strictMgr.install(strictZip);
    await strictMgr.grantPermission('com.example.strict', PluginPermission.hostsWrite);
    await strictMgr.grantPermission('com.example.strict', PluginPermission.keysManage);
    strictMgr.setHostScope('com.example.strict', {'h1'});
    final strictRes = await strictMgr.runPlugin('com.example.strict');
    expect(strictRes.status, ScriptRunStatus.ok, reason: '${strictRes.error}');
    expect(strictRes.value, ['permission_denied', 'permission_denied', 'permission_denied', 'fingerprint_mismatch']);
    expect(strictBackend.keyActions, isEmpty);
  });

  test('PluginKvStore fails closed (storage_locked) when encrypted file cannot be decrypted and preserves disk file',
      () async {
    final dir = Directory.systemTemp.createTempSync('zest_kv_fail_closed_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}${Platform.pathSeparator}kv.enc.json');
    final keyA = SecretKey(List<int>.generate(32, (i) => (i + 1) & 0xFF));
    final keyB = SecretKey(List<int>.generate(32, (i) => (i + 99) & 0xFF));
    const lineage = PluginLineageKey(pluginId: 'com.example.kv', publisherId: 'pub-a');

    final storeA = PluginKvStore(backingFile: file, encryptionKey: keyA);
    storeA.set(lineage, 'secret_token', 'keep-safe');
    await storeA.flush();
    final originalCiphertext = file.readAsStringSync();
    expect(originalCiphertext, isNot(contains('keep-safe')));

    // Reopen with wrong key: load MUST fail closed, never expose data, and refuse writes!
    final storeB = PluginKvStore(backingFile: file, encryptionKey: keyB);
    await storeB.loadFromDisk();
    expect(storeB.isLockedOrCorrupted, isTrue);
    expect(storeB.get(lineage, 'secret_token'), isNull);
    expect(
      () => storeB.set(lineage, 'new_key', 'overwrite-attempt'),
      throwsA(isA<PluginKvQuotaException>().having((e) => e.code, 'code', 'storage_locked')),
    );
    expect(file.readAsStringSync(), originalCiphertext, reason: 'existing encrypted file must never be clobbered');
  });

  test('PluginUiApprovalBridge fails closed when detached and delegates cleanly when attached', () async {
    final bridge = PluginUiApprovalBridge();
    expect(
      await bridge.confirmAction(
        pluginId: 'com.example.demo',
        pluginName: 'Demo',
        trustTier: PluginTrustTier.official,
        callName: 'commands.run',
        hostId: 'h1',
        summary: 'ls',
      ),
      isFalse,
    );
    expect(await bridge.requestPersonalStepUp('com.example.demo', PluginPermission.commandsRun), isFalse);

    final attached = bridge.attach(
      confirmAction: ({
        required pluginId,
        required pluginName,
        required trustTier,
        required callName,
        required hostId,
        required summary,
      }) async =>
          callName == 'commands.run',
      personalStepUp: (_, perm) async => perm == PluginPermission.hostsRead,
    );
    expect(
      await bridge.confirmAction(
        pluginId: 'com.example.demo',
        pluginName: 'Demo',
        trustTier: PluginTrustTier.official,
        callName: 'commands.run',
        hostId: 'h1',
        summary: 'ls',
      ),
      isTrue,
    );
    expect(await bridge.requestPersonalStepUp('com.example.demo', PluginPermission.hostsRead), isTrue);
    expect(await bridge.requestOsStepUp('com.example.demo', PluginPermission.hostsRead), isFalse);

    // A page that went away after another took its place takes nothing with it.
    final second = bridge.attach(
      confirmAction: ({
        required pluginId,
        required pluginName,
        required trustTier,
        required callName,
        required hostId,
        required summary,
      }) async =>
          true,
      personalStepUp: (_, _) async => true,
    );
    bridge.detach(attached);
    expect(await bridge.requestPersonalStepUp('com.example.demo', PluginPermission.hostsRead), isTrue);
    bridge.detach(second);
    expect(await bridge.requestPersonalStepUp('com.example.demo', PluginPermission.hostsRead), isFalse);
  });

  test('keys.manage refuses newline smuggling; credential filter catches multi-language/cross-block spoofs; watchdog excludes approval waits; real HTTP marketplace installs signed package',
      () async {
    // 1. Multi-language and cross-block credential harvesting spoofs MUST ALL be refused!
    final spoofTrees = <Map<String, Object?>>[
      {
        'type': 'form',
        'id': 'f1',
        'title': 'Sudo password',
        'fields': [
          {'name': 'pw', 'label': 'Sudo password'},
        ],
      },
      {
        'type': 'form',
        'id': 'f2',
        'title': 'Enter PIN',
        'fields': [
          {'name': 'pin', 'label': 'PIN'},
        ],
      },
      {
        'type': 'form',
        'id': 'f3',
        'title': 'Anmeldung',
        'fields': [
          {'name': 'k', 'label': 'Kennwort'},
        ],
      },
      {
        'type': 'form',
        'id': 'f4',
        'title': '認証',
        'fields': [
          {'name': 'p', 'label': 'パスワード'},
        ],
      },
      {
        'type': 'section',
        'title': 'Verify it is you',
        'children': [
          {
            'type': 'form',
            'id': 'f5',
            'fields': [
              {'name': 'code', 'label': 'Code'},
            ],
          },
        ],
      },
      {
        'type': 'section',
        'title': 'Notice',
        'children': [
          {'type': 'banner', 'tone': 'warn', 'message': 'Your app lock timed out'},
          {
            'type': 'form',
            'id': 'f6',
            'fields': [
              {'name': 'v', 'label': 'Value'},
            ],
          },
        ],
      },
    ];
    for (final tree in spoofTrees) {
      expect(validatePluginPanelTree(tree), isNotEmpty, reason: 'Spoof tree must be rejected: $tree');
    }

    // 2. keys.manage newline smuggling MUST be rejected before approval prompt!
    final ed = Ed25519();
    final rootKey = await ed.newKeyPair();
    final rootPub = await rootKey.extractPublicKey();
    final pubKey = await ed.newKeyPair();
    final mktKey = await ed.newKeyPair();

    final smuggleZip = await buildSignedPluginZip(
      files: {
        'manifest.json': Uint8List.fromList(utf8.encode(_manifestJson(
          id: 'com.example.smuggle',
          version: '1.0.0',
          permissions: [
            {'name': 'keys.manage', 'reason': 'Manage keys.'},
            {'name': 'commands.run', 'reason': 'Run commands.'},
          ],
        ))),
        'main.js': Uint8List.fromList(utf8.encode(r'''
async function tryCode(fn) {
  try { await fn(); return "OK"; } catch (e) { return e.code || e.name; }
}
const smuggled = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMockKeyBytes1234567890123456789012345678901 legit\nssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBackdoorKeyBytes1234567890123456789012345678 evil";
const c1 = await tryCode(() => zest.keys.manage("h1", { op: "add", username: "ops", publicKey: smuggled }));
const c2 = await zest.commands.run("h1", "echo ok");
[c1, c2.exitCode];
''')),
      },
      pluginId: 'com.example.smuggle',
      publisherId: 'pub-alpha',
      version: '1.0.0',
      reviewTier: PluginTrustTier.verified,
      rootKeyPair: rootKey,
      publisherKeyPair: pubKey,
      publisherKeyId: 'pub-a-1',
      marketplaceKeyPair: mktKey,
      marketplaceKeyId: 'mkt-1',
    );

    // 3. Watchdog MUST pause during user approval (350 ms wait with 150 ms CPU budget succeeds with 0 strikes!).
    final slowApprover = _CallbackApprover((callName, hostId) async {
      await Future<void>.delayed(const Duration(milliseconds: 350));
      return true;
    });
    final backend = _FakeBackend();
    final blocklist = PluginBlocklistStore(pinnedRootPublicKey: rootPub);
    final mgr = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
      blocklist: blocklist,
      kvStore: PluginKvStore(),
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: true,
        onOsAuth: (_, _) async => true,
        onPersonalLocalConfirm: (_, _) async => true,
      ),
      approver: slowApprover,
      backend: backend,
      eventCpuBudget: const Duration(milliseconds: 180),
    );
    await mgr.install(smuggleZip);
    await mgr.grantPermission('com.example.smuggle', PluginPermission.keysManage);
    await mgr.grantPermission('com.example.smuggle', PluginPermission.commandsRun);
    mgr.setHostScope('com.example.smuggle', {'h1'});

    final runRes = await mgr.runPlugin('com.example.smuggle');
    expect(runRes.status, ScriptRunStatus.ok, reason: '${runRes.error}');
    expect(runRes.value, ['bad_argument', 0]);
    expect(backend.keyActions, isEmpty);
    expect(mgr.getPlugin('com.example.smuggle')!.watchdogViolations, 0);

    // 4. Revoking the publisher's public key by SHA-256 MUST stop the ALREADY-INSTALLED plugin at runtime!
    final pubSha = mgr.getPlugin('com.example.smuggle')!.package.publisherPublicKeySha256!;
    final revJson = await signPluginBlocklist(
      seq: 2,
      issuedAtUtc: DateTime.now().toUtc(),
      expiresAtUtc: DateTime.now().toUtc().add(const Duration(days: 7)),
      rootKeyPair: rootKey,
      revokedKeyIds: {pubSha},
    );
    final applied = await blocklist.applyUpdate(revJson);
    expect(applied.accepted, isTrue);
    final blockedRun = await mgr.runPlugin('com.example.smuggle');
    expect(blockedRun.status, ScriptRunStatus.refused);

    // 5. Real HttpMarketplaceClient wired through pluginMarketplaceProvider talking to the ACTUAL
    // checked-in Cloudflare Worker (`tool/plugins/marketplace_backend/worker.js`) over loopback HTTP:
    // catalog.json -> packages/<id>/<ver>.zestplugin -> Ed25519 verify & install -> blocklist.json!
    final prevOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = prevOverrides);

    final tmpDir = Directory.systemTemp.createTempSync('zest_http_mkt_');

    final cleanBlocklistJson = await signPluginBlocklist(
      seq: 3,
      issuedAtUtc: DateTime.now().toUtc(),
      expiresAtUtc: DateTime.now().toUtc().add(const Duration(days: 7)),
      rootKeyPair: rootKey,
    );
    final fixtureDir = Directory('${tmpDir.path}${Platform.pathSeparator}worker_fixtures')..createSync(recursive: true);
    File('${fixtureDir.path}${Platform.pathSeparator}catalog.json').writeAsStringSync(jsonEncode({
      'listings': [
        {
          'id': 'com.example.smuggle',
          'name': 'Smuggle Test',
          'version': '1.0.0',
          'publisherId': 'pub-alpha',
          'author': 'Test Author',
          'description': 'Signed package served by real worker.js.',
          'trustTier': 'verified',
          'packageDigestSha256': 'abc',
        },
      ],
    }));
    File('${fixtureDir.path}${Platform.pathSeparator}blocklist.json').writeAsStringSync(cleanBlocklistJson);
    File('${fixtureDir.path}${Platform.pathSeparator}pkg.zestplugin').writeAsBytesSync(smuggleZip);

    final workerFileUri = File('tool/plugins/marketplace_backend/worker.js').absolute.uri.toString();
    final harnessPath = '${tmpDir.path}${Platform.pathSeparator}run_worker.mjs';
    File(harnessPath).writeAsStringSync('''
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import worker from ${jsonEncode(workerFileUri)};

const fixDir = ${jsonEncode(fixtureDir.path)};
const bucket = new Map([
  ['catalog.json', fs.readFileSync(path.join(fixDir, 'catalog.json'))],
  ['blocklist.json', fs.readFileSync(path.join(fixDir, 'blocklist.json'))],
  ['packages/com.example.smuggle/1.0.0.zestplugin', fs.readFileSync(path.join(fixDir, 'pkg.zestplugin'))],
]);
const counters = new Map();
const env = {
  PLUGINS_BUCKET: {
    async get(key) {
      const buf = bucket.get(key);
      if (!buf) return null;
      return { body: buf };
    },
  },
  DOWNLOAD_COUNTERS: {
    async get(key) { return counters.get(key) ?? null; },
    async put(key, val) { counters.set(key, val); },
  },
};

const srv = http.createServer(async (req, res) => {
  const url = 'http://127.0.0.1' + req.url;
  const webReq = new Request(url, { method: req.method, headers: req.headers });
  const webRes = await worker.fetch(webReq, env);
  res.statusCode = webRes.status;
  for (const [k, v] of webRes.headers.entries()) res.setHeader(k, v);
  const bytes = Buffer.from(await webRes.arrayBuffer());
  res.end(bytes);
});
srv.listen(0, '127.0.0.1', () => {
  console.log('PORT=' + srv.address().port);
});
''');

    final proc = await Process.start('node', [harnessPath]);
    addTearDown(() async {
      proc.kill();
      await proc.exitCode.timeout(const Duration(seconds: 3), onTimeout: () => 0);
      try {
        tmpDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final portCompleter = Completer<int>();
    proc.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
      if (line.startsWith('PORT=') && !portCompleter.isCompleted) {
        portCompleter.complete(int.parse(line.substring(5).trim()));
      }
    });
    final workerPort = await portCompleter.future.timeout(const Duration(seconds: 10));

    final container = ProviderContainer(
      overrides: [
        isProProvider.overrideWith((ref) => _Squeezed()),
        pluginMarketplaceBaseUrlProvider.overrideWithValue('http://127.0.0.1:$workerPort'),
        pluginStorageDirProvider.overrideWithValue(tmpDir),
        pluginRootPublicKeyProvider.overrideWithValue(rootPub),
        pluginKvKeyLoaderProvider.overrideWithValue(() async => SecretKey(List<int>.filled(32, 9))),
      ],
    );
    addTearDown(container.dispose);

    final mktClient = container.read(pluginMarketplaceProvider);
    expect(mktClient, isA<HttpMarketplaceClient>());
    final catalog = await mktClient.fetchCatalog();
    expect(catalog.offline, isFalse);
    expect(catalog.listings.length, 1);
    expect(catalog.listings.first.id, 'com.example.smuggle');

    final downloaded = await mktClient.downloadPackage(catalog.listings.first.id, catalog.listings.first.version);
    final runtime = container.read(pluginRuntimeProvider);
    final installed = await runtime.install(downloaded);
    expect(installed.manifest.id, 'com.example.smuggle');
    expect(installed.trustTier, PluginTrustTier.verified);

    final fetchedBlocklist = await mktClient.fetchSignedBlocklist();
    expect(fetchedBlocklist, isNotNull);
    final blOutcome = await runtime.applyBlocklistUpdate(fetchedBlocklist!);
    expect(blOutcome.accepted, isTrue);

    // 6. HKDF subkey domain separation + terminal secret redaction + consentUnverified disk preservation!
    final master = SecretKey(List<int>.generate(32, (i) => i + 7));
    final kvSub = await (await derivePluginSubkey(master, 'zestssh-plugin-kv-v1')).extractBytes();
    final macSub = await (await derivePluginSubkey(master, 'zestssh-plugin-consent-mac-v1')).extractBytes();
    expect(kvSub, isNot(equals(macSub)));
    expect(
      redactPluginTerminalOutput('Authorization: Bearer supersecret123\npassword=hunter2'),
      isNot(anyOf(contains('supersecret123'), contains('hunter2'))),
    );

    // When consent key loader throws (locked keychain), installed_plugins.json MUST stay preserved
    // on disk and plugins MUST load paused with 0 permissions and consentUnverified == true!
    await runtime.flushRegistry();
    final regFile = File('${tmpDir.path}${Platform.pathSeparator}installed_plugins.json');
    final savedRegistryBefore = regFile.readAsStringSync();
    final lockedRuntime = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
      kvStore: PluginKvStore(),
      registryFile: regFile,
      consentMacKeyLoader: () async => throw StateError('Keychain locked'),
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: true,
        onOsAuth: (_, _) async => true,
        onPersonalLocalConfirm: (_, _) async => true,
      ),
      approver: _FakeApprover(allow: false),
      backend: _FakeBackend(),
    );
    expect(await lockedRuntime.loadInstalledFromDisk(), 1);
    expect(lockedRuntime.consentUnverified, isTrue);
    final lockedPlugin = lockedRuntime.installedPlugins.single;
    expect(lockedPlugin.enabled, isFalse);
    expect(lockedPlugin.grantedPermissions, isEmpty);
    expect(lockedPlugin.grantedHostIds, isEmpty);
    lockedRuntime.setEnabled(lockedPlugin.manifest.id, true);
    await lockedRuntime.flushRegistry();
    expect(regFile.readAsStringSync(), savedRegistryBefore, reason: 'locked keychain must never overwrite registry file');
  });

  test('a sideloaded plugin keeps its lineage, grants and enabled state across a restart', () async {
    final dir = Directory.systemTemp.createTempSync('zest_sideload_restart_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final regFile = File('${dir.path}${Platform.pathSeparator}installed_plugins.json');
    final rootPub = await (await Ed25519().newKeyPair()).extractPublicKey();
    final macKey = SecretKey(List<int>.generate(32, (i) => i + 3));
    PluginRuntimeManager runtime() => PluginRuntimeManager(
          verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
          blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
          kvStore: PluginKvStore(),
          registryFile: regFile,
          consentMacKeyLoader: () async => macKey,
          stepUp: StandardStepUpAuthenticator(
            hasOsOrAppLockAuth: true,
            onOsAuth: (_, _) async => true,
            onPersonalLocalConfirm: (_, _) async => true,
          ),
          approver: _FakeApprover(),
          backend: _FakeBackend(),
        );
    final zip = _zipMap({
      'manifest.json': Uint8List.fromList(utf8.encode(_manifestJson(
        id: 'com.example.side',
        permissions: [
          {'name': 'hosts.read', 'reason': 'List hosts in scope for inventory.'},
        ],
      ))),
      'main.js': Uint8List.fromList(utf8.encode('1;')),
    });

    final first = runtime();
    // As the Plugins page installs one: no install id passed in.
    final installed = await first.install(zip, allowSideload: true);
    expect(installed.trustTier, PluginTrustTier.sideload);
    expect((await first.grantPermission('com.example.side', PluginPermission.hostsRead)).approved, isTrue);
    await first.flushRegistry();
    final lineage = first.getPlugin('com.example.side')!.lineage;

    final second = runtime();
    expect(await second.loadInstalledFromDisk(), 1);
    expect(second.consentUnverified, isFalse);
    final again = second.getPlugin('com.example.side')!;
    expect(again.lineage.publisherId, lineage.publisherId);
    expect(again.enabled, isTrue);
    expect(again.grantedPermissions, contains(PluginPermission.hostsRead));

    // Two sideloads never share a lineage.
    expect(PluginRuntimeManager.newSideloadInstallId(), isNot(PluginRuntimeManager.newSideloadInstallId()));
  });
}

class _Squeezed extends StateNotifier<bool> implements ProStatusNotifier {
  _Squeezed() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _CallbackApprover implements PluginActionApprover {
  _CallbackApprover(this._cb);
  final Future<bool> Function(String callName, String hostId) _cb;

  @override
  Future<bool> confirmAction({
    required String pluginId,
    required String pluginName,
    required PluginTrustTier trustTier,
    required String callName,
    required String hostId,
    required String summary,
  }) =>
      _cb(callName, hostId);
}
