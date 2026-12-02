// Who names a saved key (key_users.dart): each way a host can name one is found, and a key is a
// host's alone only where no other host names it in any of them.
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/key_users.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/features/logon_actions/logon_actions.dart';
import 'package:zestssh/features/screens/model/screen_options.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/services/identity_secret_store.dart';

void main() {
  late AppDatabase db;
  final at = DateTime(2026, 11, 26);

  Future<void> open() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
  }

  tearDown(() => db.close());

  Future<String> key(String label, {String? password = 'pw'}) =>
      IdentityCrudNotifier(db.identitiesDao, IdentitySecretStore.forDatabase(db, const FlutterSecureStorage()),
              db.connectionsDao)
          .create(label: label, username: 'alex', authMethod: 'password', password: password);

  Future<void> host(String id, {String? keyId, String protocol = 'ssh', String? options, String? proxy, String? logon}) =>
      db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: id,
            label: id,
            host: '192.168.10.${10 + id.codeUnitAt(id.length - 1) % 200}',
            protocol: Value(protocol),
            identityId: Value(keyId),
            screenOptions: Value(options),
            proxy: Value(proxy),
            logonActions: Value(logon),
            createdAt: at,
            updatedAt: at,
          ));

  Future<void> rule(String id, String hostId, {String? keyId, String? proxy}) =>
      db.into(db.hostNetworkOverrides).insert(HostNetworkOverridesCompanion.insert(
          id: id,
          connectionId: hostId,
          networkId: 'office',
          identityId: Value(keyId),
          proxy: Value(proxy),
          createdAt: at,
          updatedAt: at));

  String proxyOf(String keyId) =>
      ProxySetting(kind: ProxyKind.socks5, host: '192.168.20.9', port: 1080, identityId: keyId).encode();

  test('every way a host names a key is found, each by its kind, and nothing that names another key', () async {
    await open();
    final k = await key('office admin');
    final other = await key('other');
    await host('a', keyId: k);
    await host('b');
    await db.hostAccountsDao.setOtherAccounts('b', [k]);
    await host('c');
    await rule('r1', 'c', keyId: k);
    await host('d',
        protocol: 'rdp',
        options: ScreenOptions.forNewHost.copyWith(gateway: ScreenGateway(host: 'rdg.example.test', keyId: k)).encode());
    await host('e', proxy: proxyOf(k));
    await host('f');
    await rule('r2', 'f', proxy: proxyOf(k));
    await host('g',
        logon: const LogonActions(steps: [LogonStep.wait('Password:'), LogonStep.password('office admin')]).encode());
    // Hosts that name another key in each of the ways, and one that names none.
    await host('n1', keyId: other, proxy: proxyOf(other));
    await host('n2',
        protocol: 'rdp',
        options:
            ScreenOptions.forNewHost.copyWith(gateway: ScreenGateway(host: 'rdg.example.test', keyId: other)).encode(),
        logon: const LogonActions(steps: [LogonStep.password('other'), LogonStep.send('office admin')]).encode());
    await host('n3');

    expect((await keyUsersOf(db, k)).toSet(), {
      const KeyUser('a', KeyUse.defaultKey),
      const KeyUser('b', KeyUse.otherAccount),
      const KeyUser('c', KeyUse.networkRule),
      const KeyUser('d', KeyUse.gateway),
      const KeyUser('e', KeyUse.proxy),
      const KeyUser('f', KeyUse.networkProxy),
      const KeyUser('g', KeyUse.logonPassword),
    });
    expect(await keyUserHostsOf(db, k), {'a', 'b', 'c', 'd', 'e', 'f', 'g'});
    expect(await keyUserHostsOf(db, 'no-such-key'), isEmpty);
  });

  test("a key is a host's alone only where no other host names it: each kind of naming by another host says no",
      () async {
    final namings = <String, Future<void> Function(String k)>{
      'default key': (k) => host('b', keyId: k),
      'other account': (k) async {
        await host('b');
        await db.hostAccountsDao.setOtherAccounts('b', [k]);
      },
      'network rule': (k) async {
        await host('b');
        await rule('r1', 'b', keyId: k);
      },
      'gateway': (k) => host('b',
          protocol: 'rdp',
          options: ScreenOptions.forNewHost.copyWith(gateway: ScreenGateway(host: 'rdg.example.test', keyId: k)).encode()),
      'proxy': (k) => host('b', proxy: proxyOf(k)),
      'network proxy': (k) async {
        await host('b');
        await rule('r1', 'b', proxy: proxyOf(k));
      },
      'logon password': (k) => host('b', logon: const LogonActions(steps: [LogonStep.password('desk')]).encode()),
    };
    for (final MapEntry(key: how, value: name) in namings.entries) {
      await open();
      final k = await key('desk');
      await host('a', protocol: 'vnc', keyId: k);
      expect(await keyIsHostsAlone(db, k, 'a'), isTrue, reason: 'before: $how');
      await name(k);
      expect(await keyIsHostsAlone(db, k, 'a'), isFalse, reason: how);
      await db.close();
    }
    await open();
  });

  test('the host itself naming its key in several ways is still alone; the one host that names it must be this one',
      () async {
    await open();
    final k = await key('desk');
    await host('a', protocol: 'rdp', keyId: k, proxy: proxyOf(k));
    await rule('r1', 'a', keyId: k, proxy: proxyOf(k));
    expect(await keyIsHostsAlone(db, k, 'a'), isTrue);
    // Asked for a host that does not name it (a session signed in with another host's key): one host
    // names it, and it is not this one.
    await host('z');
    expect(await keyIsHostsAlone(db, k, 'z'), isFalse);
  });

  test('a logon action names a sign-in by its name: another name, or text that is only typed, names no key',
      () async {
    await open();
    final k = await key('desk');
    await host('a', keyId: k);
    await host('b', logon: const LogonActions(steps: [LogonStep.password('desk 2'), LogonStep.send('desk')]).encode());
    expect(await keyIsHostsAlone(db, k, 'a'), isTrue);
    expect((await keyUsersOf(db, k)).map((u) => u.use), [KeyUse.defaultKey]);
  });
}
