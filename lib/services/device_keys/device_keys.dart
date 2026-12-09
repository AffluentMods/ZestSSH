// Device-bound SSH keys (5.3): a P-256 key made and kept inside this device's
// secure hardware (the Secure Enclave on an iPhone, iPad or Mac; the Android
// Keystore, StrongBox where the phone has it). It never leaves that chip and
// signs only after the person approves (Face ID, Touch ID, a fingerprint or
// the device passcode). The server sees an ordinary ecdsa-sha2-nistp256 key.


import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
// ignore: implementation_imports
import 'package:zest_ssh_core/src/hostkey/hostkey_ecdsa.dart' show SSHEcdsaPublicKey, SSHEcdsaSignature;
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/type_name.dart';

/// The SSH key type of every device key.
const kDeviceKeyType = 'ecdsa-sha2-nistp256';

/// What holds this device's keys, where any can be made.
enum DeviceKeyHardware {
  /// The Secure Enclave (iPhone, iPad, Mac).
  secureEnclave,

  /// Android's StrongBox, a secure chip of its own.
  strongBox,

  /// Android's trusted environment beside the main processor.
  trustedEnvironment,
}

/// Why a device key did not do what was asked.
enum DeviceKeyFailureKind {
  /// The person cancelled the prompt or did not approve.
  cancelled,

  /// This device has no secure hardware for keys, or it is turned off.
  unavailable,

  /// The key is not on this device any more (deleted, or the device reset).
  keyGone,

  /// Too many failed tries: the device locked biometrics for a while.
  lockedOut,

  /// No passcode or biometric is set up, which the key needs.
  notEnrolled,

  /// Anything else the platform said.
  failed,
}

class DeviceKeyFailure implements Exception, HasTypeName {
  const DeviceKeyFailure(this.kind, [this.detail]);

  final DeviceKeyFailureKind kind;
  final String? detail;

  static DeviceKeyFailure fromPlatform(PlatformException e) => DeviceKeyFailure(
        switch (e.code) {
          'cancelled' => DeviceKeyFailureKind.cancelled,
          'unavailable' => DeviceKeyFailureKind.unavailable,
          'keyGone' => DeviceKeyFailureKind.keyGone,
          'lockedOut' => DeviceKeyFailureKind.lockedOut,
          'notEnrolled' => DeviceKeyFailureKind.notEnrolled,
          _ => DeviceKeyFailureKind.failed,
        },
        e.message,
      );

  @override
  String toString() => 'DeviceKeyFailure(${kind.name}${detail == null ? '' : ': $detail'})';

  @override
  String get typeName => 'DeviceKeyFailure';
}

/// A key just made: its public point (X9.62, uncompressed, 65 bytes) and
/// what holds it.
class DeviceKeyCreated {
  const DeviceKeyCreated(this.publicPoint, this.hardware);

  final Uint8List publicPoint;
  final DeviceKeyHardware hardware;
}

/// The platform's side: the Secure Enclave or the Android Keystore.
abstract class DeviceKeyPlatform {
  /// What would hold a new key, or null where this device cannot make one.
  Future<DeviceKeyHardware?> hardware();

  /// Makes a key named [id] (the identity's id). Nothing is asked of the
  /// person here; using it asks every time.
  Future<DeviceKeyCreated> create(String id);

  /// The public point of key [id], or null where it is not on this device.
  Future<Uint8List?> publicPoint(String id);

  /// An ECDSA signature (DER) over SHA-256 of [data], after the person
  /// approves a prompt with [title] and [reason] shown.
  Future<Uint8List> sign(String id, Uint8List data, {required String title, required String reason});

  /// Deletes key [id]; nothing where there is none.
  Future<void> delete(String id);
}

/// Through the app's channel `zestssh/device_keys` (Swift and Kotlin).
class ChannelDeviceKeyPlatform implements DeviceKeyPlatform {
  const ChannelDeviceKeyPlatform();

  static const _channel = MethodChannel('zestssh/device_keys');

  Future<T?> _call<T>(String method, [Map<String, Object?>? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      throw DeviceKeyFailure.fromPlatform(e);
    } on MissingPluginException {
      throw const DeviceKeyFailure(DeviceKeyFailureKind.unavailable, 'no device keys on this platform');
    } on TypeError {
      // An answer of the wrong kind is a failure like any other.
      throw const DeviceKeyFailure(DeviceKeyFailureKind.failed, 'the platform answered with the wrong kind');
    }
  }

  @override
  Future<DeviceKeyHardware?> hardware() async {
    try {
      final name = await _call<String>('hardware');
      return DeviceKeyHardware.values.where((h) => h.name == name).firstOrNull;
    } on DeviceKeyFailure {
      return null;
    }
  }

