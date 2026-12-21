import 'package:cryptography/cryptography.dart';

/// Ed25519 checks for plugin signatures that refuse weak public keys first.
///
/// A public key of small order (the all-zero placeholder root key is one)
/// lets a made-up signature verify for many messages under the plain
/// verifier: with R the identity point and S zero the equation holds. So a
/// key of small order, or one whose y is not below the field prime, is
/// refused before any signature is checked, and every signature under it
/// fails.

/// The eight points of small order, as encoded (the sign bit cleared; it is
/// masked off before the comparison). Non-canonical encodings of these
/// (y at or above the prime) are refused by [isWeakEd25519PublicKey] too.
const List<List<int>> _smallOrderEncodings = [
  // y = 0 (order 4)
  [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  // y = 1, the identity (order 1)
  [1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  // order 8
  [
    0x26, 0xe8, 0x95, 0x8f, 0xc2, 0xb2, 0x27, 0xb0, 0x45, 0xc3, 0xf4, 0x89, 0xf2, 0xef, 0x98, 0xf0, //
    0xd5, 0xdf, 0xac, 0x05, 0xd3, 0xc6, 0x33, 0x39, 0xb1, 0x38, 0x02, 0x88, 0x6d, 0x53, 0xfc, 0x05,
  ],
  // order 8
  [
    0xc7, 0x17, 0x6a, 0x70, 0x3d, 0x4d, 0xd8, 0x4f, 0xba, 0x3c, 0x0b, 0x76, 0x0d, 0x10, 0x67, 0x0f, //
    0x2a, 0x20, 0x53, 0xfa, 0x2c, 0x39, 0xcc, 0xc6, 0x4e, 0xc7, 0xfd, 0x77, 0x92, 0xac, 0x03, 0x7a,
  ],
  // y = p - 1 (order 2)
  [
    0xec, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, //
    0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x7f,
  ],
];

/// Whether [bytes] is not a key to check a signature with: not 32 bytes, a
/// point of small order, or a y encoded at or above the field prime
/// 2^255 - 19.
bool isWeakEd25519PublicKey(List<int> bytes) {
  if (bytes.length != 32) return true;
  final y = List<int>.of(bytes);
  y[31] &= 0x7f;
  for (final small in _smallOrderEncodings) {
    var same = true;
    for (var i = 0; i < 32; i++) {
      if (y[i] != small[i]) {
        same = false;
        break;
      }
    }
    if (same) return true;
  }
  // y >= p: the top byte 0x7f, bytes 1 to 30 all 0xff, the low byte 0xed
  // or more.
  if (y[31] == 0x7f && y[0] >= 0xed) {
    var allFf = true;
    for (var i = 1; i < 31; i++) {
      if (y[i] != 0xff) {
        allFf = false;
        break;
      }
    }
    if (allFf) return true;
  }
  return false;
}

/// [Ed25519.verify] of [signature] over [message], false at once where the
/// public key is weak ([isWeakEd25519PublicKey]) or the signature is not
/// 64 bytes.
Future<bool> verifyEd25519Strict(
  List<int> message, {
  required List<int> signature,
  required SimplePublicKey publicKey,
}) async {
  if (publicKey.type != KeyPairType.ed25519) return false;
  if (isWeakEd25519PublicKey(publicKey.bytes)) return false;
  if (signature.length != 64) return false;
  try {
    return await Ed25519().verify(
      message,
      signature: Signature(signature, publicKey: publicKey),
    );
  } catch (_) {
    return false;
  }
}
