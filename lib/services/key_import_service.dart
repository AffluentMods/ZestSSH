import 'dart:convert';
import 'dart:isolate';

import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/openssh_key_serializer.dart';
import 'package:zestssh/utils/ppk_converter.dart';

/// The OpenSSH public key line of the private key [privatePem] ("ssh-ed25519
/// AAAA... [comment]"), what an authorized_keys file takes: made from the key
/// itself (opened with [passphrase] where it is sealed), with [comment] after
/// it where there is one. Null where it cannot be read: no key, or one sealed
/// under a passphrase that is not given.
///
/// The key is named by its type (`name`: ssh-rsa for an RSA key), not by
/// the signature it makes (`type`: rsa-sha2-256), which an authorized_keys
/// file, ssh-keygen and a site taking SSH keys do not take for a key.
String? publicKeyLineOf(String privatePem, {String? passphrase, String comment = ''}) {
  try {
    final pairs = SSHKeyPair.fromPem(privatePem, passphrase);
    if (pairs.isEmpty) return null;
    final pair = pairs.first;
    final line = '${pair.name} ${base64.encode(pair.toPublicKey().encode())}';
    final said = comment.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
    return said.isEmpty ? line : '$line $said';
  } catch (_) {
    return null;
  }
}

/// Whether [privatePem] is the key file of a security key (an OpenSSH "sk"
/// key: sk-ssh-ed25519@openssh.com or sk-ecdsa-sha2-nistp256@openssh.com).
/// Such a file holds no secret: its "private" part is the key handle the
/// security key is asked by, with the public key, the application and the
/// flags, and it signs in only with the security key itself. Read from the
/// file's public keys, which a passphrase does not seal, so a sealed file is
/// told too. False for anything else or what cannot be read.
bool isSecurityKeyFile(String privatePem) {
  try {
    final pem = SSHPem.decode(privatePem);
    if (pem.type != 'OPENSSH PRIVATE KEY') return false;
    final keys = OpenSSHKeyPairs.decode(pem.content).publicKeys;
    return keys.isNotEmpty && keys.every((blob) => OpenSSHSkKeyPair.isSkType(_keyTypeOf(blob)));
  } catch (_) {
    return false;
  }
}

/// The type name a public key [blob] starts with (an SSH string), or empty.
String _keyTypeOf(List<int> blob) {
  if (blob.length < 4) return '';
  final length = (blob[0] << 24) | (blob[1] << 16) | (blob[2] << 8) | blob[3];
  if (length > blob.length - 4) return '';
  return latin1.decode(blob.sublist(4, 4 + length));
}

/// [line], a public key line, with an RSA key named by its type: a line made
/// before 3.0 ([publicKeyLineOf]) named it by the signature it makes
/// (rsa-sha2-256), which OpenSSH reads but a site taking SSH keys does not.
String publicKeyLineNamed(String line) => line.replaceFirst(RegExp(r'^rsa-sha2-(256|512)(?=\s)'), 'ssh-rsa');

/// Result of importing a key file.
class ImportedKey {
  final String privatePem;
  final String keyType;
  final String fingerprint;

  const ImportedKey({
    required this.privatePem,
    required this.keyType,
    required this.fingerprint,
  });
}

/// Imports SSH keys from various formats.
class KeyImportService {
  /// Import an OpenSSH, PEM, or PKCS#8 private key.
  ///
  /// Ignores stray spaces around or inside a pasted PEM key, storing a clean
  /// copy so later exports remain readable by other SSH tools.
  /// Throws if the key is invalid or the passphrase is wrong.
  ImportedKey importOpenSSHKey(String pemContent, [String? passphrase]) {
    AppLogger.info('Importing OpenSSH key');
    final normalized = normalizePem(pemContent);
    final pairs = SSHKeyPair.fromPem(normalized, passphrase);
    if (pairs.isEmpty) throw const FormatException('No valid keys found in PEM');

    final pair = pairs.first;
    final fingerprint = _computeFingerprint(pair);
    return ImportedKey(
      privatePem: normalized,
      keyType: pair.type,
      fingerprint: fingerprint,
    );
  }

