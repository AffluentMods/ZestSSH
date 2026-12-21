import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';

/// Official plugin ID for the bundled ZestSSH 6.0 SSH Access Auditor (plan item C1).
const String kSshAccessAuditorPluginId = 'com.affluentlabs.ssh-access-auditor';

/// Actor string emitted in activity logs for every SSH Access Auditor mutation.
const String kSshAccessAuditorActor = 'plugin:$kSshAccessAuditorPluginId';

/// Severity of an SSH access finding.
enum SshAuditSeverity { high, medium, low }

/// Specific security/hygiene finding category produced by the SSH Access Auditor.
enum SshAuditFindingKind {
  goneUser,
  unnamedKey,
  permitRootLogin,
  weakKey,
  passwordAuthEnabled,
  reusedKey,
  unreadableInput,
  configIncludeOrMatch,
}

/// Completeness classification of a single host audit scan.
enum SshHostScanStatus { complete, partial, unreadable }

/// One parsed line from a remote `~/.ssh/authorized_keys` file.
class AuditedAuthorizedKey {
  const AuditedAuthorizedKey({
    required this.hostId,
    required this.hostName,
    required this.account,
    required this.lineNumber,
    required this.rawLine,
    required this.keyType,
    required this.keyBlobBase64,
    required this.fingerprintSha256,
    required this.comment,
    this.rsaBits,
    this.optionsPrefix = '',
  });

  final String hostId;
  final String hostName;
  final String account;
  final int lineNumber;
  final String rawLine;
  final String keyType;
  final String keyBlobBase64;
  final String fingerprintSha256;
  final String comment;
  final int? rsaBits;
  final String optionsPrefix;

  bool get isWeakKey => keyType == 'ssh-dss' || (keyType == 'ssh-rsa' && rsaBits != null && rsaBits! < 2048);
}

/// Parsed security-relevant settings from `/etc/ssh/sshd_config` (or effective `sshd -T`).
class AuditedSshdConfig {
  const AuditedSshdConfig({
    this.permitRootLogin,
    this.passwordAuthentication,
    this.pubkeyAuthentication,
    this.permitEmptyPasswords,
    this.hasIncludeDirectives = false,
    this.hasMatchBlocks = false,
    this.isEffectivePolicy = false,
  });

  final String? permitRootLogin;
  final String? passwordAuthentication;
  final String? pubkeyAuthentication;
  final String? permitEmptyPasswords;
  final bool hasIncludeDirectives;
  final bool hasMatchBlocks;
  final bool isEffectivePolicy;
}

/// Raw snapshot collected from a single scoped SSH host.
class SshHostAuditSnapshot {
  const SshHostAuditSnapshot({
    required this.hostId,
    required this.hostName,
    required this.authorizedKeysByAccount,
    this.sshdConfigText = '',
    this.sshdConfigIsEffective = false,
    this.keysReadError,
    this.configReadError,
  });

  final String hostId;
  final String hostName;
  final Map<String, String> authorizedKeysByAccount;
  final String sshdConfigText;
  final bool sshdConfigIsEffective;
  final String? keysReadError;
  final String? configReadError;

  SshHostScanStatus get scanStatus {
    if (keysReadError != null && configReadError != null) return SshHostScanStatus.unreadable;
    if (keysReadError != null || configReadError != null) return SshHostScanStatus.partial;
    return SshHostScanStatus.complete;
  }
}

/// One actionable finding produced by [SshAccessAuditor.audit].
class SshAuditFinding {
  const SshAuditFinding({
    required this.kind,
    required this.severity,
    required this.hostIds,
    required this.hostNames,
    this.account,
    this.fingerprintSha256,
    required this.summary,
    required this.remediation,
  });

  final SshAuditFindingKind kind;
  final SshAuditSeverity severity;
  final List<String> hostIds;
  final List<String> hostNames;
  final String? account;
  final String? fingerprintSha256;
  final String summary;
  final String remediation;
}

/// Complete result of an SSH Access Auditor scan across scoped hosts.
class SshAuditReport {
  const SshAuditReport({
    required this.generatedAtUtc,
    required this.hostsAudited,
    required this.keys,
    required this.matchedKeyLabels,
    required this.findings,
  });

  final DateTime generatedAtUtc;
  final int hostsAudited;
  final List<AuditedAuthorizedKey> keys;

