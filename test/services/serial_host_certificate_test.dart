import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/services/serial_service.dart';
import 'package:zestssh/services/ssh_service.dart' show SSHHostKey;

/// Serial over SSH offers and checks a console server's OpenSSH host
/// certificate (5.0) as a host's session does: with the authorities trusted
/// for it, certificates are offered first, and the one the server shows
/// reaches the host key verifier (the session's own, which settles a key by
/// a certificate that counts) on [SSHHostKey.certificate]. Without any, the
/// server is checked by its plain key, as before.
///
/// The server is the WSL test sshd that shows host certificates
/// (packages/zest_ssh_core/tool/test_sshd.sh, 127.0.0.1:2283, its Ed25519
/// host key certified for 127.0.0.1 by the host authority made there); its
/// own client key logs in. Skips itself where it is not running.
void main() {
  final env = Platform.environment;
  final host = env['ZESTSSH_TEST_SSHD_HOST'] ?? '127.0.0.1';
  final port = int.tryParse(env['ZESTSSH_TEST_HOSTCERT_SSHD_PORT'] ?? '') ?? 2283;
  final user = env['ZESTSSH_TEST_SSHD_USER'] ?? env['USERNAME'] ?? env['USER'] ?? '';
  final dir = env['ZESTSSH_TEST_SSHD_DIR'] ?? '//wsl.localhost/Ubuntu/home/$user/zestssh-sshd-test';
  String? unavailable;
  late List<SSHKeyPair> keys;
  late String authority;

  setUpAll(() async {
    try {
      final socket = await Socket.connect(host, port, timeout: const Duration(seconds: 2));
      socket.destroy();
    } catch (_) {
      unavailable = 'no test sshd with host certificates at $host:$port';
      return;
    }
    final key = File('$dir/client_ed25519');
    final ca = File('$dir/host_ca.pub');
    if (!key.existsSync() || !ca.existsSync()) {
      unavailable = 'the test key or the host authority of the test sshd is not there';
      return;
    }
    keys = SSHKeyPair.fromPem(key.readAsStringSync());
    authority = ca.readAsStringSync();
  });

  /// Opens a console session to the server with [trust], and what the
  /// verifier was given.
  Future<List<SSHHostKey>> connect(SSHHostCertificateTrust? trust) async {
    final seen = <SSHHostKey>[];
    final service = SerialOverSshService(
      host: host,
      port: port,
      username: user,
      keyPairs: keys,
      serialConfig: SerialConfig.cisco(),
      hostCertificates: trust,
      onHostKeyVerify: (h, p, key) async {
        seen.add(key);
        return true;
      },
    );
    addTearDown(service.disconnect);
    await service.connect().timeout(const Duration(seconds: 20));
    expect(service.isConnected, isTrue);
    return seen;
  }

  test('with the authority trusted, the certificate is offered and reaches the verifier, accepted', () async {
    if (unavailable != null) return markTestSkipped(unavailable!);
    final seen = await connect(SSHHostCertificateTrust(
      authorities: [base64.decode(authority.trim().split(RegExp(r'\s+'))[1])],
      hostName: host,
    ));
    final certificate = seen.single.certificate;
    expect(certificate, isNotNull, reason: 'no certificate was offered or handed over');
    expect(certificate!.accepted, isTrue);
    expect(seen.single.type, 'ssh-ed25519', reason: 'the key it certifies, as a plain key');
  });

  test('with none, the plain key, as before', () async {
    if (unavailable != null) return markTestSkipped(unavailable!);
    final seen = await connect(null);
    expect(seen.single.certificate, isNull);
  });
}
