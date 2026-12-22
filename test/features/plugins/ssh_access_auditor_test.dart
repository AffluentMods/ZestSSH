import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/plugins/official/ssh_access_auditor.dart';
import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_checker.dart';
import 'package:zestssh/features/plugins/plugin_kv_store.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_policy.dart';
import 'package:zestssh/features/plugins/plugin_providers.dart' show collectPluginCommandOutput;
import 'package:zestssh/features/plugins/plugin_runtime.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';
import 'package:zestssh/features/scripting/script_runner.dart';

/// Builds a structurally valid OpenSSH `ssh-rsa` public key blob of exact [modulusBits].
String _fakeOpenSshRsaKey(int modulusBits, {String comment = ''}) {
  final out = BytesBuilder();
  void writeStr(List<int> bytes) {
    final len = ByteData(4)..setUint32(0, bytes.length, Endian.big);
    out.add(len.buffer.asUint8List());
    out.add(bytes);
  }

  writeStr(utf8.encode('ssh-rsa'));
  writeStr(const [0x01, 0x00, 0x01]); // e = 65537
  final byteLen = (modulusBits + 7) ~/ 8;
  final mod = Uint8List(byteLen + 1);
  mod[0] = 0x00; // positive mpint sign byte
  mod[1] = 0x80; // MSB set -> exact modulusBits!
  writeStr(mod);
  final b64 = base64Encode(out.toBytes());
  return comment.isEmpty ? 'ssh-rsa $b64' : 'ssh-rsa $b64 $comment';
}

String _fakeEd25519Key(int seed, {String comment = ''}) {
  final out = BytesBuilder();
  void writeStr(List<int> bytes) {
    final len = ByteData(4)..setUint32(0, bytes.length, Endian.big);
    out.add(len.buffer.asUint8List());
    out.add(bytes);
  }

  writeStr(utf8.encode('ssh-ed25519'));
  writeStr(List<int>.generate(32, (i) => (seed * 31 + i) & 0xFF));
  final b64 = base64Encode(out.toBytes());
  return comment.isEmpty ? 'ssh-ed25519 $b64' : 'ssh-ed25519 $b64 $comment';
}

String _fakeDsaKey(int seed, {String comment = ''}) {
  final b64 = base64Encode(List<int>.generate(40, (i) => (seed + i) & 0xFF));
  return comment.isEmpty ? 'ssh-dss $b64' : 'ssh-dss $b64 $comment';
}

class _FakeAuthorizedKeysTransport implements AuthorizedKeysRemoteTransport {
  _FakeAuthorizedKeysTransport(
    this.files, {
    this.failAtomicReplace = false,
    this.concurrentEditAfterBackup,
  });

  final Map<String, String> files;
  final Map<String, String> backups = {};
  final bool failAtomicReplace;
  final String? concurrentEditAfterBackup;

  String _k(String hostId, String account) => '$hostId:$account';

  @override
  Future<String> readAuthorizedKeys(String hostId, String account) async => files[_k(hostId, account)] ?? '';

  @override
  Future<void> writeBackup(String hostId, String account, String backupPath, String originalContent) async {
    backups['$hostId:$account:$backupPath'] = originalContent;
    if (concurrentEditAfterBackup != null) {
      // Simulate an admin editing authorized_keys AFTER read/backup and BEFORE atomic replace!
      files[_k(hostId, account)] = concurrentEditAfterBackup!;
    }
  }

  @override
  Future<void> atomicReplaceAuthorizedKeys(
    String hostId,
    String account,
    String newContent, {
    required String expectedOriginalContent,
  }) async {
    if (failAtomicReplace) {
      throw const FileSystemException('Simulated remote I/O interruption during atomic swap');
    }
    final current = files[_k(hostId, account)] ?? '';
    if (current != expectedOriginalContent) {
      throw StateError('concurrent_modification: remote authorized_keys changed before atomic replace');
    }
    files[_k(hostId, account)] = newContent;
  }
}

