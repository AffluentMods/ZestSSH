import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/plugins/marketplace_client.dart';
import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_blocklist_sync.dart';
import 'package:zestssh/features/plugins/plugin_kv_store.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_policy.dart';
import 'package:zestssh/features/plugins/plugin_providers.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';
import 'package:zestssh/features/plugins/ui/plugins_page.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';

class _StubApprover implements PluginActionApprover {
  @override
  Future<bool> confirmAction({
    required String pluginId,
    required String pluginName,
    required PluginTrustTier trustTier,
    required String callName,
    required String hostId,
    required String summary,
  }) async =>
      false;
}

class _StubBackend implements PluginHostBackend {
  @override
  Future<List<Map<String, Object?>>> listHosts(Set<String> allowedHostIds, {String? query}) async => const [];

  @override
  Future<Map<String, Object?>> runCommand(String hostId, String command) async => const {};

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

class _CountingMarketplaceClient implements MarketplaceClient {
  _CountingMarketplaceClient({this.onFetchBlocklist});

  Future<String?> Function()? onFetchBlocklist;
  var blocklistFetchCount = 0;

  @override
  Future<MarketplaceCatalogResult> fetchCatalog({String query = '', PluginTrustTier? tierFilter}) async =>
      const MarketplaceCatalogResult(listings: [], offline: true);

  @override
  Future<Uint8List> downloadPackage(String pluginId, String version) async =>
      throw StateError('Not used in blocklist sync test.');