  /// Fingerprint -> matched ZestSSH saved/team key name.
  final Map<String, String> matchedKeyLabels;
  final List<SshAuditFinding> findings;

  int countBySeverity(SshAuditSeverity s) => findings.where((f) => f.severity == s).length;
}

/// Remote file transport used by [SshAccessAuditor.executeKeyRemoval] for safe backup + atomic CAS swap.
abstract interface class AuthorizedKeysRemoteTransport {
  Future<String> readAuthorizedKeys(String hostId, String account);
  Future<void> writeBackup(String hostId, String account, String backupPath, String originalContent);

  /// Atomically replaces `authorized_keys` ONLY IF the current remote contents still equal
  /// [expectedOriginalContent]. Must throw if a concurrent edit occurred before commit.
  Future<void> atomicReplaceAuthorizedKeys(
    String hostId,
    String account,
    String newContent, {
    required String expectedOriginalContent,
  });
}

/// Planned removal/rotation of one specific public key on one host/account.
class KeyRemovalPlan {
  const KeyRemovalPlan({
    required this.hostId,
    required this.hostName,
    required this.account,
    required this.fingerprintSha256,
    required this.backupPath,
    required this.removedLineCount,
    required this.remainingKeyCount,
    required this.originalContent,
    required this.updatedContent,
  });

  final String hostId;
  final String hostName;
  final String account;
  final String fingerprintSha256;
  final String backupPath;
  final int removedLineCount;
  final int remainingKeyCount;
  final String originalContent;
  final String updatedContent;

  /// True when applying this plan leaves zero valid public keys in `authorized_keys`
  /// (lockout risk).
  bool get removesLastKey => remainingKeyCount == 0;
}

/// Outcome of [SshAccessAuditor.executeKeyRemoval].
class KeyRemovalOutcome {
  const KeyRemovalOutcome({
    required this.applied,
    required this.backupPath,
    required this.removedLineCount,
    required this.activityEntry,
    this.error,
  });

  final bool applied;
  final String backupPath;
  final int removedLineCount;
  final PluginActivityEntry activityEntry;
  final String? error;
}

/// Official ZestSSH 6.0 SSH Access Auditor engine (plan item C1).
abstract final class SshAccessAuditor {
  static final _keyTypePattern = RegExp(r'^(?:ssh-|ecdsa-sha2-|sk-ssh-|sk-ecdsa-)');

  /// Computes standard OpenSSH `SHA256:<base64-no-pad>` fingerprint from raw key blob bytes.
  static String openSshSha256Fingerprint(Uint8List blobBytes) {
    final digest = sha256.convert(blobBytes).bytes;
    final b64 = base64Encode(digest).replaceAll('=', '');
    return 'SHA256:$b64';
  }

  /// Extracts RSA modulus bit length from an OpenSSH `ssh-rsa` binary key blob
  /// (`string "ssh-rsa" | mpint e | mpint n`), returning null if malformed.
  static int? parseOpenSshRsaBits(Uint8List blob) {
    try {
      final bd = ByteData.sublistView(blob);
      var offset = 0;
      Uint8List readString() {
        if (offset + 4 > blob.length) throw const FormatException();
        final len = bd.getUint32(offset, Endian.big);
        offset += 4;
        if (offset + len > blob.length) throw const FormatException();
        final slice = blob.sublist(offset, offset + len);
        offset += len;
        return slice;
      }

      final typeStr = utf8.decode(readString());
      if (typeStr != 'ssh-rsa') return null;
      readString(); // exponent e
      final modulus = readString(); // mpint n (may have leading 0x00 sign byte)
      var i = 0;
      while (i < modulus.length && modulus[i] == 0) {
        i++;
      }
      if (i >= modulus.length) return 0;
      final firstByte = modulus[i];
      var topBits = 0;
      var v = firstByte;
      while (v > 0) {
        topBits++;
        v >>= 1;
      }
      return (modulus.length - i - 1) * 8 + topBits;
    } catch (_) {
      return null;
    }
  }

