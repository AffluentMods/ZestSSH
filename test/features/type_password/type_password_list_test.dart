// "Type a saved password" (5.0): which saved passwords it offers for a session,
// and which it reads. The password sign-ins the host uses first (the account
// the session signed in with, its default, its other accounts), then the
// person's other password sign-ins in their Tree, by name; never a key with no
// password, never one a password manager keeps; by name and user, never the
// password. A team host's own sign-ins only where the team's vault lets this
// member see that password (typed into a shell, its programs can read it): not
// one they may only sign in with, not one whose vault asks again first. The
// rule is checked again when the password is read.

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/features/orchards/guardrails.dart' show OrchardAccessRefused;
import 'package:zestssh/features/orchards/record/orchard_record.dart';
import 'package:zestssh/features/orchards/rules/route_authors.dart' show TeamRouteRequest;
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/features/type_password/type_password.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/identity_secret_store.dart';
import 'package:zestssh/services/ssh_service.dart';

import '../../helpers/orchard_db_fixture.dart';
import '../sharing/share_fakes.dart' show until;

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

class _AsSaved implements ConnectionResolver {
  @override
  Future<ResolvedConnection> resolve(String hostId) async => throw StateError('no networks here');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The team space of [db], open.
class _OneOrchard extends OrchardDatabasesNotifier {
  _OneOrchard(AppDatabase db) : super(OrchardDatabaseKeys(const FlutterSecureStorage())) {
    state = {kFixtureOrchardId: db};
  }
}

/// An SSH connection as far as the sessions can tell, that nothing is sent on.
class _Shell extends ShellService {
  final _state = StreamController<bool>.broadcast();
  bool _connected = false;

  @override
  Future<void> connect() async {
    _connected = true;
    _state.add(true);
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
    _state.add(false);
  }

  @override
  Stream<Uint8List> get stdout => const Stream.empty();
  @override
  Stream<Uint8List> get stderr => const Stream.empty();
  @override
  void write(Uint8List data) {}
  @override
  void resize(int width, int height) {}
  @override
  bool get isConnected => _connected;
  @override
  Stream<bool> get connectionState => _state.stream;
  @override
  bool get exitedCleanly => false;
  @override
  bool get isEncryptedSsh => true;
}

const _keysConnect = '11111111-1111-4111-8111-111111111111';
const _keysUse = '22222222-2222-4222-8222-222222222222';
const _keysAsk = '77777777-7777-4777-8777-777777777777';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase tree;
  late AppDatabase team;
  late ProviderContainer container;
  final at = DateTime(2026, 11, 23);

