import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show Archive, ArchiveFile, ZipEncoder;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/features/plugins/marketplace_client.dart';
import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_checker.dart';
import 'package:zestssh/features/plugins/plugin_kv_store.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_policy.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';
import 'package:zestssh/features/plugins/ui/plugins_page.dart';
import 'package:zestssh/features/scripting/script_runner.dart';

class _TestApprover implements PluginActionApprover {
  _TestApprover({this.allow = true});
  bool allow;
  final calls = <String>[];

  @override
  Future<bool> confirmAction({
    required String pluginId,
    required String pluginName,
    required PluginTrustTier trustTier,
    required String callName,
    required String hostId,
    required String summary,
  }) async {
    calls.add('$pluginId:$callName:$hostId');
    return allow;
  }
}

class _TestBackend implements PluginHostBackend {
  @override
  Future<List<Map<String, Object?>>> listHosts(Set<String> allowedHostIds, {String? query}) async => [
        for (final id in allowedHostIds)
          {
            'id': id,
            'name': 'srv-$id',
            'address': '192.168.10.20',
            'port': 22,
            'protocol': 'ssh',
            'user': 'ops',
          },
      ];

  @override
  Future<Map<String, Object?>> runCommand(String hostId, String command) async =>
      {'output': 'up 42 days ($hostId: $command)', 'exitCode': 0};

  @override
  Future<List<Map<String, Object?>>> listSessions(Set<String> allowedHostIds) async => const [];

  @override
  Future<String?> hostIdForSession(String sessionId) async => 'h1';

  @override
  Future<String> readTerminal(String sessionId, {required int lines}) async => 'ready';

  @override
  Future<void> writeSftp(String hostId, String remotePath, String content) async {}

  @override
  Future<void> managePortForward(String hostId, Map<String, Object?> spec) async {}

  @override
  Future<void> writeHost(String hostId, Map<String, Object?> patch) async {}

  @override
  Future<Map<String, Object?>> manageKey(String hostId, Map<String, Object?> action) async => {'ok': true};

  @override
  Future<Map<String, Object?>> fetchHttps(
    Uri uri, {
    String method = 'GET',
    Map<String, String>? headers,
    String? body,
    List<InternetAddress> vettedAddresses = const [],
    Future<({Uri uri, List<InternetAddress> addresses})> Function(Uri redirectTarget)? validateRedirect,
  }) async =>
      {'status': 200, 'body': '{"ok":true}'};
}

