import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/host_cas/host_cas.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/known_hosts_service.dart';
import 'package:zestssh/services/ssh_connection_factory.dart';
import 'package:zestssh/services/ssh_service.dart' show SSHHostKey;

/// Server Monitor's background connection (ActiveSessionsNotifier.openExecClient) on a host that
/// shows an OpenSSH host certificate (5.0): it offers and checks host certificates with the
/// authorities of the host's space that cover it, as a session does, and a certificate that counts
/// settles the host's key with nobody asked, a changed one too; the known key stays as it was.
/// Without an authority that covers the host, the changed key is refused and the host waits for a
/// person to look at it.
///
/// The server is the WSL test sshd that shows host certificates
/// (packages/zest_ssh_core/tool/test_sshd.sh, 127.0.0.1:2283, its Ed25519 host key certified for
/// 127.0.0.1 by the host authority made there); its own client key logs in. Skips itself where it
/// is not running.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final env = Platform.environment;
  final address = env['ZESTSSH_TEST_SSHD_HOST'] ?? '127.0.0.1';
  final port = int.tryParse(env['ZESTSSH_TEST_HOSTCERT_SSHD_PORT'] ?? '') ?? 2283;
  final user = env['ZESTSSH_TEST_SSHD_USER'] ?? env['USERNAME'] ?? env['USER'] ?? '';
  final dir = env['ZESTSSH_TEST_SSHD_DIR'] ?? '//wsl.localhost/Ubuntu/home/$user/zestssh-sshd-test';

  String? unavailable;
  String clientKey = '';
  String hostAuthority = '';
  setUpAll(() async {
    try {
      final socket = await Socket.connect(address, port, timeout: const Duration(seconds: 2));
      socket.destroy();
    } catch (_) {
      unavailable = 'no test sshd with host certificates at $address:$port';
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

  // Another key than the host's: what this device knows for it, so the key the host shows is a
  // changed one.
  final otherKey = SSHHostKey(type: 'ssh-ed25519', bytes: Uint8List.fromList(List<int>.generate(51, (i) => i + 7)));

  late AppDatabase db;
  late ProviderContainer container;

  /// A Tree with the saved host h1 at the test server, signed in to with its client key;
  /// [authority] trusted for every host where given; [otherKey] known for it.
  Future<Connection> monitored({String? authority}) async {
    FlutterSecureStorage.setMockInitialValues({'identity_key_k1': clientKey});
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
      connectionTimeoutProvider.overrideWith((ref) => 5),
    ]);
    container.read(databaseSessionProvider.notifier).seed(db);
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    final at = DateTime(2026, 11, 26);
    await db.into(db.identities).insert(IdentitiesCompanion.insert(
          id: 'k1',
          label: 'test key',
          username: user,
          authMethod: 'publicKey',
          createdAt: at,
        ));
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'h1',
          label: 'certified',
          host: address,
          port: Value(port),
          identityId: const Value('k1'),
          createdAt: at,
          updatedAt: at,
        ));
    if (authority != null) {
      await HostCas(db).add(name: 'Test authority', key: HostCaKey.parse(authority), patterns: '*');
    }
    await KnownHostsService(db.knownHostsDao).trustHost(address, port, otherKey);
    return (await db.connectionsDao.getById('h1'))!;
  }

  test('with an authority of the host\'s space that covers it: the certificate settles a changed key, and the '
      'poll signs in', () async {
    if (unavailable != null) return markTestSkipped(unavailable!);
    final host = await monitored(authority: hostAuthority);
    final result = await container.read(activeSessionsProvider.notifier).openExecClient(host).timeout(
          const Duration(seconds: 30),
        );
    expect(result.outcome, MonitorExecOutcome.ok, reason: '${result.failedWith}');
    await result.service!.disconnect();
    final known = await db.knownHostsDao.getAll();
    expect(known.single.fingerprint, KnownHostsService(db.knownHostsDao).getFingerprint(otherKey),
        reason: 'a certificate never changes the known key');
  });

  test('with none: the changed key is refused, and waits for a person to look at it', () async {
    if (unavailable != null) return markTestSkipped(unavailable!);
    final host = await monitored();
    final result = await container.read(activeSessionsProvider.notifier).openExecClient(host).timeout(
          const Duration(seconds: 30),
        );
    expect(result.outcome, MonitorExecOutcome.needsHostKeyReview, reason: '${result.failedWith}');
  });
}

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