  @override
  Future<DeviceKeyCreated> create(String id) async {
    final r = await _call<Map<Object?, Object?>>('create', {'id': id});
    final point = r?['publicPoint'];
    final hw = DeviceKeyHardware.values.where((h) => h.name == r?['hardware']).firstOrNull;
    if (point is! Uint8List || hw == null) {
      throw const DeviceKeyFailure(DeviceKeyFailureKind.failed, 'the platform gave no key');
    }
    return DeviceKeyCreated(point, hw);
  }

  @override
  Future<Uint8List?> publicPoint(String id) => _call<Uint8List>('publicPoint', {'id': id});

  @override
  Future<Uint8List> sign(String id, Uint8List data, {required String title, required String reason}) =>
      deviceKeyOnePromptAtATime(() async {
        final der = await _call<Uint8List>('sign', {'id': id, 'data': data, 'title': title, 'reason': reason});
        if (der == null) throw const DeviceKeyFailure(DeviceKeyFailureKind.failed, 'no signature');
        return der;
      });

  @override
  Future<void> delete(String id) => _call<void>('delete', {'id': id});
}

Future<void> _lastPrompt = Future.value();

/// One signature prompt at a time in this app: each waits for the one before
/// to be answered, so an approval always signs for the host its own prompt
/// named (two sessions that sign at once used to put two prompts up together,
/// and Android's prompts in one activity share their answer).
Future<T> deviceKeyOnePromptAtATime<T>(Future<T> Function() prompt) {
  final before = _lastPrompt;
  final done = Completer<void>();
  _lastPrompt = done.future;
  return before.then((_) => prompt()).whenComplete(done.complete);
}

/// A stand-in for tests.
@visibleForTesting
DeviceKeyPlatform? debugDeviceKeyPlatform;

DeviceKeyPlatform get deviceKeyPlatform => debugDeviceKeyPlatform ?? const ChannelDeviceKeyPlatform();

/// Erases the key [id] from this device's secure chip, once its identity is
/// gone. What the chip says is only logged: the identity is gone either way,
/// and a key left in the chip is one nothing names (its next make replaces
/// it).
Future<void> eraseDeviceKey(String id) async {
  try {
    await deviceKeyPlatform.delete(id);
  } catch (e) {
    AppLogger.warning('Device key: the chip did not erase a key (${e is DeviceKeyFailure ? e.kind.name : errorKind(e)})');
  }
}

/// The SSH public key of a device key, from its X9.62 uncompressed point.
SSHEcdsaPublicKey deviceKeyPublicKey(Uint8List point) {
  if (point.length != 65 || point[0] != 0x04) {
    throw const FormatException('not an uncompressed P-256 point');
  }
  return SSHEcdsaPublicKey(type: kDeviceKeyType, curveId: 'nistp256', q: Uint8List.fromList(point));
}

/// SSH's ECDSA signature from a DER one: SEQUENCE { INTEGER r, INTEGER s }.
/// Refuses anything else (a wrong tag, a length past the end, bytes left
/// over, a negative or out-of-range number).
SSHEcdsaSignature deviceKeySignature(Uint8List der) {
  var i = 0;
  int byte() {
    if (i >= der.length) throw const FormatException('DER signature cut short');
    return der[i++];
  }

  int length() {
    final first = byte();
    if (first < 0x80) return first;
    final n = first & 0x7f;
    if (n == 0 || n > 2) throw const FormatException('DER length not allowed');
    var len = 0;
    for (var k = 0; k < n; k++) {
      len = (len << 8) | byte();
    }
    if (len < 0x80) throw const FormatException('DER length not minimal');
    return len;
  }

  BigInt integer() {
    if (byte() != 0x02) throw const FormatException('DER: not an INTEGER');
    final len = length();
    if (len == 0 || len > 33 || i + len > der.length) throw const FormatException('DER INTEGER length');
    final bytes = der.sublist(i, i + len);
    i += len;
    if (bytes[0] & 0x80 != 0) throw const FormatException('DER INTEGER negative');
    if (len > 1 && bytes[0] == 0 && bytes[1] & 0x80 == 0) throw const FormatException('DER INTEGER not minimal');
    var v = BigInt.zero;
    for (final b in bytes) {
      v = (v << 8) | BigInt.from(b);
    }
    if (v == BigInt.zero || v >= _p256Order) throw const FormatException('ECDSA value out of range');
    return v;
  }

  if (byte() != 0x30) throw const FormatException('DER: not a SEQUENCE');
  final seqLen = length();
  if (i + seqLen != der.length) throw const FormatException('DER SEQUENCE length');
  final r = integer();
  final s = integer();
  if (i != der.length) throw const FormatException('DER: bytes left over');
  return SSHEcdsaSignature(kDeviceKeyType, r, s);
}

final _p256Order = BigInt.parse('ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551', radix: 16);
