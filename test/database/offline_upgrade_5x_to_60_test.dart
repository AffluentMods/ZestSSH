import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/networks/engine/route_depends_on_network.dart';
import 'package:zestssh/features/plugins/marketplace_client.dart';
import 'package:zestssh/features/plugins/official/ssh_access_auditor.dart';
import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_kv_store.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_policy.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';
import 'package:zestssh/features/scripting/crt_layer.dart';
import 'package:zestssh/features/scripting/crt_script_host.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/scripting/vbscript_converter_service.dart';

import '../features/scripting/fake_network_device.dart';
import '../features/scripting/script_test_support.dart';

class _OfflineApprover implements PluginActionApprover {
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

class _OfflinePluginBackend implements PluginHostBackend {
  _OfflinePluginBackend(this.db);
  final AppDatabase db;

  @override
  Future<List<Map<String, Object?>>> listHosts(Set<String> allowedHostIds, {String? query}) async {
    final all = await db.connectionsDao.getAll();
    return [
      for (final c in all)
        if (allowedHostIds.contains(c.id))
          {'id': c.id, 'name': c.label, 'address': c.host, 'port': c.port, 'protocol': c.protocol, 'user': c.username ?? ''},
    ];
  }

  @override
  Future<Map<String, Object?>> runCommand(String hostId, String command) async =>
      {'output': 'PermitRootLogin no\nPasswordAuthentication no\n', 'exitCode': 0};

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
      throw const SocketException('Simulated offline network');
}

/// D9 release blocker gate:
/// Creates a genuine 5.x (schema v66) SQLite database on disk (missing 5.4+ columns
/// `networks_allow_only` and `match_all`), upgrades it offline to 6.0 through real Drift
/// `onUpgrade` migrations with marketplace and backend unreachable, and verifies:
///   1. Real v66 -> v68 schema migration preserves saved 5.x SSH + Serial-over-SSH hosts and
///      keeps `'serial'` network-routed while `'local_serial'` bypasses network routing.
///   2. An installed 6.0 plugin (Official SSH Access Auditor) with HMAC-authenticated consent
///      persists and runs end-to-end offline across restart, while tampered consent fails closed.
///   3. An imported script (converted from SecureCRT VBScript + Python 3) runs offline.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('D9 offline 5.x -> 6.0 upgrade gate: genuine v66 migration, saved hosts, persisted plugin, and imported script work offline', () async {
    final tmpDir = Directory.systemTemp.createTempSync('zest_d9_offline_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    final dbFile = File('${tmpDir.path}${Platform.pathSeparator}zest_5x.sqlite');

    // Step 0: Create a real 5.x schema v66 SQLite fixture on disk containing:
    // - a saved 5.x SSH host (`host-5x-1`),
    // - a saved 5.x Serial-over-SSH (`protocol='serial'`) host (`host-5x-serial-ssh`) with a
    //   network skip rule (`net-office`), and
    // - a saved 5.x script.
    final now = DateTime.utc(2026, 12, 16, 12);
    final seedDb = AppDatabase.forTesting(NativeDatabase(dbFile), skipMigrationBackup: true);
    await seedDb.connectionsDao.insertConnection(
      ConnectionsCompanion.insert(
        id: 'host-5x-1',
        label: 'core-router-01',
        host: '192.168.10.10',
        createdAt: now,
        updatedAt: now,
      ),
    );
    await seedDb.connectionsDao.insertConnection(
      ConnectionsCompanion.insert(
        id: 'host-5x-serial-ssh',
        label: 'console-server-01',
        host: '192.168.10.11',
        protocol: const Value('serial'),
        createdAt: now,
        updatedAt: now,
      ),
    );
    await seedDb.customStatement(
      'INSERT INTO networks (id, name, color_index, icon_code_point, triggers_json, is_fallback, sort_order, created_at, updated_at) '
      "VALUES ('net-office', 'Office', 0, 57344, '[]', 0, 0, 0, 0)",
    );
    await seedDb.customStatement(
      'INSERT INTO host_network_overrides (id, connection_id, network_id, skip_host, created_at, updated_at) '
      "VALUES ('ovr-5x-1', 'host-5x-serial-ssh', 'net-office', 1, 0, 0)",
    );
    await seedDb.scriptsDao.insertScript(
      ScriptsCompanion.insert(
        id: 'script-5x-1',
        name: 'Router version check',
        source: 'const x = 2 + 2; x;',
        createdAt: now,
        updatedAt: now,
      ),
    );
    await seedDb.close();

    // Reopen raw SQLite to downgrade the fixture on disk to genuine schema v66 (pre-5.4/6.0).
    var downgraded = false;
    final db60 = AppDatabase.forTesting(
      NativeDatabase(
        dbFile,
        setup: (raw) {
          if (downgraded) return;
          downgraded = true;
          raw.execute('ALTER TABLE connections DROP COLUMN networks_allow_only');
          raw.execute('ALTER TABLE networks DROP COLUMN match_all');
          raw.execute('PRAGMA user_version = 66');
        },
      ),
      skipMigrationBackup: true,
    );
    addTearDown(db60.close);

    // Confirm marketplace is unreachable (strict offline mode).
    final offlineMarketplace = StandInMarketplaceClient(simulateOffline: true);
    final cat = await offlineMarketplace.fetchCatalog();
    expect(cat.offline, isTrue, reason: 'Marketplace must be simulated unreachable for D9');

    // ---- Verification 1: Real Drift v66 -> v68 migration ran offline and preserved hosts ----
    final userVersion = (await db60.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version');
    expect(userVersion, AppDatabase.currentSchemaVersion);

    final savedHost = await db60.connectionsDao.getById('host-5x-1');
    expect(savedHost, isNotNull);
    expect(savedHost!.label, 'core-router-01');
    expect(savedHost.host, '192.168.10.10');
    expect(savedHost.networksAllowOnly, isNull);
    expect(await routeDependsOnNetwork(db60, savedHost), isFalse);

    // Serial-over-SSH (`protocol='serial'`) MUST keep obeying its 5.x network skip rule!
    final serialOverSsh = await db60.connectionsDao.getById('host-5x-serial-ssh');
    expect(serialOverSsh, isNotNull);
    expect(serialOverSsh!.protocol, 'serial');
    expect(await routeDependsOnNetwork(db60, serialOverSsh), isTrue);

    // Local serial console (`protocol='local_serial'`) bypasses network detection.
    await db60.connectionsDao.insertConnection(
      ConnectionsCompanion.insert(
        id: 'host-60-local-serial',
        label: 'USB-COM3',
        host: 'COM3',
        protocol: const Value('local_serial'),
        createdAt: now,
        updatedAt: now,
      ),
    );
    final localSerial = (await db60.connectionsDao.getById('host-60-local-serial'))!;
    expect(await routeDependsOnNetwork(db60, localSerial), isFalse);

    // ---- Verification 2: Installed 6.0 plugin with HMAC consent runs offline across restart ----
    final ed = Ed25519();
    final rootKey = await ed.newKeyPair();
    final rootPub = await rootKey.extractPublicKey();
    final pubKey = await ed.newKeyPair();
    final mktKey = await ed.newKeyPair();

    final manifestJson = File('tool/plugins/official/ssh-access-auditor/manifest.json').readAsStringSync();
    final mainJs = File('tool/plugins/official/ssh-access-auditor/main.js').readAsStringSync();
    final officialZip = await buildSignedPluginZip(
      files: {
        'manifest.json': Uint8List.fromList(utf8.encode(manifestJson)),
        'main.js': Uint8List.fromList(utf8.encode(mainJs)),
      },
      pluginId: kSshAccessAuditorPluginId,
      publisherId: 'affluentlabs',
      version: (jsonDecode(File('tool/plugins/official/ssh-access-auditor/manifest.json').readAsStringSync()) as Map)['version'] as String,
      reviewTier: PluginTrustTier.official,
      rootKeyPair: rootKey,
      publisherKeyPair: pubKey,
      publisherKeyId: 'official-key-1',
      marketplaceKeyPair: mktKey,
      marketplaceKeyId: 'marketplace-key-1',
    );

    final registryFile = File('${tmpDir.path}${Platform.pathSeparator}installed_plugins.json');
    final kvKey = SecretKey(List<int>.generate(32, (i) => (i * 5 + 3) & 0xFF));
    Future<SecretKey> keyLoader() async => kvKey;
    final kvStore = PluginKvStore(
      backingFile: File('${tmpDir.path}${Platform.pathSeparator}plugin_kv.enc.json'),
      encryptionKeyLoader: keyLoader,
    );
    final blocklist = PluginBlocklistStore(
      pinnedRootPublicKey: rootPub,
      stateFile: File('${tmpDir.path}${Platform.pathSeparator}blocklist.json'),
    );
    final manager = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
      blocklist: blocklist,
      kvStore: kvStore,
      registryFile: registryFile,
      consentMacKeyLoader: keyLoader,
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: true,
        onOsAuth: (_, _) async => true,
        onPersonalLocalConfirm: (_, _) async => true,
      ),
      approver: _OfflineApprover(),
      backend: _OfflinePluginBackend(db60),
    );
    await manager.install(officialZip);
    await manager.grantPermission(kSshAccessAuditorPluginId, PluginPermission.hostsRead);
    await manager.grantPermission(kSshAccessAuditorPluginId, PluginPermission.commandsRun);
    manager.setHostScope(kSshAccessAuditorPluginId, {'host-5x-1'});
    await manager.flushRegistry();

