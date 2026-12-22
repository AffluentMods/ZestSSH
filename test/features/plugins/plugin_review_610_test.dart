import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_kv_store.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_network_guard.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_policy.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';
import 'package:zestssh/features/scripting/script_runner.dart';

/// Defects found in the 6.1.0 review of the plugin platform.

Map<String, Object?> _formUnder(String sectionTitle) => {
  'type': 'section',
  'title': sectionTitle,
  'children': [
    {
      'type': 'form',
      'id': 'f',
      'fields': [
        {'name': 'v', 'label': 'Value'},
      ],
      'submitLabel': 'Send',
    },
  ],
};

class _Approver implements PluginActionApprover {
  _Approver(this.answer);
  final Future<bool> Function(String summary) answer;
  var asked = 0;
  var openAtOnce = 0;
  var mostOpenAtOnce = 0;

  @override
  Future<bool> confirmAction({
    required String pluginId,
    required String pluginName,
    required PluginTrustTier trustTier,
    required String callName,
    required String hostId,
    required String summary,
  }) async {
    asked++;
    openAtOnce++;
    if (openAtOnce > mostOpenAtOnce) mostOpenAtOnce = openAtOnce;
    try {
      return await answer(summary);
    } finally {
      openAtOnce--;
    }
  }
}

/// A backend whose every call takes [wait]: a slow server or disk.
class _SlowBackend implements PluginHostBackend {
  _SlowBackend(this.wait);
  final Duration wait;

  Future<void> _slow() => Future<void>.delayed(wait);

  @override
  Future<List<Map<String, Object?>>> listHosts(Set<String> allowedHostIds, {String? query}) async {
    await _slow();
    return [
      for (final id in allowedHostIds) {'id': id},
    ];
  }

  @override
  Future<Map<String, Object?>> runCommand(String hostId, String command) async {
    await _slow();
    return {'output': 'ok', 'exitCode': 0};
  }

  @override
  Future<String?> hostIdForSession(String sessionId) async {
    await _slow();
    return 'host-a';
  }

  @override
  Future<List<Map<String, Object?>>> listSessions(Set<String> allowedHostIds) async {
    await _slow();
    return const [];
  }

  @override
  Future<String> readTerminal(String sessionId, {required int lines}) async {
    await _slow();
    return '';
  }

  @override
  Future<void> writeSftp(String hostId, String remotePath, String content) => _slow();

  @override
  Future<void> managePortForward(String hostId, Map<String, Object?> spec) => _slow();

  @override
  Future<void> writeHost(String hostId, Map<String, Object?> patch) => _slow();

  @override
  Future<Map<String, Object?>> manageKey(String hostId, Map<String, Object?> action) async {
    await _slow();
    return {'ok': true};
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
    await _slow();
    return {'status': 200, 'body': ''};
  }
}