class _AuditorPluginApprover implements PluginActionApprover {
  @override
  Future<bool> confirmAction({
    required String pluginId,
    required String pluginName,
    required PluginTrustTier trustTier,
    required String callName,
    required String hostId,
    required String summary,
  }) async =>
      true;
}

class _AuditorPluginBackend implements PluginHostBackend {
  _AuditorPluginBackend(this.keysByHost, this.sshdByHost);

  final Map<String, String> keysByHost;
  final Map<String, String> sshdByHost;
  final managedKeys = <String>[];

  @override
  Future<List<Map<String, Object?>>> listHosts(Set<String> allowedHostIds, {String? query}) async => [
        for (final id in allowedHostIds)
          {'id': id, 'name': 'host-$id', 'address': '192.168.10.50', 'port': 22, 'protocol': 'ssh', 'user': 'ops'},
      ];

  @override
  Future<Map<String, Object?>> runCommand(String hostId, String command) async {
    if (command.contains('authorized_keys')) {
      final out = keysByHost[hostId];
      if (out == null) return {'output': 'Permission denied', 'exitCode': 1};
      return {'output': out, 'exitCode': 0};
    }
    if (command.contains('sshd -T')) {
      return {'output': '', 'exitCode': 1}; // force fallback to raw sshd_config in test
    }
    if (command.contains('sshd_config')) {
      final out = sshdByHost[hostId];
      if (out == null) return {'output': 'Permission denied', 'exitCode': 1};
      return {'output': out, 'exitCode': 0};
    }
    return {'output': '', 'exitCode': 0};
  }

  @override
  Future<List<Map<String, Object?>>> listSessions(Set<String> allowedHostIds) async => const [];

  @override
  Future<String?> hostIdForSession(String sessionId) async => null;

  @override
  Future<String> readTerminal(String sessionId, {required int lines}) async => '';

  @override
  Future<void> writeSftp(String hostId, String remotePath, String content) async {}

  @override
  Future<void> managePortForward(String hostId, Map<String, Object?> spec) async {}

  @override
  Future<void> writeHost(String hostId, Map<String, Object?> patch) async {}

  @override
  Future<Map<String, Object?>> manageKey(String hostId, Map<String, Object?> action) async {
    managedKeys.add('$hostId:${action['op']}:${action['fingerprint']}');
    return {'ok': true};
  }

  @override
  Future<Map<String, Object?>> fetchHttps(
    Uri uri, {
    String method = 'GET',
    Map<String, String>? headers,
    String? body,
    List<InternetAddress> vettedAddresses = const [],
    Future<({Uri uri, List<InternetAddress> addresses})> Function(Uri redirectTarget)? validateRedirect,
  }) async =>
      throw StateError('Official SSH Access Auditor makes zero network calls.');
}

