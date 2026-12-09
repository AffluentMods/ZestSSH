import 'dart:convert';
import 'dart:typed_data';

// ignore: implementation_imports
import 'package:zest_ssh_core/src/hostkey/hostkey_ecdsa.dart' show SSHEcdsaPublicKey;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/services/device_keys/device_key_pair.dart';
import 'package:zestssh/services/device_keys/device_keys.dart';

/// The OpenSSH public key line of a device key whose public point is
/// [point], with [comment] after it (spaces in it made dashes, as a line
/// has three fields): what its identity keeps, and what goes in a host's
/// authorized_keys.
String deviceKeyPublicLine(Uint8List point, String comment) {
  final blob = base64.encode(deviceKeyPublicKey(point).encode());
  final c = comment.trim().replaceAll(RegExp(r'\s+'), '-');
  return c.isEmpty ? '$kDeviceKeyType $blob' : '$kDeviceKeyType $blob $c';
}

/// The public point of a device key from the OpenSSH public key line its
/// identity keeps (`ecdsa-sha2-nistp256 <base64> <comment>`). Throws a
/// [FormatException] where there is none, or it is not a P-256 key.
Uint8List deviceKeyPointOf(String? publicKeyLine) {
  final parts = (publicKeyLine ?? '').trim().split(RegExp(r'\s+'));
  if (parts.length < 2 || parts[0] != kDeviceKeyType) {
    throw const FormatException('no ecdsa-sha2-nistp256 public key on file');
  }
  final SSHEcdsaPublicKey key;
  try {
    key = SSHEcdsaPublicKey.decode(Uint8List.fromList(base64.decode(parts[1])));
  } catch (e) {
    throw FormatException('the public key on file cannot be read: $e');
  }
  if (key.type != kDeviceKeyType) throw const FormatException('not a P-256 key');
  // Checks the point's form as well.
  deviceKeyPublicKey(key.q);
  return key.q;
}

/// The key pair a device key identity [id] signs in with, whose public key
/// line is [publicKeyLine]: each signature asks the person, on a prompt
/// naming [host] and the key [keyLabel]. Throws a [FormatException] where the
/// public key on file cannot be read.
DeviceKeyPair deviceKeyPairFor(
  AppLocalizations l10n, {
  required String id,
  required String? publicKeyLine,
  required String host,
  required String keyLabel,
  DeviceKeyPlatform? platform,
}) =>
    DeviceKeyPair(
      id: id,
      publicPoint: deviceKeyPointOf(publicKeyLine),
      title: l10n.deviceKeyPromptTitle,
      reason: l10n.deviceKeyPromptReason(host, keyLabel),
      platform: platform,
    );