  @override
  Future<String?> fetchSignedBlocklist() async {
    blocklistFetchCount++;
    return onFetchBlocklist != null ? onFetchBlocklist!() : null;
  }
}

Future<Uint8List> _buildPluginZip({
  required String id,
  required String name,
  required String publisherId,
  required String publisherKeyId,
  required SimpleKeyPair rootKey,
  required SimpleKeyPair pubKey,
  required SimpleKeyPair mktKey,
}) {
  final manifest = jsonEncode({
    'id': id,
    'name': name,
    'version': '1.0.0',
    'apiVersion': 2,
    'entry': 'main.js',
    'description': 'Blocklist sync test plugin.',
    'author': 'Test Publisher',
    'permissions': [],
  });
  return buildSignedPluginZip(
    files: {
      'manifest.json': Uint8List.fromList(utf8.encode(manifest)),
      'main.js': Uint8List.fromList(utf8.encode('function onEvent() { return { ok: true }; }')),
    },
    pluginId: id,
    publisherId: publisherId,
    version: '1.0.0',
    reviewTier: PluginTrustTier.verified,
    rootKeyPair: rootKey,
    publisherKeyPair: pubKey,
    publisherKeyId: publisherKeyId,
    marketplaceKeyPair: mktKey,
    marketplaceKeyId: 'mkt-key-1',
  );
}

PluginRuntimeManager _makeRuntime({
  required SimplePublicKey rootPub,
  required Directory storageDir,
  DateTime Function()? clock,
}) {
  return PluginRuntimeManager(
    verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
    blocklist: PluginBlocklistStore(
      pinnedRootPublicKey: rootPub,
      stateFile: File('${storageDir.path}${Platform.pathSeparator}blocklist_state.json'),
      clock: clock,
    ),
    kvStore: PluginKvStore(),
    registryFile: File('${storageDir.path}${Platform.pathSeparator}installed_plugins.json'),
    stepUp: StandardStepUpAuthenticator(
      hasOsOrAppLockAuth: false,
      onOsAuth: (_, _) async => false,
      onPersonalLocalConfirm: (_, _) async => false,
    ),
    approver: _StubApprover(),
    backend: _StubBackend(),
  );
}

void main() {
  late SimpleKeyPair rootKey;
  late SimplePublicKey rootPub;
  late SimpleKeyPair wrongRootKey;
  late SimpleKeyPair pubKeyA;
  late SimpleKeyPair pubKeyB;
  late SimpleKeyPair mktKey;

  setUpAll(() async {
    final ed = Ed25519();
    rootKey = await ed.newKeyPair();
    rootPub = await rootKey.extractPublicKey();
    wrongRootKey = await ed.newKeyPair();
    pubKeyA = await ed.newKeyPair();
    pubKeyB = await ed.newKeyPair();
    mktKey = await ed.newKeyPair();
  });

  test('accepted newer blocklist pauses blocked plugins (by ID and revoked key) while expired list keeps applying without pausing unblocked plugins', () async {
    final tmpDir = await Directory.systemTemp.createTemp('zest_bl_sync_apply_');
    var now = DateTime.utc(2026, 12, 16, 10, 0);
    final runtime = _makeRuntime(rootPub: rootPub, storageDir: tmpDir, clock: () => now);
    addTearDown(() async {
      await runtime.flushRegistry();
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    final pluginGood = await _buildPluginZip(
      id: 'org.example.good-tool',
      name: 'Good Tool',
      publisherId: 'pub-a',
      publisherKeyId: 'pub-key-a',
      rootKey: rootKey,
      pubKey: pubKeyA,
      mktKey: mktKey,
    );
    final pluginBadId = await _buildPluginZip(
      id: 'org.example.bad-tool',
      name: 'Bad Tool',
      publisherId: 'pub-a',
      publisherKeyId: 'pub-key-a',
      rootKey: rootKey,
      pubKey: pubKeyA,
      mktKey: mktKey,
    );
    final pluginBadKey = await _buildPluginZip(
      id: 'org.example.compromised-key-tool',
      name: 'Compromised Key Tool',
      publisherId: 'pub-b',
      publisherKeyId: 'pub-key-revoked',
      rootKey: rootKey,
      pubKey: pubKeyB,
      mktKey: mktKey,
    );

    await runtime.install(pluginGood);
    await runtime.install(pluginBadId);
    await runtime.install(pluginBadKey);
    expect(runtime.getPlugin('org.example.good-tool')!.enabled, isTrue);
    expect(runtime.getPlugin('org.example.bad-tool')!.enabled, isTrue);
    expect(runtime.getPlugin('org.example.compromised-key-tool')!.enabled, isTrue);

    final listSeq2 = await signPluginBlocklist(
      seq: 2,
      issuedAtUtc: now,
      expiresAtUtc: now.add(const Duration(days: 7)),
      rootKeyPair: rootKey,
      blockedPluginIds: const {'org.example.bad-tool'},
      revokedKeyIds: const {'pub-key-revoked'},
      reasons: const {
        'org.example.bad-tool': 'Revoked due to policy violation.',
        'pub-key-revoked': 'Publisher key compromised.',
      },
    );

    final client = _CountingMarketplaceClient(onFetchBlocklist: () async => listSeq2);
    final sync = PluginBlocklistSyncService(
      runtime: runtime,
      marketplace: client,
      marketplaceConfigured: true,
      stateFile: File('${tmpDir.path}${Platform.pathSeparator}$kBlocklistSyncStateFileName'),
      clock: () => now,
    );

    final result = await sync.sync();
    expect(result.status, BlocklistSyncStatus.applied);
    expect(result.pausedPluginCount, 2);
    expect(runtime.blocklist.lastAcceptedSeq, 2);
    expect(runtime.blocklist.lastGoodAtUtc, now);

    // Blocked plugins are paused immediately and cannot be re-enabled while blocked.
    expect(runtime.getPlugin('org.example.bad-tool')!.enabled, isFalse);
    expect(runtime.getPlugin('org.example.bad-tool')!.disabledReason, contains('policy violation'));
    expect(runtime.getPlugin('org.example.compromised-key-tool')!.enabled, isFalse);
    expect(runtime.getPlugin('org.example.compromised-key-tool')!.disabledReason, contains('compromised'));
    runtime.setEnabled('org.example.bad-tool', true);
    expect(runtime.getPlugin('org.example.bad-tool')!.enabled, isFalse);

    // Unblocked plugin stays enabled even after blocklist expires (decision: do not pause on expiry).
    expect(runtime.getPlugin('org.example.good-tool')!.enabled, isTrue);
    now = now.add(const Duration(days: 30));
    expect(runtime.blocklist.isStale, isTrue);
    expect(runtime.recheckInstalledAgainstBlocklist(), 0);
    expect(runtime.getPlugin('org.example.good-tool')!.enabled, isTrue);
    expect(runtime.getPlugin('org.example.bad-tool')!.enabled, isFalse);
  });

  test('older, forged, and same-seq-different blocklists are refused leaving state unchanged', () async {
    final tmpDir = await Directory.systemTemp.createTemp('zest_bl_sync_reject_');
    var now = DateTime.utc(2026, 12, 16, 12, 0);
    final runtime = _makeRuntime(rootPub: rootPub, storageDir: tmpDir, clock: () => now);
    addTearDown(() async {
      await runtime.flushRegistry();
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });
    final zip = await _buildPluginZip(
      id: 'org.example.keep-running',
      name: 'Keep Running',
      publisherId: 'pub-a',
      publisherKeyId: 'pub-key-a',
      rootKey: rootKey,
      pubKey: pubKeyA,
      mktKey: mktKey,
    );
    await runtime.install(zip);

    String? nextPayload = await signPluginBlocklist(
      seq: 5,
      issuedAtUtc: now,
      expiresAtUtc: now.add(const Duration(days: 7)),
      rootKeyPair: rootKey,
    );
    final client = _CountingMarketplaceClient(onFetchBlocklist: () async => nextPayload);
    final sync = PluginBlocklistSyncService(
      runtime: runtime,
      marketplace: client,
      marketplaceConfigured: true,
      stateFile: File('${tmpDir.path}${Platform.pathSeparator}$kBlocklistSyncStateFileName'),
      clock: () => now,
    );

    final first = await sync.sync(force: true);
    expect(first.status, BlocklistSyncStatus.applied);
    final acceptedDigest = runtime.blocklist.lastAcceptedDigest;
    final acceptedAt = runtime.blocklist.lastGoodAtUtc;

    // 1. Older seq (rollback) refused.
    now = now.add(const Duration(hours: 1));
    nextPayload = await signPluginBlocklist(
      seq: 4,
      issuedAtUtc: now,
      expiresAtUtc: now.add(const Duration(days: 7)),
      rootKeyPair: rootKey,
      blockedPluginIds: const {'org.example.keep-running'},
    );
    final olderRes = await sync.sync(force: true);
    expect(olderRes.status, BlocklistSyncStatus.rejected);
    expect(runtime.blocklist.lastAcceptedSeq, 5);
    expect(runtime.blocklist.lastAcceptedDigest, acceptedDigest);
    expect(runtime.blocklist.lastGoodAtUtc, acceptedAt);
    expect(runtime.getPlugin('org.example.keep-running')!.enabled, isTrue);

    // 2. Forged signature (wrong key) refused.
    now = now.add(const Duration(hours: 1));
    nextPayload = await signPluginBlocklist(
      seq: 6,
      issuedAtUtc: now,
      expiresAtUtc: now.add(const Duration(days: 7)),
      rootKeyPair: wrongRootKey,
      blockedPluginIds: const {'org.example.keep-running'},
    );
    final forgedRes = await sync.sync(force: true);
    expect(forgedRes.status, BlocklistSyncStatus.rejected);
    expect(runtime.blocklist.lastAcceptedSeq, 5);
    expect(runtime.blocklist.lastGoodAtUtc, acceptedAt);
    expect(runtime.getPlugin('org.example.keep-running')!.enabled, isTrue);

    // 3. Same seq with different content (equivocation) refused.
    now = now.add(const Duration(hours: 1));
    nextPayload = await signPluginBlocklist(
      seq: 5,
      issuedAtUtc: now,
      expiresAtUtc: now.add(const Duration(days: 7)),
      rootKeyPair: rootKey,
      blockedPluginIds: const {'org.example.keep-running'},
    );
    final equivRes = await sync.sync(force: true);
    expect(equivRes.status, BlocklistSyncStatus.rejected);
    expect(runtime.blocklist.lastAcceptedSeq, 5);
    expect(runtime.blocklist.lastAcceptedDigest, acceptedDigest);
    expect(runtime.blocklist.lastGoodAtUtc, acceptedAt);
    expect(runtime.getPlugin('org.example.keep-running')!.enabled, isTrue);
  });

  test('fetch failure (offline, 5xx, exception, timeout) is silent and leaves state unchanged', () async {
    final prevOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = prevOverrides);

    final tmpDir = await Directory.systemTemp.createTemp('zest_bl_sync_fail_');
    final now = DateTime.utc(2026, 12, 16, 14, 0);
    final runtime = _makeRuntime(rootPub: rootPub, storageDir: tmpDir, clock: () => now);
    addTearDown(() async {
      await runtime.flushRegistry();
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });
    final zip = await _buildPluginZip(
      id: 'org.example.steady',
      name: 'Steady',
      publisherId: 'pub-a',
      publisherKeyId: 'pub-key-a',
      rootKey: rootKey,
      pubKey: pubKeyA,
      mktKey: mktKey,
    );
    await runtime.install(zip);

    final baseline = await signPluginBlocklist(
      seq: 2,
      issuedAtUtc: now,
      expiresAtUtc: now.add(const Duration(days: 7)),
      rootKeyPair: rootKey,
    );
    expect((await runtime.applyBlocklistUpdate(baseline)).accepted, isTrue);

    // Offline (returns null).
    final offlineSync = PluginBlocklistSyncService(
      runtime: runtime,
      marketplace: _CountingMarketplaceClient(onFetchBlocklist: () async => null),
      marketplaceConfigured: true,
      stateFile: File('${tmpDir.path}${Platform.pathSeparator}$kBlocklistSyncStateFileName'),
      clock: () => now,
    );
    expect((await offlineSync.sync(force: true)).status, BlocklistSyncStatus.fetchFailed);

    // Thrown error.
    final errorSync = PluginBlocklistSyncService(
      runtime: runtime,
      marketplace: _CountingMarketplaceClient(onFetchBlocklist: () async => throw const SocketException('unreachable')),
      marketplaceConfigured: true,
      stateFile: File('${tmpDir.path}${Platform.pathSeparator}$kBlocklistSyncStateFileName'),
      clock: () => now,
    );
    expect((await errorSync.sync(force: true)).status, BlocklistSyncStatus.fetchFailed);

    // Timeout.
    final timeoutSync = PluginBlocklistSyncService(
      runtime: runtime,
      marketplace: _CountingMarketplaceClient(
        onFetchBlocklist: () => Future<String?>.delayed(const Duration(seconds: 2), () => null),
      ),
      marketplaceConfigured: true,
      fetchTimeout: const Duration(milliseconds: 50),
      stateFile: File('${tmpDir.path}${Platform.pathSeparator}$kBlocklistSyncStateFileName'),
      clock: () => now,
    );
    expect((await timeoutSync.sync(force: true)).status, BlocklistSyncStatus.fetchFailed);

    // HTTP 503 via real local server.
    var http503Hits = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      http503Hits++;
      req.response.statusCode = HttpStatus.serviceUnavailable;
      await req.response.close();
    });
    final httpSync = PluginBlocklistSyncService(
      runtime: runtime,
      marketplace: HttpMarketplaceClient(baseUrl: Uri.parse('http://127.0.0.1:${server.port}')),
      marketplaceConfigured: true,
      stateFile: File('${tmpDir.path}${Platform.pathSeparator}$kBlocklistSyncStateFileName'),
      clock: () => now,
    );
    expect((await httpSync.sync(force: true)).status, BlocklistSyncStatus.fetchFailed);
    expect(http503Hits, 1);

    // Existing blocklist and installed plugin remain completely untouched.
    expect(runtime.blocklist.lastAcceptedSeq, 2);
    expect(runtime.blocklist.isCorrupted, isFalse);
    expect(runtime.getPlugin('org.example.steady')!.enabled, isTrue);
  });