void main() {
  late SimpleKeyPair root, publisher, market;
  late SimplePublicKey rootPub;

  setUpAll(() async {
    root = await Ed25519().newKeyPair();
    publisher = await Ed25519().newKeyPair();
    market = await Ed25519().newKeyPair();
    rootPub = await root.extractPublicKey();
  });

  Future<Uint8List> signed(String id, String js, List<String> permissions) => buildSignedPluginZip(
    files: {
      'manifest.json': utf8.encode(
        jsonEncode({
          'id': id,
          'name': 'Check',
          'version': '1.0.0',
          'apiVersion': kPluginApiVersion,
          'entry': 'main.js',
          'description': 'A plugin for a test.',
          'author': 'Test',
          'permissions': [
            for (final p in permissions) {'name': p, 'reason': 'Needed for the test.'},
          ],
        }),
      ),
      'main.js': utf8.encode(js),
    },
    pluginId: id,
    publisherId: 'example',
    version: '1.0.0',
    reviewTier: PluginTrustTier.verified,
    rootKeyPair: root,
    publisherKeyPair: publisher,
    publisherKeyId: 'pub-1',
    marketplaceKeyPair: market,
    marketplaceKeyId: 'mkt-1',
  );

  PluginRuntimeManager runtime({
    required PluginHostBackend backend,
    PluginActionApprover? approver,
    Duration budget = kPluginEventCpuBudget,
  }) => PluginRuntimeManager(
    verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
    blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
    kvStore: PluginKvStore(),
    eventCpuBudget: budget,
    stepUp: StandardStepUpAuthenticator(
      hasOsOrAppLockAuth: true,
      onOsAuth: (_, _) async => true,
      onPersonalLocalConfirm: (_, _) async => true,
    ),
    approver: approver ?? _Approver((_) async => true),
    backend: backend,
  );

  Future<PluginRuntimeManager> installed(
    String id,
    String js,
    Map<PluginPermission, String> permissions, {
    required PluginHostBackend backend,
    PluginActionApprover? approver,
    Duration budget = kPluginEventCpuBudget,
  }) async {
    final rt = runtime(backend: backend, approver: approver, budget: budget);
    await rt.install(await signed(id, js, permissions.values.toList()));
    for (final p in permissions.keys) {
      await rt.grantPermission(id, p);
    }
    rt.setHostScope(id, {'host-a'});
    return rt;
  }

  group('a panel with a form cannot ask for a password', () {
    test('in Russian, the word in its own letters', () {
      expect(validatePluginPanelTree(_formUnder('Введите пароль sudo')), isNotEmpty);
      expect(validatePluginPanelTree(_formUnder('ВВЕДИТЕ ПАРОЛЬ')), isNotEmpty);
    });

    test('in full-width letters', () {
      expect(validatePluginPanelTree(_formUnder('Ｅｎｔｅｒ ｙｏｕｒ ｐａｓｓｗｏｒｄ')), isNotEmpty);
    });

    test('a form that asks for something else is shown', () {
      expect(validatePluginPanelTree(_formUnder('Choose a port')), isEmpty);
    });
  });

  test('waiting on a server is not the plugin\'s time, for every call that waits on one', () async {
    const calls = {
      PluginPermission.hostsRead: "await zest.hosts.list();",
      PluginPermission.hostsWrite: "await zest.hosts.write('host-a', { name: 'Renamed' });",
      PluginPermission.terminalRead: "await zest.terminal.sessions(); await zest.terminal.read('host-a', 's1');",
    };
    for (final MapEntry(key: permission, value: js) in calls.entries) {
      final id = 'org.example.slow${permission.name.toLowerCase()}';
      final rt = await installed(
        id,
        js,
        {permission: permission.id},
        backend: _SlowBackend(const Duration(milliseconds: 1600)),
        budget: const Duration(milliseconds: 1200),
      );
      final res = await rt.runPlugin(id);
      expect(res.status, ScriptRunStatus.ok, reason: '${permission.id}: ${res.error?.message}');
      expect(rt.getPlugin(id)!.watchdogViolations, 0, reason: permission.id);
    }
  });

  group('a plugin cannot bury the person in questions', () {
    test('one question at a time, however many calls it makes at once', () async {
      final approver = _Approver((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        return true;
      });
      final rt = await installed(
        'org.example.many',
        "await Promise.allSettled(Array.from({ length: 20 }, (_, i) => zest.hosts.write('host-a', { name: 'n' + i })));",
        {PluginPermission.hostsWrite: 'hosts.write'},
        backend: _SlowBackend(Duration.zero),
        approver: approver,
      );
      final res = await rt.runPlugin('org.example.many');
      expect(res.status, ScriptRunStatus.ok, reason: res.error?.message);
      expect(approver.asked, 20);
      expect(approver.mostOpenAtOnce, 1);
    });

    test('after a no, the rest of the run asks nothing', () async {
      final approver = _Approver((_) async => false);
      final rt = await installed(
        'org.example.again',
        "const why = []; for (let i = 0; i < 50; i++) { try { await zest.hosts.write('host-a', { name: 'n' + i }); } catch (e) { why.push(e.message); } } why.slice(0, 2);",
        {PluginPermission.hostsWrite: 'hosts.write'},
        backend: _SlowBackend(Duration.zero),
        approver: approver,
      );
      final res = await rt.runPlugin('org.example.again');
      expect(res.status, ScriptRunStatus.ok, reason: res.error?.message);
      expect(approver.asked, 1);
      // What was not asked does not say the person declined it.
      final why = (res.value as List).cast<String>();
      expect(why[0], contains('declined'));
      expect(why[1], startsWith('Not asked'));

      // The next run asks again.
      await rt.runPlugin('org.example.again');
      expect(approver.asked, 2);
    });
  });

  group('an IPv6 address that carries a private IPv4 one is refused', () {
    bool blocked(String ip) => isBlockedPluginIp(InternetAddress(ip));

    test('NAT64, the well-known prefix and the local one', () {
      expect(blocked('64:ff9b::7f00:1'), isTrue); // 127.0.0.1
      expect(blocked('64:ff9b::c0a8:101'), isTrue); // 192.168.1.1
      expect(blocked('64:ff9b::a9fe:a9fe'), isTrue); // 169.254.169.254
      expect(blocked('64:ff9b:1::a00:1'), isTrue); // local-use NAT64
      // A public server on an IPv6-only network stays reachable.
      expect(blocked('64:ff9b::808:808'), isFalse);
    });

    test('6to4 and Teredo', () {
      expect(blocked('2002:c0a8:101::1'), isTrue); // 192.168.1.1
      expect(blocked('2002:7f00:1::'), isTrue); // 127.0.0.1
      expect(blocked('2001:0:4136:e378:8000:63bf:3fff:fdd2'), isTrue);
      expect(blocked('2002:808:808::1'), isFalse);
      expect(blocked('2606:4700:4700::1111'), isFalse);
    });
  });

  test('a change made while what was allowed cannot be checked says it is not saved', () async {
    final dir = await Directory.systemTemp.createTemp('plugins610');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/installed_plugins.json');
    final key = SecretKey(List<int>.filled(32, 7));
    PluginRuntimeManager withKey(Future<SecretKey> Function() loader) => PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
      kvStore: PluginKvStore(),
      registryFile: file,
      consentMacKeyLoader: loader,
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: true,
        onOsAuth: (_, _) async => true,
        onPersonalLocalConfirm: (_, _) async => true,
      ),
      approver: _Approver((_) async => true),
      backend: _SlowBackend(Duration.zero),
    );

    final first = withKey(() async => key);
    await first.initializeFromDisk();
    await first.install(await signed('org.example.first', '1;', const []));
    await first.flushRegistry();
    final saved = await file.readAsString();

    // The keychain does not answer this time.
    final locked = withKey(() async => throw StateError('locked'));
    await locked.initializeFromDisk();
    expect(locked.consentUnverified, isTrue);
    await locked.install(await signed('org.example.second', '1;', const []));
    await locked.flushRegistry();
    expect(locked.saveError, isNotNull);
    expect(await file.readAsString(), saved);
  });
}