  /// The passwords kept, by identity, where the app keeps a Tree's.
  const treePasswords = {
    'i-deploy': 'pw-deploy-1',
    'i-root': 'pw-root-2',
    'i-keypw': 'pw-admin-3',
    'i-other': 'pw-backup-4',
    'i-alpha': 'pw-alpha-5',
    'i-stale': 'pw-stale-6',
  };

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({
      for (final e in treePasswords.entries) 'identity_password_${e.key}': e.value,
    });
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    team = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true);
    await seedOrchardAsOwner(team);
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
      connectionResolverProvider.overrideWithValue(_AsSaved()),
      orchardDatabasesProvider.overrideWith((ref) => _OneOrchard(team)),
    ]);
    container.read(databaseSessionProvider.notifier).seed(tree);
    container.read(activeSessionsProvider.notifier).debugShellFor = (_) => _Shell();

    Future<void> identity(AppDatabase db, String id, String label, String user, String method,
            {bool passwordAfterKey = false}) =>
        db.into(db.identities).insert(IdentitiesCompanion.insert(
              id: id,
              label: label,
              username: user,
              authMethod: method,
              passwordAfterKey: Value(passwordAfterKey),
              createdAt: at,
            ));
    // Your Tree.
    await identity(tree, 'i-deploy', 'prod deploy', 'deploy', 'password');
    await identity(tree, 'i-root', 'prod root', 'root', 'password');
    await identity(tree, 'i-ci', 'ci key', 'ci', 'publicKey');
    await identity(tree, 'i-keypw', 'admin key', 'admin', 'publicKey', passwordAfterKey: true);
    await identity(tree, 'i-other', 'Backup box', 'backup', 'password');
    await identity(tree, 'i-alpha', 'alpha', 'ops', 'password');
    // A password left from before it became a key: not one in use.
    await identity(tree, 'i-stale', 'old key', 'old', 'publicKey');
    await identity(tree, 'i-pm', 'from 1Password', 'svc', 'passwordManager');
    await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: 'h-web',
          label: 'web-01',
          host: '10.50.0.11',
          identityId: const Value('i-deploy'),
          createdAt: at,
          updatedAt: at,
        ));
    await tree.hostAccountsDao.setOtherAccounts('h-web', ['i-ci', 'i-root']);
  });

  tearDown(() async {
    container.dispose();
    await tree.close();
    await team.close();
  });

  ActiveSessionsNotifier notifier() => container.read(activeSessionsProvider.notifier);

  Future<String> open(AppDatabase db, String host, {String? asAccount, Space? space}) async {
    final connection = (await db.connectionsDao.getById(host))!;
    final id = notifier().startSession(connection, asAccount: asAccount, space: space)!;
    await until(() => container.read(activeSessionsProvider)[id]?.status == SessionStatus.connected,
        what: 'the session to $host');
    return id;
  }

  List<(String, bool, bool)> shown(SavedPasswordChoices found) =>
      [for (final c in found.choices) (c.identityId, c.ofThisHost, c.team)];

  group('A host of your Tree', () {
    test("the host's own sign-ins first, then your others by name; no key without a password, no password "
        "manager's", () async {
      final s = await open(tree, 'h-web');
      final found = await savedPasswordChoices(container.read, s);
      expect(shown(found), [
        ('i-deploy', true, false),
        ('i-root', true, false),
        ('i-keypw', false, false),
        ('i-alpha', false, false),
        ('i-other', false, false),
      ]);
      expect(found.teamLeftOut, isFalse);
      final deploy = found.choices.first;
      expect((deploy.label, deploy.username), ('prod deploy', 'deploy'));
    });

    test('the account the session signed in with comes first', () async {
      final s = await open(tree, 'h-web', asAccount: 'i-root');
      final found = await savedPasswordChoices(container.read, s);
      expect(shown(found).take(2), [('i-root', true, false), ('i-deploy', true, false)]);
    });

    test('never a password: by name and user only', () async {
      final s = await open(tree, 'h-web');
      final found = await savedPasswordChoices(container.read, s);
      final words = [for (final c in found.choices) ...[c.identityId, c.label, c.username, '$c']];
      for (final password in treePasswords.values) {
        expect(words.any((w) => w.contains(password)), isFalse, reason: password);
      }
    });

    test('the one picked is read, and only one in use', () async {
      final s = await open(tree, 'h-web');
      final found = await savedPasswordChoices(container.read, s);
      final byId = {for (final c in found.choices) c.identityId: c};
      expect(await readSavedPassword(container.read, s, byId['i-root']!), 'pw-root-2');
      expect(await readSavedPassword(container.read, s, byId['i-keypw']!), 'pw-admin-3');
      // A forged choice of a key whose password is not one in use reads nothing.
      const stale = SavedPasswordChoice(
          identityId: 'i-stale', label: 'old key', username: 'old', ofThisHost: false, team: false);
      expect(await readSavedPassword(container.read, s, stale), isNull);
    });
  });

  group("A team host's sign-ins follow the team's rules", () {
    setUp(() async {
      Future<void> crate(String id, Set<String> switches) => team.customStatement(
          "INSERT INTO orchard_crates (crate_id, name, level, switches, key_generation) VALUES (?, 'c', 'use', ?, 1)",
          [id, jsonEncode(switchList(switches))]);
      await crate(_keysConnect, levelSwitches(CrateLevel.connect));
      await crate(_keysUse, levelSwitches(CrateLevel.use));
      await crate(_keysAsk, levelSwitches(CrateLevel.use));
      await team.customStatement('UPDATE orchard_crates SET confirm_reveal = 1 WHERE crate_id = ?', [_keysAsk]);
      final secrets = IdentitySecretStore.forDatabase(team, const FlutterSecureStorage());
      for (final (id, label, password) in [
        ('t-use', 'team deploy', 'team-pw-use'),
        ('t-connect', 'team root', 'team-pw-connect'),
        ('t-ask', 'team admin', 'team-pw-ask'),
      ]) {
        await team.into(team.identities).insert(IdentitiesCompanion.insert(
              id: id,
              label: label,
              username: label.split(' ').last,
              authMethod: 'password',
              createdAt: at,
            ));
        await secrets.write(id, IdentitySecret.password, password);
      }
      await team.into(team.connections).insert(ConnectionsCompanion.insert(
            id: 'h-team',
            label: 'team-web',
            host: '10.50.0.5',
            identityId: const Value('t-connect'),
            createdAt: at,
            updatedAt: at,
          ));
      await team.hostAccountsDao.setOtherAccounts('h-team', ['t-use', 't-ask']);
      Future<void> place(String kind, String key, String crateId) => team.customStatement(
          'INSERT OR REPLACE INTO crate_items_meta (kind, item_key, crate_id, server_revision) VALUES (?, ?, ?, 1)',
          [kind, key, crateId]);
      await place('key', 't-use', _keysUse);
      await place('key', 't-connect', _keysConnect);
      await place('key', 't-ask', _keysAsk);
      await place('host', 'h-team', kFixtureCrateId);
    });

    test('only one this member may see, and whose vault does not ask again first; it says one was left out',
        () async {
      final s = await open(team, 'h-team', space: const OrchardSpace(kFixtureOrchardId));
      final found = await savedPasswordChoices(container.read, s);
      expect(shown(found).where((c) => c.$2), [('t-use', true, true)]);
      expect(found.teamLeftOut, isTrue);
      // Your own Tree's still follow, never the team's others.
      expect(shown(found).where((c) => !c.$2).map((c) => c.$1), ['i-keypw', 'i-alpha', 'i-other', 'i-deploy', 'i-root']);
      expect(found.choices.where((c) => !c.ofThisHost).every((c) => !c.team), isTrue);
      expect(await readSavedPassword(container.read, s, found.choices.first), 'team-pw-use');
    });

    test('the rule is checked again when the password is read', () async {
      final s = await open(team, 'h-team', space: const OrchardSpace(kFixtureOrchardId));
      for (final id in ['t-connect', 't-ask']) {
        final forged =
            SavedPasswordChoice(identityId: id, label: id, username: id, ofThisHost: true, team: true);
        expect(await readSavedPassword(container.read, s, forged), isNull, reason: id);
      }
    });

    test('typed into a session whose way there someone who may not see the password set last: asked first, as at a '
        'sign-in ("Send this password?"), once for that way, and nothing read on a no', () async {
      final s = await open(team, 'h-team', space: const OrchardSpace(kFixtureOrchardId));
      final choice = (await savedPasswordChoices(container.read, s)).choices.first;
      expect(choice.identityId, 't-use');
      // The host last written by a member this device holds no rights for.
      await team.customStatement(
          "UPDATE crate_items_meta SET author = 'uid-alex', edited_at = 1795000000000 WHERE item_key = 'h-team'");
      final asked = <TeamRouteRequest>[];
      var yes = false;
      Future<bool> ask(TeamRouteRequest r) async {
        asked.add(r);
        return yes;
      }

      await expectLater(readSavedPassword(container.read, s, choice, askRoute: ask), throwsA(isA<OrchardAccessRefused>()));
      expect((asked.single.key, asked.single.destination, asked.single.setters.single.by),
          (false, '10.50.0.5:22', 'uid-alex'));
      yes = true;
      expect(await readSavedPassword(container.read, s, choice, askRoute: ask), 'team-pw-use');
      expect(await readSavedPassword(container.read, s, choice, askRoute: ask), 'team-pw-use');
      expect(asked, hasLength(2), reason: 'confirmed once for that way');
    });

    test('the rule itself', () async {
      expect(await teamPasswordMayBeTyped(team, 't-use', 'h-team'), isTrue);
      expect(await teamPasswordMayBeTyped(team, 't-connect', 'h-team'), isFalse, reason: 'sign in only');
      expect(await teamPasswordMayBeTyped(team, 't-ask', 'h-team'), isFalse, reason: 'asks again first');
      expect(await teamPasswordMayBeTyped(tree, 'i-deploy', 'h-web'), isTrue, reason: 'your Tree');
    });
  });
}
