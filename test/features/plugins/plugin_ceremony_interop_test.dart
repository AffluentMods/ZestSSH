import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_providers.dart';

void main() {
  test('parsePinnedPluginRootPublicKey fails closed when unset, malformed, wrong length, or all-zero', () async {
    final zeroBytes = List<int>.filled(32, 0);
    expect(parsePinnedPluginRootPublicKey('').bytes, zeroBytes);
    expect(parsePinnedPluginRootPublicKey('   ').bytes, zeroBytes);
    expect(parsePinnedPluginRootPublicKey('not-valid-base64!!!').bytes, zeroBytes);
    // 16 bytes (too short)
    expect(parsePinnedPluginRootPublicKey('AAAAAAAAAAAAAAAAAAAAAA==').bytes, zeroBytes);
    // 32 zero bytes
    expect(parsePinnedPluginRootPublicKey('AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=').bytes, zeroBytes);

    // Valid 32-byte Ed25519 key parses cleanly.
    final tmp = Directory.systemTemp.createTempSync('zest_ceremony_test_');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    // 1. ceremony.mjs MUST refuse an --out directory inside the git repository.
    final insideRepo = Process.runSync(
      'node',
      ['tool/plugins/marketplace_backend/ceremony.mjs', '--new-keys', '--out', 'tool/plugins/ceremony-out'],
    );
    expect(insideRepo.exitCode, isNot(0), reason: 'ceremony.mjs must refuse output inside the git repo');

    // 2. Run ceremony.mjs into an external temp directory and verify zero private-key output.
    final run = Process.runSync(
      'node',
      ['tool/plugins/marketplace_backend/ceremony.mjs', '--new-keys', '--out', tmp.path],
    );
    expect(run.exitCode, 0, reason: 'stderr=${run.stderr}\nstdout=${run.stdout}');
    final combinedOut = '${run.stdout}\n${run.stderr}';
    expect(combinedOut, isNot(contains('PRIVATE KEY')));
    expect(combinedOut, isNot(contains('MC4CAQAw'))); // PKCS#8 Ed25519 DER prefix

    // 3. Verify root public key parses via parsePinnedPluginRootPublicKey.
    final rootPubB64 = File(p.join(tmp.path, 'root-public-key.b64')).readAsStringSync().trim();
    final rootPub = parsePinnedPluginRootPublicKey(rootPubB64);
    expect(rootPub.bytes, isNot(zeroBytes));
    expect(rootPub.type, KeyPairType.ed25519);

    // 4. Verify the Node-signed official SSH Access Auditor .zestplugin verifies as Official in Dart.
    final zipBytes = Directory(p.join(tmp.path, 'r2-upload', 'packages', 'com.affluentlabs.ssh-access-auditor'))
        .listSync()
        .whereType<File>()
        .single
        .readAsBytesSync();

    final verifier = PluginPackageVerifier(pinnedRootPublicKey: rootPub);
    final verified = await verifier.verify(zipBytes);
    expect(verified.manifest.id, 'com.affluentlabs.ssh-access-auditor');
    expect(verified.trustTier, PluginTrustTier.official);
    expect(verified.officialKeyId, startsWith('affluentlabs-official-'));

    // 5. With unset/invalid root public key (fail-closed zero key), the SAME signed package MUST be rejected.
    final failClosedVerifier = PluginPackageVerifier(
      pinnedRootPublicKey: parsePinnedPluginRootPublicKey(''),
    );
    await expectLater(
      () => failClosedVerifier.verify(zipBytes),
      throwsA(isA<PluginVerificationException>()),
    );
    final badKeyVerifier = PluginPackageVerifier(
      pinnedRootPublicKey: parsePinnedPluginRootPublicKey('not-a-valid-key'),
    );
    await expectLater(
      () => badKeyVerifier.verify(zipBytes),
      throwsA(isA<PluginVerificationException>()),
    );

    // 6. Verify the Node-signed baseline blocklist.json verifies cleanly in Dart's PluginBlocklistStore.
    final blocklistRaw = File(p.join(tmp.path, 'r2-upload', 'blocklist.json')).readAsStringSync();
    final blocklistStore = PluginBlocklistStore(pinnedRootPublicKey: rootPub);
    final applied = await blocklistStore.applyUpdate(blocklistRaw);
    expect(applied.accepted, isTrue, reason: applied.reason);
    expect(blocklistStore.current?.seq, 1);

    // And fails closed under unset root key.
    final failClosedBlocklist = PluginBlocklistStore(
      pinnedRootPublicKey: parsePinnedPluginRootPublicKey(''),
    );
    final rejected = await failClosedBlocklist.applyUpdate(blocklistRaw);
    expect(rejected.accepted, isFalse);
  });
}
