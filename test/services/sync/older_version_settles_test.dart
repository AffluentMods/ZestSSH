// Real Argon2id key derivation (the weakest profile deriveKey accepts),
// done once for the file. Allow for a machine busy with the whole suite.
@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';

import 'package:cryptography/cryptography.dart' show SecretKey;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/database/tables/port_forward_network_overrides.dart';
import 'package:zestssh/features/hosts/data/host_network_overrides_repository.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/highlights/highlight_style.dart';
import 'package:zestssh/features/hosts/host_sign_ins.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/features/logon_actions/logon_actions.dart';
import 'package:zestssh/features/session_logs/host_log_setting.dart';
import 'package:zestssh/features/triggers/trigger_action.dart';
import 'package:zestssh/services/auto_sync_service.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';
import 'package:zestssh/services/sync_service.dart';

import '../../helpers/memory_store_backend.dart';
import '../../helpers/older_sync_device.dart';

/// A device on this version and one still on 4.3 in one sync, each through its own cycle (this
/// one's the app's; the older one's as the 4.3.1 sources have it, OlderSyncDevice). What this
/// version added to rows the older one carries too (a host's proxy, logon actions and session log,
/// a group's session log, a network rule's proxy, what a trigger does and how its highlight draws)
/// must leave the two quiet once each has what the other sent, and must survive every push of the
/// older one.
///
/// (Carried inside the rows, those fields made the two push after each other for as long as both
/// ran: the older device hashes a row whole, took one that differed from its own by a key it does
/// not know, wrote it back without the key and sent that; this one took that for a change, and
/// sent the key again.)
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const fast = {'memory': 65536, 'iterations': 3, 'parallelism': 4};
  const storage = FlutterSecureStorage();

  final proxy = const ProxySetting(kind: ProxyKind.socks5, host: '192.168.10.5', port: 1080).encode();
  final ruleProxy = ProxySetting.none.encode();
  final logon = const LogonActions(steps: [LogonStep.wait('login:'), LogonStep.send('deploy')]).encode();
  final hostLog =
      const HostLogSetting(mode: HostLogMode.on, template: '{host}_{date}', format: HostLogFormat.asReceived, daily: true)
          .encode();
  final groupLog = const HostLogSetting(mode: HostLogMode.off).encode();
  final action = const TriggerAct(action: ZestAction.text(' '), cooldownMs: 1000, perMinute: 60).encode();
  final style = const TriggerHighlightStyle(foreground: 0xFFEF4444, bold: true, noBackground: true).encode();

  late SettingsService settings;
  late AppDatabase pc;
  late MemoryStore memory;
  late MemoryStoreBackend backend;
  late AutoSyncService sync;
  late OlderSyncDevice phone;
  late SecretKey dek;
  late SecretKey mek;
  late Uint8List salt;
  late Uint8List verHash;
  final listeners = <dynamic>[];

  setUpAll(() async {
    salt = SyncService.generateSalt();
    dek = SyncService.generateDek();
    mek = await SyncService.deriveKey('correct-password', salt, params: fast);
    verHash = await SyncService.computeVerificationHash(mek);
  });

  final made = DateTime.utc(2026, 10, 1, 9);

  Future<void> host(AppDatabase db, String id, {String protocol = 'ssh'}) =>
      db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: id,
          label: id,
          host: '$id.example.com',
          protocol: Value(protocol),
          groupId: const Value('g1'),
          createdAt: made,
          updatedAt: made));

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    settings = SettingsService(await SharedPreferences.getInstance());
    pc = AppDatabase.forTesting(NativeDatabase.memory());
    memory = MemoryStore();
    backend = MemoryStoreBackend(memory);

    // What the person had on 4.3: two SSH hosts and an FTPS one in a group, a network with a rule
    // for one host, and a trigger.
    await pc.into(pc.connectionGroups).insert(ConnectionGroupsCompanion.insert(
        id: 'g1', name: 'Servers', createdAt: made, updatedAt: Value(made)));
    await host(pc, 'web');
    await host(pc, 'db');
    await host(pc, 'files', protocol: 'ftps');
    await pc.into(pc.networks).insert(NetworksCompanion.insert(
        id: 'office', name: 'Office', iconCodePoint: 0xe318, createdAt: made, updatedAt: Value(made)));
    await pc.networksDao.upsertOverride(HostNetworkOverridesCompanion.insert(
        id: 'o1', connectionId: 'web', networkId: 'office', address: const Value('192.168.20.7'), createdAt: made, updatedAt: made));
    await pc.terminalTriggersDao.upsert(TerminalTriggersCompanion.insert(
        id: 't1', name: 'Errors', pattern: 'ERROR', createdAt: made, updatedAt: Value(made)));

    final v1 = (await backend.push(
      data: await memoryDataService(pc, storage, settings).gatherAll(forSync: true),
      dek: dek,
      salt: salt,
      verificationHash: verHash,
      wrappedDekPassword: await SyncService.wrapDek(dek, mek),
      createOnly: true,
      argon2Params: fast,
    ))
        .version;
    await settings.setSyncServerVersion(v1);
    await settings.setLastSyncTime(DateTime.now());
    sync = AutoSyncService(
      syncDataService: memoryDataService(pc, storage, settings),
      settingsService: settings,
      secureStorage: storage,
      resolveBackend: () => backend,
    );
    await storage.write(key: 'sync_salt', value: base64Encode(salt));
    await sync.storeSyncCredentials(dek, verHash, argon2Params: fast);
    // As the app listens (app.dart): a write to a table that syncs marks changes waiting, a
    // pull's own writes too. (Without the timer notifyLocalChange also sets: the test runs each
    // cycle itself.)
    listeners.add(pc
        .tableUpdates(TableUpdateQuery.onAllTables(treeTablesThatSync(pc)))
        .listen((_) => settings.setSyncDirty(true)));

    phone = OlderSyncDevice(
      backend: MemoryStoreBackend(memory),
      dek: dek,
      salt: salt,
      verificationHash: verHash,
      argon2Params: fast,
    );
  });

  tearDown(() async {
    for (final l in listeners) {
      await l.cancel();
    }
    listeners.clear();
    sync.dispose();
    await pc.close();
  });

  Future<Map<String, dynamic>> store() async => SyncService.decrypt((await backend.pull()).encryptedData, dek);
  Future<int> storeVersion() async => (await backend.getStatus()).version;

  /// One cycle of this device; whether it pushed.
  Future<bool> pcCycle() async {
    await pumpEventQueue();
    final before = await storeVersion();
    await sync.triggerSync();
    expect(sync.syncError.value, isNull);
    await pumpEventQueue();
    return await storeVersion() != before;
  }

  /// Each device's cycle in turn, [rounds] times: for each round, which of them pushed.
  Future<List<String>> rounds(int rounds) async {
    final out = <String>[];
    for (var i = 0; i < rounds; i++) {
      final older = await phone.cycle();
      final newer = await pcCycle();
      out.add('${older ? 'phone' : '-'}/${newer ? 'pc' : '-'}');
    }
    return out;
  }

  /// The person, on 5.0, gives the hosts, the group, the rule and the trigger what 5.0 added.
  Future<void> use50() async {
    final now = DateTime.now();
    for (final id in ['web', 'files']) {
      await (pc.update(pc.connections)..where((t) => t.id.equals(id))).write(ConnectionsCompanion(
          proxy: Value(proxy), logonActions: Value(logon), sessionLog: Value(hostLog), updatedAt: Value(now)));
    }
    await (pc.update(pc.connectionGroups)..where((t) => t.id.equals('g1')))
        .write(ConnectionGroupsCompanion(sessionLog: Value(groupLog), updatedAt: Value(now)));
    await (pc.update(pc.hostNetworkOverrides)..where((t) => t.id.equals('o1')))
        .write(HostNetworkOverridesCompanion(proxy: Value(ruleProxy), updatedAt: Value(now)));
    await (pc.update(pc.terminalTriggers)..where((t) => t.id.equals('t1'))).write(TerminalTriggersCompanion(
        triggerAction: Value(action), highlightStyle: Value(style), updatedAt: Value(now)));
    // (A trigger's table marks nothing by itself; the rest did.)
    await settings.setSyncDirty(true);
  }

  Future<void> expectAllHere(AppDatabase db) async {
    for (final id in ['web', 'files']) {
      final c = (await db.connectionsDao.getById(id))!;
      expect(c.proxy, proxy, reason: "$id's proxy");
      expect(c.logonActions, logon, reason: "$id's logon actions");
      expect(c.sessionLog, hostLog, reason: "$id's session log");
    }
    final plain = (await db.connectionsDao.getById('db'))!;
    expect([plain.proxy, plain.logonActions, plain.sessionLog], [null, null, null]);
    expect((await db.connectionGroupsDao.getById('g1'))!.sessionLog, groupLog);
    expect((await db.networksDao.getOverride(hostId: 'web', networkId: 'office'))!.proxy, ruleProxy);
    final t = (await db.terminalTriggersDao.getAll()).single;
    expect([t.triggerAction, t.highlightStyle], [action, style]);
  }

  test('a row in the store holds only what 4.3 writes, in every list 4.3 reads: what 5.0 added to it travels '
      'beside it', () async {
    await use50();
    // A row of every other kind 4.3 carries too, each as this version saves it.
    await host(pc, 'screen', protocol: 'vnc');
    await host(pc, 'desk', protocol: 'rdp');
    await pc.into(pc.identities).insert(IdentitiesCompanion.insert(
        id: 'k1', label: 'deploy key', username: 'deploy', authMethod: 'publicKey', createdAt: made));
    await pc.into(pc.snippets).insert(SnippetsCompanion.insert(
        id: 's1', label: 'Uptime', command: 'uptime', createdAt: made, updatedAt: made));
    await pc.into(pc.snippetCategories).insert(SnippetCategoriesCompanion.insert(name: 'Ops'));
    await pc.into(pc.commandHistory).insert(CommandHistoryCompanion.insert(id: 'c1', command: 'ls', createdAt: made));
    await pc.portForwardRulesDao.upsertRule(PortForwardRulesCompanion(
      id: const Value('fwd'),
      connectionId: const Value('web'),
      type: const Value('local'),
      bindAddress: const Value('127.0.0.1'),
      bindPort: const Value(8080),
      remoteHost: const Value('localhost'),
      remotePort: const Value(80),
      createdAt: Value(made),
      updatedAt: Value(made),
    ));
    await pc.portForwardRulesDao
        .setNetworkOverrideState(ruleId: 'fwd', networkId: 'office', state: PortForwardNetworkState.on);
    expect(await pcCycle(), isTrue);
    final held = await store();
    for (final (list, _, kind) in OlderSyncDevice.lists) {
      final rows = (held[list] as List).cast<Map>();
      expect(rows, isNotEmpty, reason: list);
      for (final row in rows) {
        expect(row.keys.toSet().difference(OlderSyncDevice.columns[kind]!), isEmpty,
            reason: 'a $list row holds a key 4.3 does not know: 4.3 hashes it, drops it and sends the row back '
                'without it, for ever. A new column of a row that syncs goes in ${SyncDataService.rowExtrasKey}.');
      }
    }
    final extras = held[SyncDataService.rowExtrasKey] as Map;
    expect((extras['connections'] as Map).keys, ['files', 'web']);
    expect((extras['connections'] as Map)['web'], {'proxy': proxy, 'logonActions': logon, 'sessionLog': hostLog});
    expect(extras['connection_groups'], {'g1': {'sessionLog': groupLog}});
    expect(extras['host_network_overrides'], {'web|office': {'proxy': ruleProxy}});
    expect(extras['terminal_triggers'], {'t1': {'highlightStyle': style, 'triggerAction': action}});
    expect(held['schema_version'], 22, reason: 'a higher one stops every 4.x device from syncing at all');
  });

  test('with a device still on 4.3, the two are quiet within two rounds and stay so, and nothing 5.0 added '
      'is lost', () async {
    // The phone, on 4.3, has what the store has.
    expect(await phone.cycle(), isFalse, reason: 'it takes the store whole, and holds then what the store holds');
    expect(await rounds(2), ['-/-', '-/-'], reason: 'both on what 4.3 wrote: nothing to send');
    phone.taken.clear();

    await use50();
    expect(await pcCycle(), isTrue, reason: 'the change goes to the store');

    final after = await rounds(6);
    expect(after.sublist(2), ['-/-', '-/-', '-/-', '-/-'],
        reason: 'neither pushes from the third round on; they went $after');
    expect(after.take(2), ['-/-', '-/-'], reason: 'nor before: the phone has nothing to take');
    expect(phone.taken, isEmpty, reason: 'every row in the store is what the phone holds and would write itself');
    expect(phone.pushes, 0);
    await expectAllHere(pc);

    // The phone's person renames a host there: its push carries no word of what 5.0 added.
    phone.edit('connections', 'db', (row) => row['label'] = 'db renamed');
    final then = await rounds(6);
    expect(then.first, 'phone/pc', reason: 'its change goes, and this device puts back what its push left out');
    expect(then.sublist(2), ['-/-', '-/-', '-/-', '-/-'], reason: 'and then both are quiet; they went $then');
    expect((await pc.connectionsDao.getById('db'))!.label, 'db renamed');
    await expectAllHere(pc);
    expect(phone.rows['connections']!.firstWhere((r) => r['id'] == 'db')['label'], 'db renamed');

    // The store holds it all: a new device on 5.0 gets every field.
    final tablet = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(tablet.close);
    expect((await memoryDataService(tablet, storage, settings).restoreAll(await store())).success, isTrue);
    await expectAllHere(tablet);
    expect((await tablet.connectionsDao.getById('db'))!.label, 'db renamed');
  });

  test("the older device's push, between two of this one's syncs, takes nothing 5.0 added away and is not "
      'taken for a change of those rows', () async {
    await phone.cycle();
    await use50();
    expect(await pcCycle(), isTrue);
    await phone.cycle();

    // The phone changes the very host that has a proxy here, and pushes.
    phone.edit('connections', 'web', (row) => row['label'] = 'web renamed');
    expect(await phone.cycle(), isTrue);
    expect((await store()).containsKey(SyncDataService.rowExtrasKey), isFalse, reason: 'a 4.3 push drops the map');

    final service = memoryDataService(pc, storage, settings);
    final before = {for (final c in await pc.connectionsDao.getAll()) c.id: c.updatedAt};
    expect(await pcCycle(), isTrue, reason: 'what the store lacks is sent back at once');
    await expectAllHere(pc);
    expect((await pc.connectionsDao.getById('web'))!.label, 'web renamed', reason: "the phone's change is taken");
    final now = {for (final c in await pc.connectionsDao.getAll()) c.id: c.updatedAt};
    expect(now['files'], before['files'], reason: 'a host the phone did not change is not written at all');
    final back = await store();
    expect(((back[SyncDataService.rowExtrasKey] as Map)['connections'] as Map).keys, ['files', 'web']);
    expect(SyncDataService.contentFingerprint(back, [1]), SyncDataService.contentFingerprint(await service.gatherAll(forSync: true), [1]));
    expect(await rounds(3), ['-/-', '-/-', '-/-']);
  });

  test("a host's setting for a network put back to the host's own on this device, and a forward put back to follow "
      'its rule, go on the 4.3 device too, and stay so', () async {
    await pc.portForwardRulesDao.upsertRule(PortForwardRulesCompanion(
      id: const Value('fwd'),
      connectionId: const Value('web'),
      type: const Value('local'),
      bindAddress: const Value('127.0.0.1'),
      bindPort: const Value(8080),
      remoteHost: const Value('localhost'),
      remotePort: const Value(80),
      createdAt: Value(made),
      updatedAt: Value(made),
    ));
    await pc.portForwardRulesDao
        .setNetworkOverrideState(ruleId: 'fwd', networkId: 'office', state: PortForwardNetworkState.on);
    expect(await pcCycle(), isTrue);
    await phone.cycle();
    Map<String, dynamic> phoneRow(String list) => phone.rows[list]!.single;
    expect(phoneRow('host_network_overrides')['address'], '192.168.20.7');
    expect(phoneRow('port_forward_network_overrides')['state'], 'on');

    // Office goes back to "Use base" in the host's editor, and the forward to follow its rule.
    await HostNetworkOverridesRepository(pc.networksDao).replaceForHost('web', const []);
    await pc.portForwardRulesDao
        .setNetworkOverrideState(ruleId: 'fwd', networkId: 'office', state: PortForwardNetworkState.inherit);
    expect(await pcCycle(), isTrue);
    await phone.cycle();
    expect(phoneRow('host_network_overrides')['address'], isNull, reason: 'the 4.3 device takes the change of the row');
    expect(phoneRow('port_forward_network_overrides')['state'], 'inherit');

    // Whatever the phone pushes from now on, it does not come back here.
    phone.edit('connections', 'db', (row) => row['label'] = 'db renamed');
    await rounds(3);
    expect(await HostNetworkOverridesRepository(pc.networksDao).listForHost('web'), isEmpty);
    expect(await pc.portForwardRulesDao.effectiveStateForNetwork('fwd', 'office'), PortForwardNetworkState.inherit);
    expect(await rounds(2), ['-/-', '-/-']);
  });

  test('what was taken away on 5.0 stays away through an older push; a blob with the fields in its rows (written '
      'before they travelled apart) is still read', () async {
    await phone.cycle();
    await use50();
    await pcCycle();
    // The proxy is taken off again here: it travels as "none", never as nothing.
    await (pc.update(pc.connections)..where((t) => t.id.equals('web')))
        .write(ConnectionsCompanion(proxy: Value(ProxySetting.none.encode()), updatedAt: Value(DateTime.now())));
    expect(await pcCycle(), isTrue);
    await phone.cycle();
    phone.edit('connections', 'db', (row) => row['label'] = 'db again');
    await rounds(3);
    expect((await pc.connectionsDao.getById('web'))!.proxy, '{"type":"none"}');
    expect((((await store())[SyncDataService.rowExtrasKey] as Map)['connections'] as Map)['web']['proxy'], '{"type":"none"}');

    // The same content with the fields inside the rows: read as the same, hash for hash.
    final apart = await store();
    final inRows = SyncDataService.withRowExtrasJoined(apart);
    expect(inRows.containsKey(SyncDataService.rowExtrasKey), isFalse);
    expect((inRows['connections'] as List).cast<Map>().firstWhere((r) => r['id'] == 'web')['logonActions'], logon);
    expect(SyncDataService.itemHashes(inRows, [1]), SyncDataService.itemHashes(apart, [1]));
    expect(SyncDataService.contentFingerprint(inRows, [1]), SyncDataService.contentFingerprint(apart, [1]));
    final tablet = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(tablet.close);
    expect((await memoryDataService(tablet, storage, settings).restoreAll(inRows)).success, isTrue);
    expect((await tablet.connectionsDao.getById('files'))!.proxy, proxy);
    expect((await tablet.connectionGroupsDao.getById('g1'))!.sessionLog, groupLog);
  });

  test("a host's sign-ins with users of their own (5.4) beside a device still on 4.3: the older one sees the "
      "host's other keys as it always did, its push takes no user away, and a key it adds is one more sign-in",
      () async {
    for (final (id, user) in [('ops', 'root'), ('build', 'ci'), ('backup', 'backup')]) {
      await pc.into(pc.identities).insert(IdentitiesCompanion.insert(
          id: id, label: '$id key', username: user, authMethod: 'publicKey', createdAt: made, updatedAt: Value(made)));
    }
    await pcCycle();
    await phone.cycle();

    // The person, on 5.4: web signs in as deploy with the Ops key, as postgres with it again, and with the
    // Build key as its own user and as release.
    const three = [HostSignIn('ops', 'postgres'), HostSignIn('build'), HostSignIn('build', 'release')];
    await (pc.update(pc.connections)..where((t) => t.id.equals('web'))).write(ConnectionsCompanion(
        identityId: const Value('ops'), username: const Value('deploy'), updatedAt: Value(DateTime.now())));
    await pc.hostAccountsDao.setOtherSignIns('web', three);
    expect(await pcCycle(), isTrue);

    final held = await store();
    for (final row in (held['connections'] as List).cast<Map>()) {
      expect(row.keys.toSet().difference(OlderSyncDevice.columns['connections']!), isEmpty,
          reason: 'a host row holds only what 4.3 writes');
    }
    expect(held['host_accounts'], {
      'web': ['build'],
    }, reason: 'each other key once, as every version reads them');
    expect(((held[SyncDataService.rowExtrasKey] as Map)['connections'] as Map)['web'],
        {'username': 'deploy', 'signIns': encodeHostSignIns(three)});

    final after = await rounds(5);
    expect(after.sublist(3), ['-/-', '-/-'], reason: 'the two settle; they went $after');
    expect(phone.accounts['web'], ['build'], reason: "the older device still sees the host's other key");
    expect(phone.rows['connections']!.firstWhere((r) => r['id'] == 'web')['identityId'], 'ops');
    expect(await pc.hostAccountsDao.otherSignInsOf('web'), three);

    // The phone's person renames the host and adds a key to it there: its push says nothing of the users.
    phone.edit('connections', 'web', (row) => row['label'] = 'web renamed');
    phone.accounts['web'] = ['build', 'backup'];
    final then = await rounds(6);
    expect(then.sublist(3), ['-/-', '-/-', '-/-'], reason: 'and then both are quiet; they went $then');
    final web = (await pc.connectionsDao.getById('web'))!;
    expect(web.label, 'web renamed');
    expect(web.username, 'deploy');
    expect(await pc.hostAccountsDao.otherSignInsOf('web'), [...three, const HostSignIn('backup')],
        reason: 'no user is lost, and the key added on the older device is one more sign-in');
    expect(phone.accounts['web'], ['build', 'backup']);

    // The store holds it all: a new device on 5.4 gets every sign-in.
    final tablet = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(tablet.close);
    expect((await memoryDataService(tablet, storage, settings).restoreAll(await store())).success, isTrue);
    expect(await tablet.hostAccountsDao.otherSignInsOf('web'), [...three, const HostSignIn('backup')]);
    expect((await tablet.connectionsDao.getById('web'))!.username, 'deploy');

    // The phone takes build off the host: its sign-ins go with it here, the default key's other user stays.
    phone.edit('connections', 'web', (row) => row['label'] = 'web again');
    phone.accounts['web'] = ['backup'];
    await rounds(5);
    expect(await pc.hostAccountsDao.otherSignInsOf('web'),
        const [HostSignIn('ops', 'postgres'), HostSignIn('backup')]);
  });
}
