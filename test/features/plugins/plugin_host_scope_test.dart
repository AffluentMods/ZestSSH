import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show Archive, ArchiveFile, ZipEncoder;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_host_scope.dart';
import 'package:zestssh/features/plugins/plugin_kv_store.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_policy.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';
import 'package:zestssh/features/plugins/ui/plugins_page.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';

class _AllowAllApprover implements PluginActionApprover {
  @override
  Future<bool> confirmAction({
    required String pluginId,
    required String pluginName,
    required PluginTrustTier trustTier,
    required String callName,
    required String hostId,
    required String summary,
  }) async =>
      true;
}

class _ScopedTestBackend implements PluginHostBackend {
  final allHosts = const <Map<String, Object?>>[
    {'id': 'host-a', 'name': 'Web Alpha', 'address': '192.0.2.10', 'port': 22, 'protocol': 'ssh', 'user': 'ops', 'group': 'g-prod', 'tags': <String>[]},
    {'id': 'host-b', 'name': 'DB Beta', 'address': '192.0.2.20', 'port': 22, 'protocol': 'ssh', 'user': 'ops', 'group': 'g-prod', 'tags': <String>[]},
  ];
  final executed = <String>[];

  @override
  Future<List<Map<String, Object?>>> listHosts(Set<String> allowedHostIds, {String? query}) async => [
        for (final h in allHosts)
          if (allowedHostIds.contains(h['id'])) h,
      ];

  @override
  Future<Map<String, Object?>> runCommand(String hostId, String command) async {
    executed.add('$hostId:$command');
    return {'output': 'ok:$hostId', 'exitCode': 0};
  }

  @override
  Future<List<Map<String, Object?>>> listSessions(Set<String> allowedHostIds) async => const [];

  @override
  Future<String?> hostIdForSession(String sessionId) async => null;

  @override
  Future<String> readTerminal(String sessionId, {required int lines}) async => '';

  @override
  Future<void> writeSftp(String hostId, String remotePath, String content) async {}

  @override
  Future<void> managePortForward(String hostId, Map<String, Object?> spec) async {}

  @override
  Future<void> writeHost(String hostId, Map<String, Object?> patch) async {}

  @override
  Future<Map<String, Object?>> manageKey(String hostId, Map<String, Object?> action) async => const {};

  @override
  Future<Map<String, Object?>> fetchHttps(
    Uri uri, {
    String method = 'GET',
    Map<String, String>? headers,
    String? body,
    List<InternetAddress> vettedAddresses = const [],
    Future<({Uri uri, List<InternetAddress> addresses})> Function(Uri redirectTarget)? validateRedirect,
  }) async =>
      const {};
}

