import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_ssh_core/dartssh2.dart'
    show SSHHostCertificate, SSHHostCertificateCheck, SSHHostCertificateProblem, SSHHostCertificateTrust;
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/host_cas/host_cas.dart';
import 'package:zestssh/features/orchards/hostkeys/team_host_keys.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/known_hosts_service.dart';
import 'package:zestssh/services/ssh_service.dart';

import '../../helpers/orchard_db_fixture.dart';

/// What a connect trusts where a host shows an OpenSSH host certificate (5.0),
/// through the terminal's own host key verifier: a certificate that counts
/// connects with no question, a new host and a changed key alike, and leaves
/// the known host keys (and a team's pins) as they were; one that does not
/// count is told to the person, and the host's key is then checked as any
/// host's is. The authorities a connect offers come from the host's own
/// space alone.
String fixture(String name) =>
    File('packages/zest_ssh_core/test/fixtures/host-certs/$name').readAsStringSync().trim();

Uint8List blobOf(String name) => base64.decode(fixture(name).split(RegExp(r'\s+'))[1]);

const _host = 'server.test.example';

/// The certificate [name] (made by ssh-keygen over the Ed25519 test host
/// key) as the engine hands it over, checked with the test authority trusted
/// for [_host].
SSHHostKey shown(String name, {List<String> authorities = const ['ca_ed25519.pub']}) {
  final certificate = SSHHostCertificate.parse(blobOf('$name-cert.pub'));
  final SSHHostCertificateCheck check = certificate.check(SSHHostCertificateTrust(
    authorities: [for (final a in authorities) blobOf(a)],
    hostName: _host,
  ));
  return SSHHostKey(type: 'ssh-ed25519', bytes: certificate.publicKey, certificate: check);
}

