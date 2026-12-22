import 'dart:convert';
import 'dart:typed_data';

import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';

/// Severity of a static-lint / verification checklist finding (B6, B12).
enum PluginCheckSeverity { error, warning, info }

/// One finding from [PluginChecker].
class PluginCheckFinding {
  const PluginCheckFinding({
    required this.severity,
    required this.code,
    required this.message,
    this.line,
  });

  final PluginCheckSeverity severity;
  final String code;
  final String message;
  final int? line;

  @override
  String toString() =>
      '[${severity.name.toUpperCase()}] $code${line == null ? '' : ' (line $line)'}: $message';
}

/// Complete static-lint + security verification checklist report for a plugin package (B6, B12).
class PluginCheckReport {
  const PluginCheckReport({
    required this.manifest,
    required this.findings,
    required this.exfiltrationPairs,
    required this.highestRiskPermissions,
  });

  final PluginManifest? manifest;
  final List<PluginCheckFinding> findings;
  final List<(PluginPermission, PluginPermission)> exfiltrationPairs;
  final List<PluginPermission> highestRiskPermissions;

  bool get passed => !findings.any((f) => f.severity == PluginCheckSeverity.error);
  int get errorCount => findings.where((f) => f.severity == PluginCheckSeverity.error).length;
  int get warningCount => findings.where((f) => f.severity == PluginCheckSeverity.warning).length;
}

/// Static-lint and Community Plugin Verification Checklist engine (B6 + B12).
///
/// Used by:
/// - The AI-first Builder Kit CLI (`B6`)
/// - The Community Plugin Verification Checklist workflow (`B12`)
/// - The in-app "Build a plugin" AI draft validator (`B15`)
/// - Release-gate tests on Official plugins (`C1` SSH Access Auditor MUST pass with 0 errors!)
class PluginChecker {
  static final _evalPattern = RegExp(r'\b(?:eval|Function)\s*\(');
  static final _remoteImagePattern = RegExp(r'''(?:icon|image|avatar|src)\s*[:=]\s*["']https?://''', caseSensitive: false);
  static final _protectedHostKeyPattern = RegExp(r'\b(?:known_hosts|knownHosts|hostKey|host_key|trustOnFirstUse)\b');
  static final _hardcodedSecretPattern = RegExp(r'-----BEGIN (?:OPENSSH|RSA|EC|DSA) PRIVATE KEY-----');

  static const Map<String, PluginPermission> _apiUsageToPermission = {
    'zest.hosts.list': PluginPermission.hostsRead,
    'zest.hosts.write': PluginPermission.hostsWrite,
    'zest.commands.run': PluginPermission.commandsRun,
    'zest.terminal.read': PluginPermission.terminalRead,
    'zest.terminal.sessions': PluginPermission.terminalRead,
    'zest.sftp.write': PluginPermission.sftpWrite,
    'zest.ports.manage': PluginPermission.portsManage,
    'zest.network.fetch': PluginPermission.network,
    'zest.keys.manage': PluginPermission.keysManage,
  };

