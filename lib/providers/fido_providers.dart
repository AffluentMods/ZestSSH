import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/services/fido/fido_key_pair.dart' show speaksToSecurityKeys;
import 'package:zestssh/services/fido/fido_signer.dart';

/// Whether this device makes a key on a security key itself: a phone or a
/// tablet ([speaksToSecurityKeys]) with a way to reach one (NFC, or USB on
/// Android). An iPad has neither for an app, and offered it all the same
/// (platform parity audit, November 2026). False while it is asked.
final makesKeysOnSecurityKeysProvider = FutureProvider<bool>((ref) async {
  if (!speaksToSecurityKeys) return false;
  return (await fidoSigner.platform.ways()).any;
});
