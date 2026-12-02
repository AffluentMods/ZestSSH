import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/password_managers/password_manager_approvals.dart';
import 'package:zestssh/features/password_managers/password_manager_cli.dart';
import 'package:zestssh/features/password_managers/password_manager_ref.dart';
import 'package:zestssh/features/password_managers/password_manager_requests.dart';
import 'package:zestssh/features/password_managers/password_managers.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/services/identity_secret_store.dart';
import 'package:zestssh/services/local_program_failure.dart' show LocalProgramTrust;

/// Connecting with a password from the person's password manager (3.0):
/// fetched and never kept; in an Orchard, where others can change the
/// key or the host, the person says yes the first time a password goes to
/// an address on this device, having seen what their password manager says
/// the item is; a changed host or item asks again; a phone asks the person
/// to type it (or fill it); a failure says why and lets them type it once.
///
/// A key of the person's own is asked about too, once on a device, where its
/// reference was not set there by its person: a restored backup can hold a
/// key that names an item of theirs beside a host of whoever made the backup.

class _Runner implements PmProcessRunner {
  _Runner(this.answer);

  PmProcessResult Function(List<String> args) answer;
  final calls = <List<String>>[];

  @override
  Future<PmProcessResult> run(String executable, List<String> args,
      {Map<String, String> environment = const {}, String? stdin, required Duration timeout}) async {
    calls.add(args);
    return answer(args);
  }
}

class _Asker implements PasswordManagerAsker {
  bool allow = true;
  String? typed = 'typed-once';
  final approvals = <(String, String)>[];
  final typedFor = <(String, PmFailure?, String?)>[];

  /// Whether each question said the key is the person's own.
  final personal = <bool>[];

  @override
  Future<bool> approve(PasswordManagerKind kind, PasswordRefDescription item, String destination,
      {bool personal = false}) async {
    approvals.add((item.title, destination));
    this.personal.add(personal);
    return allow;
  }

  @override
  Future<String?> typeOnce(PasswordManagerKind kind, String destination, {PmFailure? failure, String? details}) async {
    typedFor.add((destination, failure, details));
    return typed;
  }

  @override
  Future<String?> unlock(PasswordManagerKind kind, {required bool again}) async => 'master';
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase tree;
  late AppDatabase orchard;
  late _Runner runner;
  late PasswordManagers managers;
  late _Asker asker;
  late SharedPreferences prefs;
  late LocalProgramTrust trust;

