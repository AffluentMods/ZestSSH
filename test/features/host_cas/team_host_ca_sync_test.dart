import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/crypto/orchard_crypto.dart';
import 'package:zestssh/features/orchards/record/local_record.dart';
import 'package:zestssh/features/orchards/record/orchard_record.dart';
import 'package:zestssh/features/orchards/sync/crate_sync_engine.dart';
import 'package:zestssh/features/teams/crypto/account_keys.dart';

import '../../helpers/record_commits.dart';
import '../orchards/fake_crate_server.dart';

/// A vault's trusted host certificate authority (kind hostca, 5.0) as the
/// sync engine takes it from the server: only one an owner or an admin wrote
/// counts, whatever else its author may do in the vault (a member who may
/// edit there writes none that any device takes); and it is written in a
/// format a version before it refuses, so no device that would not keep to
/// that holds one.

const _orchard = '0c2f8a6e-5b1d-4d3a-9f47-2a61c0e9b7d3';
const _crate = '2e4a0c8a-7d3f-4f5c-9a69-4c83e2a1d9f5';
const _owner = 'owner-1';
const _alice = 'alice-1';
const _bob = 'bob-1';
const _writer = 'role-writer';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AccountKeys ownerKeys;
  late AccountKeys aliceKeys;
  late AccountKeys bobKeys;
  late Uint8List crateKey;
  late FakeCrateServer server;
  late List<RecordEntry> entries;
  final dbs = <AppDatabase>[];
  final caLine = File('packages/zest_ssh_core/test/fixtures/host-certs/ca_ed25519.pub')
      .readAsStringSync()
      .trim()
      .split(RegExp(r'\s+'))
      .take(2)
      .join(' ');

  /// The record: made with the vault and a role that may add, edit and
  /// delete there; Alice added with that role, Bob as an admin.
  setUpAll(() async {
    ownerKeys = await AccountKeys.generate();
    aliceKeys = await AccountKeys.generate();
    bobKeys = await AccountKeys.generate();
    final chain = <RecordEntry>[];
    Future<void> add(AccountKeys keys, String by, String type, Map<String, Object?> body) async {
      chain.add(await signRecordEntry(keys,
          orchardId: _orchard,
          seq: chain.length + 1,
          prev: chain.isEmpty ? const [] : chain.last.hash(_orchard),
          type: type,
          body: body,
          by: by));
    }

    await add(ownerKeys, _owner, RecordTypes.create, {
      'owner': {...recordKeysBody(await ownerKeys.publish(_owner)), 'uid': _owner},
      'key_commit': testCommit('orchard'),
      'crate': {'id': _crate, 'owners_only': false, 'allow': ['forward', 'sftp'], 'key_commit': testCommit(_crate)},
      'roles': [
        {
          'id': _writer,
          'rank': 30,
          'name_enc': base64Encode(utf8.encode('sealed-$_writer')),
          'name_gen': 1,
          'can': const <String>[],
          'crates': {
            _crate: ['add', 'connect', 'delete', 'edit', 'manage'],
          },
        },
      ],
    });
    await add(ownerKeys, _owner, RecordTypes.memberAdd,
        {...recordKeysBody(await aliceKeys.publish(_alice)), 'uid': _alice, 'role': _writer});
    await add(ownerKeys, _owner, RecordTypes.memberAdd,
        {...recordKeysBody(await bobKeys.publish(_bob)), 'uid': _bob, 'role': FixedRoles.admin});
    entries = chain;
  });

  setUp(() {
    crateKey = newSpaceKey();
    server = FakeCrateServer(accountUid: _owner)..addCrate(_crate);
  });

  tearDown(() async {
    for (final db in dbs) {
      await db.close();
    }
    dbs.clear();
  });

  Future<(AppDatabase, CrateSyncEngine)> device({int readsFormat = kItemRecordFormat}) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true);
    dbs.add(db);
    await db.customStatement(
      'INSERT INTO orchard_info (id, orchard_id, name, role, key_generation, default_crate_id) '
      "VALUES (1, ?, 'Acme', 'owner', 1, ?)",
      [_orchard, _crate],
    );
    await LocalRecord.empty(_orchard).extend(db, entries);
    await db.customStatement(
      "INSERT INTO orchard_crates (crate_id, name, level, switches, key_generation) VALUES (?, 'c', 'manage', ?, 1)",
      [_crate, jsonEncode(switchList(CrateSwitches.all.difference({CrateSwitches.agent})))],
    );
    await db.customStatement(
      "INSERT INTO space_keys (scope, scope_id, generation, secret) VALUES ('crate', ?, 1, ?)",
      [_crate, crateKey],
    );
    Future<List<int>?> signers(String who, int version) async => switch (who) {
          _owner when version == ownerKeys.version => ownerKeys.signingPublicKey,
          _alice when version == aliceKeys.version => aliceKeys.signingPublicKey,
          _bob when version == bobKeys.version => bobKeys.signingPublicKey,
          _ => null,
        };
    return (
      db,
      CrateSyncEngine(
        db: db,
        orchardId: _orchard,
        server: server,
        author: CrateAuthor(uid: _owner, keys: ownerKeys),
        signers: signers,
        readsFormat: readsFormat,
      ),
    );
  }

  /// A trusted host certificate authority [key] as [author] writes it.
  Future<SealedItem> authorityBy(String author, AccountKeys keys, String key) async {
    final at = DateTime.now().millisecondsSinceEpoch;
    final record = ItemRecord(
      kind: kHostCaKind,
      key: key,
      author: author,
      authorKeyVersion: keys.version,
      editedAt: at,
      data: {
        'host_cas': [
          {
            'id': key,
            'name': 'Office',
            'public_key': caLine,
            'patterns': '*.corp.example',
            'removed': false,
            'created_at': at ~/ 1000,
          },
        ],
      },
      recordSeq: entries.length,
      recordHead: entries.last.hash(_orchard),
    );
    expect(record.format, 5, reason: 'a version before host certificate authorities refuses it');
    return sealItem(record,
        place: ItemPlace(
            orchardId: _orchard,
            crateId: _crate,
            itemId: crateItemId(await crateItemIdKey(crateKey, orchardId: _orchard, crateId: _crate),
                kind: kHostCaKind, key: key),
            generation: 1),
        crateKey: crateKey,
        signer: keys);
  }

  Future<List<String>> authorities(AppDatabase db) async =>
      [for (final r in await db.customSelect('SELECT id FROM host_cas ORDER BY id').get()) r.read<String>('id')];

  test('one the owner wrote is taken', () async {
    final (db, engine) = await device();
    server.forceItem(_crate, await authorityBy(_owner, ownerKeys, 'ca-owner'));
    final report = await engine.sync();
    expect(report.rejected, 0);
    expect(await authorities(db), ['ca-owner']);
  });

  test('one an admin wrote is taken', () async {
    final (db, engine) = await device();
    server.forceItem(_crate, await authorityBy(_bob, bobKeys, 'ca-admin'));
    final report = await engine.sync();
    expect(report.rejected, 0);
    expect(await authorities(db), ['ca-admin']);
  });

  test('one a member who may edit and manage the vault wrote is refused', () async {
    final (db, engine) = await device();
    server.forceItem(_crate, await authorityBy(_alice, aliceKeys, 'ca-member'));
    final report = await engine.sync();
    expect(report.rejected, 1);
    expect(await authorities(db), isEmpty);
  });

  test('a version that reads up to format 4 does not take one', () async {
    final (db, engine) = await device(readsFormat: 4);
    server.forceItem(_crate, await authorityBy(_owner, ownerKeys, 'ca-owner'));
    await engine.sync();
    expect(await authorities(db), isEmpty);
  });

  test('the format of a deletion stays 1, of any kind', () {
    expect(itemRecordFormatOf(kHostCaKind, null), 1);
    expect(itemRecordFormatOf(kHostCaKind, const {'host_cas': []}), 5);
  });
}