  /// Parses an OpenSSH `authorized_keys` file into structured [AuditedAuthorizedKey] entries.
  static List<AuditedAuthorizedKey> parseAuthorizedKeys(
    String content, {
    required String hostId,
    required String hostName,
    required String account,
  }) {
    final result = <AuditedAuthorizedKey>[];
    final lines = content.split(RegExp(r'\r?\n'));
    for (var idx = 0; idx < lines.length; idx++) {
      final raw = lines[idx];
      final trimmed = raw.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;

      final tokens = _splitAuthorizedKeyTokens(trimmed);
      var typeIndex = -1;
      for (var t = 0; t < tokens.length; t++) {
        if (_keyTypePattern.hasMatch(tokens[t])) {
          typeIndex = t;
          break;
        }
      }
      if (typeIndex < 0 || typeIndex + 1 >= tokens.length) continue;

      final keyType = tokens[typeIndex];
      final blobB64 = tokens[typeIndex + 1];
      Uint8List blobBytes;
      try {
        blobBytes = base64Decode(blobB64);
      } catch (_) {
        continue;
      }
      final fp = openSshSha256Fingerprint(blobBytes);
      final comment = tokens.sublist(typeIndex + 2).join(' ').trim();
      final options = typeIndex > 0 ? tokens.sublist(0, typeIndex).join(' ') : '';
      final rsaBits = keyType == 'ssh-rsa' ? parseOpenSshRsaBits(blobBytes) : null;

      result.add(AuditedAuthorizedKey(
        hostId: hostId,
        hostName: hostName,
        account: account,
        lineNumber: idx + 1,
        rawLine: raw,
        keyType: keyType,
        keyBlobBase64: blobB64,
        fingerprintSha256: fp,
        comment: comment,
        rsaBits: rsaBits,
        optionsPrefix: options,
      ));
    }
    return result;
  }