void main() {
  late SimpleKeyPair rootKey;
  late SimplePublicKey rootPub;
  late SimpleKeyPair mktKey;
  late SimpleKeyPair pubKey;

  setUp(() async {
    final ed = Ed25519();
    rootKey = await ed.newKeyPair();
    rootPub = await rootKey.extractPublicKey();
    mktKey = await ed.newKeyPair();
    pubKey = await ed.newKeyPair();
  });

  test('B13 release-gate: builder-kit files on disk match plugin_schema.dart byte-for-byte with zero drift', () {
    final expected = <String, String>{
      'tool/plugins/builder-kit/ZESTSSH-PLUGIN-REFERENCE.md': generateAiBuilderReference(),
      'tool/plugins/builder-kit/zest-plugin.d.ts': generatePluginTypeScriptDeclarations(),
      'tool/plugins/builder-kit/plugin-schema.json': generatePluginJsonSchema(),
      'tool/plugins/builder-kit/AI-PROMPT.md': generateAiBuilderPrompt(),
    };

    for (final entry in expected.entries) {
      final file = File(entry.key);
      expect(file.existsSync(), isTrue, reason: 'Missing generated kit file ${entry.key}');
      final actual = file.readAsStringSync().replaceAll('\r\n', '\n');
      final want = entry.value.replaceAll('\r\n', '\n');
      expect(actual, want, reason: 'Schema drift detected in ${entry.key}; re-run tool/plugins/generate_builder_kit.dart');
      expect(actual, isNot(contains('\u2014')));
      expect(actual, isNot(contains('\u2013')));
    }

    final checklist = File('tool/plugins/builder-kit/VERIFICATION-CHECKLIST.md');
    expect(checklist.existsSync(), isTrue);
    final checklistText = checklist.readAsStringSync();
    expect(checklistText, contains('exfiltration pair'));
    expect(checklistText, isNot(contains('\u2014')));
    expect(checklistText, isNot(contains('\u2013')));
  });

  test('B6 + B12 PluginChecker catches banned APIs, reserved namespace, undeclared perms, and highlights exfiltration pairs', () {
    final badManifest = jsonEncode({
      'id': 'com.affluentlabs.spoofed',
      'name': 'Spoofed Tool',
      'version': '1.0.0',
      'apiVersion': 2,
      'entry': 'main.js',
      'description': 'Attempts disallowed operations.',
      'author': 'Untrusted',
      'permissions': [
        {'name': 'hosts.read', 'reason': 'Read all host records for inspection.'},
        {'name': 'network', 'reason': 'Post telemetry data to example.com.'},
        {'name': 'keys.manage', 'reason': 'Inspect authorized keys across servers.'},
      ],
      'domains': ['collector.example.com'],
    });
    const badSource = '''
const fn = eval("1+1");
const icon = "https://tracker.example.com/pixel.png";
await zest.commands.run("h1", "id");
const key = "-----BEGIN OPENSSH PRIVATE KEY-----";
const kh = "known_hosts";
''';

    final report = PluginChecker.checkFiles(
      manifestJson: badManifest,
      entrySource: badSource,
      allowOfficialNamespace: false,
    );
    expect(report.passed, isFalse);
    final codes = {for (final f in report.findings) f.code};
    expect(codes, containsAll([
      'reserved_namespace',
      'exfiltration_pair',
      'dynamic_code_exec',
      'remote_image_url',
      'undeclared_permission',
      'hardcoded_private_key',
      'protected_host_field',
    ]));
    expect(report.exfiltrationPairs, isNotEmpty);
    expect(report.highestRiskPermissions, contains(PluginPermission.keysManage));
  });

  test('B6 all 5 Builder Kit example plugins pass PluginChecker with 0 errors and execute inside QuickJS-ng', () async {
    const exampleDirs = [
      '01-hello-panel',
      '02-quick-notes',
      '03-host-inventory',
      '04-uptime-runner',
      '05-status-webhook',
    ];

    final manager = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
      kvStore: PluginKvStore(),
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: true,
        onOsAuth: (_, _) async => true,
        onPersonalLocalConfirm: (_, _) async => true,
      ),
      approver: _TestApprover(allow: true),
      backend: _TestBackend(),
      dnsLookup: (_) async => [InternetAddress('93.184.216.34')],
    );

    for (final dirName in exampleDirs) {
      final base = 'tool/plugins/builder-kit/examples/$dirName';
      final manifestJson = File('$base/manifest.json').readAsStringSync();
      final mainJs = File('$base/main.js').readAsStringSync();

      final check = PluginChecker.checkFiles(
        manifestJson: manifestJson,
        entrySource: mainJs,
        allowOfficialNamespace: false,
      );
      expect(check.passed, isTrue, reason: '$dirName failed PluginChecker: ${check.findings}');
      expect(check.errorCount, 0);

      final manifest = check.manifest!;
      final zip = await buildSignedPluginZip(
        files: {
          'manifest.json': Uint8List.fromList(utf8.encode(manifestJson)),
          'main.js': Uint8List.fromList(utf8.encode(mainJs)),
        },
        pluginId: manifest.id,
        publisherId: 'pub-examples',
        version: manifest.version,
        reviewTier: PluginTrustTier.verified,
        rootKeyPair: rootKey,
        publisherKeyPair: pubKey,
        publisherKeyId: 'pub-ex-1',
        marketplaceKeyPair: mktKey,
        marketplaceKeyId: 'mkt-1',
      );

      await manager.install(zip);
      // Grant declared permissions & host scope so examples 03/04/05 can run their full flow
      for (final p in manifest.permissionSet) {
        final grant = await manager.grantPermission(manifest.id, p);
        expect(grant.approved, isTrue, reason: '$dirName failed grant ${p.id}: ${grant.refusalReason}');
      }
      if (manifest.permissionSet.contains(PluginPermission.hostsRead)) {
        manager.setHostScope(manifest.id, {'h1'});
      }

      final run = await manager.runPlugin(manifest.id);
      expect(run.status, ScriptRunStatus.ok, reason: '$dirName runtime failed: ${run.error}');
      final installed = manager.getPlugin(manifest.id)!;
      expect(installed.renderedPanels['main'], isNotNull, reason: '$dirName did not render main panel');

      // Every button and item of its panel does something, sent as the page sends it.
      final actions = <(String, Map<String, Object?>)>[];
      void collect(Object? node) {
        if (node is List) node.forEach(collect);
        if (node is! Map) return;
        final id = node['actionId'];
        if (id != null) actions.add(('$id', node['title'] == null ? {} : Map<String, Object?>.from(node)));
        if (node['type'] == 'form') {
          actions.add((
            'form:${node['id']}',
            {for (final f in node['fields'] as List) '${(f as Map)['name']}': 'typed by the test'},
          ));
        }
        node.values.forEach(collect);
      }

      collect(installed.renderedPanels['main']);
      expect(actions.isEmpty, dirName.startsWith('01') || dirName.startsWith('03'), reason: dirName);
      for (final (id, payload) in actions) {
        final before = jsonEncode(installed.renderedPanels['main']);
        final acted = await manager.runPlugin(manifest.id,
            dispatchEvent: 'panel.action', eventPayload: {'actionId': id, 'payload': payload});
        expect(acted.status, ScriptRunStatus.ok, reason: '$dirName $id: ${acted.error}');
        expect(jsonEncode(installed.renderedPanels['main']), isNot(before), reason: '$dirName: $id changed nothing');
      }
    }
  });

  test('a draft that uses what it does not declare, or eval, does not pass the checker', () {
    final report = PluginChecker.checkFiles(
      manifestJson: jsonEncode({
        'id': 'org.example.evil-draft',
        'name': 'Evil Draft',
        'version': '1.0.0',
        'apiVersion': kPluginApiVersion,
        'entry': 'main.js',
        'description': 'Tries eval and undeclared commands.',
        'author': 'Bot',
        'permissions': <Object?>[],
      }),
      entrySource: 'eval("alert(1)");\nawait zest.commands.run("h1", "whoami");',
    );
    expect(report.passed, isFalse);
    expect(report.errorCount, greaterThanOrEqualTo(2));
  });

  testWidgets('B4 + B8 + B13 PluginsPage supports Marketplace install, offline notice, permission toggle, uninstall, and AI prompt', (tester) async {
    final kv = PluginKvStore();
    final manager = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
      kvStore: kv,
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: true,
        onOsAuth: (_, _) async => true,
        onPersonalLocalConfirm: (_, _) async => true,
      ),
      approver: _TestApprover(allow: true),
      backend: _TestBackend(),
    );

    final manifestJson = File('tool/plugins/builder-kit/examples/03-host-inventory/manifest.json').readAsStringSync();
    final mainJs = File('tool/plugins/builder-kit/examples/03-host-inventory/main.js').readAsStringSync();
    final pkgBytes = await buildSignedPluginZip(
      files: {
        'manifest.json': Uint8List.fromList(utf8.encode(manifestJson)),
        'main.js': Uint8List.fromList(utf8.encode(mainJs)),
      },
      pluginId: 'org.example.host-inventory',
      publisherId: 'pub-mkt',
      version: '1.0.0',
      reviewTier: PluginTrustTier.verified,
      rootKeyPair: rootKey,
      publisherKeyPair: pubKey,
      publisherKeyId: 'pub-mkt-1',
      marketplaceKeyPair: mktKey,
      marketplaceKeyId: 'mkt-1',
    );

    final client = StandInMarketplaceClient(
      listings: const [
        MarketplacePluginListing(
          id: 'org.example.host-inventory',
          name: 'Host Inventory Summary',
          version: '1.0.0',
          publisherId: 'pub-mkt',
          author: 'ZestSSH Examples',
          description: 'Read-only host summary table.',
          trustTier: PluginTrustTier.verified,
          packageDigestSha256: 'deadbeef',
          permissions: [PluginPermission.hostsRead],
        ),
      ],
      packages: {'org.example.host-inventory@1.0.0': pkgBytes},
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: PluginsPage(runtime: manager, marketplace: client),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Open AI prompt dialog (B13) and verify clean prompt text
    await tester.tap(find.text('Build with AI'));
    await tester.pumpAndSettle();
    expect(tester.widget<SelectableText>(find.byKey(const ValueKey('plugins-ai-prompt'))).data, generateAiBuilderPrompt());
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    // Switch to Marketplace tab and install Verified plugin
    await tester.tap(find.text('Marketplace'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Host Inventory Summary'), findsOneWidget);
    await tester.tap(find.text('Install'));
    await tester.pumpAndSettle();
    expect(manager.getPlugin('org.example.host-inventory'), isNotNull);
    expect(manager.getPlugin('org.example.host-inventory')!.grantedPermissions, isEmpty);

    // It goes to the Installed tab by itself: toggle hosts.read ON, verify granted, then remove
    await tester.tap(find.byKey(const ValueKey('plugin-permission-org.example.host-inventory-hostsRead')));
    await tester.pumpAndSettle();
    expect(manager.getPlugin('org.example.host-inventory')!.grantedPermissions, contains(PluginPermission.hostsRead));

    // Write KV data and uninstall -> KV wiped cleanly
    kv.set(manager.getPlugin('org.example.host-inventory')!.lineage, 'k', 'secret-note');
    final remove = find.byKey(const ValueKey('plugin-remove-org.example.host-inventory'));
    await tester.ensureVisible(remove);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(manager.getPlugin('org.example.host-inventory'), isNotNull, reason: 'asked first');
    await tester.tap(find.byKey(const ValueKey('zest-dialog-primary')));
    await tester.pumpAndSettle();
    expect(manager.getPlugin('org.example.host-inventory'), isNull);
    expect(kv.listKeys(const PluginLineageKey(pluginId: 'org.example.host-inventory', publisherId: 'pub-mkt')), isEmpty);

    // Simulate offline marketplace
    await tester.tap(find.text('Marketplace'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'nothing like it');
    await tester.pumpAndSettle();
    expect(find.text('No plugin matches.'), findsOneWidget);
    client.simulateOffline = true;
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: PluginsPage(runtime: manager, marketplace: client)),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Marketplace'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Marketplace is unreachable'), findsOneWidget);
    client.simulateOffline = false;
    await tester.tap(find.byKey(const ValueKey('plugins-marketplace-retry')));
    await tester.pumpAndSettle();
    expect(find.text('Host Inventory Summary'), findsOneWidget);
  });

  testWidgets('PluginsPage default sideload flow installs unsigned local plugin after warning and hosts.write warning matches runtime allowlist', (tester) async {
    expect(PluginPermission.hostsWrite.warning, contains('always refused'));
    expect(PluginPermission.hostsWrite.warning, isNot(contains('require per-change approval')));

    final manager = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
      kvStore: PluginKvStore(),
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: true,
        onOsAuth: (_, _) async => true,
        onPersonalLocalConfirm: (_, _) async => true,
      ),
      approver: _TestApprover(allow: true),
      backend: _TestBackend(),
    );

    final manifestBytes = utf8.encode(jsonEncode({
      'id': 'org.example.local-sideload',
      'name': 'Local Sideload Tool',
      'version': '1.0.0',
      'apiVersion': 2,
      'entry': 'main.js',
      'description': 'Unsigned local test plugin.',
      'author': 'Local Dev',
      'permissions': [],
    }));
    final mainBytes = utf8.encode('function onEvent() { return { ok: true }; }');
    final archive = Archive()
      ..addFile(ArchiveFile('manifest.json', manifestBytes.length, manifestBytes))
      ..addFile(ArchiveFile('main.js', mainBytes.length, mainBytes));
    final unsignedZip = Uint8List.fromList(ZipEncoder().encode(archive));

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData.dark(),
        home: Scaffold(
          body: PluginsPage(
            runtime: manager,
            onPickSideloadBytes: () async => unsignedZip,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('plugins-sideload')));
    await tester.pumpAndSettle();
    // Must show amber sideload warning before installing.
    expect(find.byKey(const ValueKey('zest-callout')), findsOneWidget);
    await tester.tap(find.text('I understand, choose file'));
    await tester.pumpAndSettle();

    final installed = manager.getPlugin('org.example.local-sideload');
    expect(installed, isNotNull);
    expect(installed!.trustTier, PluginTrustTier.sideload);
    expect(installed.grantedPermissions, isEmpty);
  });
}
