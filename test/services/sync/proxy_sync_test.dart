// A host's proxy (5.0) travels with the host, and a network rule's with the
// rule: in what personal sync and a backup carry, left out while a host or a
// rule never had one, so every older host travels exactly as before; a value
// missing from a row is no word on it (a version before 5.0 sends rows
// without it), and one taken away travels as `none`. The proxy's password is
// a saved key's, never in the host's own JSON, and a shared host carries no
// proxy at all.
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/services/connection_share_service.dart';
import 'package:zestssh/services/identity_secret_store.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

SyncDataService _service(AppDatabase db, FlutterSecureStorage storage, SettingsService s) => SyncDataService(
      database: db,
      connectionsDao: db.connectionsDao,
      identitiesDao: db.identitiesDao,
      groupsDao: db.connectionGroupsDao,
      knownHostsDao: db.knownHostsDao,
      snippetsDao: db.snippetsDao,
      snippetCategoriesDao: db.snippetCategoriesDao,
      portForwardRulesDao: db.portForwardRulesDao,
      networksDao: db.networksDao,
      connectionTagsDao: db.connectionTagsDao,
      secureStorage: storage,
      settingsService: s,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  FlutterSecureStorage.setMockInitialValues({});
  const storage = FlutterSecureStorage();
  const http = '{"type":"http","host":"proxy.example.com","port":3128,"identityId":"proxy-key","plainSignIn":true}';
  const socks = '{"type":"socks5","host":"socks.example.com"}';

  late AppDatabase src;
  late AppDatabase dst;
  setUp(() {
    src = AppDatabase.forTesting(NativeDatabase.memory());
    dst = AppDatabase.forTesting(NativeDatabase.memory());
  });
  tearDown(() async {
    await src.close();
    await dst.close();
  });

  Future<SettingsService> settings() async {
    SharedPreferences.setMockInitialValues(const {});
    return SettingsService(await SharedPreferences.getInstance());
  }

  Future<void> host(AppDatabase db, String id, {String? proxy, DateTime? at}) =>
      db.connectionsDao.insertConnection(ConnectionsCompanion(
        id: Value(id),
        label: Value(id),
        host: Value('$id.example.com'),
        port: const Value(22),
        protocol: const Value('ssh'),
        proxy: Value(proxy),
        createdAt: Value(DateTime.utc(2026)),
        updatedAt: Value(at ?? DateTime.utc(2026)),
      ));

  Future<void> rule(AppDatabase db, String hostId, {String? proxy, String? address, DateTime? at}) =>
      db.networksDao.upsertOverride(HostNetworkOverridesCompanion(
        id: Value('o-$hostId'),
        connectionId: Value(hostId),
        networkId: const Value('office'),
        address: Value(address),
        proxy: Value(proxy),
        createdAt: Value(DateTime.utc(2026)),
        updatedAt: Value(at ?? DateTime.utc(2026)),
      ));

  test('a host and a rule go out with their proxy and come back as they were; one that never had one has no key',
      () async {
    await host(src, 'plain');
    await host(src, 'proxied', proxy: http);
    await host(src, 'taken', proxy: ProxySetting.none.encode());
    await rule(src, 'plain', address: '10.0.0.5');
    await rule(src, 'proxied', proxy: socks);
    final s = await settings();
    final blob = await _service(src, storage, s).gatherAll();
    // Beside the rows, never in them: a version before 5.0 hashes a row whole.
    for (final list in ['connections', 'host_network_overrides']) {
      expect([for (final row in blob[list] as List) (row as Map).containsKey('proxy')], everyElement(isFalse));
    }
    expect((blob[SyncDataService.rowExtrasKey] as Map)['connections'], {
      'proxied': {'proxy': http},
      'taken': {'proxy': '{"type":"none"}'},
    });
    expect((blob[SyncDataService.rowExtrasKey] as Map)['host_network_overrides'], {
      'proxied|office': {'proxy': socks},
    });
    final read = SyncDataService.withRowExtrasJoined(blob);
    final sent = {for (final c in read['connections'] as List) (c as Map)['id']: c};
    expect(sent['plain']!.containsKey('proxy'), isFalse, reason: 'left out while null');
    expect(sent['proxied']!['proxy'], http);
    expect(sent['taken']!['proxy'], '{"type":"none"}', reason: 'one taken away travels as such');
    final rules = {for (final o in read['host_network_overrides'] as List) (o as Map)['connectionId']: o};
    expect(rules['plain']!.containsKey('proxy'), isFalse);
    expect(rules['proxied']!['proxy'], socks);

    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
    expect({for (final c in await dst.connectionsDao.getAll()) c.id: c.proxy},
        {'plain': null, 'proxied': http, 'taken': '{"type":"none"}'});
    expect((await dst.networksDao.getOverride(hostId: 'proxied', networkId: 'office'))!.proxy, socks);
    expect((await dst.networksDao.getOverride(hostId: 'plain', networkId: 'office'))!.proxy, isNull);
  });

  test('a row from a version before 5.0 (no proxy key) keeps the proxy here; an explicit none takes it away', () async {
    await host(dst, 'a', proxy: http);
    await host(dst, 'b', proxy: http);
    await rule(dst, 'a', proxy: socks);
    final s = await settings();
    Map<String, dynamic> from(String id, {Object? proxy, bool withKey = false}) => {
          'id': id,
          'label': '$id renamed',
          'host': '$id.example.com',
          'port': 22,
          'protocol': 'ssh',
          if (withKey) 'proxy': proxy,
          'createdAt': DateTime.utc(2026).toIso8601String(),
          'updatedAt': DateTime.utc(2026, 2).toIso8601String(),
        };
    final blob = await _service(dst, storage, s).gatherAll();
    blob['connections'] = [from('a'), from('b', withKey: true, proxy: '{"type":"none"}')];
    blob['host_network_overrides'] = [
      {
        'id': 'o-a',
        'connectionId': 'a',
        'networkId': 'office',
        'address': '10.0.0.9',
        'createdAt': DateTime.utc(2026).toIso8601String(),
        'updatedAt': DateTime.utc(2026, 2).toIso8601String(),
      },
    ];
    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
    final a = (await dst.connectionsDao.getById('a'))!;
    expect(a.label, 'a renamed', reason: 'the rest of the change is taken');
    expect(a.proxy, http, reason: 'a missing key is no word on the proxy');
    expect((await dst.connectionsDao.getById('b'))!.proxy, '{"type":"none"}');
    final o = (await dst.networksDao.getOverride(hostId: 'a', networkId: 'office'))!;
    expect(o.address, '10.0.0.9');
    expect(o.proxy, socks, reason: "a rule's proxy stays as well");
  });

  test('a proxy that reads as nothing is not restored; one with more than its kind uses is cut to it', () async {
    await host(src, 'h1', proxy: http);
    await host(src, 'h2', proxy: http);
    final s = await settings();
    final blob = await _service(src, storage, s).gatherAll();
    for (final c in blob['connections'] as List) {
      final row = c as Map;
      if (row['id'] == 'h1') row['proxy'] = '{"type":"command","command":"nc %h %p | sh"}';
      if (row['id'] == 'h2') row['proxy'] = '{"type":"socks5","host":"s.example","command":"calc.exe","password":"x"}';
    }
    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
    expect((await dst.connectionsDao.getById('h1'))!.proxy, isNull);
    expect((await dst.connectionsDao.getById('h2'))!.proxy, '{"type":"socks5","host":"s.example"}');
  });

  // A proxy of a kind a later version made is kept as it came, and travels on unchanged: the host is
  // refused here (ZS-1028) rather than dialled directly. (It was written over with nothing.)
  test("a later version's proxy is kept as it came, and the host is refused rather than dialled directly",
      () async {
    await host(src, 'h1', proxy: http);
    final s = await settings();
    final blob = await _service(src, storage, s).gatherAll();
    for (final c in blob['connections'] as List) {
      final row = c as Map;
      if (row['id'] == 'h1') row['proxy'] = '{"type":"quic-relay","host":"relay.example"}';
    }
    expect((await _service(dst, storage, s).restoreAll(blob)).success, isTrue);
    final kept = (await dst.connectionsDao.getById('h1'))!.proxy;
    expect(kept, '{"type":"quic-relay","host":"relay.example"}');
    expect(ConnectionResolver.effectiveProxy(kept, null)?.unreadable, isTrue);
    final again = SyncDataService.withRowExtrasJoined(await _service(dst, storage, s).gatherAll());
    final row = (again['connections'] as List).cast<Map>().firstWhere((r) => r['id'] == 'h1');
    expect(row['proxy'], '{"type":"quic-relay","host":"relay.example"}', reason: 'it goes on to the devices that can read it');
  });

  group("the proxy's password", () {
    late Directory temp;
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    setUp(() {
      temp = Directory.systemTemp.createTempSync('zest_proxy_share_');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => temp.path);
      FlutterSecureStorage.setMockInitialValues({});
    });
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      try {
        temp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test("is a saved key's: never in the host's JSON, and a shared host carries neither the proxy nor it", () async {
      final crud = IdentityCrudNotifier(
          src.identitiesDao, IdentitySecretStore.forDatabase(src, const FlutterSecureStorage()), src.connectionsDao);
      final keyId = await crud.create(
          label: 'proxy sign-in', username: 'alice', authMethod: 'password', password: 'proxy-hunter2-secret');
      final proxy = ProxySetting(
              kind: ProxyKind.http, host: 'proxy.example.com', port: 3128, identityId: keyId, plainSignIn: true)
          .encode();
      await host(src, 'web', proxy: proxy);
      final row = (await src.connectionsDao.getById('web'))!;
      expect(jsonEncode(SyncDataService.hostJson(row)), isNot(contains('proxy-hunter2-secret')));
      expect(row.proxy, isNot(contains('alice')), reason: 'its username is the key\'s too');

      // A `.zest` file of the host, without secrets: no proxy, no password.
      final path = await ConnectionShareService.exportConnection(connection: row, identity: null, portForwardRules: const []);
      final text = File(path).readAsStringSync();
      expect(text, isNot(contains('proxy-hunter2-secret')));
      expect(text, isNot(contains('proxy.example.com')));
    });
  });
}