Uint8List _zipMap(Map<String, String> files) {
  final archive = Archive();
  for (final e in files.entries) {
    final bytes = utf8.encode(e.value);
    archive.addFile(ArchiveFile(e.key, bytes.length, bytes));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Future<Uint8List> _signedPluginZip({
  required String id,
  required String name,
  required List<Map<String, String>> permissions,
  required String entryJs,
  required SimpleKeyPair rootKey,
  required SimpleKeyPair pubKey,
  required SimpleKeyPair mktKey,
  List<String> domains = const [],
}) {
  final manifest = jsonEncode({
    'id': id,
    'name': name,
    'version': '1.0.0',
    'apiVersion': 2,
    'entry': 'main.js',
    'description': 'Host scope test plugin.',
    'author': 'Test Publisher',
    'permissions': permissions,
    if (domains.isNotEmpty) 'domains': domains,
  });
  return buildSignedPluginZip(
    files: {
      'manifest.json': Uint8List.fromList(utf8.encode(manifest)),
      'main.js': Uint8List.fromList(utf8.encode(entryJs)),
    },
    pluginId: id,
    publisherId: 'pub-scope-test',
    version: '1.0.0',
    reviewTier: PluginTrustTier.verified,
    rootKeyPair: rootKey,
    publisherKeyPair: pubKey,
    publisherKeyId: 'pub-scope-1',
    marketplaceKeyPair: mktKey,
    marketplaceKeyId: 'mkt-scope-1',
  );
}

void main() {
  late SimpleKeyPair rootKey;
  late SimplePublicKey rootPub;
  late SimpleKeyPair pubKey;
  late SimpleKeyPair mktKey;

  setUpAll(() async {
    final ed = Ed25519();
    rootKey = await ed.newKeyPair();
    rootPub = await rootKey.extractPublicKey();
    pubKey = await ed.newKeyPair();
    mktKey = await ed.newKeyPair();
  });

  test('pluginDeclaresHostScopedPermission matches the 7 host-scoped permissions and excludes network-only/Tier-0', () {
    expect(pluginDeclaresHostScopedPermission(const {}), isFalse);
    expect(pluginDeclaresHostScopedPermission(const {PluginPermission.network}), isFalse);

    const hostScoped = [
      PluginPermission.hostsRead,
      PluginPermission.hostsWrite,
      PluginPermission.commandsRun,
      PluginPermission.terminalRead,
      PluginPermission.sftpWrite,
      PluginPermission.portsManage,
      PluginPermission.keysManage,
    ];
    for (final perm in hostScoped) {
      expect(pluginDeclaresHostScopedPermission({perm}), isTrue, reason: '${perm.id} should be host-scoped');
    }
  });

  test('resolvePluginHostScope resolves groups to personal host IDs and refuses team-space hosts', () {
    const catalog = PluginHostScopeCatalog(
      hosts: [
        PluginScopeHost(id: 'h1', label: 'Prod Web', address: '192.0.2.1:22', groupId: 'g-prod'),
        PluginScopeHost(id: 'h2', label: 'Prod DB', address: '192.0.2.2:22', groupId: 'g-prod'),
        PluginScopeHost(id: 'h3', label: 'Bastion', address: '198.51.100.5:22'),
        PluginScopeHost(
          id: 'team-h1',
          label: 'Team Shared',
          address: '203.0.113.9:22',
          groupId: 'g-prod',
          isTeamSpace: true,
        ),
      ],
      groups: [
        PluginScopeGroup(id: 'g-prod', name: 'Production'),
      ],
    );

    expect(catalog.personalHosts.map((h) => h.id), ['h1', 'h2', 'h3']);
    expect(hostIdsInGroup('g-prod', catalog), {'h1', 'h2'});
    expect(
      resolvePluginHostScope(
        selectedHostIds: const ['h3', 'team-h1', 'unknown-team-id'],
        selectedGroupIds: const ['g-prod'],
        catalog: catalog,
      ),
      {'h1', 'h2', 'h3'},
    );
  });

  test('empty scope refuses host-scoped calls; setting scope allows only that host and bumps authRevision', () async {
    final backend = _ScopedTestBackend();
    final runtime = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
      kvStore: PluginKvStore(),
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: true,
        onOsAuth: (_, _) async => true,
        onPersonalLocalConfirm: (_, _) async => true,
      ),
      approver: _AllowAllApprover(),
      backend: backend,
    );

    const js = '''
async function runCheck() {
  const hosts = await zest.hosts.list();
  let runA = 'ok';
  try { await zest.commands.run('host-a', 'uptime'); } catch (e) { runA = 'refused:' + e.message; }
  let runB = 'ok';
  try { await zest.commands.run('host-b', 'uptime'); } catch (e) { runB = 'refused:' + e.message; }
  await zest.storage.set('result', JSON.stringify({ ids: hosts.map(h => h.id), runA, runB }));
}
await runCheck();
''';

    final zip = await _signedPluginZip(
      id: 'org.example.scope-check',
      name: 'Scope Check',
      permissions: const [
        {'name': 'hosts.read', 'reason': 'List hosts chosen by the user for status checks.'},
        {'name': 'commands.run', 'reason': 'Run uptime on hosts chosen by the user.'},
      ],
      entryJs: js,
      rootKey: rootKey,
      pubKey: pubKey,
      mktKey: mktKey,
    );

    final installed = await runtime.install(zip);
    expect(installed.grantedHostIds, isEmpty);
    expect((await runtime.grantPermission(installed.manifest.id, PluginPermission.hostsRead)).approved, isTrue);
    expect((await runtime.grantPermission(installed.manifest.id, PluginPermission.commandsRun)).approved, isTrue);

    // 1. Scope empty -> hosts.list returns [] and both host-a / host-b are refused.
    final emptyRun = await runtime.runPlugin(installed.manifest.id);
    expect(emptyRun.status, ScriptRunStatus.ok, reason: '${emptyRun.error}');
    final emptyResult = jsonDecode(runtime.kvStore.get(installed.lineage, 'result')!) as Map<String, Object?>;
    expect(emptyResult['ids'], isEmpty);
    expect(emptyResult['runA'], startsWith('refused:'));
    expect(emptyResult['runB'], startsWith('refused:'));
    expect(backend.executed, isEmpty);

    // 2. Scope set to host-a only -> authRevision bumps; host-a allowed, host-b still refused.
    final revBefore = installed.authRevision;
    runtime.setHostScope(installed.manifest.id, {'host-a'});
    expect(installed.authRevision, greaterThan(revBefore));

    final scopedRun = await runtime.runPlugin(installed.manifest.id);
    expect(scopedRun.status, ScriptRunStatus.ok, reason: '${scopedRun.error}');
    final scopedResult = jsonDecode(runtime.kvStore.get(installed.lineage, 'result')!) as Map<String, Object?>;
    expect(scopedResult['ids'], ['host-a']);
    expect(scopedResult['runA'], 'ok');
    expect(scopedResult['runB'], startsWith('refused:'));
    expect(backend.executed, ['host-a:uptime']);
  });

  test('grantedHostIds survives cold restart for both signed and sideloaded plugins', () async {
    final tmpDir = await Directory.systemTemp.createTemp('zest_host_scope_restart_');
    final registryFile = File('${tmpDir.path}${Platform.pathSeparator}installed_plugins.json');
    final macKey = SecretKey(List<int>.generate(32, (i) => i + 7));
    Future<SecretKey> keyLoader() async => macKey;

    PluginRuntimeManager makeManager(_ScopedTestBackend backend) => PluginRuntimeManager(
          verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
          blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
          kvStore: PluginKvStore(),
          registryFile: registryFile,
          consentMacKeyLoader: keyLoader,
          stepUp: StandardStepUpAuthenticator(
            hasOsOrAppLockAuth: true,
            onOsAuth: (_, _) async => true,
            onPersonalLocalConfirm: (_, _) async => true,
          ),
          approver: _AllowAllApprover(),
          backend: backend,
        );

    final backend1 = _ScopedTestBackend();
    final rt1 = makeManager(backend1);
    addTearDown(() async {
      await rt1.flushRegistry();
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    const js = '''
const hosts = await zest.hosts.list();
await zest.storage.set('seen', JSON.stringify(hosts.map(h => h.id)));
''';

    final signedZip = await _signedPluginZip(
      id: 'org.example.persist-signed',
      name: 'Persist Signed',
      permissions: const [
        {'name': 'hosts.read', 'reason': 'Read allowed hosts across app restarts.'},
      ],
      entryJs: js,
      rootKey: rootKey,
      pubKey: pubKey,
      mktKey: mktKey,
    );
    final sideloadZip = _zipMap({
      'manifest.json': jsonEncode({
        'id': 'org.example.persist-sideload',
        'name': 'Persist Sideload',
        'version': '1.0.0',
        'apiVersion': 2,
        'entry': 'main.js',
        'description': 'Sideloaded host scope persistence check.',
        'author': 'Local Dev',
        'permissions': [
          {'name': 'hosts.read', 'reason': 'Read allowed hosts across restarts for local plugin.'},
        ],
      }),
      'main.js': js,
    });

    await rt1.install(signedZip);
    await rt1.install(sideloadZip, allowSideload: true);
    expect((await rt1.grantPermission('org.example.persist-signed', PluginPermission.hostsRead)).approved, isTrue);
    expect((await rt1.grantPermission('org.example.persist-sideload', PluginPermission.hostsRead)).approved, isTrue);
    rt1.setHostScope('org.example.persist-signed', {'host-a'});
    rt1.setHostScope('org.example.persist-sideload', {'host-b'});
    await rt1.flushRegistry();

    // Cold restart with a fresh PluginRuntimeManager reading the persisted registry.
    final backend2 = _ScopedTestBackend();
    final rt2 = makeManager(backend2);
    await rt2.initializeFromDisk();
    expect(rt2.consentUnverified, isFalse);

    final reloadedSigned = rt2.getPlugin('org.example.persist-signed');
    final reloadedSideload = rt2.getPlugin('org.example.persist-sideload');
    expect(reloadedSigned, isNotNull);
    expect(reloadedSideload, isNotNull);
    expect(reloadedSigned!.enabled, isTrue);
    expect(reloadedSideload!.enabled, isTrue);
    expect(reloadedSigned.grantedHostIds, {'host-a'});
    expect(reloadedSideload.grantedHostIds, {'host-b'});

    expect((await rt2.runPlugin('org.example.persist-signed')).status, ScriptRunStatus.ok);
    expect((await rt2.runPlugin('org.example.persist-sideload')).status, ScriptRunStatus.ok);
    expect(jsonDecode(rt2.kvStore.get(reloadedSigned.lineage, 'seen')!), ['host-a']);
    expect(jsonDecode(rt2.kvStore.get(reloadedSideload.lineage, 'seen')!), ['host-b']);
  });

  testWidgets('PluginsPage host scope picker works on desktop and phone layouts, resolves groups, and excludes team hosts',
      (tester) async {
    Future<void> exerciseViewport(Size size, double textScale) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final backend = _ScopedTestBackend();
      final runtime = PluginRuntimeManager(
        verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
        blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
        kvStore: PluginKvStore(),
        stepUp: StandardStepUpAuthenticator(
          hasOsOrAppLockAuth: true,
          onOsAuth: (_, _) async => true,
          onPersonalLocalConfirm: (_, _) async => true,
        ),
        approver: _AllowAllApprover(),
        backend: backend,
      );

      final scopedZip = await _signedPluginZip(
        id: 'org.example.ui-scoped',
        name: 'Audit Tool',
        permissions: const [
          {'name': 'hosts.read', 'reason': 'Audit SSH settings on selected hosts.'},
        ],
        entryJs: 'function onEvent() { return {}; }',
        rootKey: rootKey,
        pubKey: pubKey,
        mktKey: mktKey,
      );
      final nonScopedZip = await _signedPluginZip(
        id: 'org.example.ui-webhook',
        name: 'Status Webhook',
        permissions: const [
          {'name': 'network', 'reason': 'Post status summaries to a declared webhook endpoint.'},
        ],
        domains: const ['status.example.com'],
        entryJs: 'function onEvent() { return {}; }',
        rootKey: rootKey,
        pubKey: pubKey,
        mktKey: mktKey,
      );
      await runtime.install(scopedZip);
      await runtime.install(nonScopedZip);

      const catalog = PluginHostScopeCatalog(
        hosts: [
          PluginScopeHost(id: 'host-a', label: 'Web Alpha', address: '192.0.2.10:22', groupId: 'g-prod'),
          PluginScopeHost(id: 'host-b', label: 'DB Beta', address: '192.0.2.20:22', groupId: 'g-prod'),
          PluginScopeHost(id: 'host-c', label: 'Standalone Jump', address: '198.51.100.30:22'),
          PluginScopeHost(
            id: 'team-host',
            label: 'Shared Team Box',
            address: '203.0.113.40:22',
            groupId: 'g-prod',
            isTeamSpace: true,
          ),
        ],
        groups: [
          PluginScopeGroup(id: 'g-prod', name: 'Production'),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: PluginsPage(
              runtime: runtime,
              loadPersonalHostCatalog: () async => catalog,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Host-scoped plugin shows host access row; network-only plugin does not.
      expect(find.byKey(const ValueKey('plugin-host-scope-org.example.ui-scoped')), findsOneWidget);
      expect(find.byKey(const ValueKey('plugin-host-scope-org.example.ui-webhook')), findsNothing);
      expect(find.text('No hosts allowed'), findsOneWidget);

      final beforeRev = runtime.getPlugin('org.example.ui-scoped')!.authRevision;

      // Open picker -> personal-only notice shown, team host excluded.
      await tester.tap(find.byKey(const ValueKey('plugin-host-scope-btn-org.example.ui-scoped')));
      await tester.pumpAndSettle();

      expect(find.text('Hosts for Audit Tool'), findsOneWidget);
      expect(find.textContaining('personal space'), findsOneWidget);
      expect(find.text('Production'), findsOneWidget);
      expect(find.text('Web Alpha'), findsOneWidget);
      expect(find.text('Shared Team Box'), findsNothing);

      // Selecting the group selects both personal hosts in Production.
      await tester.tap(find.byKey(const ValueKey('host-scope-group-g-prod')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('host-scope-save')));
      await tester.pumpAndSettle();

      final updated = runtime.getPlugin('org.example.ui-scoped')!;
      expect(updated.grantedHostIds, {'host-a', 'host-b'});
      expect(updated.authRevision, greaterThan(beforeRev));
      expect(find.text('2 hosts allowed'), findsOneWidget);

      // Re-open picker and clear all back to empty.
      await tester.tap(find.byKey(const ValueKey('plugin-host-scope-btn-org.example.ui-scoped')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('host-scope-clear')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('host-scope-save')));
      await tester.pumpAndSettle();

      expect(runtime.getPlugin('org.example.ui-scoped')!.grantedHostIds, isEmpty);
      expect(find.text('No hosts allowed'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    // Desktop layout
    await exerciseViewport(const Size(1280, 800), 1.0);
    // Phone layout at 1.5x text scale
    await exerciseViewport(const Size(390, 844), 1.5);
  });
}
