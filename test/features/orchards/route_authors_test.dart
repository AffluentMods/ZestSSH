import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/guardrails.dart';
import 'package:zestssh/features/orchards/record/local_record.dart';
import 'package:zestssh/features/orchards/record/orchard_record.dart';
import 'package:zestssh/features/orchards/rules/route_authors.dart';
import 'package:zestssh/features/orchards/widgets/team_route_question.dart';
import 'package:zestssh/features/teams/crypto/account_keys.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';

import '../../helpers/orchard_db_fixture.dart';
import '../../helpers/record_commits.dart';

// Who chose where a team key's password goes: where a host on the way (the
// host, a jump host, a screen's carrier) was last written by a member who
// may not see the key's password, the connecting member is asked before it
// goes, once for that very way on this device and again when it changes.

const _keys = '11111111-1111-4111-8111-111111111111'; // the key's vault
const _hosts = '22222222-2222-4222-8222-222222222222'; // the hosts' vault
const _editor = '33333333-3333-4333-8333-333333333333'; // edits hosts, uses keys
const _owner = 'uid-owner';
const _mallory = 'uid-mallory';
const _eve = 'uid-eve'; // edits hosts, no access to the keys' vault
const _hostsOnly = '44444444-4444-4444-8444-444444444444';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late AppDatabase tree;

  Map<String, Object?> role(String id, int rank, Map<String, CrateLevel> crates) => {
        'id': id,
        'rank': rank,
        'name_enc': base64Encode(utf8.encode('sealed-$id')),
        'name_gen': 1,
        'can': <String>[],
        'crates': {for (final e in crates.entries) e.key: switchList(levelSwitches(e.value))},
      };

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true);
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    await seedOrchardAsOwner(db, crateId: _hosts);
    await db.customStatement(
        "INSERT INTO orchard_crates (crate_id, name, level, switches, key_generation) VALUES (?, 'Production', 'manage', ?, 1)",
        [_keys, jsonEncode(CrateSwitches.all.toList()..sort())]);
    final owner = await AccountKeys.generate();
    final mallory = await AccountKeys.generate();
    var state = OrchardRecord(kFixtureOrchardId);
    final entries = <RecordEntry>[];
    Future<void> add(AccountKeys who, String by, String type, Map<String, Object?> body) async {
      final e = await signRecordEntry(who,
          orchardId: kFixtureOrchardId, seq: state.seq + 1, prev: state.head, type: type, body: body, by: by);
      await state.append(e);
      entries.add(e);
    }

    await add(owner, _owner, RecordTypes.create, {
      'owner': {...recordKeysBody(await owner.publish(_owner)), 'uid': _owner},
      'key_commit': testCommit('orchard'),
      'crate': {'id': _keys, 'owners_only': false, 'allow': <String>[], 'key_commit': testCommit(_keys)},
      'roles': <Object?>[],
    });
    await add(owner, _owner, RecordTypes.crateAdd,
        {'id': _hosts, 'owners_only': false, 'allow': <String>[], 'key_commit': testCommit(_hosts)});
    await add(owner, _owner, RecordTypes.roleSet, role(_editor, 200, {_keys: CrateLevel.connect, _hosts: CrateLevel.edit}));
    await add(owner, _owner, RecordTypes.memberAdd,
        {...recordKeysBody(await mallory.publish(_mallory)), 'uid': _mallory, 'role': _editor});
    final eve = await AccountKeys.generate();
    await add(owner, _owner, RecordTypes.roleSet, role(_hostsOnly, 150, {_hosts: CrateLevel.edit}));
    await add(owner, _owner, RecordTypes.memberAdd,
        {...recordKeysBody(await eve.publish(_eve)), 'uid': _eve, 'role': _hostsOnly});
    final local = await LocalRecord.load(db, kFixtureOrchardId);
    await local.extend(db, entries);

    final at = DateTime.utc(2026, 11);
    Future<void> host(String id, {String? via, required String author, int editedAt = 1795000000000}) async {
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: id, label: id, host: '192.168.20.10', connectViaId: Value(via), createdAt: at, updatedAt: at));
      await db.customStatement(
          'INSERT INTO crate_items_meta (kind, item_key, crate_id, author, edited_at) VALUES (?, ?, ?, ?, ?)',
          ['host', id, _hosts, author, editedAt]);
    }

    await host('h-mallory', author: _mallory);
    await host('h-owner', author: _owner);
    await host('t-via-mallory', via: 'h-mallory', author: _owner);
    await host('h-eve', author: _eve);
    await host('t-via-eve', via: 'h-eve', author: _owner);
    await db.customStatement(
        "INSERT INTO crate_items_meta (kind, item_key, crate_id) VALUES ('key', 'k-prod', ?)", [_keys]);
  });

  tearDown(() async {
    await db.close();
    await tree.close();
  });

  test('a host on the way last written by a member who may not see the password is named, with who and when',
      () async {
    final direct = await routeSetByOthersIn(db, 'k-prod', 'h-mallory');
    expect([for (final s in direct) (s.hostId, s.by)], [('h-mallory', _mallory)]);
    expect(direct.single.at, DateTime.fromMillisecondsSinceEpoch(1795000000000));
    // Written by someone who may see it: nothing asked.
    expect(await routeSetByOthersIn(db, 'k-prod', 'h-owner'), isEmpty);
    // A jump host on the way counts as the host does.
    expect([for (final s in await routeSetByOthersIn(db, 'k-prod', 't-via-mallory')) s.hostId], ['h-mallory']);
    // In your Tree, nothing of this.
    expect(await routeSetByOthersIn(tree, 'k-prod', 'h-mallory'), isEmpty);
  });

  test('asked once for that very way on this device, and again once a host on it is written again', () async {
    var asked = 0;
    var yes = false;
    Future<bool> ask(TeamRouteRequest r) async {
      asked++;
      expect(r.vaultName, 'Production');
      expect(r.destination, '192.168.20.10:22');
      expect(r.setters.single.by, _mallory);
      return yes;
    }

    Future<void> go() => requireRouteConfirmedIn(db, 'k-prod', 't-via-mallory', host: '192.168.20.10', port: 22, ask: ask);
    await expectLater(go(), throwsA(isA<OrchardAccessRefused>().having((e) => e.message, 'message', gl10n.teamRouteNotSent)));
    expect(asked, 1, reason: 'a no is not remembered');
    yes = true;
    await go();
    await go();
    expect(asked, 2, reason: 'confirmed once, then not asked again');
    // The jump host is written again: a new way, asked again.
    await db.customStatement("UPDATE crate_items_meta SET edited_at = 1795000999000 WHERE item_key = 'h-mallory'");
    await go();
    expect(asked, 3);
    // Elsewhere, nothing asked.
    await requireRouteConfirmedIn(db, 'k-prod', 'h-owner', host: '192.168.20.10', port: 22, ask: ask);
    expect(asked, 3);
  });

  test('a private key, a certificate or a security key: asked where a host on the way was last written by a member '
      'who may not use the key at all, once for that way, apart from its password, and again after a change', () async {
    // Mallory may sign in with the key (Connect): no question for a key.
    expect(await routeSetByOthersIn(db, 'k-prod', 't-via-mallory', key: true), isEmpty);
    expect([for (final s in await routeSetByOthersIn(db, 'k-prod', 't-via-eve', key: true)) (s.hostId, s.by)],
        [('h-eve', _eve)]);
    expect(await routeSetByOthersIn(tree, 'k-prod', 't-via-eve', key: true), isEmpty);

    var asked = 0;
    var yes = false;
    Future<bool> ask(TeamRouteRequest r) async {
      asked++;
      expect(r.key, isTrue);
      expect((r.vaultName, r.destination, r.setters.single.hostId), ('Production', '192.168.20.10:22', 'h-eve'));
      return yes;
    }

    Future<void> go() =>
        requireRouteConfirmedIn(db, 'k-prod', 't-via-eve', host: '192.168.20.10', port: 22, key: true, ask: ask);
    await expectLater(
        go(), throwsA(isA<OrchardAccessRefused>().having((e) => e.message, 'message', gl10n.teamRouteKeyNotUsed)));
    // The password's question for the same way does not answer the key's.
    await requireRouteConfirmedIn(db, 'k-prod', 't-via-eve',
        host: '192.168.20.10', port: 22, ask: (r) async => !r.key);
    yes = true;
    await go();
    await go();
    expect(asked, 2, reason: 'a no is not remembered; a yes is');
    await db.customStatement("UPDATE crate_items_meta SET edited_at = 1795000999000 WHERE item_key = 'h-eve'");
    await go();
    expect(asked, 3, reason: 'the jump host written again: asked again');
    await requireRouteConfirmedIn(db, 'k-prod', 't-via-mallory', host: '192.168.20.10', port: 22, key: true, ask: ask);
    expect(asked, 3);
  });

  testWidgets("the key's question says so: sign in with this key, or not", (tester) async {
    final request = TeamRouteRequest(
      vaultName: 'Production',
      destination: '192.168.20.10:22',
      key: true,
      setters: const [RouteSetter(hostId: 'h', hostLabel: 'bastion', by: _eve, byName: 'alex@example.com')],
    );
    bool? answer;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => answer = await showTeamRouteQuestion(context, request),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(tester.element(find.byKey(const ValueKey('team-route-setters'))))!;
    expect(find.text(l10n.teamRouteKeyTitle), findsOneWidget);
    expect(find.text(l10n.teamRouteKeyBody('Production', '192.168.20.10:22')), findsOneWidget);
    expect(find.text(l10n.teamRouteKeyHint), findsOneWidget);
    await tester.tap(find.text(l10n.teamRouteKeySignIn));
    await tester.pumpAndSettle();
    expect(answer, isTrue);
  });

  testWidgets('the question names the vault, where the password goes, and who set each host and when', (tester) async {
    final request = TeamRouteRequest(
      vaultName: 'Production',
      destination: '192.168.20.10:22',
      setters: [
        RouteSetter(hostId: 'h', hostLabel: 'bastion', by: _mallory, byName: 'deploy@example.com', at: DateTime(2026, 11, 20, 9, 30)),
      ],
    );
    bool? answer;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => answer = await showTeamRouteQuestion(context, request),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(tester.element(find.byKey(const ValueKey('team-route-setters'))))!;
    expect(find.text(l10n.teamRouteBody('Production', '192.168.20.10:22')), findsOneWidget);
    expect(find.textContaining('bastion'), findsOneWidget);
    expect(find.textContaining('deploy@example.com'), findsOneWidget);
    await tester.tap(find.text(l10n.teamRouteDontSend));
    await tester.pumpAndSettle();
    expect(answer, isFalse);
  });
}
