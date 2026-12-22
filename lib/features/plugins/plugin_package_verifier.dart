import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show Archive, ArchiveFile, ZipEncoder;
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:zestssh/features/plugins/ed25519_strict.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';
import 'package:zestssh/utils/type_name.dart';

/// Maximum uncompressed size of a `.zestplugin` ZIP archive (4 MiB).
const int kPluginArchiveMaxBytes = 4 * 1024 * 1024;

/// Maximum number of files inside a `.zestplugin` ZIP archive.
const int kPluginArchiveMaxFiles = 64;

/// Canonical domain prefix bound into every plugin Ed25519 signature.
const String kPluginSignatureDomain = 'zestssh-plugin-v1';

/// Error thrown when a `.zestplugin` archive fails structural, manifest, or cryptographic verification.
class PluginVerificationException implements Exception, HasTypeName {
  const PluginVerificationException(this.code, this.message);

  final String code;
  final String message;

  @override
  String get typeName => 'PluginVerificationException';

  @override
  String toString() => 'PluginVerificationException($code): $message';
}

/// An operational signing key certificate signed by a pinned offline root Ed25519 key.
class OperationalKeyCert {
  const OperationalKeyCert({
    required this.keyId,
    required this.role,
    required this.publicKeyBase64,
    required this.expiresAtUtc,
    required this.rootSignatureBase64,
  });

  final String keyId;

  /// Must be 'marketplace_review' or 'official_publisher'.
  final String role;
  final String publicKeyBase64;
  final DateTime expiresAtUtc;
  final String rootSignatureBase64;

  Uint8List canonicalBytes() => Uint8List.fromList(
        utf8.encode('$kPluginSignatureDomain:keycert\n$keyId\n$role\n$publicKeyBase64\n${expiresAtUtc.toUtc().toIso8601String()}\n'),
      );

  Map<String, Object?> toJson() => {
        'keyId': keyId,
        'role': role,
        'publicKey': publicKeyBase64,
        'expiresAt': expiresAtUtc.toUtc().toIso8601String(),
        'rootSignature': rootSignatureBase64,
      };

  static OperationalKeyCert? fromJson(Object? raw) {
    if (raw is! Map<String, Object?>) return null;
    final keyId = raw['keyId'] as String?;
    final role = raw['role'] as String?;
    final pk = raw['publicKey'] as String?;
    final exp = DateTime.tryParse('${raw['expiresAt'] ?? ''}');
    final sig = raw['rootSignature'] as String?;
    if (keyId == null || role == null || pk == null || exp == null || sig == null) return null;
    return OperationalKeyCert(
      keyId: keyId,
      role: role,
      publicKeyBase64: pk,
      expiresAtUtc: exp.toUtc(),
      rootSignatureBase64: sig,
    );
  }
}

/// Verified `.zestplugin` package ready for installation or runtime execution.
class VerifiedPluginPackage {
  const VerifiedPluginPackage({
    required this.manifest,
    required this.lineage,
    required this.trustTier,
    required this.packageDigestSha256,
    required this.files,
    this.publisherKeyId,
    this.publisherPublicKeySha256,
    this.marketplaceKeyId,
    this.officialKeyId,
  });

  final PluginManifest manifest;
  final PluginLineageKey lineage;
  final PluginTrustTier trustTier;
  final String packageDigestSha256;
  final Map<String, Uint8List> files;
  final String? publisherKeyId;
  final String? publisherPublicKeySha256;
  final String? marketplaceKeyId;
  final String? officialKeyId;

  String get entrySource => utf8.decode(files[manifest.entry]!, allowMalformed: false);
}

/// Verifies `.zestplugin` ZIP archives against zip-slip/zip-bomb/duplicate/symlink attacks,
/// validates `manifest.json`, and checks dual-role Ed25519 signatures (publisher + marketplace review)
/// chained to the pinned offline root public key (B1, B2).
class PluginPackageVerifier {
  PluginPackageVerifier({
    required SimplePublicKey pinnedRootPublicKey,
    DateTime Function()? clock,
  })  : _pinnedRoot = pinnedRootPublicKey,
        _clock = clock ?? _nowUtc;

  static DateTime _nowUtc() => DateTime.now().toUtc();

  final SimplePublicKey _pinnedRoot;
  final DateTime Function() _clock;

