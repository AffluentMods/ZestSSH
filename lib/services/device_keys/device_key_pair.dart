import 'dart:typed_data';

import 'package:zest_ssh_core/dartssh2.dart';
// ignore: implementation_imports
import 'package:zest_ssh_core/src/ssh_hostkey.dart' as core_hk;
import 'package:zestssh/services/device_keys/device_keys.dart';
import 'package:zestssh/utils/error_kind.dart';

/// The app ended the sign-in itself: the device key did not sign ([failure]
/// says why). As with a security key, nothing else (a saved password, another
/// key) is tried in its place: a person who cancelled meant no.
class DeviceKeySignInAborted extends SSHAuthAbortError {
  DeviceKeySignInAborted(this.failure)
      : super('The key on this device did not sign (${failure.kind.name}'
            '${failure.detail == null ? '' : ': ${failure.detail}'}). No other way of signing in was tried in its place.');

  final DeviceKeyFailure failure;
}

/// A device key as SSH signs in with it: the public key here, the private
/// key in the device's secure hardware, asked through [platform] for each
/// signature with [title] and [reason] on the prompt.
class DeviceKeyPair extends SSHKeyPair {
  DeviceKeyPair(
      {required this.id,
      required Uint8List publicPoint,
      required this.title,
      required this.reason,
      DeviceKeyPlatform? platform})
      : _public = deviceKeyPublicKey(publicPoint),
        _platform = platform;

  /// The identity's id, which names the key on the device.
  final String id;

  /// The prompt's title and what it says it is for (the host being signed
  /// in to), in the person's language.
  final String title;
  final String reason;

  final core_hk.SSHHostKey _public;
  final DeviceKeyPlatform? _platform;

  @override
  String get name => kDeviceKeyType;

  @override
  String get type => kDeviceKeyType;

  @override
  core_hk.SSHHostKey toPublicKey() => _public;

  @override
  SSHSignature sign(Uint8List data) => throw UnsupportedError(
        'DeviceKeyPair.sign(): a device key signs with signAsync(): it waits for the person to approve.',
      );

  @override
  Future<SSHSignature> signAsync(Uint8List data) async {
    // Whatever goes wrong ends the sign-in: nothing may fall through to
    // "try the next way".
    try {
      final der = await (_platform ?? deviceKeyPlatform).sign(id, data, title: title, reason: reason);
      return deviceKeySignature(der);
    } on DeviceKeyFailure catch (failure) {
      throw DeviceKeySignInAborted(failure);
    } on FormatException catch (e) {
      throw DeviceKeySignInAborted(DeviceKeyFailure(DeviceKeyFailureKind.failed, 'unreadable signature: ${e.message}'));
    } catch (e) {
      // Anything else too: a sign-in that falls through to another way after
      // the device key failed is the one thing this must never do.
      throw DeviceKeySignInAborted(DeviceKeyFailure(DeviceKeyFailureKind.failed, errorKind(e)));
    }
  }

  /// A device key has no private part that can be written anywhere.
  @override
  String toPem() => throw UnsupportedError('A key on this device cannot be exported.');
}
