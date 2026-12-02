import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_ssh_core/dartssh2.dart' show SSHHostCertificateProblem;
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/host_cas/host_cas.dart';
import 'package:zestssh/features/hosts/host_tester.dart';
import 'package:zestssh/features/hosts/widgets/host_network_overrides_section.dart' show EffectiveTestConfig;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/services/known_hosts_service.dart';
import 'package:zestssh/services/ssh_service.dart' show SSHHostKey;

/// The host editor's Test connection on a host that shows an OpenSSH host
/// certificate (5.0): the certificate is offered and checked as a session
/// offers and checks it, with the authorities of the host's space that cover
/// the address. One that counts settles the host's key with no question, a
/// changed key too (the Test failed it, though a session connects), and the
/// known key stays as it was; of one that does not count the person is told
/// why, and the key is checked as before (a changed one fails the test before
/// anything is sent).
///
/// The server is the WSL test sshd that shows host certificates
/// (packages/zest_ssh_core/tool/test_sshd.sh, 127.0.0.1:2283, its Ed25519
/// host key certified for 127.0.0.1 by the host authority made there); its
/// own client key logs in. Skips itself where it is not running. Override the
/// location with ZESTSSH_TEST_SSHD_HOST / ZESTSSH_TEST_HOSTCERT_SSHD_PORT /
/// ZESTSSH_TEST_SSHD_USER / ZESTSSH_TEST_SSHD_DIR.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final env = Platform.environment;
  final address = env['ZESTSSH_TEST_SSHD_HOST'] ?? '127.0.0.1';
  final port = int.tryParse(env['ZESTSSH_TEST_HOSTCERT_SSHD_PORT'] ?? '') ?? 2283;
  final user = env['ZESTSSH_TEST_SSHD_USER'] ?? env['USERNAME'] ?? env['USER'] ?? '';
  final dir = env['ZESTSSH_TEST_SSHD_DIR'] ?? '//wsl.localhost/Ubuntu/home/$user/zestssh-sshd-test';
  final en = lookupAppLocalizations(const Locale('en'));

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

  // Another key than the host's: what this device knows for it, so that the
  // key the host shows is a changed one.
  final otherKey = SSHHostKey(type: 'ssh-ed25519', bytes: Uint8List.fromList(List<int>.generate(51, (i) => i + 7)));

  late AppDatabase db;
  late ProviderContainer container;

  /// A Tree with the saved host h1 at the test server, signed in to with its
  /// client key; [authority] trusted for every host; [otherKey] known for it.
  Future<(BuildContext, WidgetRef)> screen(WidgetTester tester, String authority) async {
    SharedPreferences.setMockInitialValues(const {});
    FlutterSecureStorage.setMockInitialValues({'identity_key_k1': clientKey});
    final prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.runAsync(() async {
      final at = DateTime(2026, 11, 24);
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
      await HostCas(db).add(name: 'Test authority', key: HostCaKey.parse(authority), patterns: '*');
      await KnownHostsService(db.knownHostsDao).trustHost(address, port, otherKey);
    });
    late BuildContext at;
    late WidgetRef widgetRef;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        databaseProvider.overrideWithValue(db),
        treeDatabaseProvider.overrideWithValue(db),
        connectionTimeoutProvider.overrideWith((ref) => 5),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: Consumer(builder: (context, ref, _) {
            at = context;
            widgetRef = ref;
            return const SizedBox();
          }),
        ),
      ),
    ));
    container = ProviderScope.containerOf(at);
    return (at, widgetRef);
  }

  Future<HostTestResult?> fullTest(WidgetTester tester, BuildContext at, WidgetRef ref) async {
    final result = await tester.runAsync(() => HostTester(
          context: at,
          ref: ref,
          hostId: 'h1',
          addressTypedHere: false,
          addressChosenHere: (_) async => false,
          wouldGoUnwatched: (db, {hostId, keyId}) async => false,
          requireCratesOpen: (db, {hostId, keyId}) async {},
        ).fullConnection(EffectiveTestConfig(host: address, port: port, identityKeyId: 'k1')).timeout(
              const Duration(seconds: 30),
            ));
    await tester.pump();
    return result;
  }

  testWidgets('a certificate of an authority trusted here: a changed key passes the test with no question, '
      'and the known key stays', (tester) async {
    if (unavailable != null) return markTestSkipped(unavailable!);
    final (at, ref) = await screen(tester, hostAuthority);
    final result = await fullTest(tester, at, ref);
    expect(result, isNotNull);
    expect(result!.success, isTrue, reason: result.message);
    expect(find.byType(Dialog), findsNothing, reason: 'nothing is asked of a host whose certificate counts');
    expect(container.read(hostCertificateNoticeProvider), isNull);
    final known = (await tester.runAsync(() => db.knownHostsDao.getAll()))!;
    expect(known.single.fingerprint, KnownHostsService(db.knownHostsDao).getFingerprint(otherKey),
        reason: 'a test keeps no trust of its own, and a certificate never changes the known key');
  });

  testWidgets('a certificate of an authority nobody trusted, with a changed key: the person is told why, and the '
      'test fails before anything is sent', (tester) async {
    if (unavailable != null) return markTestSkipped(unavailable!);
    final other = File('packages/zest_ssh_core/test/fixtures/host-certs/ca_other.pub').readAsStringSync();
    final (at, ref) = await screen(tester, other);
    final result = await fullTest(tester, at, ref);
    expect(result, isNotNull);
    expect(result!.success, isFalse);
    expect(result.message, en.connectionEditHostKeyUntrusted);
    final notice = container.read(hostCertificateNoticeProvider);
    expect(notice?.problem, SSHHostCertificateProblem.unknownAuthority);
    expect(notice?.host, address);
    expect(notice?.port, port);
  });
}
