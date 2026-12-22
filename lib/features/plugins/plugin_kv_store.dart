import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/utils/type_name.dart';

/// Maximum total bytes stored per plugin lineage (5 MiB, B1/Gap #7).
const int kPluginKvMaxTotalBytes = 5 * 1024 * 1024;

/// Maximum UTF-8 byte length of a single KV value (256 KiB).
const int kPluginKvMaxValueBytes = 256 * 1024;

/// Maximum number of keys per plugin lineage.
const int kPluginKvMaxKeys = 1000;

/// Maximum UTF-8 byte length of a key name.
const int kPluginKvMaxKeyBytes = 256;

/// Error thrown when a plugin exceeds its isolated local KV storage quotas.
class PluginKvQuotaException implements Exception, HasTypeName {
  const PluginKvQuotaException(this.code, this.message);
  final String code;
  final String message;

  @override
  String get typeName => 'PluginKvQuotaException';

  @override
  String toString() => 'PluginKvQuotaException($code): $message';
}

/// Isolated local-only encrypted key-value store for plugins, strictly partitioned by
/// [PluginLineageKey] (`(pluginId, publisherId)`) and EXCLUDED from vault sync (B1, B2).
///
/// Guarantees:
/// - Two plugins (or two publishers claiming the same pluginId) NEVER see each other's keys.
/// - Enforces 5 MB total cap, 256 KB single-value cap, and 1,000 max keys per lineage.
/// - When backed by [backingFile], ALL persisted bytes are authenticated AES-256-GCM ciphertext
///   (zero plaintext keys or values ever touch disk).
/// - Uninstalling a plugin wipes its entire namespace atomically and flushes the encrypted wipe.
class PluginKvStore {
  PluginKvStore({
    this.maxTotalBytes = kPluginKvMaxTotalBytes,
    this.maxValueBytes = kPluginKvMaxValueBytes,
    this.maxKeys = kPluginKvMaxKeys,
    this.backingFile,
    this.encryptionKey,
    this.encryptionKeyLoader,
  }) {
    if (backingFile != null && encryptionKey == null && encryptionKeyLoader == null) {
      throw ArgumentError(
        'PluginKvStore requires an AES-256-GCM encryptionKey or encryptionKeyLoader whenever backingFile is set.',
      );
    }
  }

  final int maxTotalBytes;
  final int maxValueBytes;
  final int maxKeys;

  /// Optional local-only encrypted persistence file (excluded from vault sync).
  final File? backingFile;

  /// Direct 256-bit AES-GCM key protecting [backingFile] at rest (primarily for tests).
  final SecretKey? encryptionKey;

  /// Asynchronous OS-keychain-backed key loader (used in production so no fixed key exists in code).
  final Future<SecretKey> Function()? encryptionKeyLoader;

  SecretKey? _resolvedKey;
  final _cipher = AesGcm.with256bits();
  final _namespaces = <String, Map<String, String>>{};
  final _usedBytes = <String, int>{};
  var _decryptFailed = false;
  var _damaged = false;
  Future<void> _persistChain = Future<void>.value();

  /// True when an existing encrypted [backingFile] could not be decrypted; writes refuse
  /// rather than silently overwriting unreadable user data.
  bool get isLockedOrCorrupted => _decryptFailed;

  /// True where [backingFile] was read, with the key, and is not what this
  /// store wrote: it will never open. False where only the key or the file
  /// could not be had for now ([loadFromDisk] again may open it).
  bool get isDamaged => _decryptFailed && _damaged;

  Future<SecretKey?> _getKey() async {
    if (encryptionKey != null) return encryptionKey;
    if (_resolvedKey != null) return _resolvedKey;
    final loader = encryptionKeyLoader;
    if (loader == null) return null;
    _resolvedKey = await loader();
    return _resolvedKey;
  }

  /// Leaves behind data whose key is gone for good, and starts empty.
  Future<void> startOver() async {
    _namespaces.clear();
    _usedBytes.clear();
    _resolvedKey = null;
    _decryptFailed = false;
    _damaged = false;
    final file = backingFile;
    if (file != null && file.existsSync()) await file.delete();
  }

  /// Decrypts and reloads persisted namespaces from [backingFile] (if present and authentic).
  /// Sets [isLockedOrCorrupted] true if the file exists on disk but cannot be decrypted.
  Future<bool> loadFromDisk() async {
    final file = backingFile;
    if (file == null || !file.existsSync()) {
      _decryptFailed = false;
      return false;
    }
    final SecretKey? key;
    final Uint8List bytesRead;
    _damaged = false;
    try {
      key = await _getKey();
      bytesRead = await file.readAsBytes();
    } catch (_) {
      _decryptFailed = true;
      return false;
    }
    if (key == null) {
      _decryptFailed = true;
      return false;
    }
    _damaged = true;
    try {
      final env = jsonDecode(utf8.decode(bytesRead));
      if (env is! Map<String, Object?> || env['v'] != 1 || env['alg'] != 'aes-256-gcm') {
        _decryptFailed = true;
        return false;
      }
      final box = SecretBox(
        base64Decode(env['ct'] as String),
        nonce: base64Decode(env['nonce'] as String),
        mac: Mac(base64Decode(env['mac'] as String)),
      );
      final plainBytes = await _cipher.decrypt(box, secretKey: key);
      final raw = jsonDecode(utf8.decode(plainBytes));
      if (raw is! Map<String, Object?>) {
        _decryptFailed = true;
        return false;
      }
      _namespaces.clear();
      _usedBytes.clear();
      for (final entry in raw.entries) {
        final nsVal = entry.value;
        if (nsVal is! Map) continue;
        final map = <String, String>{};
        var bytes = 0;
        for (final kv in nsVal.entries) {
          final k = '${kv.key}';
          final v = '${kv.value}';
          map[k] = v;
          bytes += utf8.encode(k).length + utf8.encode(v).length;
        }
        _namespaces[entry.key] = map;
        _usedBytes[entry.key] = bytes;
      }
      _decryptFailed = false;
      _damaged = false;
      return true;
    } catch (_) {
      _decryptFailed = true;
      return false;
    }
  }