  test('no fetch and no state write when ZEST_MARKETPLACE_URL is empty', () async {
    final tmpDir = await Directory.systemTemp.createTemp('zest_bl_sync_empty_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    final runtime = _makeRuntime(rootPub: rootPub, storageDir: tmpDir);
    final client = _CountingMarketplaceClient();
    final stateFile = File('${tmpDir.path}${Platform.pathSeparator}$kBlocklistSyncStateFileName');

    final sync = PluginBlocklistSyncService(
      runtime: runtime,
      marketplace: client,
      marketplaceConfigured: false,
      stateFile: stateFile,
    );

    expect((await sync.sync()).status, BlocklistSyncStatus.skippedNotConfigured);
    expect((await sync.sync(force: true)).status, BlocklistSyncStatus.skippedNotConfigured);
    expect(client.blocklistFetchCount, 0);
    expect(stateFile.existsSync(), isFalse);

    // Provider wiring with empty URL also reports marketplaceConfigured == false.
    final container = ProviderContainer(overrides: [
      pluginStorageDirProvider.overrideWithValue(tmpDir),
      pluginMarketplaceBaseUrlProvider.overrideWithValue(''),
      pluginMarketplaceProvider.overrideWithValue(client),
    ]);
    addTearDown(container.dispose);

    final providerSync = container.read(pluginBlocklistSyncProvider);
    expect(providerSync.marketplaceConfigured, isFalse);
    expect((await providerSync.sync(force: true)).status, BlocklistSyncStatus.skippedNotConfigured);
    expect(client.blocklistFetchCount, 0);
  });

  test('with no plugin installed the check at start asks nothing and makes no file; the page still asks', () async {
    final tmpDir = await Directory.systemTemp.createTemp('zest_bl_sync_none_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    final runtime = _makeRuntime(rootPub: rootPub, storageDir: tmpDir);
    final client = _CountingMarketplaceClient(onFetchBlocklist: () async => null);
    final sync = PluginBlocklistSyncService(
      runtime: runtime,
      marketplace: client,
      marketplaceConfigured: true,
      stateFile: File('${tmpDir.path}${Platform.pathSeparator}$kBlocklistSyncStateFileName'),
    );
    expect((await sync.sync()).status, BlocklistSyncStatus.skippedNoPlugins);
    expect(client.blocklistFetchCount, 0);
    expect(tmpDir.listSync(), isEmpty);

    // One installed and removed again: a registry with nothing in it.
    await runtime.install(await _buildPluginZip(
      id: 'org.example.gone',
      name: 'Gone',
      publisherId: 'pub-a',
      publisherKeyId: 'pub-key-a',
      rootKey: rootKey,
      pubKey: pubKeyA,
      mktKey: mktKey,
    ));
    runtime.uninstall('org.example.gone');
    await runtime.flushRegistry();
    expect((await sync.sync()).status, BlocklistSyncStatus.skippedNoPlugins);
    expect(client.blocklistFetchCount, 0);

    expect((await sync.sync(force: true)).status, BlocklistSyncStatus.fetchFailed);
    expect(client.blocklistFetchCount, 1);
  });

  test('24 h throttle persists across restarts in plugin storage dir and forced PluginsPage check updates last try time', () async {
    final tmpDir = await Directory.systemTemp.createTemp('zest_bl_sync_throttle_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    var now = DateTime.utc(2026, 12, 16, 8, 0);
    final stateFile = File('${tmpDir.path}${Platform.pathSeparator}$kBlocklistSyncStateFileName');
    final runtime = _makeRuntime(rootPub: rootPub, storageDir: tmpDir, clock: () => now);
    await runtime.install(await _buildPluginZip(
      id: 'org.example.kept',
      name: 'Kept',
      publisherId: 'pub-a',
      publisherKeyId: 'pub-key-a',
      rootKey: rootKey,
      pubKey: pubKeyA,
      mktKey: mktKey,
    ));
    await runtime.flushRegistry();
    final client = _CountingMarketplaceClient(onFetchBlocklist: () async => null);

    final sync1 = PluginBlocklistSyncService(
      runtime: runtime,
      marketplace: client,
      marketplaceConfigured: true,
      stateFile: stateFile,
      clock: () => now,
    );

    // First app start attempts fetch and writes blocklist_sync.json.
    expect((await sync1.sync()).status, BlocklistSyncStatus.fetchFailed);
    expect(client.blocklistFetchCount, 1);
    expect(stateFile.existsSync(), isTrue);

    // 23 h 59 m later on a fresh service instance (simulating app restart): throttled!
    now = now.add(const Duration(hours: 23, minutes: 59));
    final syncRestarted = PluginBlocklistSyncService(
      runtime: runtime,
      marketplace: client,
      marketplaceConfigured: true,
      stateFile: stateFile,
      clock: () => now,
    );
    expect((await syncRestarted.sync()).status, BlocklistSyncStatus.skippedThrottled);
    expect(client.blocklistFetchCount, 1);

    // 2 minutes later (24 h 01 m since first attempt): allowed!
    now = now.add(const Duration(minutes: 2));
    expect((await syncRestarted.sync()).status, BlocklistSyncStatus.fetchFailed);
    expect(client.blocklistFetchCount, 2);

    // Forced check (Plugins page open) runs immediately even within 24 h and resets the 24 h window.
    now = now.add(const Duration(hours: 1));
    expect((await syncRestarted.sync(force: true)).status, BlocklistSyncStatus.fetchFailed);
    expect(client.blocklistFetchCount, 3);

    now = now.add(const Duration(hours: 23, minutes: 30));
    expect((await syncRestarted.sync()).status, BlocklistSyncStatus.skippedThrottled);
    expect(client.blocklistFetchCount, 3);
  });

  test('HttpMarketplaceClient blocklist fetch is anonymous with zero tracking headers or plugin IDs', () async {
    final prevOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = prevOverrides);

    final tmpDir = await Directory.systemTemp.createTemp('zest_bl_sync_http_');
    final now = DateTime.utc(2026, 12, 16, 16, 0);
    final runtime = _makeRuntime(rootPub: rootPub, storageDir: tmpDir, clock: () => now);
    addTearDown(() async {
      await runtime.flushRegistry();
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    final signedList = await signPluginBlocklist(
      seq: 3,
      issuedAtUtc: now,
      expiresAtUtc: now.add(const Duration(days: 7)),
      rootKeyPair: rootKey,
      blockedPluginIds: const {'org.example.secret-installed-plugin'},
    );

    String? seenPath;
    String? seenQuery;
    final seenHeaders = <String, String>{};
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      seenPath = req.uri.path;
      seenQuery = req.uri.query;
      req.headers.forEach((k, v) => seenHeaders[k.toLowerCase()] = v.join(','));
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(signedList);
      await req.response.close();
    });

    final zip = await _buildPluginZip(
      id: 'org.example.secret-installed-plugin',
      name: 'Secret Installed Plugin',
      publisherId: 'pub-a',
      publisherKeyId: 'pub-key-a',
      rootKey: rootKey,
      pubKey: pubKeyA,
      mktKey: mktKey,
    );
    await runtime.install(zip);

    final sync = PluginBlocklistSyncService(
      runtime: runtime,
      marketplace: HttpMarketplaceClient(baseUrl: Uri.parse('http://127.0.0.1:${server.port}')),
      marketplaceConfigured: true,
      stateFile: File('${tmpDir.path}${Platform.pathSeparator}$kBlocklistSyncStateFileName'),
      clock: () => now,
    );

    final res = await sync.sync(force: true);
    expect(res.status, BlocklistSyncStatus.applied);
    expect(res.pausedPluginCount, 1);
    expect(runtime.getPlugin('org.example.secret-installed-plugin')!.enabled, isFalse);

    expect(seenPath, '/v1/blocklist.json');
    expect(seenQuery, isEmpty);
    expect(seenHeaders.containsKey('authorization'), isFalse);
    expect(seenHeaders.containsKey('cookie'), isFalse);
    expect(seenHeaders.keys.where((k) => k.startsWith('x-')), isEmpty);
    expect(seenHeaders.values.join(' '), isNot(contains('secret-installed-plugin')));
  });

  testWidgets('PluginsPage fetches blocklist on open, pauses newly blocked plugin, and quietly shows last good time', (tester) async {
    final now = DateTime.now().toUtc();
    final runtime = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub, clock: () => now),
      kvStore: PluginKvStore(),
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: false,
        onOsAuth: (_, _) async => false,
        onPersonalLocalConfirm: (_, _) async => false,
      ),
      approver: _StubApprover(),
      backend: _StubBackend(),
    );
    final zip = await _buildPluginZip(
      id: 'org.example.ui-blocked',
      name: 'UI Blocked Plugin',
      publisherId: 'pub-a',
      publisherKeyId: 'pub-key-a',
      rootKey: rootKey,
      pubKey: pubKeyA,
      mktKey: mktKey,
    );
    await runtime.install(zip);
    expect(runtime.getPlugin('org.example.ui-blocked')!.enabled, isTrue);

    final signedList = await signPluginBlocklist(
      seq: 2,
      issuedAtUtc: now,
      expiresAtUtc: now.add(const Duration(days: 7)),
      rootKeyPair: rootKey,
      blockedPluginIds: const {'org.example.ui-blocked'},
      reasons: const {'org.example.ui-blocked': 'Paused by signed blocklist.'},
    );
    final client = _CountingMarketplaceClient(onFetchBlocklist: () async => signedList);
    final sync = PluginBlocklistSyncService(
      runtime: runtime,
      marketplace: client,
      marketplaceConfigured: true,
      clock: () => now,
    );

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData.dark(),
        home: Scaffold(
          body: PluginsPage(
            runtime: runtime,
            marketplace: client,
            blocklistSync: sync,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(client.blocklistFetchCount, 1);
    expect(runtime.getPlugin('org.example.ui-blocked')!.enabled, isFalse);
    expect(find.text('Paused by signed blocklist.'), findsOneWidget);
    expect(find.byKey(const ValueKey('plugins-blocklist-last-good')), findsOneWidget);
    expect(find.textContaining('Revocation list updated'), findsOneWidget);
  });

  testWidgets('PluginsPage fetch failure is silent with no error dialog and leaves plugins enabled', (tester) async {
    final now = DateTime.now().toUtc();
    final runtime = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub, clock: () => now),
      kvStore: PluginKvStore(),
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: false,
        onOsAuth: (_, _) async => false,
        onPersonalLocalConfirm: (_, _) async => false,
      ),
      approver: _StubApprover(),
      backend: _StubBackend(),
    );
    final zip = await _buildPluginZip(
      id: 'org.example.ui-stays-ok',
      name: 'UI Stays OK Plugin',
      publisherId: 'pub-a',
      publisherKeyId: 'pub-key-a',
      rootKey: rootKey,
      pubKey: pubKeyA,
      mktKey: mktKey,
    );
    await runtime.install(zip);

    final client = _CountingMarketplaceClient(onFetchBlocklist: () async => throw const SocketException('offline'));
    final sync = PluginBlocklistSyncService(
      runtime: runtime,
      marketplace: client,
      marketplaceConfigured: true,
      clock: () => now,
    );

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData.dark(),
        home: Scaffold(
          body: PluginsPage(
            runtime: runtime,
            marketplace: client,
            blocklistSync: sync,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(client.blocklistFetchCount, 1);
    expect(runtime.getPlugin('org.example.ui-stays-ok')!.enabled, isTrue);
    expect(find.byType(Dialog), findsNothing);
    expect(find.byKey(const ValueKey('plugins-blocklist-last-good')), findsNothing);
  });
}
