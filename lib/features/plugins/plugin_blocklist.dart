import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:zestssh/features/plugins/ed25519_strict.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';

/// Baseline blocklist sequence number shipped with ZestSSH 6.0 (prevents rollback below shipped baseline).
const int kBaselineBlocklistSeq = 1;

/// Canonical domain prefix for signed marketplace blocklists.
const String kBlocklistSignatureDomain = 'zestssh-blocklist-v1';

/// Signed marketplace revocation/blocklist payload (B1, B2).
class PluginBlocklist {
  const PluginBlocklist({
    required this.seq,
    required this.issuedAtUtc,
    required this.expiresAtUtc,
    this.revokedKeyIds = const {},
    this.blockedPluginIds = const {},
    this.blockedDigests = const {},
    this.reasons = const {},
    required this.signatureBase64,
  });

  final int seq;
  final DateTime issuedAtUtc;
  final DateTime expiresAtUtc;
  final Set<String> revokedKeyIds;
  final Set<String> blockedPluginIds;
  final Set<String> blockedDigests;
  final Map<String, String> reasons;
  final String signatureBase64;

  /// Canonical JSON payload covered by Ed25519 signature and equal-seq digest verification.
  String canonicalPayload() {
    final obj = {
      'domain': kBlocklistSignatureDomain,
      'seq': seq,
      'issuedAt': issuedAtUtc.toUtc().toIso8601String(),
      'expiresAt': expiresAtUtc.toUtc().toIso8601String(),
      'revokedKeyIds': revokedKeyIds.toList()..sort(),
      'blockedPluginIds': blockedPluginIds.toList()..sort(),
      'blockedDigests': blockedDigests.toList()..sort(),
      'reasons': Map.fromEntries(reasons.entries.toList()..sort((a, b) => a.key.compareTo(b.key))),
    };
    return jsonEncode(obj);
  }

  String get payloadSha256 => sha256.convert(utf8.encode(canonicalPayload())).toString();

  bool isStale(DateTime nowUtc) => nowUtc.toUtc().isAfter(expiresAtUtc);

  String? blockReasonFor({
    required String pluginId,
    required String packageDigestSha256,
    String? publisherKeyId,
    String? publisherPublicKeySha256,
    String? marketplaceKeyId,
    String? officialKeyId,
  }) {
    if (blockedPluginIds.contains(pluginId)) {
      return reasons[pluginId] ?? 'Plugin "$pluginId" has been disabled by the ZestSSH security blocklist.';
    }
    if (blockedDigests.contains(packageDigestSha256)) {
      return reasons[packageDigestSha256] ?? 'This plugin package version has been revoked by the ZestSSH security blocklist.';
    }
    if (publisherKeyId != null && revokedKeyIds.contains(publisherKeyId)) {
      return reasons[publisherKeyId] ?? 'The publisher signing key for this plugin has been revoked.';
    }
    if (publisherPublicKeySha256 != null && revokedKeyIds.contains(publisherPublicKeySha256)) {
      return reasons[publisherPublicKeySha256] ?? 'The publisher signing key for this plugin has been revoked.';
    }
    if (marketplaceKeyId != null && revokedKeyIds.contains(marketplaceKeyId)) {
      return reasons[marketplaceKeyId] ?? 'The operational signing key for this plugin has been revoked.';
    }
    if (officialKeyId != null && revokedKeyIds.contains(officialKeyId)) {
      return reasons[officialKeyId] ?? 'The official publisher certificate for this plugin has been revoked.';
    }
    return null;
  }

  Map<String, Object?> toJson() => {
        'seq': seq,
        'issuedAt': issuedAtUtc.toUtc().toIso8601String(),
        'expiresAt': expiresAtUtc.toUtc().toIso8601String(),
        'revokedKeyIds': revokedKeyIds.toList()..sort(),
        'blockedPluginIds': blockedPluginIds.toList()..sort(),
        'blockedDigests': blockedDigests.toList()..sort(),
        'reasons': reasons,
        'signature': signatureBase64,
      };