  void _schedulePersist() {
    final file = backingFile;
    if (file == null || _decryptFailed) return;
    final snapshot = jsonEncode(_namespaces);
    _persistChain = _persistChain.then((_) async {
      try {
        final key = await _getKey();
        if (key == null) return;
        final nonce = _cipher.newNonce();
        final box = await _cipher.encrypt(
          utf8.encode(snapshot),
          secretKey: key,
          nonce: nonce,
        );
        final envelope = jsonEncode({
          'v': 1,
          'alg': 'aes-256-gcm',
          'nonce': base64Encode(box.nonce),
          'mac': base64Encode(box.mac.bytes),
          'ct': base64Encode(box.cipherText),
        });
        await file.parent.create(recursive: true);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(envelope, flush: true);
        // (In the old one's place at once: never a moment with neither.)
        await tmp.rename(file.path);
      } catch (_) {
        // Never poison _persistChain permanently after one transient keychain or I/O error.
      }
    });
  }

  /// Waits for all pending encrypted disk writes (including uninstall wipes) to complete.
  Future<void> flush() => _persistChain;

  String? get(PluginLineageKey lineage, String key) {
    _checkKey(key);
    return _namespaces[lineage.storageKey]?[key];
  }

  void set(PluginLineageKey lineage, String key, String value) {
    if (_decryptFailed) {
      throw const PluginKvQuotaException(
        'storage_locked',
        'Plugin encrypted storage could not be decrypted; refusing write to prevent overwriting existing data.',
      );
    }
    _checkKey(key);
    final keyBytes = utf8.encode(key).length;
    final valBytes = utf8.encode(value).length;
    if (valBytes > maxValueBytes) {
      throw PluginKvQuotaException(
        'value_too_large',
        'Plugin storage value exceeds the ${maxValueBytes ~/ 1024} KB per-key limit.',
      );
    }

    final nsKey = lineage.storageKey;
    final map = _namespaces.putIfAbsent(nsKey, () => <String, String>{});
    final existing = map[key];
    if (existing == null && map.length >= maxKeys) {
      throw PluginKvQuotaException(
        'too_many_keys',
        'Plugin storage exceeded the $maxKeys-key limit.',
      );
    }
    final oldEntryBytes = existing == null ? 0 : (keyBytes + utf8.encode(existing).length);
    final newEntryBytes = keyBytes + valBytes;
    final currentTotal = _usedBytes[nsKey] ?? 0;
    final nextTotal = currentTotal - oldEntryBytes + newEntryBytes;
    if (nextTotal > maxTotalBytes) {
      throw PluginKvQuotaException(
        'quota_exceeded',
        'Plugin storage exceeded the ${maxTotalBytes ~/ (1024 * 1024)} MB local quota.',
      );
    }
    map[key] = value;
    _usedBytes[nsKey] = nextTotal;
    _schedulePersist();
  }

  void delete(PluginLineageKey lineage, String key) {
    _checkKey(key);
    final nsKey = lineage.storageKey;
    final map = _namespaces[nsKey];
    if (map == null) return;
    final removed = map.remove(key);
    if (removed != null) {
      final delta = utf8.encode(key).length + utf8.encode(removed).length;
      _usedBytes[nsKey] = ((_usedBytes[nsKey] ?? 0) - delta).clamp(0, maxTotalBytes);
      _schedulePersist();
    }
  }

  List<String> listKeys(PluginLineageKey lineage) {
    final map = _namespaces[lineage.storageKey];
    if (map == null) return const [];
    final keys = map.keys.toList()..sort();
    return keys;
  }

  int bytesUsed(PluginLineageKey lineage) => _usedBytes[lineage.storageKey] ?? 0;

  /// Atomically wipes all stored keys for [lineage] (called on plugin uninstall) and schedules
  /// an encrypted disk flush.
  void wipe(PluginLineageKey lineage) {
    _namespaces.remove(lineage.storageKey);
    _usedBytes.remove(lineage.storageKey);
    _schedulePersist();
  }

  void _checkKey(String key) {
    if (key.isEmpty || utf8.encode(key).length > kPluginKvMaxKeyBytes) {
      throw const PluginKvQuotaException('bad_key', 'Plugin storage key must be 1 to 256 UTF-8 bytes.');
    }
  }
}