    // Simulate a FULL OFFLINE RESTART: fresh PluginRuntimeManager loads authenticated plugin from disk!
    final restartedManager = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
      blocklist: PluginBlocklistStore(
        pinnedRootPublicKey: rootPub,
        stateFile: File('${tmpDir.path}${Platform.pathSeparator}blocklist.json'),
      ),
      kvStore: PluginKvStore(
        backingFile: File('${tmpDir.path}${Platform.pathSeparator}plugin_kv.enc.json'),
        encryptionKeyLoader: keyLoader,
      ),
      registryFile: registryFile,
      consentMacKeyLoader: keyLoader,
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: true,
        onOsAuth: (_, _) async => true,
        onPersonalLocalConfirm: (_, _) async => true,
      ),
      approver: _OfflineApprover(),
      backend: _OfflinePluginBackend(db60),
    );
    final restoredCount = await restartedManager.loadInstalledFromDisk();
    expect(restoredCount, 1);

    final pluginRun = await restartedManager.runPlugin(kSshAccessAuditorPluginId);
    expect(pluginRun.status, ScriptRunStatus.ok, reason: '${pluginRun.error}');
    expect((pluginRun.value as Map)['hostsComplete'], 1);

    // Tampering with installed_plugins.json consent record (adding extra host without valid MAC)
    // MUST fail closed: restore 0 risky permissions and EMPTY HostScope!
    final rawReg = jsonDecode(registryFile.readAsStringSync()) as Map<String, Object?>;
    final entries = (rawReg['plugins'] as List).cast<Map<String, Object?>>();
    entries.first['grantedHostIds'] = ['host-5x-1', 'host-5x-serial-ssh'];
    registryFile.writeAsStringSync(jsonEncode(rawReg));

    final tamperedManager = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
      blocklist: PluginBlocklistStore(
        pinnedRootPublicKey: rootPub,
        stateFile: File('${tmpDir.path}${Platform.pathSeparator}blocklist.json'),
      ),
      kvStore: PluginKvStore(
        backingFile: File('${tmpDir.path}${Platform.pathSeparator}plugin_kv.enc.json'),
        encryptionKeyLoader: keyLoader,
      ),
      registryFile: registryFile,
      consentMacKeyLoader: keyLoader,
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: true,
        onOsAuth: (_, _) async => true,
        onPersonalLocalConfirm: (_, _) async => true,
      ),
      approver: _OfflineApprover(),
      backend: _OfflinePluginBackend(db60),
    );
    expect(await tamperedManager.loadInstalledFromDisk(), 1);
    final tamperedPlugin = tamperedManager.installedPlugins.single;
    expect(tamperedPlugin.grantedPermissions, isEmpty);
    expect(tamperedPlugin.grantedHostIds, isEmpty);

    // ---- Verification 3: Imported script (VBScript-converted + Python 3) runs offline ----
    final converter = VbScriptConverterService();
    final conv = await converter.convert(
      '''
Dim n
n = 21 * 2
crt.Screen.Send "show version" & vbCr
''',
      target: VbScriptTarget.javascript,
    );
    expect(conv.ok, isTrue, reason: '${conv.errors}');

    final dev = FakeNetworkDevice(scenario: FakeDeviceScenario.normalRouter);
    await dev.connect();
    const routerInfo = ScriptHostInfo(
      id: 'host-5x-1',
      name: 'core-router-01',
      address: '192.168.10.10',
      port: 22,
      protocol: 'ssh',
      user: 'netops',
    );
    final crtHost = CrtScriptHost(
      hosts: TestHosts([routerInfo]),
      connector: TestConnector((_) async => dev),
      attachedShell: dev,
      attachedHost: routerInfo,
      onAttachedSend: (bytes) {
        dev.write(bytes);
        return true;
      },
    );
    final runner = ScriptRunner();
    final jsRun = await runner
        .start(
          conv.code,
          crtHost,
          extraPrelude: crtApiLayer(),
          extraCalls: kCrtCompatCallsByName,
          allowExtraLanguages: true,
        )
        .done;
    expect(jsRun.status, ScriptRunStatus.ok, reason: '${jsRun.error}');
    expect(dev.sentLog.join(), contains('show version'));

    const pyScript = '# zest-language: python\nprint(sum(range(1, 6)))\n';
    final pyHost = CrtScriptHost(
      hosts: TestHosts([routerInfo]),
      connector: TestConnector((_) async => dev),
      attachedShell: dev,
      attachedHost: routerInfo,
      onAttachedSend: (bytes) {
        dev.write(bytes);
        return true;
      },
    );
    final pyRun = await runner
        .start(
          pyScript,
          pyHost,
          extraPrelude: crtApiLayer(),
          extraCalls: kCrtCompatCallsByName,
          allowExtraLanguages: true,
        )
        .done;
    expect(pyRun.status, ScriptRunStatus.ok, reason: '${pyRun.error}');
    expect(pyRun.output.join(), contains('15'));
  });
}