  /// Computes canonical archive member digest bytes covering every archive member EXCEPT `SIGNATURE`.
  static ({String packageDigest, String memberTable}) computeCanonicalMembers(Map<String, Uint8List> files) {
    final names = files.keys.where((k) => k != 'SIGNATURE').toList()..sort();
    final tableBuf = StringBuffer();
    for (final name in names) {
      final bytes = files[name]!;
      final digest = sha256.convert(bytes).toString();
      tableBuf.writeln('$name\t${bytes.length}\t$digest');
    }
    final table = tableBuf.toString();
    final packageDigest = sha256.convert(utf8.encode(table)).toString();
    return (packageDigest: packageDigest, memberTable: table);
  }

  /// Canonical payload bytes signed by the publisher (`role: "publisher"`), binding
  /// [publisherKeyId] cryptographically so editing `publisherKeyId` cannot evade revocation.
  static Uint8List publisherSigningPayload({
    required String pluginId,
    required String publisherId,
    required String publisherKeyId,
    required String version,
    required String memberTable,
  }) =>
      Uint8List.fromList(
        utf8.encode('$kPluginSignatureDomain\npublisher\n$pluginId\n$publisherId\n$publisherKeyId\n$version\n$memberTable'),
      );

  /// Canonical payload bytes signed by the marketplace (`role: "marketplace_review"`), binding
  /// review tier strictly to `(pluginId, version, publisherId, publisherKeyId, reviewTier, packageDigest)`.
  static Uint8List marketplaceSigningPayload({
    required String pluginId,
    required String publisherId,
    required String publisherKeyId,
    required String version,
    required PluginTrustTier reviewTier,
    required String packageDigest,
  }) =>
      Uint8List.fromList(
        utf8.encode('$kPluginSignatureDomain\nmarketplace_review\n$pluginId\n$publisherId\n$publisherKeyId\n$version\n${reviewTier.id}\n$packageDigest\n'),
      );