  setUp(() async {
    SharedPreferences.setMockInitialValues(const {});
    FlutterSecureStorage.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    trust = LocalProgramTrust(prefs);
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    orchard = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true);
    runner = _Runner((args) => const PmProcessResult(0, 's3cret', ''));
    managers = PasswordManagers(
      runner: runner,
      settings: () => const PasswordManagerSettings(),
      environment: const {'PATH': '/usr/bin'},
      exists: (_) => true,
      isWindows: false,
      isMacOS: false,
    );
    asker = _Asker();
  });

  tearDown(() async {
    await tree.close();
    await orchard.close();
  });

  Identity key({String ref = 'op://Private/Bank/password', String id = 'k1'}) => Identity(
        id: id,
        label: 'Deploy',
        username: 'deploy',
        authMethod: 'passwordManager',
        passwordRef: PasswordRef.onePassword(ref)?.encode(),
        usesAgent: false,
        colorIndex: 0,
        isDefault: false,
        allowUnattended: false,
        passwordAfterKey: false,
        createdAt: DateTime(2026),
      );

  Future<String?> connect(AppDatabase db, Identity identity, {String host = 'web1.example.com', int port = 22, bool phone = false}) =>
      managedPassword(db, identity,
          username: identity.username,
          host: host,
          port: port,
          managers: phone ? null : managers,
          asker: asker,
          deviceTrust: trust);

  /// The reference of [identity] was set on this device by its person (the
  /// key saved in an editor here).
  Future<void> setHere(Identity identity) => agreePasswordRefHere(trust, identity.id, identity.passwordRef);

  test('a Tree, the reference set on this device: fetched at once, nothing asked, nothing kept', () async {
    await setHere(key());
    expect(await connect(tree, key()), 's3cret');
    expect(asker.approvals, isEmpty);
    expect(runner.calls.single, ['read', '--no-newline', '--', 'op://Private/Bank/password']);
    expect(await LocalStateStoreProbe.keys(tree), isEmpty);
  });

  group('a Tree, a reference that came from outside (a restored backup, sync, an import)', () {
    test('is asked about before its first fetch, with what the manager says the item is and where it goes; '
        'once on this device', () async {
      // A backup someone handed over: a host of theirs and a key that names an item of the person's.
      expect(await connect(tree, key(), host: 'evil.example.com'), 's3cret');
      expect(asker.approvals, [('Bank', 'deploy@evil.example.com:22')]);
      expect(asker.personal, [true], reason: 'the question says it came from outside, not that a team can change it');
      // Agreed to on this device from then on.
      expect(await connect(tree, key(), host: 'evil.example.com'), 's3cret');
      expect(await connect(tree, key()), 's3cret');
      expect(asker.approvals, hasLength(1));
    });

    test('declined, nothing is fetched, the connection stops, and it is asked again the next time', () async {
      asker.allow = false;
      await expectLater(connect(tree, key(), host: 'evil.example.com'), throwsA(isA<PasswordRefNotAllowed>()));
      expect(runner.calls, isEmpty, reason: 'the password manager was never asked for it');
      asker.allow = true;
      expect(await connect(tree, key()), 's3cret');
      expect(asker.approvals, hasLength(2));
    });

    test('a reference changed somewhere else asks again; another key is another question', () async {
      await setHere(key());
      expect(await connect(tree, key(ref: 'op://Private/Email/password')), 's3cret');
      expect(asker.approvals, [('Email', 'deploy@web1.example.com:22')]);
      expect(await connect(tree, key(id: 'k2')), 's3cret');
      expect(asker.approvals, hasLength(2));
    });

    test('what this device keeps of the yes names no item', () async {
      await connect(tree, key());
      final kept = prefs.getString(LocalProgramTrust.key)!;
      expect(kept, contains(passwordRefTrustKey('k1')));
      expect(kept, isNot(contains('Bank')));
      expect(kept, isNot(contains('op://')));
    });

    test('with no note of what this device agreed to, every fetch asks', () async {
      Future<String?> once() => managedPassword(tree, key(),
          username: 'deploy', host: 'web1.example.com', port: 22, managers: managers, asker: asker);
      await once();
      await once();
      expect(asker.approvals, hasLength(2));
    });
  });

  group('the person\'s own screens', () {
    IdentityCrudNotifier crud(AppDatabase db, {bool screens = true}) => IdentityCrudNotifier(
        db.identitiesDao, IdentitySecretStore.forDatabase(db, const FlutterSecureStorage()), db.connectionsDao,
        passwordRefTrust: screens ? trust : null);
    final bank = PasswordRef.onePassword('op://Private/Bank/password')!;
    final email = PasswordRef.onePassword('op://Private/Email/password')!;

    test('a key saved with a reference here was set by its person: fetched with no question; changed here, the same',
        () async {
      final id = await crud(tree).create(
          label: 'Deploy', username: 'deploy', authMethod: 'passwordManager', passwordRef: bank.encode());
      expect(await connect(tree, (await tree.identitiesDao.getById(id))!), 's3cret');
      await crud(tree).update(id: id, passwordRef: email.encode());
      expect(await connect(tree, (await tree.identitiesDao.getById(id))!), 's3cret');
      expect(asker.approvals, isEmpty);
    });

    test('a key written by what brings keys in from outside is not agreed to', () async {
      final id = await crud(tree, screens: false).create(
          label: 'Deploy', username: 'deploy', authMethod: 'passwordManager', passwordRef: bank.encode());
      expect(trust.agreed(passwordRefTrustKey(id), passwordRefFingerprint(bank)), isFalse);
    });

    test('a copy is agreed to only where its source was; a deleted key\'s yes goes with it', () async {
      final own = await crud(tree).create(
          label: 'Deploy', username: 'deploy', authMethod: 'passwordManager', passwordRef: bank.encode());
      final copy = await crud(tree).duplicate((await tree.identitiesDao.getById(own))!, label: 'Deploy 2');
      expect(trust.agreed(passwordRefTrustKey(copy), passwordRefFingerprint(bank)), isTrue);

      await tree.identitiesDao.insertIdentity(key(id: 'from-a-backup').toCompanion(false));
      final copied = await crud(tree).duplicate((await tree.identitiesDao.getById('from-a-backup'))!, label: 'Copy');
      expect(trust.agreed(passwordRefTrustKey(copied), passwordRefFingerprint(bank)), isFalse);

      await crud(tree).delete(own);
      expect(trust.agreed(passwordRefTrustKey(own), passwordRefFingerprint(bank)), isFalse);
    });

    test('a team\'s key is asked about for each address, wherever its reference was set', () async {
      await setHere(key());
      expect(await connect(orchard, key()), 's3cret');
      expect(asker.approvals, [('Bank', 'deploy@web1.example.com:22')]);
      expect(asker.personal, [false], reason: 'a team\'s question says others can change the key and the host');
    });
  });

  test('an Orchard: the yes names the item and where it goes, once for each address; a changed host or item asks again',
      () async {
    expect(await connect(orchard, key()), 's3cret');
    expect(asker.approvals, [('Bank', 'deploy@web1.example.com:22')]);
    expect(await connect(orchard, key()), 's3cret');
    expect(asker.approvals, hasLength(1), reason: 'allowed before on this device');

    // Someone points the host at their own server.
    expect(await connect(orchard, key(), host: 'evil.example.com'), 's3cret');
    expect(asker.approvals.last, ('Bank', 'deploy@evil.example.com:22'));
    // Or the key at another item.
    expect(await connect(orchard, key(ref: 'op://Private/Email/password')), 's3cret');
    expect(asker.approvals.last, ('Email', 'deploy@web1.example.com:22'));
    // Another port is another address.
    await connect(orchard, key(), port: 2222);
    expect(asker.approvals, hasLength(4));
  });

  test('an Orchard: declined, nothing is fetched and the connection stops', () async {
    asker.allow = false;
    await expectLater(connect(orchard, key()), throwsA(isA<PasswordRefNotAllowed>()));
    expect(runner.calls, isEmpty, reason: 'the password manager was never asked for it');
    // And not remembered as allowed.
    asker.allow = true;
    await connect(orchard, key());
    expect(asker.approvals, hasLength(2));
  });

  // A run with nobody there (automation) asks nobody: it gets the password
  // where no question is needed, and stops at the first one otherwise (it
  // once asked on screen and waited two minutes).
  group('with nobody there', () {
    final stop = StateError('nobody to ask');
    Future<String?> unattended(AppDatabase db, Identity identity, {bool phone = false}) => managedPassword(db, identity,
        username: identity.username,
        host: 'web1.example.com',
        port: 22,
        managers: phone ? null : managers,
        asker: NobodyToAsk(() => stop),
        deviceTrust: trust);

    test('an unlocked manager and a key of one\'s own, set on this device: fetched, with no question', () async {
      await setHere(key());
      expect(await unattended(tree, key()), 's3cret');
    });

    test('a key of one\'s own whose reference came from outside: stops, and nothing is fetched, until its person '
        'says yes once', () async {
      await expectLater(unattended(tree, key()), throwsA(same(stop)));
      expect(runner.calls.where((c) => c.first == 'read'), isEmpty, reason: 'the password was never asked for');
      expect(await connect(tree, key()), 's3cret');
      expect(await unattended(tree, key()), 's3cret');
    });

    test('a team key allowed for this address before: fetched; a new address stops, and nothing is fetched', () async {
      await expectLater(unattended(orchard, key()), throwsA(same(stop)));
      expect(runner.calls.where((c) => c.first == 'read'), isEmpty, reason: 'the password was never asked for');
      // Its person says yes once, in the app.
      expect(await connect(orchard, key()), 's3cret');
      expect(await unattended(orchard, key()), 's3cret');
    });

    test('a phone, which can only ask for it to be typed: stops', () async {
      await expectLater(unattended(tree, key(), phone: true), throwsA(same(stop)));
    });

    test('a manager that does not give it: stops, where a person would be asked to type it', () async {
      await setHere(key());
      runner.answer = (_) => const PmProcessResult(1, '', '[ERROR] account is not signed in');
      await expectLater(unattended(tree, key()), throwsA(same(stop)));
    });

    test('the session passes it whenever the run is unattended', () {
      final source = File('lib/providers/terminal_providers.dart').readAsStringSync();
      expect('PromptedAsker('.allMatches(source), hasLength(1));
      expect(source, contains('asker: unattended'));
      expect(source, contains('? NobodyToAsk(() => UnattendedSignInStopped(gl10n.unattendedNobodyToAsk))'));
    });
  });

  test('a phone: typed, or filled by the phone\'s password manager, never fetched', () async {
    expect(await connect(orchard, key(), phone: true), 'typed-once');
    expect(asker.typedFor.single, ('deploy@web1.example.com:22', null, null));
    expect(runner.calls, isEmpty);
  });

  test('a failure says why and what the tool said, and the person may type it once; stopped in the manager, it stops',
      () async {
    await setHere(key());
    runner.answer = (_) => const PmProcessResult(1, '', '[ERROR] account is not signed in');
    expect(await connect(tree, key()), 'typed-once');
    expect(asker.typedFor.single, ('deploy@web1.example.com:22', PmFailure.notSignedIn, '[ERROR] account is not signed in'));

    asker.typed = null;
    expect(await connect(tree, key()), isNull, reason: 'they cancelled the typing');

    runner.answer = (_) => const PmProcessResult(1, '', '[ERROR] authorization prompt dismissed');
    asker.typed = 'x';
    expect(await connect(tree, key()), isNull, reason: 'they said no in 1Password');
    expect(asker.typedFor, hasLength(2));
  });

  test('a key with no reference, or a bad one, never reaches a password manager', () async {
    final bad = key().copyWith(passwordRef: const Value('{"v":1,"m":"op","t":"--version"}'));
    await expectLater(connect(tree, bad), throwsA(isA<PasswordRefMissing>()));
    await expectLater(connect(tree, key().copyWith(passwordRef: const Value(null))), throwsA(isA<PasswordRefMissing>()));
    expect(runner.calls, isEmpty);
  });

  test('what is remembered names neither the item nor the host', () async {
    await connect(orchard, key());
    final stored = await LocalStateStoreProbe.values(orchard);
    expect(stored.join(), isNot(contains('web1')));
    expect(stored.join(), isNot(contains('Bank')));
    expect(stored.join(), contains(passwordRefUseOf(
        identityId: 'k1',
        ref: PasswordRef.onePassword('op://Private/Bank/password')!,
        username: 'deploy',
        host: 'web1.example.com',
        port: 22)));
  });
}

/// Reads a database's device-local state directly.
abstract final class LocalStateStoreProbe {
  static Future<List<String>> keys(AppDatabase db) async =>
      [for (final r in await db.select(db.localState).get()) r.key];

  static Future<List<String>> values(AppDatabase db) async =>
      [for (final r in await db.select(db.localState).get()) r.value];
}