  /// Splits an `authorized_keys` line while respecting quoted option strings (e.g. `command="foo bar"`).
  static List<String> _splitAuthorizedKeyTokens(String line) {
    final tokens = <String>[];
    final buf = StringBuffer();
    var inQuotes = false;
    var escaped = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (escaped) {
        buf.write(ch);
        escaped = false;
        continue;
      }
      if (ch == r'\' && inQuotes) {
        buf.write(ch);
        escaped = true;
        continue;
      }
      if (ch == '"') {
        inQuotes = !inQuotes;
        buf.write(ch);
        continue;
      }
      if (!inQuotes && (ch == ' ' || ch == '\t')) {
        if (buf.isNotEmpty) {
          tokens.add(buf.toString());
          buf.clear();
        }
        continue;
      }
      buf.write(ch);
    }
    if (buf.isNotEmpty) tokens.add(buf.toString());
    return tokens;
  }

  /// Parses effective first-match directives from `/etc/ssh/sshd_config` (or `sshd -T`),
  /// tracking `Include` and `Match` directives so raw-file observations are never mistaken for
  /// complete effective policy when conditional blocks exist.
  static AuditedSshdConfig parseSshdConfig(String content, {bool isEffectivePolicy = false}) {
    String? permitRoot;
    String? passwordAuth;
    String? pubkeyAuth;
    String? emptyPass;
    var hasInclude = false;
    var hasMatch = false;

    for (final raw in content.split(RegExp(r'\r?\n'))) {
      final noComment = raw.split('#').first.trim();
      if (noComment.isEmpty) continue;
      final parts = noComment.split(RegExp(r'[\s=]+'));
      if (parts.length < 2) continue;
      final key = parts[0].toLowerCase();
      final val = parts[1].toLowerCase();
      if (!isEffectivePolicy && key == 'include') {
        hasInclude = true;
        continue;
      }
      if (!isEffectivePolicy && key == 'match') {
        hasMatch = true;
        continue;
      }
      if (!isEffectivePolicy && hasMatch) {
        // Directives inside a Match block apply conditionally; do not treat them as global defaults.
        continue;
      }
      switch (key) {
        case 'permitrootlogin':
          permitRoot ??= val;
        case 'passwordauthentication':
          passwordAuth ??= val;
        case 'pubkeyauthentication':
          pubkeyAuth ??= val;
        case 'permitemptypasswords':
          emptyPass ??= val;
      }
    }
    return AuditedSshdConfig(
      permitRootLogin: permitRoot,
      passwordAuthentication: passwordAuth,
      pubkeyAuthentication: pubkeyAuth,
      permitEmptyPasswords: emptyPass,
      hasIncludeDirectives: hasInclude,
      hasMatchBlocks: hasMatch,
      isEffectivePolicy: isEffectivePolicy,
    );
  }

  /// Audits all scoped [snapshots] against saved/team key fingerprints and [departedUsers].
  static SshAuditReport audit({
    required List<SshHostAuditSnapshot> snapshots,
    Map<String, String> knownKeyLabelsByFingerprint = const {},
    Set<String> departedUsers = const {},
    DateTime? nowUtc,
  }) {
    final allKeys = <AuditedAuthorizedKey>[];
    final findings = <SshAuditFinding>[];
    final matchedLabels = <String, String>{};
    final departedLower = {for (final u in departedUsers) u.trim().toLowerCase()};

    // Track fingerprint -> distinct hosts map for reused-key detection.
    final fpHosts = <String, Map<String, String>>{};

    for (final snap in snapshots) {
      if (snap.keysReadError != null) {
        findings.add(SshAuditFinding(
          kind: SshAuditFindingKind.unreadableInput,
          severity: SshAuditSeverity.high,
          hostIds: [snap.hostId],
          hostNames: [snap.hostName],
          summary: 'Could not read authorized_keys on ${snap.hostName}: ${snap.keysReadError}',
          remediation: 'Verify SSH permissions to read ~/.ssh/authorized_keys on ${snap.hostName}.',
        ));
      }
      if (snap.configReadError != null) {
        findings.add(SshAuditFinding(
          kind: SshAuditFindingKind.unreadableInput,
          severity: SshAuditSeverity.medium,
          hostIds: [snap.hostId],
          hostNames: [snap.hostName],
          summary: 'Could not read sshd_config on ${snap.hostName}: ${snap.configReadError}',
          remediation: 'Verify permissions to read /etc/ssh/sshd_config or run sshd -T on ${snap.hostName}.',
        ));
      } else {
        final sshd = parseSshdConfig(snap.sshdConfigText, isEffectivePolicy: snap.sshdConfigIsEffective);
        final sourceLabel = sshd.isEffectivePolicy
            ? 'baseline sshd -T (without Match context)'
            : 'raw sshd_config';
        if (sshd.hasIncludeDirectives || sshd.hasMatchBlocks) {
          findings.add(SshAuditFinding(
            kind: SshAuditFindingKind.configIncludeOrMatch,
            severity: SshAuditSeverity.low,
            hostIds: [snap.hostId],
            hostNames: [snap.hostName],
            summary: 'Raw sshd_config on ${snap.hostName} contains Include or Match blocks; effective policy may differ.',
            remediation: 'Run sshd -T on ${snap.hostName} with target connection context to verify effective SSH policy.',
          ));
        }
        if (sshd.permitRootLogin == 'yes') {
          findings.add(SshAuditFinding(
            kind: SshAuditFindingKind.permitRootLogin,
            severity: SshAuditSeverity.high,
            hostIds: [snap.hostId],
            hostNames: [snap.hostName],
            summary: 'PermitRootLogin is set to yes on ${snap.hostName} ($sourceLabel).',
            remediation: 'Set PermitRootLogin no or prohibit-password in /etc/ssh/sshd_config and reload sshd.',
          ));
        }
        if (sshd.passwordAuthentication == 'yes') {
          findings.add(SshAuditFinding(
            kind: SshAuditFindingKind.passwordAuthEnabled,
            severity: SshAuditSeverity.medium,
            hostIds: [snap.hostId],
            hostNames: [snap.hostName],
            summary: 'PasswordAuthentication is enabled on ${snap.hostName} ($sourceLabel).',
            remediation: 'Set PasswordAuthentication no in /etc/ssh/sshd_config after verifying key login works.',
          ));
        }
      }

      for (final acctEntry in snap.authorizedKeysByAccount.entries) {
        final keys = parseAuthorizedKeys(
          acctEntry.value,
          hostId: snap.hostId,
          hostName: snap.hostName,
          account: acctEntry.key,
        );
        for (final key in keys) {
          allKeys.add(key);
          fpHosts.putIfAbsent(key.fingerprintSha256, () => <String, String>{})[snap.hostId] = snap.hostName;

          final knownLabel = knownKeyLabelsByFingerprint[key.fingerprintSha256];
          if (knownLabel != null) {
            matchedLabels[key.fingerprintSha256] = knownLabel;
          }

          // 1. Departed / gone user check (account or key comment matches departed user)
          final commentLower = key.comment.toLowerCase();
          final acctLower = key.account.toLowerCase();
          final matchedDeparted = departedLower.where(
            (u) => u.isNotEmpty && (acctLower == u || commentLower.contains(u)),
          );
          if (matchedDeparted.isNotEmpty) {
            findings.add(SshAuditFinding(
              kind: SshAuditFindingKind.goneUser,
              severity: SshAuditSeverity.high,
              hostIds: [snap.hostId],
              hostNames: [snap.hostName],
              account: key.account,
              fingerprintSha256: key.fingerprintSha256,
              summary: 'Departed user key (${matchedDeparted.first}) still authorized for ${key.account} on ${snap.hostName}.',
              remediation: 'Remove ${key.fingerprintSha256} from ${key.account} authorized_keys with backup.',
            ));
          }

          // 2. Weak key check (DSA or RSA < 2048 bits)
          if (key.isWeakKey) {
            final desc = key.keyType == 'ssh-dss' ? 'DSA (ssh-dss)' : 'RSA-${key.rsaBits}';
            findings.add(SshAuditFinding(
              kind: SshAuditFindingKind.weakKey,
              severity: SshAuditSeverity.high,
              hostIds: [snap.hostId],
              hostNames: [snap.hostName],
              account: key.account,
              fingerprintSha256: key.fingerprintSha256,
              summary: 'Weak $desc key found for ${key.account} on ${snap.hostName} (${key.fingerprintSha256}).',
              remediation: 'Replace with an Ed25519 or RSA-3072+ key and remove the weak key.',
            ));
          }

          // 3. Unnamed / unrecognized key check
          if (knownLabel == null && key.comment.isEmpty) {
            findings.add(SshAuditFinding(
              kind: SshAuditFindingKind.unnamedKey,
              severity: SshAuditSeverity.low,
              hostIds: [snap.hostId],
              hostNames: [snap.hostName],
              account: key.account,
              fingerprintSha256: key.fingerprintSha256,
              summary: 'Unnamed and unrecognized ${key.keyType} key on ${snap.hostName} (${key.account}).',
              remediation: 'Identify the key owner or remove ${key.fingerprintSha256} if no longer needed.',
            ));
          }
        }
      }
    }

    // 4. Reused key across 2+ distinct hosts
    for (final entry in fpHosts.entries) {
      if (entry.value.length > 1) {
        final ids = entry.value.keys.toList()..sort();
        final names = [for (final id in ids) entry.value[id]!];
        findings.add(SshAuditFinding(
          kind: SshAuditFindingKind.reusedKey,
          severity: SshAuditSeverity.medium,
          hostIds: ids,
          hostNames: names,
          fingerprintSha256: entry.key,
          summary: 'Public key ${entry.key} is reused across ${names.length} hosts (${names.join(', ')}).',
          remediation: 'Consider separate per-environment keys to limit blast radius.',
        ));
      }
    }

    return SshAuditReport(
      generatedAtUtc: (nowUtc ?? DateTime.now()).toUtc(),
      hostsAudited: snapshots.length,
      keys: allKeys,
      matchedKeyLabels: matchedLabels,
      findings: findings,
    );
  }

  /// Builds a safe, reviewable removal plan for [fingerprintSha256] on [hostId]/[account]
  /// without mutating anything yet.
  static KeyRemovalPlan planKeyRemoval({
    required String hostId,
    required String hostName,
    required String account,
    required String fingerprintSha256,
    required String originalAuthorizedKeys,
    DateTime? nowUtc,
  }) {
    final ts = (nowUtc ?? DateTime.now()).toUtc().toIso8601String().replaceAll(RegExp(r'[:.-]'), '');
    final backupPath = '~/.ssh/authorized_keys.zestbak.$ts';
    final parsed = parseAuthorizedKeys(
      originalAuthorizedKeys,
      hostId: hostId,
      hostName: hostName,
      account: account,
    );
    final lineNumbersToRemove = {
      for (final k in parsed)
        if (k.fingerprintSha256 == fingerprintSha256) k.lineNumber,
    };

    final lines = originalAuthorizedKeys.split(RegExp(r'\r?\n'));
    final kept = <String>[];
    for (var i = 0; i < lines.length; i++) {
      if (!lineNumbersToRemove.contains(i + 1)) {
        kept.add(lines[i]);
      }
    }
    final updated = kept.join('\n');
    final remainingKeys = parseAuthorizedKeys(
      updated,
      hostId: hostId,
      hostName: hostName,
      account: account,
    );

    return KeyRemovalPlan(
      hostId: hostId,
      hostName: hostName,
      account: account,
      fingerprintSha256: fingerprintSha256,
      backupPath: backupPath,
      removedLineCount: lineNumbersToRemove.length,
      remainingKeyCount: remainingKeys.length,
      originalContent: originalAuthorizedKeys,
      updatedContent: updated,
    );
  }

  /// Executes a [KeyRemovalPlan] with strict safety guarantees:
  /// 1. Refuses to remove the key currently authenticating the active SSH session
  ///    when [activeSessionFingerprint] is supplied.
  /// 2. Requires explicit per-key user confirmation naming host, account, and fingerprint
  ///    (callers can also warn prominently when [KeyRemovalPlan.removesLastKey] is true).
  /// 3. Re-reads remote `authorized_keys` (compare-and-swap) right before writing and refuses
  ///    if the remote file changed since the plan was built.
  /// 4. Writes timestamped backup (`authorized_keys.zestbak.<ts>`) FIRST.
  /// 5. Atomically replaces `authorized_keys`; if backup or replace fails, original file stays intact.
  /// 6. Emits an audit [PluginActivityEntry] with `actor: "plugin:com.affluentlabs.ssh-access-auditor"`.
  static Future<KeyRemovalOutcome> executeKeyRemoval({
    required KeyRemovalPlan plan,
    required AuthorizedKeysRemoteTransport transport,
    required Future<bool> Function(KeyRemovalPlan plan) confirmWithUser,
    String? activeSessionFingerprint,
    DateTime? nowUtc,
  }) async {
    final ts = (nowUtc ?? DateTime.now()).toUtc();
    if (plan.removedLineCount == 0) {
      final entry = PluginActivityEntry(
        timestampUtc: ts,
        actor: kSshAccessAuditorActor,
        callName: 'keys.manage',
        hostId: plan.hostId,
        outcome: 'noop',
        summary: 'Key ${plan.fingerprintSha256} not present for ${plan.account}',
      );
      return KeyRemovalOutcome(
        applied: false,
        backupPath: plan.backupPath,
        removedLineCount: 0,
        activityEntry: entry,
        error: 'Target key was not found in authorized_keys.',
      );
    }

    if (activeSessionFingerprint != null &&
        activeSessionFingerprint.trim().isNotEmpty &&
        activeSessionFingerprint.trim() == plan.fingerprintSha256) {
      final entry = PluginActivityEntry(
        timestampUtc: ts,
        actor: kSshAccessAuditorActor,
        callName: 'keys.manage',
        hostId: plan.hostId,
        outcome: 'refused',
        summary: 'Blocked self-lockout removing active session key ${plan.fingerprintSha256} (${plan.account})',
      );
      return KeyRemovalOutcome(
        applied: false,
        backupPath: plan.backupPath,
        removedLineCount: 0,
        activityEntry: entry,
        error: 'Refused to remove the key authenticating the active SSH session.',
      );
    }

    final approved = await confirmWithUser(plan);
    if (!approved) {
      final entry = PluginActivityEntry(
        timestampUtc: ts,
        actor: kSshAccessAuditorActor,
        callName: 'keys.manage',
        hostId: plan.hostId,
        outcome: 'refused',
        summary: 'User declined removing ${plan.fingerprintSha256} (${plan.account})',
      );
      return KeyRemovalOutcome(
        applied: false,
        backupPath: plan.backupPath,
        removedLineCount: 0,
        activityEntry: entry,
        error: 'User declined key removal.',
      );
    }

    try {
      // Step 1: Compare-and-swap check so concurrent edits on the remote host are never clobbered.
      final latestRemote = await transport.readAuthorizedKeys(plan.hostId, plan.account);
      if (latestRemote != plan.originalContent) {
        final entry = PluginActivityEntry(
          timestampUtc: ts,
          actor: kSshAccessAuditorActor,
          callName: 'keys.manage',
          hostId: plan.hostId,
          outcome: 'conflict',
          summary: 'Aborted removing ${plan.fingerprintSha256} (${plan.account}): authorized_keys changed on host',
        );
        return KeyRemovalOutcome(
          applied: false,
          backupPath: plan.backupPath,
          removedLineCount: 0,
          activityEntry: entry,
          error: 'Remote authorized_keys changed since the plan was created; re-run audit before removing keys.',
        );
      }
      // Step 2: Always write timestamped backup BEFORE touching authorized_keys.
      await transport.writeBackup(plan.hostId, plan.account, plan.backupPath, plan.originalContent);
      // Step 3: Atomic conditional replacement of authorized_keys (transport verifies expectedOriginalContent at commit!).
      await transport.atomicReplaceAuthorizedKeys(
        plan.hostId,
        plan.account,
        plan.updatedContent,
        expectedOriginalContent: plan.originalContent,
      );
      final entry = PluginActivityEntry(
        timestampUtc: ts,
        actor: kSshAccessAuditorActor,
        callName: 'keys.manage',
        hostId: plan.hostId,
        outcome: 'ok',
        summary: 'Removed ${plan.fingerprintSha256} from ${plan.account} (backup: ${plan.backupPath})',
      );
      return KeyRemovalOutcome(
        applied: true,
        backupPath: plan.backupPath,
        removedLineCount: plan.removedLineCount,
        activityEntry: entry,
      );
    } catch (e) {
      final entry = PluginActivityEntry(
        timestampUtc: ts,
        actor: kSshAccessAuditorActor,
        callName: 'keys.manage',
        hostId: plan.hostId,
        outcome: 'error',
        summary: 'Failed removing ${plan.fingerprintSha256} from ${plan.account}: $e',
      );
      return KeyRemovalOutcome(
        applied: false,
        backupPath: plan.backupPath,
        removedLineCount: 0,
        activityEntry: entry,
        error: '$e',
      );
    }
  }

  /// Exports [report] as RFC 4180 CSV suitable for compliance records and spreadsheets.
  /// Neutralizes spreadsheet formula prefixes (`=`, `+`, `-`, `@`, tab, CR) so untrusted
  /// remote host names or key comments cannot trigger CSV formula injection.
  static String exportCsv(SshAuditReport report) {
    String esc(String s) {
      var safe = s;
      if (safe.isNotEmpty) {
        final first = safe.codeUnitAt(0);
        if (first == 0x3D || first == 0x2B || first == 0x2D || first == 0x40 || first == 0x09 || first == 0x0D) {
          safe = "'$safe";
        }
      }
      if (safe.contains(',') || safe.contains('"') || safe.contains('\n') || safe.contains('\r')) {
        return '"${safe.replaceAll('"', '""')}"';
      }
      return safe;
    }

    final buf = StringBuffer('severity,kind,hosts,account,fingerprint,summary,remediation\n');
    for (final f in report.findings) {
      buf.writeln([
        esc(f.severity.name),
        esc(f.kind.name),
        esc(f.hostNames.join('; ')),
        esc(f.account ?? ''),
        esc(f.fingerprintSha256 ?? ''),
        esc(f.summary),
        esc(f.remediation),
      ].join(','));
    }
    return buf.toString();
  }

  /// Exports [report] as a clean printable/PDF-ready plain-text audit summary.
  static String exportPlainTextReport(SshAuditReport report) {
    final buf = StringBuffer();
    buf.writeln('ZestSSH SSH Access Audit Report');
    buf.writeln('Generated (UTC): ${report.generatedAtUtc.toIso8601String()}');
    buf.writeln('Hosts audited: ${report.hostsAudited}');
    buf.writeln('Authorized keys inspected: ${report.keys.length}');
    buf.writeln(
      'Findings: ${report.findings.length} '
      '(High: ${report.countBySeverity(SshAuditSeverity.high)}, '
      'Medium: ${report.countBySeverity(SshAuditSeverity.medium)}, '
      'Low: ${report.countBySeverity(SshAuditSeverity.low)})',
    );
    buf.writeln('');
    if (report.findings.isEmpty) {
      buf.writeln('No SSH access findings detected.');
    } else {
      for (var i = 0; i < report.findings.length; i++) {
        final f = report.findings[i];
        buf.writeln('${i + 1}. [${f.severity.name.toUpperCase()}] ${f.summary}');
        if (f.fingerprintSha256 != null) {
          buf.writeln('   Fingerprint: ${f.fingerprintSha256}');
        }
        buf.writeln('   Remediation: ${f.remediation}');
      }
    }
    return buf.toString();
  }
}
