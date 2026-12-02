import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/host_cas/host_cas.dart';
import 'package:zestssh/features/orchards/record/orchard_record.dart';

import '../../helpers/orchard_db_fixture.dart';

/// The trusted host certificate authorities of a space ([HostCas]): what a
/// key line reads as, and which authorities a connection to a host is given
/// (those whose patterns cover it; in a team, only those of the host's own
/// vault), and that only owners and admins write one in a team.
const _otherCrate = '77777777-7777-4777-8777-777777777777';

String fixture(String name) =>
    File('packages/zest_ssh_core/test/fixtures/host-certs/$name').readAsStringSync().trim();

Uint8List blobOf(String name) => base64.decode(fixture(name).split(RegExp(r'\s+'))[1]);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('reading an authority\'s key', () {
    test('a .pub line, its comment left off', () {
      final key = HostCaKey.parse(fixture('ca_ed25519.pub'));
      expect(key.type, 'ssh-ed25519');
      expect(key.blob, blobOf('ca_ed25519.pub'));
      expect(key.line.split(' '), hasLength(2));
      expect(key.patterns, isNull);
      expect(key.fingerprint, startsWith('SHA256:'));
    });

    test('RSA and ECDSA authorities', () {
      expect(HostCaKey.parse(fixture('ca_rsa.pub')).type, 'ssh-rsa');
      expect(HostCaKey.parse(fixture('ca_p384.pub')).type, 'ecdsa-sha2-nistp384');
    });

    test('a known_hosts @cert-authority line brings its patterns', () {
      final key = HostCaKey.parse('@cert-authority *.corp.example,!bastion.corp.example ${fixture('ca_ed25519.pub')}');
      expect(key.patterns, '*.corp.example,!bastion.corp.example');
      expect(key.blob, blobOf('ca_ed25519.pub'));
    });

    test('what is no authority\'s key is refused, saying which', () {
      HostCaKeyProblem? problem(String text) {
        try {
          HostCaKey.parse(text);
          return null;
        } on HostCaKeyRefused catch (e) {
          return e.problem;
        }
      }

      expect(problem(''), HostCaKeyProblem.notAKey);
      expect(problem('hello'), HostCaKeyProblem.notAKey);
      expect(problem('ssh-ed25519 not-base64!'), HostCaKeyProblem.notAKey);
      expect(problem('@revoked * ${fixture('ca_ed25519.pub')}'), HostCaKeyProblem.notAKey);
      // The type in front is not the one inside.
      expect(problem('ssh-rsa ${fixture('ca_ed25519.pub').split(' ')[1]}'), HostCaKeyProblem.notAKey);
      // Two keys at once.
      expect(problem('${fixture('ca_ed25519.pub')}\n${fixture('ca_rsa.pub')}'), HostCaKeyProblem.notAKey);
      // A certificate is a key of a kind no authority is.
      expect(problem(fixture('ed25519-cert.pub')), HostCaKeyProblem.notTaken);
      final rsa = File('packages/zest_ssh_core/test/fixtures/ssh-rsa/id_rsa.pub').readAsStringSync();
      expect(HostCaKey.tryParse(rsa), isNotNull, reason: 'an RSA key of 2048 to 16384 bits is taken');
    });
  });

  group('in the Tree', () {
    late AppDatabase db;
    late HostCas cas;
    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      cas = HostCas(db);
    });
    tearDown(() => db.close());

    test('no authority: nothing is offered, for any host', () async {
      expect(await cas.trustFor('web-01.corp.example', 22), isNull);
    });

    test('an authority counts for the hosts its patterns cover, and no other', () async {
      await cas.add(name: 'Office', key: HostCaKey.parse(fixture('ca_ed25519.pub')), patterns: '*.corp.example, !bastion.corp.example');
      final trust = await cas.trustFor('Web-01.corp.example.', 22);
      expect(trust, isNotNull);
      expect(trust!.authorities.single, blobOf('ca_ed25519.pub'));
      expect(trust.removed, isEmpty);
      expect(trust.hostName, 'web-01.corp.example', reason: 'the name a principal must be, as the host is held');
      expect(await cas.trustFor('bastion.corp.example', 22), isNull);
      expect(await cas.trustFor('web-01.other.example', 22), isNull);
      expect(await cas.trustFor('web-01.corp.example', 2222), isNull, reason: '[name]:port for another port');
    });

    test('a removed authority is given as removed, so connecting can say so', () async {
      final id = await cas.add(name: 'Office', key: HostCaKey.parse(fixture('ca_ed25519.pub')), patterns: '*.corp.example');
      await cas.setRemoved(id, true);
      final trust = (await cas.trustFor('web-01.corp.example', 22))!;
      expect(trust.authorities, isEmpty);
      expect(trust.removed.single, blobOf('ca_ed25519.pub'));
      expect(trust.offersCertificates, isTrue);
      await cas.setRemoved(id, false);
      expect((await cas.trustFor('web-01.corp.example', 22))!.authorities, hasLength(1));
      await cas.delete(id);
      expect(await cas.trustFor('web-01.corp.example', 22), isNull);
    });

    test('the same key is listed once', () async {
      await cas.add(name: 'Office', key: HostCaKey.parse(fixture('ca_ed25519.pub')), patterns: '*.corp.example');
      expect(
        () => cas.add(name: 'Again', key: HostCaKey.parse(fixture('ca_ed25519.pub')), patterns: '*'),
        throwsA(isA<HostCaAlreadyListed>().having((e) => e.name, 'name', 'Office')),
      );
    });

    test('patterns that cannot be saved are refused', () async {
      final key = HostCaKey.parse(fixture('ca_ed25519.pub'));
      expect(() => cas.add(name: 'x', key: key, patterns: ''), throwsArgumentError);
      expect(() => cas.add(name: 'x', key: key, patterns: '!a.example'), throwsArgumentError);
      final id = await cas.add(name: 'x', key: key, patterns: 'a.example');
      expect(() => cas.edit(id, name: 'x', patterns: 'a b'), throwsArgumentError);
    });

    test('a row that does not read (a key written by hand) is passed over', () async {
      final now = DateTime(2026, 11, 24);
      await db.into(db.hostCas).insert(HostCasCompanion.insert(
          id: 'bad', name: 'Bad', publicKey: 'ssh-ed25519 AAAA', patterns: '*', createdAt: now, updatedAt: now));
      expect(await cas.trustFor('web-01.corp.example', 22), isNull);
    });
  });

  group('an authority counts only in its own space', () {
    test('one of the Tree is not given for a team\'s database, nor the other way', () async {
      final tree = AppDatabase.forTesting(NativeDatabase.memory());
      final team = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true);
      addTearDown(tree.close);
      addTearDown(team.close);
      await seedOrchardAsOwner(team);
      await HostCas(tree).add(name: 'Mine', key: HostCaKey.parse(fixture('ca_ed25519.pub')), patterns: '*');
      final at = DateTime(2026, 11, 24);
      await team.into(team.connections).insert(
          ConnectionsCompanion.insert(id: 'h1', label: 'h1', host: 'web-01.corp.example', createdAt: at, updatedAt: at));
      expect(await HostCas(team).trustFor('web-01.corp.example', 22, hostId: 'h1'), isNull);
      await HostCas(team).add(
          name: 'Team', key: HostCaKey.parse(fixture('ca_rsa.pub')), patterns: '*', crateId: kFixtureCrateId);
      expect((await HostCas(team).trustFor('web-01.corp.example', 22, hostId: 'h1'))!.authorities.single,
          blobOf('ca_rsa.pub'));
      expect((await HostCas(tree).trustFor('web-01.corp.example', 22))!.authorities.single, blobOf('ca_ed25519.pub'));
    });
  });

  group('in a team', () {
    late AppDatabase db;
    final at = DateTime(2026, 11, 24);

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true);
      await seedOrchardAsOwner(db);
      await db.customStatement(
          "INSERT INTO orchard_crates (crate_id, name, level, switches, key_generation) VALUES (?, 'Other', 'manage', ?, 1)",
          [_otherCrate, jsonEncode(CrateSwitches.all.toList()..sort())]);
      for (final (id, crate) in [('h-a', kFixtureCrateId), ('h-b', _otherCrate)]) {
        await db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: id, label: id, host: '$id.corp.example', createdAt: at, updatedAt: at));
        await db.customStatement(
            "UPDATE crate_items_meta SET crate_id = ? WHERE kind = 'host' AND item_key = ?", [crate, id]);
        await db.customStatement(
            "INSERT OR IGNORE INTO crate_items_meta (kind, item_key, crate_id) VALUES ('host', ?, ?)", [id, crate]);
      }
    });
    tearDown(() => db.close());

    test('an authority counts only for the hosts of its own vault', () async {
      await HostCas(db).add(
          name: 'A', key: HostCaKey.parse(fixture('ca_ed25519.pub')), patterns: '*.corp.example', crateId: kFixtureCrateId);
      expect(await HostCas(db).trustFor('h-a.corp.example', 22, hostId: 'h-a'), isNotNull);
      expect(await HostCas(db).trustFor('h-b.corp.example', 22, hostId: 'h-b'), isNull);
      // A host that is none of this team's, and a connection with no saved host.
      expect(await HostCas(db).trustFor('h-a.corp.example', 22, hostId: 'elsewhere'), isNull);
      expect(await HostCas(db).trustFor('h-a.corp.example', 22), isNull);
    });

    test('a vault is required', () async {
      expect(() => HostCas(db).add(name: 'A', key: HostCaKey.parse(fixture('ca_ed25519.pub')), patterns: '*'),
          throwsArgumentError);
    });

    for (final role in ['owner', 'admin']) {
      test('an $role who may edit the vault writes one', () async {
        await db.customStatement('UPDATE orchard_info SET role = ? WHERE id = 1', [role]);
        await HostCas(db).add(
            name: 'A', key: HostCaKey.parse(fixture('ca_ed25519.pub')), patterns: '*', crateId: kFixtureCrateId);
        expect(await HostCas(db).all(), hasLength(1));
      });
    }

    test('anyone else may not, whatever they may do in the vault: the write guard refuses it', () async {
      final id = await HostCas(db).add(
          name: 'A', key: HostCaKey.parse(fixture('ca_ed25519.pub')), patterns: '*', crateId: kFixtureCrateId);
      await db.customStatement("UPDATE orchard_info SET role = 'r-ops' WHERE id = 1");
      final refused = throwsA(predicate((e) => '$e'.contains('orchard-access')));
      expect(
          () => HostCas(db).add(
              name: 'B', key: HostCaKey.parse(fixture('ca_rsa.pub')), patterns: '*', crateId: kFixtureCrateId),
          refused);
      expect(() => HostCas(db).edit(id, name: 'A', patterns: '*.corp.example'), refused);
      expect(() => HostCas(db).setRemoved(id, true), refused);
      expect(() => HostCas(db).delete(id), refused);
      expect((await HostCas(db).all()).single.patterns, '*');
    });

    test('an admin who may not edit the vault may not either', () async {
      await db.customStatement("UPDATE orchard_info SET role = 'admin' WHERE id = 1");
      await db.customStatement('UPDATE orchard_crates SET switches = ? WHERE crate_id = ?',
          [jsonEncode(['connect']), kFixtureCrateId]);
      expect(
          () => HostCas(db).add(
              name: 'A', key: HostCaKey.parse(fixture('ca_ed25519.pub')), patterns: '*', crateId: kFixtureCrateId),
          throwsA(predicate((e) => '$e'.contains('orchard-access'))));
    });
  });
}
