import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:zest_ssh_core/src/hostkey/hostkey_ecdsa.dart' show SSHEcdsaPublicKey, SSHEcdsaSignature;
import 'package:zestssh/services/device_keys/device_key_pair.dart';
import 'package:zestssh/services/device_keys/device_keys.dart';

import '../../helpers/soft_device_keys.dart';

void main() {
  test("a device key's signature is SSH's ecdsa-sha2-nistp256 and checks against its public key, many times over",
      () async {
    final soft = SoftDeviceKeys();
    final made = await soft.create('id-1');
    final pair = DeviceKeyPair(id: 'id-1', publicPoint: made.publicPoint, title: 'Sign in', reason: 'web-01', platform: soft);
    expect(pair.type, 'ecdsa-sha2-nistp256');
    final pub = pair.toPublicKey() as SSHEcdsaPublicKey;
    expect(pub.curveId, 'nistp256');
    // Over 64 signatures, r and s come with and without a leading zero byte
    // in DER: each must turn into SSH's mpints rightly.
    for (var n = 0; n < 64; n++) {
      final data = Uint8List.fromList(List.generate(40 + n, (i) => (i * 31 + n) & 0xff));
      final sig = await pair.signAsync(data) as SSHEcdsaSignature;
      expect(sig.type, 'ecdsa-sha2-nistp256');
      expect(pub.verify(data, sig), isTrue, reason: 'signature $n');
      expect(pub.verify(Uint8List.fromList([...data, 1]), sig), isFalse, reason: 'other data, $n');
      expect(SSHEcdsaSignature.decode(sig.encode()).r, sig.r);
    }
    expect(soft.reasons.toSet(), {'web-01'}, reason: 'the prompt names the host');
  });

  test('a refusal or a cancel ends the sign-in, never falling through to another way', () async {
    for (final kind in DeviceKeyFailureKind.values) {
      final soft = SoftDeviceKeys(refuse: DeviceKeyFailure(kind, 'said'));
      final made = await soft.create('id');
      final pair = DeviceKeyPair(id: 'id', publicPoint: made.publicPoint, title: 'Sign in', reason: 'db-01', platform: soft);
      await expectLater(
          pair.signAsync(Uint8List(8)),
          throwsA(isA<DeviceKeySignInAborted>()
              .having((e) => e.failure.kind, 'kind', kind)
              .having((e) => e.message, 'message', contains('No other way of signing in was tried'))));
    }
  });

  test('a device key has no private part to export, and signs only through the device', () async {
    final soft = SoftDeviceKeys();
    final made = await soft.create('k');
    final pair = DeviceKeyPair(id: 'k', publicPoint: made.publicPoint, title: 't', reason: 'r', platform: soft);
    expect(pair.toPem, throwsUnsupportedError);
    expect(() => pair.sign(Uint8List(4)), throwsUnsupportedError);
  });

  test('a public point that is not an uncompressed P-256 point is refused', () {
    expect(() => deviceKeyPublicKey(Uint8List(64)), throwsFormatException);
    expect(() => deviceKeyPublicKey(Uint8List(65)), throwsFormatException, reason: 'no 0x04 prefix');
    expect(() => deviceKeyPublicKey(Uint8List.fromList([0x02, ...List.filled(32, 1)])), throwsFormatException);
  });

  test('DER that is not exactly SEQUENCE { INTEGER r, INTEGER s } is refused', () {
    final r = BigInt.from(123456789);
    final s = BigInt.from(987654321);
    final good = der(r, s);
    expect(deviceKeySignature(good).r, r);
    final bad = <String, List<int>>{
      'empty': [],
      'not a sequence': [0x31, ...good.sublist(1)],
      'cut short': good.sublist(0, good.length - 1),
      'bytes left over': [...good, 0],
      'sequence length wrong': [0x30, good[1] + 1, ...good.sublist(2)],
      'one integer': [0x30, derInt(r).length, ...derInt(r)],
      'negative r': [0x30, 6, 0x02, 1, 0x80, 0x02, 1, 0x01],
      'zero s': [0x30, 6, 0x02, 1, 0x01, 0x02, 1, 0x00],
      'not minimal': [0x30, 7, 0x02, 2, 0x00, 0x01, 0x02, 1, 0x01],
      'r over the order': [0x30, 0x25, ...derInt(BigInt.parse('ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551', radix: 16)), 0x02, 1, 0x01],
    };
    for (final e in bad.entries) {
      expect(() => deviceKeySignature(Uint8List.fromList(e.value)), throwsFormatException, reason: e.key);
    }
  });

  test('any other failure on the way ends the sign-in too, never falling through to another way', () async {
    final made = await SoftDeviceKeys().create('x');
    for (final error in <Object>[StateError('bad state'), TypeError(), ArgumentError('odd')]) {
      final pair = DeviceKeyPair(id: 'x', publicPoint: made.publicPoint, title: 't', reason: 'r', platform: _Throwing(error));
      await expectLater(pair.signAsync(Uint8List(4)), throwsA(isA<DeviceKeySignInAborted>()), reason: '$error');
    }
  });

  test('one prompt at a time: the second waits until the first is answered, and a failed one lets the next go', () async {
    final first = Completer<void>();
    final order = <String>[];
    final a = deviceKeyOnePromptAtATime(() async {
      order.add('a up');
      await first.future;
      order.add('a answered');
      throw const DeviceKeyFailure(DeviceKeyFailureKind.cancelled);
    });
    final b = deviceKeyOnePromptAtATime(() async {
      order.add('b up');
      return 2;
    });
    await Future<void>.delayed(Duration.zero);
    expect(order, ['a up'], reason: 'b waits while a is up');
    first.complete();
    await expectLater(a, throwsA(isA<DeviceKeyFailure>()));
    expect(await b, 2);
    expect(order, ['a up', 'a answered', 'b up']);
  });

  test('an unreadable signature from the platform ends the sign-in too', () async {
    final soft = _Garbage();
    final pair = DeviceKeyPair(id: 'g', publicPoint: (await SoftDeviceKeys().create('x')).publicPoint, title: 't', reason: 'r', platform: soft);
    await expectLater(pair.signAsync(Uint8List(4)), throwsA(isA<DeviceKeySignInAborted>()));
  });
}

class _Throwing extends SoftDeviceKeys {
  _Throwing(this.error);
  final Object error;
  @override
  Future<Uint8List> sign(String id, Uint8List data, {required String title, required String reason}) async => throw error;
}

class _Garbage extends SoftDeviceKeys {
  @override
  Future<Uint8List> sign(String id, Uint8List data, {required String title, required String reason}) async =>
      Uint8List.fromList([1, 2, 3]);
}