  static PluginBlocklist? tryFromJson(String rawJson) {
    try {
      final m = jsonDecode(rawJson);
      if (m is! Map<String, Object?>) return null;
      final seq = (m['seq'] as num?)?.toInt();
      final issued = DateTime.tryParse('${m['issuedAt'] ?? ''}');
      final expires = DateTime.tryParse('${m['expiresAt'] ?? ''}');
      final sig = m['signature'] as String?;
      if (seq == null || issued == null || expires == null || sig == null || sig.isEmpty) return null;
      return PluginBlocklist(
        seq: seq,
        issuedAtUtc: issued.toUtc(),
        expiresAtUtc: expires.toUtc(),
        revokedKeyIds: {for (final x in (m['revokedKeyIds'] as List? ?? const [])) '$x'},
        blockedPluginIds: {for (final x in (m['blockedPluginIds'] as List? ?? const [])) '$x'},
        blockedDigests: {for (final x in (m['blockedDigests'] as List? ?? const [])) '$x'},
        reasons: {
          for (final e in (m['reasons'] as Map? ?? const {}).entries) '${e.key}': '${e.value}',
        },
        signatureBase64: sig,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Why a plugin is off while the kept blocklist cannot be read. It goes on
/// again by itself once a good one was fetched.
const String kPluginBlocklistUnreadable =
    'The list of blocked plugins on this device could not be read. It is fetched again when this page opens with a connection.';

/// Manages rollback/freeze/corruption-protected offline plugin blocklist state (B1, B2).
class PluginBlocklistStore {
  PluginBlocklistStore({
    required SimplePublicKey pinnedRootPublicKey,
    this.baselineSeq = kBaselineBlocklistSeq,
    int? initialLastAcceptedSeq,
    String? initialLastAcceptedDigest,
    this.stateFile,
    DateTime Function()? clock,
  })  : _pinnedRoot = pinnedRootPublicKey,
        _lastAcceptedSeq = initialLastAcceptedSeq ?? (baselineSeq - 1),
        _lastAcceptedDigest = initialLastAcceptedDigest,
        _clock = clock ?? _nowUtc {
    _restoreWatermarkSync();
  }

  static DateTime _nowUtc() => DateTime.now().toUtc();

  final SimplePublicKey _pinnedRoot;
  final int baselineSeq;
  final File? stateFile;
  final DateTime Function() _clock;

  PluginBlocklist? _current;
  int _lastAcceptedSeq;
  String? _lastAcceptedDigest;
  DateTime? _lastAcceptedAtUtc;
  var _corrupted = false;

  PluginBlocklist? get current => _current;
  int get lastAcceptedSeq => _lastAcceptedSeq;
  String? get lastAcceptedDigest => _lastAcceptedDigest;

  /// Timestamp (UTC) of the last accepted signed blocklist (falls back to the
  /// cached list's `issuedAtUtc` when loaded from an older state snapshot).
  DateTime? get lastGoodAtUtc => _lastAcceptedAtUtc ?? _current?.issuedAtUtc;
  bool get isCorrupted => _corrupted;
  bool get isStale => _current != null && _current!.isStale(_clock());

  /// Synchronously restores the monotonic high-water mark (`seq` and `digest`) from [stateFile]
  /// on startup so rollback protection holds across restarts even before async verification runs.
  void _restoreWatermarkSync() {
    final file = stateFile;
    if (file == null || !file.existsSync()) return;
    try {
      final m = jsonDecode(file.readAsStringSync());
      if (m is! Map<String, Object?>) {
        _corrupted = true;
        return;
      }
      final seq = (m['lastAcceptedSeq'] as num?)?.toInt();
      final digest = m['lastAcceptedDigest'] as String?;
      if (seq != null && seq > _lastAcceptedSeq) {
        _lastAcceptedSeq = seq;
        _lastAcceptedDigest = digest;
      }
    } catch (_) {
      _corrupted = true;
    }
  }

  /// Loads and verifies the persisted blocklist snapshot from [stateFile] on startup.
  /// Restores high-water mark FIRST so a tampered body cannot roll back the accepted sequence.
  Future<bool> loadFromStateFile() async {
    final file = stateFile;
    if (file == null || !file.existsSync()) return false;
    _restoreWatermarkSync();
    try {
      final m = jsonDecode(await file.readAsString());
      if (m is! Map<String, Object?>) {
        _corrupted = true;
        _current = null;
        return false;
      }
      final rawJson = m['rawJson'] as String?;
      final expectedDigest = m['lastAcceptedDigest'] as String?;
      if (rawJson == null || rawJson.isEmpty) {
        _corrupted = true;
        _current = null;
        return false;
      }
      final ok = await loadCached(rawJson, expectedDigestSha256: expectedDigest);
      if (ok) {
        final rawAcceptedAt = m['lastAcceptedAtUtc'] as String?;
        final parsedAt = rawAcceptedAt != null ? DateTime.tryParse(rawAcceptedAt) : null;
        if (parsedAt != null) {
          _lastAcceptedAtUtc = parsedAt.toUtc();
        }
      }
      return ok;
    } catch (_) {
      _corrupted = true;
      _current = null;
      return false;
    }
  }

  void _persistState(String rawJson) {
    final file = stateFile;
    if (file == null) return;
    file.parent.createSync(recursive: true);
    final payload = jsonEncode({
      'lastAcceptedSeq': _lastAcceptedSeq,
      'lastAcceptedDigest': _lastAcceptedDigest,
      if (_lastAcceptedAtUtc != null) 'lastAcceptedAtUtc': _lastAcceptedAtUtc!.toUtc().toIso8601String(),
      'rawJson': rawJson,
    });
    final tmp = File('${file.path}.tmp');
    tmp.writeAsStringSync(payload, flush: true);
    // (In the old one's place at once: with neither, an older list would be taken again.)
    tmp.renameSync(file.path);
  }

  /// Loads persisted blocklist JSON on startup. If corrupted or failing signature verification,
  /// marks [isCorrupted] true so community plugins fail closed until the next valid signed update.
  /// Crucially preserves [_lastAcceptedSeq] and [_lastAcceptedDigest] so corruption recovery
  /// can NEVER roll back to an older signed revocation list.
  Future<bool> loadCached(String rawJson, {String? expectedDigestSha256}) async {
    final parsed = PluginBlocklist.tryFromJson(rawJson);
    if (parsed == null) {
      _corrupted = true;
      _current = null;
      return false;
    }
    if (parsed.seq < baselineSeq || parsed.seq < _lastAcceptedSeq) {
      _corrupted = true;
      _current = null;
      return false;
    }
    final digest = parsed.payloadSha256;
    if (expectedDigestSha256 != null && expectedDigestSha256 != digest) {
      _corrupted = true;
      _current = null;
      return false;
    }
    if (parsed.seq == _lastAcceptedSeq && _lastAcceptedDigest != null && digest != _lastAcceptedDigest) {
      _corrupted = true;
      _current = null;
      return false;
    }
    if (!await _verifySignature(parsed)) {
      _corrupted = true;
      _current = null;
      return false;
    }
    _current = parsed;
    if (parsed.seq > _lastAcceptedSeq || _lastAcceptedDigest == null) {
      _lastAcceptedSeq = parsed.seq;
      _lastAcceptedDigest = digest;
    }
    _corrupted = false;
    return true;
  }

  /// Applies a freshly fetched signed blocklist update.
  /// - Rejects invalid signature or `seq < baselineSeq`
  /// - Rejects rollback (`seq < lastAcceptedSeq`) EVEN during corruption recovery
  /// - Rejects equal `seq` if SHA-256 digest differs (prevents equivocation at same seq)
  /// - Recovers cleanly from a previously corrupted cache only when `seq >= lastAcceptedSeq`
  Future<({bool accepted, String? reason})> applyUpdate(String rawJson) async {
    final next = PluginBlocklist.tryFromJson(rawJson);
    if (next == null) return (accepted: false, reason: 'Blocklist payload is malformed.');
    if (next.seq < baselineSeq) {
      return (accepted: false, reason: 'Blocklist seq ${next.seq} is below baseline $baselineSeq.');
    }
    if (!await _verifySignature(next)) {
      return (accepted: false, reason: 'Blocklist Ed25519 signature verification failed.');
    }
    final nextDigest = next.payloadSha256;
    if (next.seq < _lastAcceptedSeq) {
      return (accepted: false, reason: 'Blocklist rollback rejected (seq ${next.seq} < $_lastAcceptedSeq).');
    }
    if (next.seq == _lastAcceptedSeq && _lastAcceptedDigest != null && nextDigest != _lastAcceptedDigest) {
      return (accepted: false, reason: 'Equal-seq blocklist digest mismatch rejected.');
    }
    _current = next;
    _lastAcceptedSeq = next.seq;
    _lastAcceptedDigest = nextDigest;
    _lastAcceptedAtUtc = _clock().toUtc();
    _corrupted = false;
    _persistState(rawJson);
    return (accepted: true, reason: null);
  }

  /// Checks whether a plugin is allowed to run under current blocklist state.
  /// When the cached blocklist is corrupted, community plugins fail CLOSED while bundled
  /// Official plugins continue operating until the next valid download recovers the cache.
  String? checkAllowed({
    required String pluginId,
    required PluginTrustTier trustTier,
    required String packageDigestSha256,
    String? publisherKeyId,
    String? publisherPublicKeySha256,
    String? marketplaceKeyId,
    String? officialKeyId,
  }) {
    if (_corrupted) {
      if (trustTier != PluginTrustTier.official) {
        return kPluginBlocklistUnreadable;
      }
      return null;
    }
    return _current?.blockReasonFor(
      pluginId: pluginId,
      packageDigestSha256: packageDigestSha256,
      publisherKeyId: publisherKeyId,
      publisherPublicKeySha256: publisherPublicKeySha256,
      marketplaceKeyId: marketplaceKeyId,
      officialKeyId: officialKeyId,
    );
  }

  Future<bool> _verifySignature(PluginBlocklist list) async {
    try {
      final sigBytes = base64Decode(list.signatureBase64);
      return await verifyEd25519Strict(
        utf8.encode(list.canonicalPayload()),
        signature: sigBytes,
        publicKey: _pinnedRoot,
      );
    } catch (_) {
      return false;
    }
  }
}

/// Signs a [PluginBlocklist] with [rootKeyPair] (for tests and marketplace backend tooling).
Future<String> signPluginBlocklist({
  required int seq,
  required DateTime issuedAtUtc,
  required DateTime expiresAtUtc,
  required SimpleKeyPair rootKeyPair,
  Set<String> revokedKeyIds = const {},
  Set<String> blockedPluginIds = const {},
  Set<String> blockedDigests = const {},
  Map<String, String> reasons = const {},
}) async {
  final draft = PluginBlocklist(
    seq: seq,
    issuedAtUtc: issuedAtUtc.toUtc(),
    expiresAtUtc: expiresAtUtc.toUtc(),
    revokedKeyIds: revokedKeyIds,
    blockedPluginIds: blockedPluginIds,
    blockedDigests: blockedDigests,
    reasons: reasons,
    signatureBase64: '',
  );
  final sig = await Ed25519().sign(utf8.encode(draft.canonicalPayload()), keyPair: rootKeyPair);
  final signed = PluginBlocklist(
    seq: seq,
    issuedAtUtc: issuedAtUtc.toUtc(),
    expiresAtUtc: expiresAtUtc.toUtc(),
    revokedKeyIds: revokedKeyIds,
    blockedPluginIds: blockedPluginIds,
    blockedDigests: blockedDigests,
    reasons: reasons,
    signatureBase64: base64Encode(sig.bytes),
  );
  return jsonEncode(signed.toJson());
}
