import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/plugins/ed25519_strict.dart';
import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_providers.dart';

// The placeholder root key (32 zero bytes) is a point of small order: a
// signature made of the identity point and S = 0 passes the plain Ed25519
// verifier for many messages under it. Every plugin signature check refuses
// such a key first.

List<int> get _forgedSignature => [1, ...List<int>.filled(63, 0)];

PluginBlocklist _list(int seq) => PluginBlocklist(
      seq: seq,
      issuedAtUtc: DateTime.utc(2026, 12, 1),
      expiresAtUtc: DateTime.utc(2027, 12, 1),
      revokedKeyIds: const {},
      blockedPluginIds: const {},
      blockedDigests: const {},
      reasons: const {},
      signatureBase64: base64Encode(_forgedSignature),
    );

void main() {
  final placeholder = parsePinnedPluginRootPublicKey('');

  test('the placeholder root key, and every key of small order, is weak', () {
    expect(isWeakEd25519PublicKey(placeholder.bytes), isTrue);
    expect(isWeakEd25519PublicKey([1, ...List<int>.filled(31, 0)]), isTrue);
    // y = 0 with the sign bit set.
    expect(isWeakEd25519PublicKey([...List<int>.filled(31, 0), 0x80]), isTrue);
    // y = p - 1, and the non-canonical y = p and y = p + 1.
    for (final low in [0xec, 0xed, 0xee, 0xff]) {
      expect(isWeakEd25519PublicKey([low, ...List<int>.filled(30, 0xff), 0x7f]), isTrue, reason: '$low');
    }
    expect(isWeakEd25519PublicKey(List<int>.filled(31, 0)), isTrue, reason: 'too short');
    // The eight points of small order, written out here on their own (not
    // read from the list being tested), each with either sign bit.
    const torsion = [
      '0000000000000000000000000000000000000000000000000000000000000000',
      '0100000000000000000000000000000000000000000000000000000000000000',
      '26e8958fc2b227b045c3f489f2ef98f0d5dfac05d3c63339b13802886d53fc05',
      'c7176a703d4dd84fba3c0b760d10670f2a2053fa2c39ccc64ec7fd7792ac037a',
      'ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f',
    ];
    for (final h in torsion) {
      final b = [for (var i = 0; i < 64; i += 2) int.parse(h.substring(i, i + 2), radix: 16)];
      expect(isWeakEd25519PublicKey(b), isTrue, reason: h);
      expect(isWeakEd25519PublicKey([...b.sublist(0, 31), b[31] | 0x80]), isTrue, reason: '$h, sign bit set');
    }
  });

  test('a real key is not weak and its signatures verify', () async {
    final pair = await Ed25519().newKeyPair();
    final pub = await pair.extractPublicKey();
    expect(isWeakEd25519PublicKey(pub.bytes), isFalse);
    final msg = utf8.encode('zestssh');
    final sig = await Ed25519().sign(msg, keyPair: pair);
    expect(await verifyEd25519Strict(msg, signature: sig.bytes, publicKey: pub), isTrue);
    expect(await verifyEd25519Strict(utf8.encode('other'), signature: sig.bytes, publicKey: pub), isFalse);
  });

  test('a made-up signature under the placeholder key is refused, where the plain verifier lets some through',
      () async {
    var plainPassed = 0;
    for (var i = 0; i < 64; i++) {
      final msg = utf8.encode('message $i');
      final plain = await Ed25519().verify(msg, signature: Signature(_forgedSignature, publicKey: placeholder));
      if (plain) plainPassed++;
      expect(await verifyEd25519Strict(msg, signature: _forgedSignature, publicKey: placeholder), isFalse);
    }
    // Shows why the check is needed (with package:cryptography 2.9.0 about
    // half pass); kept as a note, not a condition, should the package start
    // refusing such keys itself.
    // ignore: avoid_print
    print('plain verifier accepted $plainPassed of 64 made-up signatures under the zero key');
  });

  test('a made-up blocklist is refused by a store pinned to the placeholder key', () async {
    var tried = 0;
    for (var seq = 2; seq < 40; seq++) {
      final list = _list(seq);
      final plain = await Ed25519().verify(utf8.encode(list.canonicalPayload()),
          signature: Signature(_forgedSignature, publicKey: placeholder));
      if (!plain) continue;
      tried++;
      final store = PluginBlocklistStore(pinnedRootPublicKey: placeholder);
      final result = await store.applyUpdate(jsonEncode(list.toJson()));
      expect(result.accepted, isFalse, reason: 'seq $seq');
    }
    // ignore: avoid_print
    print('made-up blocklists the plain verifier would pass, all refused: $tried');
  });
}
