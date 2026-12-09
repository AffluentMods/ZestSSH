import 'package:uuid/uuid.dart';
import 'package:zestssh/models/enums.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/services/device_keys/device_key_sign_in.dart';
import 'package:zestssh/services/device_keys/device_keys.dart';
import 'package:zestssh/utils/openssh_key_serializer.dart';

/// A key just made in this device's secure chip and saved as a key of the
/// app.
class MadeDeviceKey {
  const MadeDeviceKey({required this.id, required this.hardware, required this.publicLine, required this.fingerprint});

  final String id;
  final DeviceKeyHardware hardware;

  /// Its OpenSSH public key line, for a host's authorized_keys.
  final String publicLine;

  /// SHA256:..., as the app shows every key's.
  final String fingerprint;
}

/// Makes a key in this device's secure chip and saves it as the key [label]
/// that signs in as [username] (5.3): the chip's key is made under the new
/// identity's id, then the identity is saved with its public key (and never
/// a private one). Where the save fails, the chip's key is erased again.
/// Throws a [DeviceKeyFailure] where the chip makes none.
Future<MadeDeviceKey> makeDeviceKey(
  IdentityCrudNotifier crud, {
  required String label,
  required String username,
  DeviceKeyPlatform? platform,
}) async {
  final chip = platform ?? deviceKeyPlatform;
  // The id names the key in the chip: a UUID matches what the platforms
  // take ([A-Za-z0-9_-]{1,64}).
  final id = const Uuid().v4();
  final made = await chip.create(id);
  try {
    final line = deviceKeyPublicLine(made.publicPoint, label);
    final fingerprint = OpenSSHKeySerializer.fingerprintFromPublicKeyString(line);
    await crud.create(
      id: id,
      label: label,
      username: username,
      authMethod: AuthMethod.deviceKey.name,
      keyType: kDeviceKeyType,
      publicKeyFingerprint: fingerprint,
      publicKeyData: line,
    );
    return MadeDeviceKey(id: id, hardware: made.hardware, publicLine: line, fingerprint: fingerprint);
  } catch (_) {
    try {
      await chip.delete(id);
    } catch (_) {
      // The save's failure is the one said.
    }
    rethrow;
  }
}