  /// Cleans stray whitespace (BOM, non-breaking spaces, leading/trailing
  /// spaces, spaces inside base64 lines, or single-line collapsed pastes) from
  /// a PEM key while leaving already-clean PEMs and non-PEM text unchanged.
  static String normalizePem(String pemContent) {
    final withoutBom = pemContent.replaceAll('\uFEFF', '').replaceAll('\u00A0', ' ');
    final trimmed = withoutBom.trim();
    if (!trimmed.startsWith('-----BEGIN ') || !trimmed.contains('-----END ')) {
      return pemContent;
    }
    final lines = trimmed
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    if (lines.isEmpty) return pemContent;

    const beginPrefix = '-----BEGIN ';
    const endPrefix = '-----END ';
    const markerEnd = '-----';

    var collapsed = false;
    if (lines.first.startsWith(beginPrefix)) {
      final headerEnd = lines.first.indexOf(markerEnd, beginPrefix.length);
      if (headerEnd != -1 && headerEnd + markerEnd.length < lines.first.length) {
        final head = lines.first.substring(0, headerEnd + markerEnd.length);
        final rest = lines.first.substring(headerEnd + markerEnd.length).trim();
        lines[0] = head;
        if (rest.isNotEmpty) {
          lines.insert(1, rest);
          collapsed = true;
        }
      }
    }
    if (lines.length >= 2) {
      final footerStart = lines.last.lastIndexOf(endPrefix);
      if (footerStart > 0) {
        final before = lines.last.substring(0, footerStart).trim();
        final foot = lines.last.substring(footerStart).trim();
        lines[lines.length - 1] = foot;
        if (before.isNotEmpty) {
          lines.insert(lines.length - 1, before);
          collapsed = true;
        }
      }
    }
    if (lines.length < 2 ||
        !lines.first.startsWith(beginPrefix) ||
        !lines.first.endsWith(markerEnd) ||
        !lines.last.startsWith(endPrefix) ||
        !lines.last.endsWith(markerEnd)) {
      return pemContent;
    }

    final headerLines = <String>[];
    final bodyLines = <String>[];
    var sawDirty = collapsed || withoutBom != pemContent || trimmed != withoutBom;
    for (final rawLine in trimmed.split(RegExp(r'\r?\n'))) {
      if (rawLine.isNotEmpty && rawLine != rawLine.trim()) {
        sawDirty = true;
        break;
      }
    }
    for (final line in lines.sublist(1, lines.length - 1)) {
      if (line.contains(':')) {
        if (bodyLines.isNotEmpty) return pemContent;
        headerLines.add(line);
      } else {
        final compact = line.replaceAll(RegExp(r'\s+'), '');
        if (compact != line) sawDirty = true;
        if (compact.isNotEmpty) bodyLines.add(compact);
      }
    }
    if (!sawDirty) return pemContent;

    final out = StringBuffer()..writeln(lines.first);
    if (headerLines.isNotEmpty) {
      for (final h in headerLines) {
        out.writeln(h);
      }
      out.writeln();
    }
    if (collapsed) {
      final joined = bodyLines.join();
      for (var i = 0; i < joined.length; i += 70) {
        final end = i + 70 < joined.length ? i + 70 : joined.length;
        out.writeln(joined.substring(i, end));
      }
    } else {
      for (final b in bodyLines) {
        out.writeln(b);
      }
    }
    out.writeln(lines.last);
    return out.toString();
  }

  /// Import a PuTTY .ppk file, converting it to OpenSSH PEM.
  ImportedKey importPpkKey(String ppkContent, [String? passphrase]) {
    AppLogger.info('Importing PuTTY .ppk key');
    final pem = PpkConverter.toPem(ppkContent, passphrase);
    return importOpenSSHKey(pem);
  }

