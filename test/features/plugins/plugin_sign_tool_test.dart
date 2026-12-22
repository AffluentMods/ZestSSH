import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_kv_store.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_policy.dart';
import 'package:zestssh/features/plugins/plugin_providers.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';

/// sign.mjs signs with the keys that exist: what it makes is what an app that
/// already trusts them takes as the next version, and it stops at a wrong key
/// or at a published version with other contents.

class _Yes implements PluginActionApprover {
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

void main() {
  const ceremony = 'tool/plugins/marketplace_backend/ceremony.mjs';
  const sign = 'tool/plugins/marketplace_backend/sign.mjs';
  const auditor = 'com.affluentlabs.ssh-access-auditor';
  late Directory tmp;
  late SimplePublicKey root;

  ProcessResult node(List<String> args) =>
      Process.runSync('node', args, stdoutEncoding: utf8, stderrEncoding: utf8);

  /// The official plugins as they are, the Auditor changed by [edit].
  Directory plugins(String name, {String? version, String extra = ''}) {
    final dir = Directory('${tmp.path}/$name/ssh-access-auditor')..createSync(recursive: true);
    const from = 'tool/plugins/official/ssh-access-auditor';
    final manifest = jsonDecode(File('$from/manifest.json').readAsStringSync()) as Map<String, Object?>;
    File('${dir.path}/manifest.json').writeAsStringSync(jsonEncode({...manifest, 'version': ?version}));
    File('${dir.path}/main.js').writeAsStringSync(File('$from/main.js').readAsStringSync() + extra);
    File('${tmp.path}/$name/categories.json').writeAsStringSync(jsonEncode({auditor: 'Security'}));
    return dir.parent;
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('zest_sign_tool_');
    final made = node([ceremony, '--new-keys', '--out', '${tmp.path}/keys']);
    expect(made.exitCode, 0, reason: '${made.stderr}');
    root = parsePinnedPluginRootPublicKey(File('${tmp.path}/keys/root-public-key.b64').readAsStringSync());
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  PluginRuntimeManager runtime({File? registry, DateTime Function()? clock}) => PluginRuntimeManager(
        verifier: PluginPackageVerifier(pinnedRootPublicKey: root, clock: clock),
        blocklist: PluginBlocklistStore(pinnedRootPublicKey: root),
        kvStore: PluginKvStore(),
        registryFile: registry,
        consentMacKeyLoader: () async => SecretKey(List<int>.filled(32, 5)),
        stepUp: StandardStepUpAuthenticator(
          hasOsOrAppLockAuth: true,
          onOsAuth: (_, _) async => true,
          onPersonalLocalConfirm: (_, _) async => true,
        ),
        approver: _Yes(),
        backend: ZestAppPluginBackend(),
      );

  test('a new version and the next blocklist are taken by an app that has the first ones', () async {
    final live = '${tmp.path}/keys/r2-upload';
    // The current version, whatever it is, published first; then the next.
    final version = (jsonDecode(File('tool/plugins/official/ssh-access-auditor/manifest.json').readAsStringSync())
        as Map<String, Object?>)['version'] as String;
    final rt = runtime();
    await rt.install(File('$live/packages/$auditor/$version.zestplugin').readAsBytesSync());
    await rt.grantPermission(auditor, PluginPermission.hostsRead);
    rt.setHostScope(auditor, {'host-a'});
    expect((await rt.applyBlocklistUpdate(File('$live/blocklist.json').readAsStringSync())).accepted, isTrue);

    final out = '${tmp.path}/out';
    final run = node([
      sign, '--keys', '${tmp.path}/keys', '--live', live, '--out', out, //
      '--official-dir', plugins('next', version: '9.0.0', extra: '\n// 9').path,
      '--block', 'org.example.bad=It sent terminal text to another server.',
    ]);
    expect(run.exitCode, 0, reason: '${run.stderr}');
    expect('${run.stdout}${run.stderr}', isNot(contains('PRIVATE KEY')));
    expect(Directory(out).listSync(recursive: true).whereType<File>().map((f) => f.path).join(), isNot(contains('.pem')));

    final updated = await rt.update(File('$out/packages/$auditor/9.0.0.zestplugin').readAsBytesSync());
    expect(updated.plugin.manifest.version, '9.0.0');
    expect(updated.plugin.trustTier, PluginTrustTier.official);
    expect(updated.plugin.grantedHostIds, {'host-a'}, reason: 'the same publisher keeps what was granted');

    final list = await rt.applyBlocklistUpdate(File('$out/blocklist.json').readAsStringSync());
    expect(list.accepted, isTrue, reason: list.reason);
    expect(rt.blocklist.current!.seq, 2);
    expect(rt.blocklist.current!.blockedPluginIds, {'org.example.bad'});
    final catalog = jsonDecode(File('$out/catalog.json').readAsStringSync()) as Map<String, Object?>;
    expect((catalog['listings'] as List).single, containsPair('version', '9.0.0'));

    // The next run carries the block on, and takes off only what is named.
    final again = node([sign, '--keys', '${tmp.path}/keys', '--live', out, '--out', '${tmp.path}/out3',
      '--official-dir', '${tmp.path}/next', '--unblock', 'org.example.bad']);
    expect(again.exitCode, 0, reason: '${again.stderr}');
    expect('${again.stdout}', contains('unchanged  $auditor 9.0.0'));
    expect((await rt.applyBlocklistUpdate(File('${tmp.path}/out3/blocklist.json').readAsStringSync())).accepted, isTrue);
    expect(rt.blocklist.current!.blockedPluginIds, isEmpty);
  });

  test('a wrong key, changed contents under a published version, and a folder in the repository are refused', () {
    final live = '${tmp.path}/keys/r2-upload';
    expect(node([ceremony, '--new-keys', '--out', '${tmp.path}/other']).exitCode, 0);
    final wrong = node([sign, '--keys', '${tmp.path}/other', '--live', live, '--out', '${tmp.path}/a']);
    expect(wrong.exitCode, 6);
    expect('${wrong.stderr}', contains('did not sign the blocklist'));
    expect(Directory('${tmp.path}/a').existsSync(), isFalse);

    final changed = node([sign, '--keys', '${tmp.path}/keys', '--live', live, '--out', '${tmp.path}/b',
      '--official-dir', plugins('changed', extra: '\n// other').path]);
    expect(changed.exitCode, 7);
    expect(Directory('${tmp.path}/b').existsSync(), isFalse);

    expect(node([sign, '--keys', '${tmp.path}/keys', '--live', live, '--out', 'tool/plugins/out']).exitCode, 3);
    expect(node([ceremony, '--out', '${tmp.path}/c']).exitCode, 5, reason: 'new keys only when asked for by name');
  });

  test('an installed plugin outlives its certificate; a new install does not', () async {
    var now = DateTime.now().toUtc();
    final registry = File('${tmp.path}/installed_plugins.json');
    final package = Directory('${tmp.path}/keys/r2-upload/packages/$auditor').listSync().whereType<File>().single;
    final first = runtime(registry: registry, clock: () => now);
    await first.install(package.readAsBytesSync());
    await first.grantPermission(auditor, PluginPermission.hostsRead);
    await first.flushRegistry();

    now = now.add(const Duration(days: 4000));
    final later = runtime(registry: registry, clock: () => now);
    expect(await later.loadInstalledFromDisk(), 1);
    expect(later.getPlugin(auditor)!.enabled, isTrue);
    expect(later.getPlugin(auditor)!.grantedPermissions, {PluginPermission.hostsRead});
    await expectLater(runtime(clock: () => now).install(package.readAsBytesSync()),
        throwsA(isA<PluginVerificationException>().having((e) => e.code, 'code', 'expired_key')));
  });
}
