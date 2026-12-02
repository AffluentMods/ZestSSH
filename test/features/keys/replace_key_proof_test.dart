import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/keys/replace_key.dart';
import 'package:zestssh/features/run/run_client.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/services/key_generation_service.dart';
import 'package:zestssh/services/known_hosts_service.dart';
import 'package:zestssh/services/proxy_dialer.dart';
import 'package:zestssh/services/ssh_service.dart';

/// Replace on all hosts' proof (step 3): the new key proves itself on a
/// connection of its own, made the way the link to the host was made.
///
/// Through the host's proxy (5.0), where the link went through one: a
/// proxy that stands in here, and records what it was asked, is asked for
/// the host. (The proof dialled the host directly, past the proxy.)
///
/// With the host certificate authorities the link offered (5.0): on the WSL
/// test sshd that shows a host certificate (packages/zest_ssh_core/tool/
/// test_sshd.sh, 127.0.0.1:2283), whose key this device knows as another
/// one, the certificate settles it; without them, the changed key is
/// refused and nothing is signed in. Those skip themselves where the server
/// is not running.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final env = Platform.environment;
  final address = env['ZESTSSH_TEST_SSHD_HOST'] ?? '127.0.0.1';
  final certPort = int.tryParse(env['ZESTSSH_TEST_HOSTCERT_SSHD_PORT'] ?? '') ?? 2283;
  final user = env['ZESTSSH_TEST_SSHD_USER'] ?? env['USERNAME'] ?? env['USER'] ?? '';
  final dir = env['ZESTSSH_TEST_SSHD_DIR'] ?? '//wsl.localhost/Ubuntu/home/$user/zestssh-sshd-test';

  late AppDatabase db;
  late ProviderContainer container;

  setUp(() async {
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
    ]);
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
  });

  Future<Connection> savedHost(String host, int port) async {
    final at = DateTime(2026, 11, 26);
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'h1',
          label: 'replaced',
          host: host,
          port: Value(port),
          createdAt: at,
          updatedAt: at,
        ));
    return (await db.connectionsDao.getById('h1'))!;
  }

  /// The proof, as the app runs it, on [link] for [host] with [keys].
  Future<void> prove(ReplaceLink link, Connection host, List<SSHKeyPair> keys) {
    final run = FutureProvider.autoDispose<void>((ref) => proveNewKey(ref, link, host, keys));
    final sub = container.listen(run.future, (_, _) {});
    addTearDown(sub.close);
    return sub.read();
  }

  test('a link made through the host\'s HTTP proxy: the proof goes through it too, never straight to the host',
      () async {
    // Nothing listens at the host's own address and port: a proof that
    // went there directly would be refused, and the proxy asked nothing.
    final unused = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final hostPort = unused.port;
    await unused.close();
    final asked = <String>[];
    final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(proxy.close);
    proxy.listen((client) {
      final got = <int>[];
      client.listen((data) {
        got.addAll(data);
        final text = latin1.decode(got);
        if (!text.contains('\r\n\r\n')) return;
        asked.add(text.split('\r\n').first);
        client.add(latin1.encode('HTTP/1.1 403 Forbidden\r\n\r\n'));
        unawaited(client.close());
      }, onError: (_) {});
    });
    final host = await savedHost('127.0.0.1', hostPort);
    final link = SshReplaceLink(RunClient(SshService(
      host: '127.0.0.1',
      port: hostPort,
      username: 'deploy',
      proxy: HttpProxyRoute('127.0.0.1', proxy.port),
      onHostKeyVerify: (_, _, _) async => true,
    )));
    expect(link.proxy, isA<HttpProxyRoute>());
    final key = SSHKeyPair.fromPem((await KeyGenerationService().generateEd25519(comment: 'demo')).privatePem).single;
    await expectLater(prove(link, host, [key]), throwsA(anything));
    expect(asked, ['CONNECT 127.0.0.1:$hostPort HTTP/1.1'], reason: 'the proof was not made through the proxy');
  });

  group('on a host that shows a host certificate (WSL test sshd)', () {
    String? unavailable;
    late List<SSHKeyPair> clientKeys;
    late List<int> authority;

    setUpAll(() async {
      try {
        final socket = await Socket.connect(address, certPort, timeout: const Duration(seconds: 2));
        socket.destroy();
      } catch (_) {
        unavailable = 'no test sshd with host certificates at $address:$certPort';
        return;
      }
      final key = File('$dir/client_ed25519');
      final ca = File('$dir/host_ca.pub');
      if (!key.existsSync() || !ca.existsSync()) {
        unavailable = 'the test key or the host authority of the test sshd is not there';
        return;
      }
      clientKeys = SSHKeyPair.fromPem(key.readAsStringSync());
      authority = base64.decode(ca.readAsStringSync().trim().split(RegExp(r'\s+'))[1]);
    });

    /// A link to the server with [trust], its key known here as another one.
    Future<(ReplaceLink, Connection)> linkWith(SSHHostCertificateTrust? trust) async {
      final host = await savedHost(address, certPort);
      final other = SSHHostKey(type: 'ssh-ed25519', bytes: Uint8List.fromList(List<int>.generate(51, (i) => i + 7)));
      await KnownHostsService(db.knownHostsDao).trustHost(address, certPort, other);
      final link = SshReplaceLink(RunClient(SshService(
        host: address,
        port: certPort,
        username: user,
        hostCertificates: trust,
        onHostKeyVerify: (_, _, _) async => true,
      )));
      return (link, host);
    }

    test('with the authorities the link offered: the certificate settles the changed key, and the key proves itself',
        () async {
      if (unavailable != null) return markTestSkipped(unavailable!);
      final (link, host) = await linkWith(SSHHostCertificateTrust(authorities: [Uint8List.fromList(authority)], hostName: address));
      await prove(link, host, clientKeys).timeout(const Duration(seconds: 30));
    });

    test('with none: the changed key is refused, and the proof fails', () async {
      if (unavailable != null) return markTestSkipped(unavailable!);
      final (link, host) = await linkWith(null);
      await expectLater(prove(link, host, clientKeys).timeout(const Duration(seconds: 30)), throwsA(anything));
    });
  });
}
