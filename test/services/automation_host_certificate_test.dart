import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/host_cas/host_cas.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/services/automation_service.dart';
import 'package:zestssh/services/known_hosts_service.dart';
import 'package:zestssh/services/ssh_service.dart' show SSHHostKey;

/// A task on a host that shows an OpenSSH host certificate (5.0), on its
/// own connection (AutomationService's own client): the certificate is
/// offered and checked as a session's is. One of an authority trusted for the
/// host settles the host's key with no question, a changed key too, and the
/// known key stays as it was; one of an authority nobody trusted does not
/// count, and the host's key is then checked as before (a changed key stops
/// the run, and nothing is run).
///
/// The server is the WSL test sshd that shows host certificates
/// (packages/zest_ssh_core/tool/test_sshd.sh, 127.0.0.1:2283, its Ed25519
/// host key certified for 127.0.0.1 by the host authority made there); its
/// own client key logs in. Skips itself where it is not running. Override the
/// location with ZESTSSH_TEST_SSHD_HOST / ZESTSSH_TEST_HOSTCERT_SSHD_PORT /
/// ZESTSSH_TEST_SSHD_USER / ZESTSSH_TEST_SSHD_DIR.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final host = env['ZESTSSH_TEST_SSHD_HOST'] ?? '127.0.0.1';
  final port = int.tryParse(env['ZESTSSH_TEST_HOSTCERT_SSHD_PORT'] ?? '') ?? 2283;
  final user = env['ZESTSSH_TEST_SSHD_USER'] ?? env['USERNAME'] ?? env['USER'] ?? '';
  final dir = env['ZESTSSH_TEST_SSHD_DIR'] ?? '//wsl.localhost/Ubuntu/home/$user/zestssh-sshd-test';
  final en = lookupAppLocalizations(const Locale('en'));
  String? unavailable;
  late String clientKey;
  late String hostAuthority;
  late AppDatabase tree;
  late AutomationService tasks;

  // Another key than the host's: what this device knows for it, so that the
  // key the host shows is a changed one.
  final otherKey = SSHHostKey(type: 'ssh-ed25519', bytes: Uint8List.fromList(List<int>.generate(51, (i) => i + 7)));

  setUpAll(() async {
    try {
      final socket = await Socket.connect(host, port, timeout: const Duration(seconds: 2));
      socket.destroy();
    } catch (_) {
      unavailable = 'no test sshd with host certificates at $host:$port';
      return;
    }
    final key = File('$dir/client_ed25519');
    final authority = File('$dir/host_ca.pub');
    if (!key.existsSync() || !authority.existsSync()) {
      unavailable = 'the test key or the host authority of the test sshd is not there';
      return;
    }
    clientKey = key.readAsStringSync();
    hostAuthority = authority.readAsStringSync();
  });

  setUp(() async {
    L10nGlobal.update(en);
    FlutterSecureStorage.setMockInitialValues({});
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    tasks = AutomationService(tree, const FlutterSecureStorage());
  });

  tearDown(() async {
    tasks.dispose();
    await tree.close();
  });

  /// [authority] trusted in the Tree for every host, and [otherKey] known
  /// for the server.
  Future<void> trustAndKnowAnotherKey(String authority) async {
    await HostCas(tree).add(name: 'Test authority', key: HostCaKey.parse(authority), patterns: '*');
    await KnownHostsService(tree.knownHostsDao).trustHost(host, port, otherKey);
  }

  Future<AutomationResult> run() => tasks.debugExecute(
        host: host,
        port: port,
        username: user,
        keyPairs: SSHKeyPair.fromPem(clientKey),
        command: 'echo certified',
      );

  test('a certificate of a trusted authority: the task runs on a host whose key changed, and the known key stays',
      () async {
    if (unavailable != null) return markTestSkipped(unavailable!);
    await trustAndKnowAnotherKey(hostAuthority);
    final result = await run();
    expect(result.error, isEmpty);
    expect(result.success, isTrue);
    expect(result.output, 'certified\n');
    final known = (await tree.knownHostsDao.getAll()).single;
    expect(known.fingerprint, KnownHostsService(tree.knownHostsDao).getFingerprint(otherKey),
        reason: 'a certificate never changes the known key');
  });

  test('a saved host, run with nobody there: no question, and the command runs', () async {
    if (unavailable != null) return markTestSkipped(unavailable!);
    await trustAndKnowAnotherKey(hostAuthority);
    FlutterSecureStorage.setMockInitialValues({'identity_key_k1': clientKey});
    final at = DateTime(2026, 11, 24);
    await tree.identitiesDao.insertIdentity(IdentitiesCompanion(
      id: const Value('k1'),
      label: const Value('test key'),
      username: Value(user),
      authMethod: const Value('publicKey'),
      allowUnattended: const Value(true),
      createdAt: Value(at),
    ));
    await tree.connectionsDao.insertConnection(ConnectionsCompanion(
      id: const Value('h1'),
      label: const Value('certified'),
      host: Value(host),
      port: Value(port),
      identityId: const Value('k1'),
      createdAt: Value(at),
      updatedAt: Value(at),
    ));
    final result = await tasks.executeCommand(connectionId: 'h1', command: 'echo certified', unattended: true);
    expect(result.error, isEmpty);
    expect(result.output, 'certified\n');
  });

  test('a certificate of an authority nobody trusted, of a host whose key changed: refused as before, nothing run',
      () async {
    if (unavailable != null) return markTestSkipped(unavailable!);
    final other = File('packages/zest_ssh_core/test/fixtures/host-certs/ca_other.pub').readAsStringSync();
    await trustAndKnowAnotherKey(other);
    final result = await run();
    expect(result.success, isFalse);
    expect(result.output, isEmpty);
    expect(result.error, en.automationSvcHostKeyChanged);
    expect((await tree.knownHostsDao.getAll()).single.fingerprint,
        KnownHostsService(tree.knownHostsDao).getFingerprint(otherKey));
  });

  test('with no authority trusted the host is checked by its key alone, as before', () async {
    if (unavailable != null) return markTestSkipped(unavailable!);
    await KnownHostsService(tree.knownHostsDao).trustHost(host, port, otherKey);
    final result = await run();
    expect(result.success, isFalse);
    expect(result.error, en.automationSvcHostKeyChanged);
  });
}
