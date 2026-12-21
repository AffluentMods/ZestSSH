import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:zestssh/features/plugins/ed25519_strict.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';

const String kTeamPluginPolicyDomain = 'zestssh-team-plugin-policy-v1';

/// Outcome of a local step-up verification check when enabling a Tier 1 risky permission (B14).
class StepUpOutcome {
  const StepUpOutcome({
    required this.approved,
    required this.verifiedByOsOrLock,
    this.refusalReason,
  });

  final bool approved;

  /// True when verified via OS biometrics, app lock password, or security key; false when only
  /// an unauthenticated personal local confirmation dialog was available.
  final bool verifiedByOsOrLock;
  final String? refusalReason;
}

/// Hook for OS biometrics / app lock / security key step-up verification.
abstract interface class StepUpAuthenticator {
  bool get hasOsOrAppLockAuth;
  Future<StepUpOutcome> verifyStepUp({
    required String pluginName,
    required PluginPermission permission,
    required bool teamRequiresStepUp,
  });
}

/// Default step-up authenticator implementing the verified B1/B14 honesty contract:
/// - When OS auth or app lock is configured, runs it.
/// - When NOT configured:
///   - If Team Policy requires step-up auth -> **explicitly refuses**!
///   - On personal installs -> runs an honest local confirmation labeled clearly as local
///     confirmation (NOT identity verification).
class StandardStepUpAuthenticator implements StepUpAuthenticator {
  StandardStepUpAuthenticator({
    required this.hasOsOrAppLockAuth,
    required this.onOsAuth,
    required this.onPersonalLocalConfirm,
  });

  @override
  final bool hasOsOrAppLockAuth;
  final Future<bool> Function(String pluginName, PluginPermission permission) onOsAuth;
  final Future<bool> Function(String pluginName, PluginPermission permission) onPersonalLocalConfirm;

  @override
  Future<StepUpOutcome> verifyStepUp({
    required String pluginName,
    required PluginPermission permission,
    required bool teamRequiresStepUp,
  }) async {
    if (hasOsOrAppLockAuth) {
      final ok = await onOsAuth(pluginName, permission);
      return StepUpOutcome(
        approved: ok,
        verifiedByOsOrLock: ok,
        refusalReason: ok ? null : 'Step-up authentication was cancelled or failed.',
      );
    }
    if (teamRequiresStepUp) {
      return const StepUpOutcome(
        approved: false,
        verifiedByOsOrLock: false,
        refusalReason: 'Your team policy requires OS authentication or ZestSSH app lock to grant risky plugin permissions. Configure an app lock first.',
      );
    }
    final ok = await onPersonalLocalConfirm(pluginName, permission);
    return StepUpOutcome(
      approved: ok,
      verifiedByOsOrLock: false,
      refusalReason: ok ? null : 'Local confirmation was cancelled.',
    );
  }
}

/// Offline-cached signed Team Plugin Policy (6.0 plan item B11).
class TeamPluginPolicy {
  const TeamPluginPolicy({
    required this.teamId,
    required this.seq,
    required this.issuedAtUtc,
    this.allowCommunityPlugins = true,
    this.allowUnverifiedPlugins = false,
    this.allowSideload = false,
    this.blockExfiltrationPairs = true,
    this.requireStepUpAuth = true,
    this.blockedPluginIds = const {},
    this.allowedPluginIds = const {},
    this.signatureBase64 = '',
  });

  final String teamId;
  final int seq;
  final DateTime issuedAtUtc;
  final bool allowCommunityPlugins;
  final bool allowUnverifiedPlugins;
  final bool allowSideload;
  final bool blockExfiltrationPairs;
  final bool requireStepUpAuth;
  final Set<String> blockedPluginIds;

  /// When non-empty, ONLY these plugin IDs (plus Official plugins if allowed) may run.
  final Set<String> allowedPluginIds;
  final String signatureBase64;

  String canonicalPayload() => jsonEncode({
        'domain': kTeamPluginPolicyDomain,
        'teamId': teamId,
        'seq': seq,
        'issuedAt': issuedAtUtc.toUtc().toIso8601String(),
        'allowCommunityPlugins': allowCommunityPlugins,
        'allowUnverifiedPlugins': allowUnverifiedPlugins,
        'allowSideload': allowSideload,
        'blockExfiltrationPairs': blockExfiltrationPairs,
        'requireStepUpAuth': requireStepUpAuth,
        'blockedPluginIds': blockedPluginIds.toList()..sort(),
        'allowedPluginIds': allowedPluginIds.toList()..sort(),
      });

  /// Returns a refusal message if [manifest] + [tier] + [grantedPermissions] violates this policy,
  /// or null when permitted. Enforced offline from the last signed cached policy.
  String? evaluate({
    required PluginManifest manifest,
    required PluginTrustTier tier,
    required Set<PluginPermission> effectivePermissions,
  }) {
    if (blockedPluginIds.contains(manifest.id)) {
      return 'Blocked by your team\'s plugin policy.';
    }
    if (allowedPluginIds.isNotEmpty && !allowedPluginIds.contains(manifest.id) && tier != PluginTrustTier.official) {
      return 'Only team-approved plugins are allowed by your team policy.';
    }
    if (tier == PluginTrustTier.sideload && !allowSideload) {
      return 'Local sideloaded plugins are disabled by your team policy.';
    }
    if (tier == PluginTrustTier.unverified && !allowUnverifiedPlugins) {
      return 'Unverified community plugins are disabled by your team policy.';
    }
    if ((tier == PluginTrustTier.verified || tier == PluginTrustTier.unverified) && !allowCommunityPlugins) {
      return 'Community plugins are disabled by your team policy (Official plugins only).';
    }
    if (blockExfiltrationPairs) {
      final pairs = detectExfiltrationPairs(effectivePermissions);
      if (pairs.isNotEmpty) {
        final desc = pairs.map((p) => '${p.$1.id} + ${p.$2.id}').join(', ');
        return 'Permission combination ($desc) is blocked by your team\'s exfiltration policy.';
      }
    }
    return null;
  }

  Future<bool> verifySignature(SimplePublicKey teamPublicKey) async {
    try {
      final sigBytes = base64Decode(signatureBase64);
      return await verifyEd25519Strict(
        utf8.encode(canonicalPayload()),
        signature: sigBytes,
        publicKey: teamPublicKey,
      );
    } catch (_) {
      return false;
    }
  }
}

/// Signs a [TeamPluginPolicy] with [teamKeyPair] for tests and team sync.
Future<TeamPluginPolicy> signTeamPluginPolicy(TeamPluginPolicy policy, SimpleKeyPair teamKeyPair) async {
  final sig = await Ed25519().sign(utf8.encode(policy.canonicalPayload()), keyPair: teamKeyPair);
  return TeamPluginPolicy(
    teamId: policy.teamId,
    seq: policy.seq,
    issuedAtUtc: policy.issuedAtUtc,
    allowCommunityPlugins: policy.allowCommunityPlugins,
    allowUnverifiedPlugins: policy.allowUnverifiedPlugins,
    allowSideload: policy.allowSideload,
    blockExfiltrationPairs: policy.blockExfiltrationPairs,
    requireStepUpAuth: policy.requireStepUpAuth,
    blockedPluginIds: policy.blockedPluginIds,
    allowedPluginIds: policy.allowedPluginIds,
    signatureBase64: base64Encode(sig.bytes),
  );
}
