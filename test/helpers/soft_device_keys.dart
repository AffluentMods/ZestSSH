import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';
import 'package:zestssh/services/device_keys/device_keys.dart';

/// A software P-256 key standing in for the Secure Enclave or Keystore: it
/// signs SHA-256 of the data and answers DER, as they do.
class SoftDeviceKeys implements DeviceKeyPlatform {
  SoftDeviceKeys({this.refuse, this.holder = DeviceKeyHardware.secureEnclave});

  /// What every signature fails with, where set.
  DeviceKeyFailure? refuse;

  /// What this device says holds its keys (null: it has nothing that can).
  DeviceKeyHardware? holder;

  /// The ids deleted, in order.
  final deleted = <String>[];
  final keys = <String, AsymmetricKeyPair<ECPublicKey, ECPrivateKey>>{};
  final reasons = <String>[];
  final _random = FortunaRandom()..seed(KeyParameter(Uint8List.fromList(List.generate(32, (i) => Random(7).nextInt(256)))));

  @override
  Future<DeviceKeyHardware?> hardware() async => holder;

  @override
  Future<DeviceKeyCreated> create(String id) async {
    final gen = ECKeyGenerator()..init(ParametersWithRandom(ECKeyGeneratorParameters(ECCurve_secp256r1()), _random));
    final pair = gen.generateKeyPair();
    keys[id] = AsymmetricKeyPair(pair.publicKey, pair.privateKey);
    return DeviceKeyCreated((await publicPoint(id))!, holder ?? DeviceKeyHardware.secureEnclave);
  }

  @override
  Future<Uint8List?> publicPoint(String id) async => keys[id]?.publicKey.Q!.getEncoded(false);

  @override
  Future<Uint8List> sign(String id, Uint8List data, {required String title, required String reason}) async {
    reasons.add(reason);
    if (refuse != null) throw refuse!;
    final key = keys[id];
    if (key == null) throw const DeviceKeyFailure(DeviceKeyFailureKind.keyGone);
    final signer = ECDSASigner(SHA256Digest(), HMac(SHA256Digest(), 64))..init(true, PrivateKeyParameter(key.privateKey));
    final sig = signer.generateSignature(data) as ECSignature;
    return der(sig.r, sig.s);
  }

  @override
  Future<void> delete(String id) async {
    deleted.add(id);
    keys.remove(id);
  }
}

Uint8List derInt(BigInt v) {
  var hex = v.toRadixString(16);
  if (hex.length.isOdd) hex = '0$hex';
  var bytes = [for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)];
  if (bytes.first & 0x80 != 0) bytes = [0, ...bytes];
  return Uint8List.fromList([0x02, bytes.length, ...bytes]);
}

Uint8List der(BigInt r, BigInt s) {
  final body = [...derInt(r), ...derInt(s)];
  return Uint8List.fromList([0x30, body.length, ...body]);
}