  /// Extracts and strictly validates ZIP archive entries using a bounded streaming parser
  /// and streaming raw-DEFLATE inflater with a hard byte ceiling on ACTUAL decompressed output
  /// (so a crafted zip bomb with lying header sizes aborts immediately without expanding in RAM).
  static Map<String, Uint8List> extractSafeZip(Uint8List zipBytes) {
    if (zipBytes.isEmpty) {
      throw const PluginVerificationException('bad_archive', 'Plugin archive is empty.');
    }
    if (zipBytes.length > kPluginArchiveMaxBytes) {
      throw const PluginVerificationException('archive_too_large', 'Archive compressed size exceeds 4 MB limit.');
    }

    final bd = ByteData.sublistView(zipBytes);
    // 1. Locate End of Central Directory record (0x06054b50) within last 65,557 bytes.
    final minEocdPos = (zipBytes.length - 65557).clamp(0, zipBytes.length);
    var eocdOffset = -1;
    for (var pos = zipBytes.length - 22; pos >= minEocdPos; pos--) {
      if (bd.getUint32(pos, Endian.little) == 0x06054b50) {
        final commentLen = bd.getUint16(pos + 20, Endian.little);
        if (pos + 22 + commentLen == zipBytes.length) {
          eocdOffset = pos;
          break;
        }
      }
    }
    if (eocdOffset < 0) {
      throw const PluginVerificationException('bad_archive', 'Invalid or corrupted .zestplugin ZIP archive.');
    }

    final diskNo = bd.getUint16(eocdOffset + 4, Endian.little);
    final cdDiskNo = bd.getUint16(eocdOffset + 6, Endian.little);
    final totalEntries = bd.getUint16(eocdOffset + 10, Endian.little);
    final cdSize = bd.getUint32(eocdOffset + 12, Endian.little);
    final cdOffset = bd.getUint32(eocdOffset + 16, Endian.little);
    if (diskNo != 0 || cdDiskNo != 0 || cdOffset + cdSize > eocdOffset) {
      throw const PluginVerificationException('bad_archive', 'Invalid or multi-disk ZIP central directory.');
    }
    if (totalEntries > kPluginArchiveMaxFiles * 2) {
      throw const PluginVerificationException('too_many_files', 'Archive exceeds maximum entry count.');
    }

    final files = <String, Uint8List>{};
    final lowerSeen = <String>{};
    var totalBytes = 0;
    var cursor = cdOffset;

    for (var i = 0; i < totalEntries; i++) {
      if (cursor + 46 > cdOffset + cdSize || bd.getUint32(cursor, Endian.little) != 0x02014b50) {
        throw const PluginVerificationException('bad_archive', 'Corrupted ZIP central directory header.');
      }
      final flags = bd.getUint16(cursor + 8, Endian.little);
      final method = bd.getUint16(cursor + 10, Endian.little);
      final expectedCrc = bd.getUint32(cursor + 16, Endian.little);
      final compSize = bd.getUint32(cursor + 20, Endian.little);
      final uncompSize = bd.getUint32(cursor + 24, Endian.little);
      final nameLen = bd.getUint16(cursor + 28, Endian.little);
      final extraLen = bd.getUint16(cursor + 30, Endian.little);
      final commentLen = bd.getUint16(cursor + 32, Endian.little);
      final extAttrs = bd.getUint32(cursor + 38, Endian.little);
      final localOffset = bd.getUint32(cursor + 42, Endian.little);

      final nameStart = cursor + 46;
      final nextCursor = nameStart + nameLen + extraLen + commentLen;
      if (nextCursor > cdOffset + cdSize) {
        throw const PluginVerificationException('bad_archive', 'Truncated ZIP central directory entry.');
      }
      cursor = nextCursor;

      // Reject encrypted entries (bit 0).
      if ((flags & 0x0001) != 0) {
        throw const PluginVerificationException('bad_archive', 'Encrypted ZIP entries are not supported.');
      }
      // Reject Unix symlinks (S_IFLNK = 0xA000 in upper 16 bits of external attributes).
      final unixMode = (extAttrs >> 16) & 0xF000;
      if (unixMode == 0xA000) {
        throw const PluginVerificationException('symlink_rejected', 'Plugin archives must not contain symbolic links.');
      }

      final String rawName;
      try {
        rawName = utf8.decode(zipBytes.sublist(nameStart, nameStart + nameLen), allowMalformed: false);
      } on FormatException {
        throw const PluginVerificationException('bad_path', 'Archive contains a non-UTF-8 entry name.');
      }
      if (rawName.endsWith('/')) continue; // directory entry

      // (A tab or a line break in a name would make the table that is signed read as another
      // package's: one name could stand for a file, its length and its digest.)
      if (rawName.isEmpty || _control.hasMatch(rawName)) {
        throw const PluginVerificationException('bad_path', 'Archive contains an empty path or one with control characters.');
      }
      if (rawName.contains(r'\') || rawName.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(rawName)) {
        throw PluginVerificationException('bad_path', 'Archive entry "$rawName" uses backslashes, drive letter, or absolute path.');
      }
      final segments = rawName.split('/');
      if (segments.any((s) => s.isEmpty || s == '.' || s == '..')) {
        throw PluginVerificationException('path_traversal', 'Archive entry "$rawName" contains invalid traversal segments.');
      }
      if (files.containsKey(rawName)) {
        throw PluginVerificationException('duplicate_entry', 'Archive contains duplicate entry "$rawName".');
      }
      final lower = rawName.toLowerCase();
      if (!lowerSeen.add(lower)) {
        throw PluginVerificationException('case_collision', 'Archive contains case-colliding paths for "$rawName".');
      }
      if (files.length >= kPluginArchiveMaxFiles) {
        throw const PluginVerificationException('too_many_files', 'Archive exceeds maximum of $kPluginArchiveMaxFiles files.');
      }

      // Check declared header size BEFORE decompressing.
      final remainingBudget = kPluginArchiveMaxBytes - totalBytes;
      if (uncompSize > remainingBudget) {
        throw const PluginVerificationException('archive_too_large', 'Archive uncompressed size exceeds 4 MB limit.');
      }

      // Parse Local File Header (0x04034b50) to locate the compressed payload slice.
      if (localOffset + 30 > zipBytes.length || bd.getUint32(localOffset, Endian.little) != 0x04034b50) {
        throw const PluginVerificationException('bad_archive', 'Corrupted ZIP local file header.');
      }
      final localNameLen = bd.getUint16(localOffset + 26, Endian.little);
      final localExtraLen = bd.getUint16(localOffset + 28, Endian.little);
      final localNameStart = localOffset + 30;
      final dataStart = localNameStart + localNameLen + localExtraLen;
      final dataEnd = dataStart + compSize;
      if (dataEnd > zipBytes.length) {
        throw const PluginVerificationException('bad_archive', 'Truncated ZIP entry payload.');
      }
      final String localName;
      try {
        localName = utf8.decode(zipBytes.sublist(localNameStart, localNameStart + localNameLen), allowMalformed: false);
      } on FormatException {
        throw const PluginVerificationException('bad_path', 'Archive local header contains a non-UTF-8 entry name.');
      }
      if (localName != rawName) {
        throw PluginVerificationException(
          'bad_archive',
          'ZIP local header name "$localName" disagrees with central directory "$rawName".',
        );
      }

      final Uint8List bytes;
      if (method == 0) {
        if (compSize > remainingBudget) {
          throw const PluginVerificationException('archive_too_large', 'Archive uncompressed size exceeds 4 MB limit.');
        }
        bytes = Uint8List.fromList(zipBytes.sublist(dataStart, dataEnd));
      } else if (method == 8) {
        bytes = _inflateBounded(zipBytes, dataStart, dataEnd, remainingBudget);
      } else {
        throw PluginVerificationException('bad_archive', 'Unsupported ZIP compression method $method.');
      }

      if (_crc32(bytes) != expectedCrc) {
        throw PluginVerificationException('bad_archive', 'CRC-32 mismatch for archive entry "$rawName".');
      }
      totalBytes += bytes.length;
      if (totalBytes > kPluginArchiveMaxBytes) {
        throw const PluginVerificationException('archive_too_large', 'Archive uncompressed size exceeds 4 MB limit.');
      }
      files[rawName] = bytes;
    }

    if (!files.containsKey('manifest.json')) {
      throw const PluginVerificationException('missing_manifest', 'Archive is missing manifest.json.');
    }
    return files;
  }

  static final _control = RegExp(r'[\x00-\x1f\x7f]');

  /// Inflates raw DEFLATE bytes in 8 KiB chunks with a hard byte ceiling on actual decompressed output.
  static Uint8List _inflateBounded(Uint8List src, int start, int end, int maxBytes) {
    final sink = _BoundedByteSink(maxBytes);
    final conv = ZLibDecoder(raw: true).startChunkedConversion(sink);
    try {
      const chunk = 8192;
      for (var pos = start; pos < end; pos += chunk) {
        final stop = (pos + chunk < end) ? pos + chunk : end;
        conv.add(Uint8List.sublistView(src, pos, stop));
      }
      conv.close();
    } on PluginVerificationException {
      rethrow;
    } catch (_) {
      throw const PluginVerificationException('bad_archive', 'Corrupted DEFLATE stream in plugin archive.');
    }
    return sink.takeBytes();
  }

  static final Uint32List _crc32Table = () {
    final t = Uint32List(256);
    for (var i = 0; i < 256; i++) {
      var c = i;
      for (var k = 0; k < 8; k++) {
        c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
      }
      t[i] = c;
    }
    return t;
  }();

  static int _crc32(Uint8List bytes) {
    var crc = 0xFFFFFFFF;
    for (var i = 0; i < bytes.length; i++) {
      crc = _crc32Table[(crc ^ bytes[i]) & 0xFF] ^ (crc >>> 8);
    }
    return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }

  /// Verifies a `.zestplugin` archive. When [allowSideload] is true and no `SIGNATURE` entry is
  /// present, produces a `PluginTrustTier.sideload` package with an isolated `unsigned-local:<sideloadInstallId>`
  /// lineage (and STILL rejects `com.affluentlabs.*` reserved IDs!).
  Future<VerifiedPluginPackage> verify(
    Uint8List zipBytes, {
    bool allowSideload = false,
    String? sideloadInstallId,
    Set<String> revokedKeyIds = const {},
    bool alreadyInstalled = false,
  }) async {
    final files = extractSafeZip(zipBytes);
    final manifestJson = utf8.decode(files['manifest.json']!, allowMalformed: false);
    final (manifest, manifestErrors) = PluginManifest.parse(manifestJson);
    if (manifest == null || manifestErrors.isNotEmpty) {
      throw PluginVerificationException('bad_manifest', manifestErrors.join(' '));
    }
    if (!files.containsKey(manifest.entry)) {
      throw PluginVerificationException('missing_entry', 'Manifest entry "${manifest.entry}" is missing from archive.');
    }

    final (:packageDigest, :memberTable) = computeCanonicalMembers(files);
    final sigBytes = files['SIGNATURE'];

    if (sigBytes == null) {
      if (!allowSideload) {
        throw const PluginVerificationException('missing_signature', 'Marketplace plugin archive is missing SIGNATURE.');
      }
      if (manifest.usesOfficialNamespace) {
        throw const PluginVerificationException(
          'reserved_namespace',
          'The com.affluentlabs.* namespace is reserved strictly for signed Official plugins.',
        );
      }
      final installToken = sideloadInstallId ?? 'local-${DateTime.now().microsecondsSinceEpoch}';
      return VerifiedPluginPackage(
        manifest: manifest,
        lineage: PluginLineageKey(pluginId: manifest.id, publisherId: 'unsigned-local:$installToken'),
        trustTier: PluginTrustTier.sideload,
        packageDigestSha256: packageDigest,
        files: files,
      );
    }

    final Object? sigDecoded;
    try {
      sigDecoded = jsonDecode(utf8.decode(sigBytes, allowMalformed: false));
    } catch (_) {
      throw const PluginVerificationException('bad_signature', 'SIGNATURE is not valid JSON.');
    }
    if (sigDecoded is! Map<String, Object?>) {
      throw const PluginVerificationException('bad_signature', 'SIGNATURE root must be a JSON object.');
    }

    final publisherId = (sigDecoded['publisherId'] as String?)?.trim() ?? '';
    final publisherKeyId = (sigDecoded['publisherKeyId'] as String?)?.trim() ?? '';
    final publisherPublicKeyB64 = (sigDecoded['publisherPublicKey'] as String?)?.trim() ?? '';
    final publisherSigB64 = (sigDecoded['publisherSignature'] as String?)?.trim() ?? '';
    final publisherRole = (sigDecoded['publisherRole'] as String?)?.trim() ?? '';

    final mktCert = OperationalKeyCert.fromJson(sigDecoded['marketplaceCert']);
    final mktSigB64 = (sigDecoded['marketplaceSignature'] as String?)?.trim() ?? '';
    final mktRole = (sigDecoded['marketplaceRole'] as String?)?.trim() ?? '';
    final reviewTier = PluginTrustTier.byId(sigDecoded['reviewTier'] as String?);

    if (publisherId.isEmpty ||
        publisherKeyId.isEmpty ||
        // Each is a line of what is signed.
        _control.hasMatch(publisherId) ||
        _control.hasMatch(publisherKeyId) ||
        publisherPublicKeyB64.isEmpty ||
        publisherSigB64.isEmpty ||
        mktCert == null ||
        mktSigB64.isEmpty ||
        reviewTier == null ||
        reviewTier == PluginTrustTier.sideload) {
      throw const PluginVerificationException('bad_signature', 'SIGNATURE is missing required publisher or marketplace fields.');
    }
    if (publisherRole != 'publisher' || mktRole != 'marketplace_review') {
      throw const PluginVerificationException('role_mismatch', 'SIGNATURE roles are invalid or swapped.');
    }
    final pubKeyRawBytes = base64Decode(publisherPublicKeyB64);
    final pubKeyFingerprint = sha256.convert(pubKeyRawBytes).toString();
    if (revokedKeyIds.contains(publisherKeyId) ||
        revokedKeyIds.contains(pubKeyFingerprint) ||
        revokedKeyIds.contains(publisherPublicKeyB64) ||
        revokedKeyIds.contains(mktCert.keyId)) {
      throw const PluginVerificationException('revoked_key', 'Plugin signing key has been revoked.');
    }

    // A certificate's end is for what is newly installed. A package installed
    // while it was good stays good, as signed code does: without this every
    // installed plugin would stop on the day the certificate ends. A key that
    // must not be trusted any more is revoked by the blocklist instead.
    final now = _clock();
    if (!alreadyInstalled && now.isAfter(mktCert.expiresAtUtc)) {
      throw const PluginVerificationException('expired_key', 'Marketplace operational signing certificate has expired.');
    }
    if (mktCert.role != 'marketplace_review') {
      throw const PluginVerificationException('role_mismatch', 'Marketplace certificate role must be marketplace_review.');
    }

    // 1. Verify marketplace operational key certificate against pinned offline root key.
    final certOk = await _verifyEd25519(
      message: mktCert.canonicalBytes(),
      signatureB64: mktCert.rootSignatureBase64,
      publicKey: _pinnedRoot,
    );
    if (!certOk) {
      throw const PluginVerificationException('bad_cert', 'Marketplace operational key certificate failed root verification.');
    }

    // 2. Verify publisher signature over canonical archive members with role "publisher".
    final pubKey = SimplePublicKey(pubKeyRawBytes, type: KeyPairType.ed25519);
    final pubPayload = publisherSigningPayload(
      pluginId: manifest.id,
      publisherId: publisherId,
      publisherKeyId: publisherKeyId,
      version: manifest.version,
      memberTable: memberTable,
    );
    final pubOk = await _verifyEd25519(
      message: pubPayload,
      signatureB64: publisherSigB64,
      publicKey: pubKey,
    );
    if (!pubOk) {
      throw const PluginVerificationException('bad_publisher_signature', 'Publisher Ed25519 signature verification failed.');
    }

    // 3. Verify marketplace attestation over (pluginId, publisherId, publisherKeyId, version, reviewTier, packageDigest).
    final mktPubKey = SimplePublicKey(base64Decode(mktCert.publicKeyBase64), type: KeyPairType.ed25519);
    final mktPayload = marketplaceSigningPayload(
      pluginId: manifest.id,
      publisherId: publisherId,
      publisherKeyId: publisherKeyId,
      version: manifest.version,
      reviewTier: reviewTier,
      packageDigest: packageDigest,
    );
    final mktOk = await _verifyEd25519(
      message: mktPayload,
      signatureB64: mktSigB64,
      publicKey: mktPubKey,
    );
    if (!mktOk) {
      throw const PluginVerificationException('bad_marketplace_signature', 'Marketplace attestation signature verification failed.');
    }

    // 4. Enforce reserved Official namespace AND Official publisher certificate chain.
    String? verifiedOfficialKeyId;
    if (manifest.usesOfficialNamespace || reviewTier == PluginTrustTier.official) {
      if (publisherId != kOfficialPublisherId || reviewTier != PluginTrustTier.official) {
        throw const PluginVerificationException(
          'reserved_namespace',
          'com.affluentlabs.* plugins must carry publisherId "$kOfficialPublisherId" and Official signature chain.',
        );
      }
      final officialCert = OperationalKeyCert.fromJson(sigDecoded['officialPublisherCert']);
      if (officialCert == null ||
          officialCert.role != 'official_publisher' ||
          officialCert.publicKeyBase64 != publisherPublicKeyB64 ||
          (!alreadyInstalled && now.isAfter(officialCert.expiresAtUtc)) ||
          revokedKeyIds.contains(officialCert.keyId)) {
        throw const PluginVerificationException(
          'bad_official_cert',
          'Official plugin is missing a valid non-expired official publisher certificate.',
        );
      }
      final offOk = await _verifyEd25519(
        message: officialCert.canonicalBytes(),
        signatureB64: officialCert.rootSignatureBase64,
        publicKey: _pinnedRoot,
      );
      if (!offOk) {
        throw const PluginVerificationException('bad_official_cert', 'Official publisher certificate failed root verification.');
      }
      verifiedOfficialKeyId = officialCert.keyId;
    }

    return VerifiedPluginPackage(
      manifest: manifest,
      lineage: PluginLineageKey(pluginId: manifest.id, publisherId: publisherId),
      trustTier: reviewTier,
      packageDigestSha256: packageDigest,
      files: files,
      publisherKeyId: publisherKeyId,
      publisherPublicKeySha256: pubKeyFingerprint,
      marketplaceKeyId: mktCert.keyId,
      officialKeyId: verifiedOfficialKeyId,
    );
  }

  Future<bool> _verifyEd25519({
    required Uint8List message,
    required String signatureB64,
    required SimplePublicKey publicKey,
  }) async {
    try {
      final sigBytes = base64Decode(signatureB64);
      return await verifyEd25519Strict(
        message,
        signature: sigBytes,
        publicKey: publicKey,
      );
    } catch (_) {
      return false;
    }
  }
}

/// Helper to build a deterministically signed `.zestplugin` ZIP archive (for tests, Official plugin
/// packaging C1, and Marketplace verifier tooling B12).
Future<Uint8List> buildSignedPluginZip({
  required Map<String, Uint8List> files,
  required String pluginId,
  required String publisherId,
  required String version,
  required PluginTrustTier reviewTier,
  required SimpleKeyPair rootKeyPair,
  required SimpleKeyPair publisherKeyPair,
  required String publisherKeyId,
  required SimpleKeyPair marketplaceKeyPair,
  required String marketplaceKeyId,
  DateTime? certExpiresAtUtc,
}) async {
  final ed = Ed25519();
  final exp = (certExpiresAtUtc ?? DateTime.now().toUtc().add(const Duration(days: 365))).toUtc();
  final pubPublic = await publisherKeyPair.extractPublicKey();
  final mktPublic = await marketplaceKeyPair.extractPublicKey();
  final pubB64 = base64Encode(pubPublic.bytes);
  final mktB64 = base64Encode(mktPublic.bytes);

  final mktCertDraft = OperationalKeyCert(
    keyId: marketplaceKeyId,
    role: 'marketplace_review',
    publicKeyBase64: mktB64,
    expiresAtUtc: exp,
    rootSignatureBase64: '',
  );
  final mktCertSig = await ed.sign(mktCertDraft.canonicalBytes(), keyPair: rootKeyPair);
  final mktCert = OperationalKeyCert(
    keyId: marketplaceKeyId,
    role: 'marketplace_review',
    publicKeyBase64: mktB64,
    expiresAtUtc: exp,
    rootSignatureBase64: base64Encode(mktCertSig.bytes),
  );

  OperationalKeyCert? officialCert;
  if (reviewTier == PluginTrustTier.official) {
    final offDraft = OperationalKeyCert(
      keyId: publisherKeyId,
      role: 'official_publisher',
      publicKeyBase64: pubB64,
      expiresAtUtc: exp,
      rootSignatureBase64: '',
    );
    final offSig = await ed.sign(offDraft.canonicalBytes(), keyPair: rootKeyPair);
    officialCert = OperationalKeyCert(
      keyId: publisherKeyId,
      role: 'official_publisher',
      publicKeyBase64: pubB64,
      expiresAtUtc: exp,
      rootSignatureBase64: base64Encode(offSig.bytes),
    );
  }

  final (:packageDigest, :memberTable) = PluginPackageVerifier.computeCanonicalMembers(files);
  final pubPayload = PluginPackageVerifier.publisherSigningPayload(
    pluginId: pluginId,
    publisherId: publisherId,
    publisherKeyId: publisherKeyId,
    version: version,
    memberTable: memberTable,
  );
  final pubSig = await ed.sign(pubPayload, keyPair: publisherKeyPair);

  final mktPayload = PluginPackageVerifier.marketplaceSigningPayload(
    pluginId: pluginId,
    publisherId: publisherId,
    publisherKeyId: publisherKeyId,
    version: version,
    reviewTier: reviewTier,
    packageDigest: packageDigest,
  );
  final mktSig = await ed.sign(mktPayload, keyPair: marketplaceKeyPair);

  final sigEnvelope = jsonEncode({
    'publisherId': publisherId,
    'publisherKeyId': publisherKeyId,
    'publisherPublicKey': pubB64,
    'publisherRole': 'publisher',
    'publisherSignature': base64Encode(pubSig.bytes),
    'marketplaceRole': 'marketplace_review',
    'marketplaceCert': mktCert.toJson(),
    'marketplaceSignature': base64Encode(mktSig.bytes),
    'reviewTier': reviewTier.id,
    if (officialCert != null) 'officialPublisherCert': officialCert.toJson(),
  });

  final archive = Archive();
  final sortedKeys = files.keys.where((k) => k != 'SIGNATURE').toList()..sort();
  for (final name in sortedKeys) {
    final data = files[name]!;
    archive.addFile(ArchiveFile(name, data.length, data));
  }
  final sigBytes = Uint8List.fromList(utf8.encode(sigEnvelope));
  archive.addFile(ArchiveFile('SIGNATURE', sigBytes.length, sigBytes));

  return Uint8List.fromList(ZipEncoder().encode(archive));
}

/// Sink used by [PluginPackageVerifier._inflateBounded] to enforce an exact hard byte ceiling
/// on decompressed output during streaming DEFLATE expansion (stops zip bombs immediately).
class _BoundedByteSink implements Sink<List<int>> {
  _BoundedByteSink(this.maxBytes);

  final int maxBytes;
  final _builder = BytesBuilder(copy: false);
  var _count = 0;

  @override
  void add(List<int> data) {
    _count += data.length;
    if (_count > maxBytes) {
      throw const PluginVerificationException('archive_too_large', 'Archive uncompressed size exceeds 4 MB limit.');
    }
    _builder.add(data);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _builder.takeBytes();
}
