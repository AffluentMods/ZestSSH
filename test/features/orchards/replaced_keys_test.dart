import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/crypto/orchard_crypto.dart';
import 'package:zestssh/features/orchards/members/team_recovery.dart' show signTeamRecovery;
import 'package:zestssh/features/orchards/record/local_record.dart';
import 'package:zestssh/features/orchards/record/orchard_record.dart';
import 'package:zestssh/features/orchards/sync/crate_sync_engine.dart';
import 'package:zestssh/features/teams/crypto/account_keys.dart';
import 'package:zestssh/services/local_state_store.dart';

import '../../helpers/record_commits.dart';

import 'fake_crate_server.dart';

/// What a member signed with keys they have replaced since. Nobody may be
/// left to sign it again (after a team recovery the member holds none of the
/// old keys), so a device that reads it afresh takes it with the keys of its
/// time, as the team's record holds them: but only what names no state of
/// the record after the replacement and says it was edited no later than
/// this device first saw the replacement. Whoever still has the old keys
/// signs nothing later with them. Here the server lets anyone write (a Crate
/// set up without a record), as one not playing by the rules would.

const _orchard = '6a1f3b2c-4d5e-4f60-8a71-92b3c4d5e6f7';
const _crate = '7b2e4c3d-5e6f-4a71-9b82-a3c4d5e6f708';
const _owner = 'owner-1';
const _owner2 = 'owner-2';
const _bob = 'bob-2';
const _role = 'member-role';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AccountKeys ownerKeys;
  late AccountKeys owner2Keys;
  late AccountKeys bobKeys;
  late AccountKeys bobNext;
  late AccountKeys stranger;

  /// The record before Bob's keys move on, the entry by which Bob replaces
  /// them himself, and the entries by which two owners recover him.
  late List<RecordEntry> base;
  late RecordEntry replacedByBob;
  late List<RecordEntry> recovered;

  late Uint8List crateKey;
  late FakeCrateServer server;
  late int t0;
  final dbs = <AppDatabase>[];

  Future<RecordEntry> sign(AccountKeys keys, String by, RecordEntry after, String type, Map<String, Object?> body) =>
      signRecordEntry(keys,
          orchardId: _orchard, seq: after.seq + 1, prev: after.hash(_orchard), type: type, by: by, body: body);

  setUpAll(() async {
    ownerKeys = await AccountKeys.generate();
    owner2Keys = await AccountKeys.generate();
    bobKeys = await AccountKeys.generate();
    bobNext = await AccountKeys.generate(version: 2);
    stranger = await AccountKeys.generate(version: 2);
    final create = await signRecordEntry(ownerKeys, orchardId: _orchard, seq: 1, prev: const [], type: RecordTypes.create, by: _owner, body: {
      'owner': {...recordKeysBody(await ownerKeys.publish(_owner)), 'uid': _owner},
      'key_commit': testCommit('orchard'),
      'crate': {'id': _crate, 'owners_only': false, 'allow': const <String>[], 'key_commit': testCommit(_crate)},
      'roles': [
        {
          'id': _role,
          'rank': 100,
          'name_enc': base64Encode(utf8.encode('sealed-role')),
          'name_gen': 1,
          'can': const <String>[],
          'crates': {_crate: switchList(levelSwitches(CrateLevel.edit))},
        },
      ],
    });
    final second = await sign(ownerKeys, _owner, create, RecordTypes.memberAdd,
        {...recordKeysBody(await owner2Keys.publish(_owner2)), 'uid': _owner2, 'role': FixedRoles.owner});
    final add = await sign(ownerKeys, _owner, second, RecordTypes.memberAdd,
        {...recordKeysBody(await bobKeys.publish(_bob)), 'uid': _bob, 'role': _role});
    base = [create, second, add];

    final next = await bobNext.publish(_bob);
    replacedByBob = await sign(bobNext, _bob, add, RecordTypes.memberKeys,
        {...recordKeysBody(next), 'endorsement': base64Encode(await bobKeys.endorse(next))});

    final on = await sign(ownerKeys, _owner, add, RecordTypes.recoverySet, {'on': true});
    final recover = await sign(ownerKeys, _owner, on, RecordTypes.memberRecover, {
      'uid': _bob,
      'keys': recordKeysBody(next),
      'approver': _owner2,
      'approver_key_version': owner2Keys.version,
      'approval': base64Encode(
          await signTeamRecovery(owner2Keys, approverUid: _owner2, orchardId: _orchard, subject: next)),
    });
    recovered = [on, recover];
  });

  setUp(() {
    t0 = DateTime.utc(2026, 11, 2, 9).millisecondsSinceEpoch;
    crateKey = newSpaceKey();
    server = FakeCrateServer()..addCrate(_crate);
  });

  tearDown(() async {
    for (final db in dbs) {
      await db.close();
    }
    dbs.clear();
  });

  /// A device of [uid] that holds [record], every entry first seen at
  /// [seenMs], and trusts [trusts] (each account's keys as it follows them).
  Future<(AppDatabase, CrateSyncEngine)> device(
    String uid,
    AccountKeys keys, {
    required Map<String, AccountKeys> trusts,
    List<RecordEntry>? record,
    int? seenMs,
    int? nowMs,
  }) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true);
    dbs.add(db);
    await db.customStatement(
      'INSERT INTO orchard_info (id, orchard_id, name, role, key_generation, default_crate_id) '
      "VALUES (1, ?, 'Acme', 'owner', 1, ?)",
      [_orchard, _crate],
    );
    await LocalRecord.empty(_orchard)
        .extend(db, record ?? base, now: DateTime.fromMillisecondsSinceEpoch(seenMs ?? t0 - 60000));
    await db.customStatement(
      "INSERT INTO orchard_crates (crate_id, name, level, switches, key_generation) VALUES (?, 'c', 'manage', ?, 1)",
      [_crate, jsonEncode(switchList(CrateSwitches.all.difference({CrateSwitches.agent})))],
    );
    await db.customStatement(
      "INSERT INTO space_keys (scope, scope_id, generation, secret) VALUES ('crate', ?, 1, ?)",
      [_crate, crateKey],
    );
    final engine = CrateSyncEngine(
      db: db,
      orchardId: _orchard,
      server: server,
      author: CrateAuthor(uid: uid, keys: keys),
      signers: (who, version) async {
        final trusted = trusts[who];
        return trusted != null && trusted.version == version ? trusted.signingPublicKey : null;
      },
      nowMs: () => nowMs ?? t0 + 120000,
    );
    return (db, engine);
  }

  Future<String?> label(AppDatabase db) async => (await db
          .customSelect("SELECT label FROM connections WHERE id = 'h-1'")
          .getSingleOrNull())
      ?.read<String>('label');

  Future<void> learn(AppDatabase db, List<RecordEntry> entries, int seenMs) async {
    await (await LocalRecord.load(db, _orchard))
        .extend(db, entries, now: DateTime.fromMillisecondsSinceEpoch(seenMs));
  }

  /// A host on the owner's device, synced to Bob's; then Bob's edit of it
  /// under his first keys, stamped [editedMs], sent to the server. Before he
  /// edits, his device learns [bobLearns] (the replacement, for a device that
  /// went on with the old keys knowing of it). The owner's device, which
  /// trusts [trusts], comes back.
  Future<(AppDatabase, CrateSyncEngine)> bobEdits(
    int editedMs, {
    required Map<String, AccountKeys> trusts,
    List<RecordEntry> bobLearns = const [],
  }) async {
    final (ownerDb, owner) = await device(_owner, ownerKeys, trusts: trusts);
    final (bobDb, bob) = await device(_bob, bobKeys, trusts: {_owner: ownerKeys, _bob: bobKeys});
    final now = DateTime.fromMillisecondsSinceEpoch(t0);
    await ownerDb.into(ownerDb.connections).insert(ConnectionsCompanion.insert(
        id: 'h-1', label: 'web', host: '192.168.10.21', port: const Value(22), createdAt: now, updatedAt: now));
    await ownerDb.customStatement('UPDATE crate_outbox SET edited_at = ?', [t0 + 1000]);
    await owner.sync();
    await bob.sync();
    expect(await label(bobDb), 'web');
    if (bobLearns.isNotEmpty) await learn(bobDb, bobLearns, t0 + 5000);
    await bobDb.customStatement("UPDATE connections SET label = 'from-bob' WHERE id = 'h-1'");
    await bobDb.customStatement('UPDATE crate_outbox SET edited_at = ?', [editedMs]);
    expect((await bob.sync()).sent, 1);
    return (ownerDb, owner);
  }

  final replacements = <String, List<RecordEntry> Function()>{
    'replaced by the member (member.keys)': () => [replacedByBob],
    'recovered by two owners (member.recover)': () => recovered,
  };

  for (final MapEntry(key: how, value: entries) in replacements.entries) {
    group('keys $how:', () {
      test('a device that reads afresh takes what the old keys signed before', () async {
        await bobEdits(t0 + 20000, trusts: {_owner: ownerKeys, _bob: bobKeys});
        final (freshDb, fresh) = await device(_owner2, owner2Keys,
            trusts: {_owner: ownerKeys, _bob: bobNext}, record: [...base, ...entries()], seenMs: t0 + 50000);
        final report = await fresh.sync();
        expect(report.rejected, 0);
        expect(await label(freshDb), 'from-bob');
      });

      test('a version of before that arrives after this device saw the replacement is taken', () async {
        final trusts = {_owner: ownerKeys, _bob: bobKeys};
        final (ownerDb, owner) = await bobEdits(t0 + 20000, trusts: trusts);
        await learn(ownerDb, entries(), t0 + 30000);
        trusts[_bob] = bobNext;
        final report = await owner.sync();
        expect(report.rejected, 0);
        expect(await label(ownerDb), 'from-bob');
      });

      test('one the old keys signed that says it was edited after this device saw the replacement is refused',
          () async {
        final trusts = {_owner: ownerKeys, _bob: bobKeys};
        final (ownerDb, owner) = await bobEdits(t0 + 60000, trusts: trusts);
        await learn(ownerDb, entries(), t0 + 30000);
        trusts[_bob] = bobNext;
        final report = await owner.sync();
        expect(report.rejected, 1);
        expect(report.received, 0);
        expect(await label(ownerDb), 'web');
      });

      test('one that names a state of the record after the replacement is refused, whatever time it says',
          () async {
        await bobEdits(t0 + 20000, trusts: {_owner: ownerKeys, _bob: bobKeys}, bobLearns: entries());
        final (freshDb, fresh) = await device(_owner2, owner2Keys,
            trusts: {_owner: ownerKeys, _bob: bobNext}, record: [...base, ...entries()], seenMs: t0 + 50000);
        final report = await fresh.sync();
        expect(report.rejected, 1);
        expect(await label(freshDb), isNull);
      });
    });
  }

  // A version of the app that looked only at an author's current keys found
  // none for such a version and passed it over for good. The first sync of a
  // version that takes them reads every vault again, once.
  test('a device that passed such a version over before reads its vaults again once, and takes it', () async {
    await bobEdits(t0 + 20000, trusts: {_owner: ownerKeys, _bob: bobKeys});
    // Passed over: nothing here for its author's keys at that version.
    final trusts = {_owner: ownerKeys};
    final (db, engine) = await device(_owner2, owner2Keys,
        trusts: trusts, record: [...base, replacedByBob], seenMs: t0 + 50000);
    expect((await engine.sync()).rejected, 1);
    expect(await label(db), isNull);
    trusts[_bob] = bobNext;
    final later = await engine.sync();
    expect((later.rejected, later.received), (0, 0), reason: 'its place in the vault is behind this device');
    expect(await label(db), isNull);

    // As an earlier version of the app left the device: no note of having
    // read its vaults under this rule.
    final state = LocalStateStore(db);
    await state.remove('crate.read_more');
    final again = await engine.sync();
    expect((again.rejected, again.received), (0, 1));
    expect(await label(db), 'from-bob');
    // Once: it is noted, and nothing is left to read again.
    expect(await state.read('crate.read_more'), '1');
    expect(await state.read('crate.read_again.$_crate'), isNull);
  });

  test('the old keys count only along keys this device trusts for their author now', () async {
    await bobEdits(t0 + 20000, trusts: {_owner: ownerKeys, _bob: bobKeys});
    final record = [...base, replacedByBob];
    // Other keys than the record shows for Bob now (a hard stop, say), and none at all.
    for (final trusts in [
      {_owner: ownerKeys, _bob: stranger},
      {_owner: ownerKeys},
    ]) {
      final (db, engine) = await device(_owner2, owner2Keys, trusts: trusts, record: record, seenMs: t0 + 50000);
      expect((await engine.sync()).rejected, 1);
      expect(await label(db), isNull);
    }
  });

  group('how a version stands against the record', () {
    late AppDatabase db;
    late LocalRecord record;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true);
      dbs.add(db);
      record = await LocalRecord.empty(_orchard)
          .extend(db, base, now: DateTime.fromMillisecondsSinceEpoch(t0 - 60000));
      record = await record.extend(db, [replacedByBob], now: DateTime.fromMillisecondsSinceEpoch(t0 + 30000));
    });

    ItemRecord version({
      String kind = 'host',
      int keyVersion = 1,
      int? editedAt,
      int? namedSeq = 3,
    }) =>
        ItemRecord(
          kind: kind,
          key: 'h-1',
          author: _bob,
          authorKeyVersion: keyVersion,
          editedAt: editedAt ?? t0 + 20000,
          data: const {},
          recordSeq: namedSeq,
          recordHead: namedSeq == null ? null : record.hashAt(namedSeq),
        );

    test('before the replacement: allowed; named or dated after it: not', () async {
      expect(await checkVersionAnchor(record, version(), _crate), VersionStanding.allowed);
      expect(await checkVersionAnchor(record, version(namedSeq: 4), _crate), VersionStanding.keysReplaced);
      expect(await checkVersionAnchor(record, version(editedAt: t0 + 31000), _crate), VersionStanding.keysReplaced);
      // The second in which this device first saw the replacement still counts
      // (first sight is kept to the second).
      expect(await checkVersionAnchor(record, version(editedAt: t0 + 30999), _crate), VersionStanding.allowed);
    });

    test('a version from before the record names no state: its time alone decides', () async {
      expect(await checkVersionAnchor(record, version(namedSeq: null), _crate), VersionStanding.allowed);
      expect(await checkVersionAnchor(record, version(namedSeq: null, editedAt: t0 + 31000), _crate),
          VersionStanding.keysReplaced);
    });

    test('the keys they hold now sign whenever, as before', () async {
      expect(await checkVersionAnchor(record, version(keyVersion: 2, namedSeq: 4, editedAt: t0 + 90000), _crate),
          VersionStanding.allowed);
    });

    test('a host key the team trusts is taken only under its author\'s current keys', () async {
      expect(await checkVersionAnchor(record, version(kind: kHostKeyKind), _crate), VersionStanding.keysReplaced);
      expect(await checkVersionAnchor(record, version(kind: kHostKeyKind, keyVersion: 2, namedSeq: 4), _crate),
          VersionStanding.allowed);
    });

    test('where this device did not note when it first saw the replacement, the old keys do not count', () async {
      await db.customStatement('UPDATE orchard_record_entries SET first_seen = NULL WHERE seq = 4');
      final unnoted = await LocalRecord.load(db, _orchard);
      expect(await checkVersionAnchor(unnoted, version(), _crate), VersionStanding.keysReplaced);
    });
  });
}