SSHHostKey plain(int seed) =>
    SSHHostKey(type: 'ssh-ed25519', bytes: Uint8List.fromList(List<int>.generate(51, (i) => (seed + i) & 0xff)));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late ProviderContainer container;
  late ActiveSessionsNotifier sessions;
  HostKeyNotAccepted? refused;

  Future<void> open({bool orchard = false}) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: orchard);
    if (orchard) await seedOrchardAsOwner(db);
    final at = DateTime(2026, 11, 24);
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
        id: 'h1', label: 'h1', host: _host, createdAt: at, updatedAt: at));
    if (orchard) {
      await db.customStatement(
          "INSERT OR IGNORE INTO crate_items_meta (kind, item_key, crate_id) VALUES ('host', 'h1', ?)", [kFixtureCrateId]);
    }
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      sharedPreferencesProvider.overrideWithValue(prefs),
      askBeforeTrustingKeysProvider.overrideWith((ref) => true),
    ]);
    sessions = container.read(activeSessionsProvider.notifier);
  }

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  /// Runs the verifier of h1 on [k]; each prompt is answered with [answer]
  /// (true trusts) and collected.
  Future<(bool, List<HostKeyVerification>)> verify(SSHHostKey k,
      {bool answer = false, bool unattended = false}) async {
    final prompts = <HostKeyVerification>[];
    final queue = container.read(hostKeyVerificationQueueProvider.notifier);
    final sub = container.listen<List<HostKeyVerification>>(hostKeyVerificationQueueProvider, (_, next) {
      for (final v in next) {
        if (prompts.contains(v)) continue;
        prompts.add(v);
        scheduleMicrotask(() => queue.resolve(v, answer));
      }
    });
    try {
      final verifier = sessions.debugHostKeyVerifier(
          connectionId: 'h1', dialedHost: _host, dialedPort: 22, unattended: unattended);
      refused = null;
      try {
        return (await verifier(_host, 22, k), prompts);
      } on HostKeyNotAccepted catch (e) {
        refused = e;
        return (false, prompts);
      }
    } finally {
      sub.close();
    }
  }

  Future<List<KnownHost>> pins() => db.knownHostsDao.getAll();

  group('in the Tree', () {
    setUp(() => open());

    test('a certificate that counts: a host never seen connects with no question, and nothing is pinned', () async {
      final (ok, prompts) = await verify(shown('ed25519'));
      expect(ok, isTrue);
      expect(prompts, isEmpty);
      expect(await pins(), isEmpty, reason: 'known host keys are only what a person accepted');
      expect(container.read(hostCertificateNoticeProvider), isNull);
    });

    test('a certificate that counts: a changed key is taken quietly, and the pin stays as it was', () async {
      final known = KnownHostsService(db.knownHostsDao);
      await known.trustHost(_host, 22, plain(7));
      final (ok, prompts) = await verify(shown('ed25519'));
      expect(ok, isTrue);
      expect(prompts, isEmpty);
      final pinned = (await pins()).single;
      expect(pinned.fingerprint, known.getFingerprint(plain(7)));
    });

    test('a run with nobody there takes a certificate that counts too', () async {
      final (ok, _) = await verify(shown('ed25519'), unattended: true);
      expect(ok, isTrue);
    });

    for (final (name, problem) in [
      ('expired', SSHHostCertificateProblem.expired),
      ('wrong_principal', SSHHostCertificateProblem.wrongPrincipal),
      ('other_ca', SSHHostCertificateProblem.unknownAuthority),
      ('user_cert', SSHHostCertificateProblem.notHostCertificate),
    ]) {
      test('$name: the person is told why, and a new host is asked about as any new host', () async {
        final (ok, prompts) = await verify(shown(name), answer: false);
        expect(ok, isFalse);
        expect(prompts.single.isChanged, isFalse);
        expect(refused?.why, HostKeyRefusal.declinedNew);
        final notice = container.read(hostCertificateNoticeProvider);
        expect(notice?.problem, problem);
        expect(notice?.host, _host);
      });
    }

    test('one that does not count, of a host whose key is pinned: trusted by the pin, and told', () async {
      final k = shown('expired');
      await KnownHostsService(db.knownHostsDao).trustHost(_host, 22, SSHHostKey(type: k.type, bytes: k.bytes));
      final (ok, prompts) = await verify(k);
      expect(ok, isTrue);
      expect(prompts, isEmpty);
      expect(container.read(hostCertificateNoticeProvider)?.problem, SSHHostCertificateProblem.expired);
    });

    test('one that does not count, with another key pinned: the changed key is asked about, and refused', () async {
      await KnownHostsService(db.knownHostsDao).trustHost(_host, 22, plain(7));
      final (ok, prompts) = await verify(shown('expired'), answer: false);
      expect(ok, isFalse);
      expect(prompts.single.isChanged, isTrue);
      expect(refused?.why, HostKeyRefusal.declinedChanged);
    });

    test('a run with nobody there: a host it does not know stops, and nobody is told', () async {
      final (ok, prompts) = await verify(shown('expired'), unattended: true);
      expect(ok, isFalse);
      expect(prompts, isEmpty);
      expect(refused?.why, HostKeyRefusal.unknownUnattended);
      expect(container.read(hostCertificateNoticeProvider), isNull);
    });

    test('the authorities a connect offers: those of the space whose patterns cover the address', () async {
      expect(await sessions.debugHostCertificateTrust('h1', _host, 22), isNull);
      await HostCas(db).add(name: 'Test', key: HostCaKey.parse(fixture('ca_ed25519.pub')), patterns: '*.test.example');
      final trust = await sessions.debugHostCertificateTrust('h1', _host, 22);
      expect(trust?.authorities.single, blobOf('ca_ed25519.pub'));
      expect(trust?.hostName, _host);
      expect(await sessions.debugHostCertificateTrust('h1', '10.50.0.10', 22), isNull);
    });
  });

  group('in a team', () {
    setUp(() => open(orchard: true));

    test('a certificate that counts connects past a team pin of another key, and the pin stays', () async {
      await TeamHostKeys(db).pin(_host, 22, plain(9), crateId: kFixtureCrateId);
      final (ok, prompts) = await verify(shown('ed25519'));
      expect(ok, isTrue);
      expect(prompts, isEmpty);
      final pin = await TeamHostKeys(db).pinFor(_host, 22, crateId: kFixtureCrateId);
      expect(pin!.matches(plain(9)), isTrue);
    });

    test('one that does not count meets the team pin as any key does', () async {
      await TeamHostKeys(db).pin(_host, 22, plain(9), crateId: kFixtureCrateId);
      final (ok, prompts) = await verify(shown('expired'), answer: false);
      expect(ok, isFalse);
      expect(prompts.single.teamPin?.pinned, isTrue);
    });

    test('the authorities offered are those of the host\'s vault in the team, never the Tree\'s', () async {
      expect(await sessions.debugHostCertificateTrust('h1', _host, 22), isNull);
      await HostCas(db).add(
          name: 'Team', key: HostCaKey.parse(fixture('ca_rsa.pub')), patterns: '*', crateId: kFixtureCrateId);
      expect((await sessions.debugHostCertificateTrust('h1', _host, 22))?.authorities.single, blobOf('ca_rsa.pub'));
    });
  });
}