void main() {
  test('C1 SSH Access Auditor detects all 6 finding classes (weak DSA/RSA-1024, reused, unnamed, gone user, PermitRootLogin, PasswordAuthentication) and exports CSV + text', () {
    final reusedEd = _fakeEd25519Key(1, comment: 'ops@workstation');
    final goneUserKey = _fakeEd25519Key(2, comment: 'former-alice@laptop');
    final weakRsa1024 = _fakeOpenSshRsaKey(1024, comment: 'legacy-rsa');
    final strongRsa4096 = _fakeOpenSshRsaKey(4096, comment: 'ci-runner');
    final weakDsa = _fakeDsaKey(9, comment: 'old-switch-dsa');
    final unnamedEd = _fakeEd25519Key(55);

    final parsedReused = SshAccessAuditor.parseAuthorizedKeys(reusedEd, hostId: 'h1', hostName: 'web-01', account: 'ops');
    final reusedFp = parsedReused.single.fingerprintSha256;

    final report = SshAccessAuditor.audit(
      snapshots: [
        SshHostAuditSnapshot(
          hostId: 'h1',
          hostName: 'web-01',
          authorizedKeysByAccount: {
            'ops': [reusedEd, goneUserKey, weakRsa1024, strongRsa4096, unnamedEd].join('\n'),
          },
          sshdConfigText: '''
# Comment line
PermitRootLogin yes
PasswordAuthentication yes
PubkeyAuthentication yes
''',
        ),
        SshHostAuditSnapshot(
          hostId: 'h2',
          hostName: 'db-01',
          authorizedKeysByAccount: {
            'admin': [reusedEd, weakDsa].join('\n'),
          },
          sshdConfigText: '''
PermitRootLogin no
PasswordAuthentication no
''',
        ),
      ],
      knownKeyLabelsByFingerprint: {reusedFp: 'Ops Primary Key'},
      departedUsers: const {'former-alice'},
      nowUtc: DateTime.utc(2026, 12, 16, 12),
    );

    expect(report.hostsAudited, 2);
    expect(report.keys.length, 7);
    expect(report.matchedKeyLabels[reusedFp], 'Ops Primary Key');

    final kinds = {for (final f in report.findings) f.kind};
    expect(
      kinds,
      containsAll([
        SshAuditFindingKind.goneUser,
        SshAuditFindingKind.unnamedKey,
        SshAuditFindingKind.permitRootLogin,
        SshAuditFindingKind.weakKey,
        SshAuditFindingKind.passwordAuthEnabled,
        SshAuditFindingKind.reusedKey,
      ]),
    );
    // Ensure strong RSA-4096 was NOT flagged as weak!
    expect(
      report.findings.where((f) => f.kind == SshAuditFindingKind.weakKey).length,
      2, // RSA-1024 + DSA only
    );

    final csv = SshAccessAuditor.exportCsv(report);
    expect(csv, startsWith('severity,kind,hosts,account,fingerprint,summary,remediation\n'));
    expect(csv, contains('permitRootLogin'));
    expect(csv, contains('weakKey'));
    expect(csv, contains('reusedKey'));
    expect(csv, isNot(contains('\u2014')));
    expect(csv, isNot(contains('\u2013')));

    final textReport = SshAccessAuditor.exportPlainTextReport(report);
    expect(textReport, contains('ZestSSH SSH Access Audit Report'));
    expect(textReport, contains('Hosts audited: 2'));
    expect(textReport, isNot(contains('\u2014')));
    expect(textReport, isNot(contains('\u2013')));
  });

  test('C1 key removal requires confirmation, writes timestamped backup FIRST, swaps atomically, preserves original on mid-run failure, and logs plugin actor', () async {
    final keepKey = _fakeEd25519Key(10, comment: 'keep@ops');
    final dropKey = _fakeOpenSshRsaKey(1024, comment: 'drop@legacy');
    final original = '$keepKey\n$dropKey\n';
    final dropFp = SshAccessAuditor.parseAuthorizedKeys(dropKey, hostId: 'h1', hostName: 'web-01', account: 'ops')
        .single
        .fingerprintSha256;

    final plan = SshAccessAuditor.planKeyRemoval(
      hostId: 'h1',
      hostName: 'web-01',
      account: 'ops',
      fingerprintSha256: dropFp,
      originalAuthorizedKeys: original,
      nowUtc: DateTime.utc(2026, 12, 16, 15, 30, 0),
    );
    expect(plan.removedLineCount, 1);
    expect(plan.backupPath, startsWith('~/.ssh/authorized_keys.zestbak.'));
    expect(plan.updatedContent, contains(keepKey));
    expect(plan.updatedContent, isNot(contains(dropKey)));

    // 1. Declined by user -> zero backups, zero edits, logged as refused with plugin actor
    final declinedTransport = _FakeAuthorizedKeysTransport({'h1:ops': original});
    final declined = await SshAccessAuditor.executeKeyRemoval(
      plan: plan,
      transport: declinedTransport,
      confirmWithUser: (_) async => false,
    );
    expect(declined.applied, isFalse);
    expect(declinedTransport.backups, isEmpty);
    expect(declinedTransport.files['h1:ops'], original);
    expect(declined.activityEntry.actor, kSshAccessAuditorActor);
    expect(declined.activityEntry.outcome, 'refused');

    // 2. Mid-run atomic swap failure -> backup exists AND original authorized_keys stays 100% intact!
    final failingTransport = _FakeAuthorizedKeysTransport({'h1:ops': original}, failAtomicReplace: true);
    final failed = await SshAccessAuditor.executeKeyRemoval(
      plan: plan,
      transport: failingTransport,
      confirmWithUser: (_) async => true,
    );
    expect(failed.applied, isFalse);
    expect(failingTransport.backups.length, 1);
    expect(failingTransport.files['h1:ops'], original);
    expect(failed.activityEntry.actor, kSshAccessAuditorActor);
    expect(failed.activityEntry.outcome, 'error');

    // 3. Approved & successful -> backup written first, key removed cleanly, actor logged!
    final okTransport = _FakeAuthorizedKeysTransport({'h1:ops': original});
    final ok = await SshAccessAuditor.executeKeyRemoval(
      plan: plan,
      transport: okTransport,
      confirmWithUser: (p) async => p.fingerprintSha256 == dropFp && p.hostId == 'h1',
    );
    expect(ok.applied, isTrue);
    expect(ok.removedLineCount, 1);
    expect(okTransport.backups.values.single, original);
    expect(okTransport.files['h1:ops'], contains(keepKey));
    expect(okTransport.files['h1:ops'], isNot(contains(dropKey)));
    expect(ok.activityEntry.actor, kSshAccessAuditorActor);
    expect(ok.activityEntry.outcome, 'ok');
  });

  test('C1 official plugin bundle passes PluginChecker with 0 errors and runs end-to-end inside QuickJS-ng PluginRuntimeManager', () async {
    final manifestJson = File('tool/plugins/official/ssh-access-auditor/manifest.json').readAsStringSync();
    final mainJs = File('tool/plugins/official/ssh-access-auditor/main.js').readAsStringSync();

    // Official namespace check: passes when allowOfficialNamespace == true, refused when false!
    final officialCheck = PluginChecker.checkFiles(
      manifestJson: manifestJson,
      entrySource: mainJs,
      allowOfficialNamespace: true,
    );
    expect(officialCheck.passed, isTrue, reason: '${officialCheck.findings}');
    expect(officialCheck.errorCount, 0);
    expect(officialCheck.exfiltrationPairs, isEmpty);

    final communityCheck = PluginChecker.checkFiles(
      manifestJson: manifestJson,
      entrySource: mainJs,
      allowOfficialNamespace: false,
    );
    expect(communityCheck.passed, isFalse);

    // Sign as Official plugin with pinned offline root key + official publisher cert!
    final ed = Ed25519();
    final rootKey = await ed.newKeyPair();
    final rootPub = await rootKey.extractPublicKey();
    final pubKey = await ed.newKeyPair();
    final mktKey = await ed.newKeyPair();

    final officialZip = await buildSignedPluginZip(
      files: {
        'manifest.json': Uint8List.fromList(utf8.encode(manifestJson)),
        'main.js': Uint8List.fromList(utf8.encode(mainJs)),
      },
      pluginId: kSshAccessAuditorPluginId,
      publisherId: 'affluentlabs',
      version: (jsonDecode(manifestJson) as Map)['version'] as String,
      reviewTier: PluginTrustTier.official,
      rootKeyPair: rootKey,
      publisherKeyPair: pubKey,
      publisherKeyId: 'official-key-1',
      marketplaceKeyPair: mktKey,
      marketplaceKeyId: 'marketplace-key-1',
    );

    final reusedKey = _fakeEd25519Key(42, comment: 'ops@shared');
    final dsaKey = _fakeDsaKey(7, comment: 'legacy-dsa');
    final backend = _AuditorPluginBackend(
      {
        'h1': '$reusedKey\n$dsaKey\n',
        'h2': '$reusedKey\n',
      },
      {
        'h1': 'PermitRootLogin yes\nPasswordAuthentication yes\n',
        'h2': 'PermitRootLogin no\nPasswordAuthentication no\n',
      },
    );

    final manager = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
      kvStore: PluginKvStore(),
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: true,
        onOsAuth: (_, _) async => true,
        onPersonalLocalConfirm: (_, _) async => true,
      ),
      approver: _AuditorPluginApprover(),
      backend: backend,
    );

    final installed = await manager.install(officialZip);
    expect(installed.trustTier, PluginTrustTier.official);
    await manager.grantPermission(kSshAccessAuditorPluginId, PluginPermission.hostsRead);
    await manager.grantPermission(kSshAccessAuditorPluginId, PluginPermission.commandsRun);
    manager.setHostScope(kSshAccessAuditorPluginId, {'h1', 'h2'});

    final run = await manager.runPlugin(kSshAccessAuditorPluginId);
    expect(run.status, ScriptRunStatus.ok, reason: '${run.error}');
    final out = run.value as Map;
    expect(out['hostsComplete'], 2);
    expect(out['hostsUnreadable'], 0);
    expect((out['findings'] as List).length, greaterThanOrEqualTo(4));
    expect(installed.renderedPanels['main'], isNotNull);
    expect(
      manager.activityLog.any((a) => a.actor == kSshAccessAuditorActor && a.callName == 'commands.run'),
      isTrue,
    );

    // Unreadable host (permission denied) MUST NOT be counted as complete or clean!
    final deniedBackend = _AuditorPluginBackend(const {}, const {});
    final deniedMgr = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
      kvStore: PluginKvStore(),
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: true,
        onOsAuth: (_, _) async => true,
        onPersonalLocalConfirm: (_, _) async => true,
      ),
      approver: _AuditorPluginApprover(),
      backend: deniedBackend,
    );
    await deniedMgr.install(officialZip);
    await deniedMgr.grantPermission(kSshAccessAuditorPluginId, PluginPermission.hostsRead);
    await deniedMgr.grantPermission(kSshAccessAuditorPluginId, PluginPermission.commandsRun);
    deniedMgr.setHostScope(kSshAccessAuditorPluginId, {'h3'});
    final deniedRun = await deniedMgr.runPlugin(kSshAccessAuditorPluginId);
    expect(deniedRun.status, ScriptRunStatus.ok, reason: '${deniedRun.error}');
    final deniedOut = deniedRun.value as Map;
    expect(deniedOut['hostsComplete'], 0);
    expect(deniedOut['hostsUnreadable'], 1);
    final deniedKinds = {for (final f in (deniedOut['findings'] as List)) (f as Map)['kind']};
    expect(deniedKinds, containsAll(['unreadable_keys', 'unreadable_config']));
  });

  test('C1 key removal guards: removesLastKey flag, activeSessionFingerprint lockout refusal, and compare-and-swap conflict',
      () async {
    final onlyKey = _fakeEd25519Key(77, comment: 'only-admin@laptop');
    final extraKey = _fakeEd25519Key(88, comment: 'backup@laptop');
    final onlyFp = SshAccessAuditor.parseAuthorizedKeys(onlyKey, hostId: 'h1', hostName: 'web-01', account: 'ops')
        .single
        .fingerprintSha256;

    // 1. Last-key detection flags removesLastKey == true.
    final lastKeyPlan = SshAccessAuditor.planKeyRemoval(
      hostId: 'h1',
      hostName: 'web-01',
      account: 'ops',
      fingerprintSha256: onlyFp,
      originalAuthorizedKeys: '$onlyKey\n',
      nowUtc: DateTime.utc(2026, 12, 16, 12),
    );
    expect(lastKeyPlan.removesLastKey, isTrue);
    expect(lastKeyPlan.remainingKeyCount, 0);

    // 2. Refuses to remove the key currently authenticating the active SSH session!
    final transport = _FakeAuthorizedKeysTransport({'h1:ops': '$onlyKey\n'});
    var confirmCalled = false;
    final lockoutOutcome = await SshAccessAuditor.executeKeyRemoval(
      plan: lastKeyPlan,
      transport: transport,
      activeSessionFingerprint: onlyFp,
      confirmWithUser: (_) async {
        confirmCalled = true;
        return true;
      },
    );
    expect(lockoutOutcome.applied, isFalse);
    expect(lockoutOutcome.activityEntry.outcome, 'refused');
    expect(confirmCalled, isFalse);
    expect(transport.backups, isEmpty);

    // 3. Compare-and-swap refuses if remote authorized_keys changed after plan was built!
    final twoKeyOrig = '$onlyKey\n$extraKey\n';
    final casPlan = SshAccessAuditor.planKeyRemoval(
      hostId: 'h1',
      hostName: 'web-01',
      account: 'ops',
      fingerprintSha256: onlyFp,
      originalAuthorizedKeys: twoKeyOrig,
      nowUtc: DateTime.utc(2026, 12, 16, 12),
    );
    expect(casPlan.removesLastKey, isFalse);
    final mutatedTransport = _FakeAuthorizedKeysTransport({'h1:ops': '$twoKeyOrig# edited concurrently\n'});
    final casOutcome = await SshAccessAuditor.executeKeyRemoval(
      plan: casPlan,
      transport: mutatedTransport,
      confirmWithUser: (_) async => true,
    );
    expect(casOutcome.applied, isFalse);
    expect(casOutcome.activityEntry.outcome, 'conflict');
    expect(mutatedTransport.backups, isEmpty);

    // 4. Concurrent edit occurring AFTER readAuthorizedKeys/writeBackup and BEFORE atomic replace
    // MUST fail atomic CAS and preserve the admin's concurrent edit!
    final adminNewKey = _fakeEd25519Key(99, comment: 'admin-added-concurrently@ops');
    final concurrentTransport = _FakeAuthorizedKeysTransport(
      {'h1:ops': twoKeyOrig},
      concurrentEditAfterBackup: '$twoKeyOrig$adminNewKey\n',
    );
    final raceOutcome = await SshAccessAuditor.executeKeyRemoval(
      plan: casPlan,
      transport: concurrentTransport,
      confirmWithUser: (_) async => true,
    );
    expect(raceOutcome.applied, isFalse);
    expect(concurrentTransport.files['h1:ops'], contains(adminNewKey));

    // 5. CSV export neutralizes spreadsheet formula prefixes (=, +, -, @).
    final formulaReport = SshAccessAuditor.audit(
      snapshots: [
        SshHostAuditSnapshot(
          hostId: 'hf',
          hostName: '=cmd|calc',
          authorizedKeysByAccount: const {'ops': ''},
          sshdConfigText: 'PermitRootLogin yes\n',
        ),
      ],
    );
    final safeCsv = SshAccessAuditor.exportCsv(formulaReport);
    expect(safeCsv, contains("'=cmd|calc"));

    // 6. Production command collector preserves REAL non-zero exit code even when stdout is non-empty!
    final nonZero = await collectPluginCommandOutput(
      stdout: Stream.value(Uint8List.fromList(utf8.encode('partial output before error'))),
      stderr: Stream.value(Uint8List.fromList(utf8.encode('Permission denied'))),
      done: Future<void>.value(),
      readExitCode: () => 1,
    );
    expect(nonZero['exitCode'], 1);
    expect(nonZero['output'], 'partial output before error');

    // Missing exit status (null) MUST map to -1, NEVER 0!
    final missingCode = await collectPluginCommandOutput(
      stdout: Stream.value(Uint8List.fromList(utf8.encode('some text'))),
      stderr: const Stream.empty(),
      done: Future<void>.value(),
      readExitCode: () => null,
    );
    expect(missingCode['exitCode'], -1);
  });
}