  /// Checks raw manifest JSON + entry source directly (used by folder dev runner & AI builder B15).
  static PluginCheckReport checkFiles({
    required String manifestJson,
    required String entrySource,
    bool allowOfficialNamespace = false,
  }) {
    final findings = <PluginCheckFinding>[];
    final (manifest, manifestErrors) = PluginManifest.parse(manifestJson);
    for (final err in manifestErrors) {
      findings.add(PluginCheckFinding(severity: PluginCheckSeverity.error, code: 'manifest', message: err));
    }
    if (manifest == null) {
      return PluginCheckReport(
        manifest: null,
        findings: findings,
        exfiltrationPairs: const [],
        highestRiskPermissions: const [],
      );
    }

    if (manifest.usesOfficialNamespace && !allowOfficialNamespace) {
      findings.add(const PluginCheckFinding(
        severity: PluginCheckSeverity.error,
        code: 'reserved_namespace',
        message: 'Community plugins cannot use the reserved com.affluentlabs.* namespace.',
      ));
    }

    final perms = manifest.permissionSet;
    final exfilPairs = detectExfiltrationPairs(perms);
    // Highlight exfiltration pairs FIRST per B12 Verification Checklist rule!
    for (final pair in exfilPairs) {
      findings.add(PluginCheckFinding(
        severity: PluginCheckSeverity.warning,
        code: 'exfiltration_pair',
        message: 'Flagged exfiltration pair declared: ${pair.$1.id} + ${pair.$2.id}. Requires heightened review.',
      ));
    }

    final highestRisk = [for (final p in perms) if (p.highestRisk) p];
    for (final p in highestRisk) {
      findings.add(PluginCheckFinding(
        severity: PluginCheckSeverity.warning,
        code: 'highest_risk_permission',
        message: 'Highest-risk permission "${p.id}" declared: verify least-privilege use and per-action user visibility.',
      ));
    }

    // Static scan of entry source line by line.
    final lines = entrySource.replaceAll('\r\n', '\n').split('\n');
    for (var i = 0; i < lines.length; i++) {
      final lineNum = i + 1;
      final line = lines[i];
      if (_evalPattern.hasMatch(line)) {
        findings.add(PluginCheckFinding(
          severity: PluginCheckSeverity.error,
          code: 'dynamic_code_exec',
          message: 'Dynamic code execution (eval / Function) is disallowed in plugins.',
          line: lineNum,
        ));
      }
      if (_remoteImagePattern.hasMatch(line)) {
        findings.add(PluginCheckFinding(
          severity: PluginCheckSeverity.error,
          code: 'remote_image_url',
          message: 'Remote image/icon URLs in plugin panels are forbidden (Tier 2 privacy rule).',
          line: lineNum,
        ));
      }
      if (_protectedHostKeyPattern.hasMatch(line)) {
        findings.add(PluginCheckFinding(
          severity: PluginCheckSeverity.error,
          code: 'protected_host_field',
          message: 'Plugins must never attempt to alter known_hosts, hostKey, or trust settings.',
          line: lineNum,
        ));
      }
      if (_hardcodedSecretPattern.hasMatch(line)) {
        findings.add(PluginCheckFinding(
          severity: PluginCheckSeverity.error,
          code: 'hardcoded_private_key',
          message: 'Hardcoded private key material detected in plugin source.',
          line: lineNum,
        ));
      }
      // Check undeclared API usage
      for (final entry in _apiUsageToPermission.entries) {
        if (line.contains(entry.key) && !perms.contains(entry.value)) {
          findings.add(PluginCheckFinding(
            severity: PluginCheckSeverity.error,
            code: 'undeclared_permission',
            message: 'Calls ${entry.key} without declaring "${entry.value.id}" in manifest.json.',
            line: lineNum,
          ));
        }
      }
    }

    return PluginCheckReport(
      manifest: manifest,
      findings: findings,
      exfiltrationPairs: exfilPairs,
      highestRiskPermissions: highestRisk,
    );
  }

  /// Checks a complete `.zestplugin` ZIP archive (structural ZIP safety + manifest + source lint).
  static PluginCheckReport checkZip(Uint8List zipBytes, {bool allowOfficialNamespace = false}) {
    final Map<String, Uint8List> files;
    try {
      files = PluginPackageVerifier.extractSafeZip(zipBytes);
    } on PluginVerificationException catch (e) {
      return PluginCheckReport(
        manifest: null,
        findings: [PluginCheckFinding(severity: PluginCheckSeverity.error, code: e.code, message: e.message)],
        exfiltrationPairs: const [],
        highestRiskPermissions: const [],
      );
    }

    final manifestJson = utf8.decode(files['manifest.json']!, allowMalformed: false);
    final (manifest, _) = PluginManifest.parse(manifestJson);
    final entryName = manifest?.entry ?? 'main.js';
    final entryBytes = files[entryName];
    if (entryBytes == null) {
      return PluginCheckReport(
        manifest: manifest,
        findings: [
          PluginCheckFinding(
            severity: PluginCheckSeverity.error,
            code: 'missing_entry',
            message: 'Entry file "$entryName" is missing from archive.',
          ),
        ],
        exfiltrationPairs: const [],
        highestRiskPermissions: const [],
      );
    }
    return checkFiles(
      manifestJson: manifestJson,
      entrySource: utf8.decode(entryBytes, allowMalformed: false),
      allowOfficialNamespace: allowOfficialNamespace,
    );
  }
}