  /// Check if a PEM or PPK key is encrypted (requires a passphrase).
  ///
  /// Returns false when a key cannot be parsed so the caller runs the normal
  /// import path and surfaces the real parse/format error instead of asking
  /// for a passphrase.
  bool isEncrypted(String pemContent) {
    // A PuTTY key says so in its own header (it was taken for a key without
    // a passphrase, and then refused as not supported).
    if (isPpkFormat(pemContent)) return PpkConverter.isEncrypted(pemContent);
    // Old-style PEM encryption headers (SSH.com's key says ENCRYPTED as well,
    // in a form that is not read here, so no passphrase is asked for it).
    if (pemContent.contains('-----BEGIN ENCRYPTED PRIVATE KEY-----') ||
        pemContent.contains('Proc-Type: 4,ENCRYPTED')) {
      return true;
    }
    // Modern OpenSSH, RSA, EC, and PKCS#8 keys: read only the encryption
    // metadata so a corrupt or unsupported key shows its real error instead
    // of triggering a passphrase prompt.
    if (pemContent.contains('BEGIN ')) {
      try {
        return SSHKeyPair.isEncryptedPem(pemContent);
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  /// Whether [content] is in a form that is read here at all: PEM, as OpenSSH
  /// and OpenSSL write it, or PuTTY's. Not SSH.com's or PGP's, nor a file that
  /// is no text (DER, PKCS#12, the old SSH 1 file).
  bool readsForm(String content) =>
      isPpkFormat(content) ||
      (content.contains(RegExp(r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----')) && !content.contains('-----BEGIN PGP '));

  /// Check if content looks like a PuTTY .ppk file.
  bool isPpkFormat(String content) {
    return content.trimLeft().startsWith('PuTTY-User-Key-File-');
  }

  /// What a key that could not be imported is said as, in the app's language
  /// (it was English in every language, or the raw error). What was thrown
  /// goes in the notice's details, not in its sentence.
  static String problemSaid(Object error, AppLocalizations l10n) {
    if (error is PpkPassphraseError) {
      return error.missing ? l10n.keyImportHasPassphrase : l10n.identityIncorrectPassphrase;
    }
    final raw = '$error';
    final lower = raw.toLowerCase();
    if (lower.contains('mac verification failed') || lower.contains('missing the private-mac')) {
      return l10n.keyImportDamaged;
    }
    if (lower.contains('unsupported') || lower.contains('unknown key type')) {
      return l10n.keyImportUnsupportedKind;
    }
    if (lower.contains('no valid keys')) return l10n.keyImportNoKeys;
    if (error is SSHKeyDecryptError || _isExplicitPassphraseError(lower)) {
      return l10n.identityIncorrectPassphrase;
    }
    if (error is SSHKeyDecodeError ||
        error is RangeError ||
        lower.contains('sshkeydecodeerror') ||
        lower.contains('invalid private key')) {
      return l10n.keyImportDamaged;
    }
    if (error is FormatException || lower.contains('header') || lower.contains('begin')) {
      return l10n.keyImportNotAKey;
    }
    return l10n.keyImportNotImported;
  }

  static bool _isExplicitPassphraseError(String lower) =>
      lower.contains('ppkpassphraseerror') ||
      lower.contains('sshkeydecrypterror') ||
      lower.contains('bad decrypt') ||
      lower.contains('incorrect passphrase') ||
      lower.contains('wrong passphrase') ||
      lower.contains('invalid passphrase') ||
      lower.contains('private key is encrypted') ||
      lower.contains('mac check') ||
      lower.contains('bad pkcs') ||
      lower.contains('decryption failed') ||
      lower.contains('decrypt error') ||
      lower.contains('authentication');

  /// [importPpkKey] for a key with a passphrase, off the screen's thread: its
  /// key is derived with Argon2, which takes a moment the app should not
  /// freeze for.
  Future<ImportedKey> importPpkKeyInBackground(String ppkContent, String? passphrase) =>
      Isolate.run(() => KeyImportService().importPpkKey(ppkContent, passphrase));

  /// Returns true if the error was caused by an incorrect passphrase.
  ///
  /// Covers dartssh2's various exception messages across formats:
  /// OpenSSH modern keys, old-style PEM, and PuTTY .ppk.
  static bool isPassphraseError(String rawError) {
    final lower = rawError.toLowerCase();
    return _isExplicitPassphraseError(lower) ||
        lower.contains('padding') ||
        lower.contains('invalid key') ||
        lower.contains('rangeerror');
  }

  /// Compute an SHA-256 fingerprint from a key pair's public key, as
  /// ssh-keygen -l writes it and a key made in the app keeps it: without
  /// base64's padding (3.0; found 16 October 2026: an imported key's ended in
  /// "=", so it matched neither, nor the same key made here).
  String _computeFingerprint(SSHKeyPair pair) {
    try {
      return OpenSSHKeySerializer.fingerprintFromBlob(pair.toPublicKey().encode());
    } catch (_) {
      // Fallback if public key encoding fails
      return 'SHA256:unknown';
    }
  }
}
