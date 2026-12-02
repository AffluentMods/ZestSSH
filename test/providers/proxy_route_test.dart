// The way through a host's proxy (5.0), as a connection builds it. A proxy
// command is a program run on this device as the person: asked about before
// it first runs here and again after it changes, as a local host's program is,
// and never on a phone or for a team's host. A proxy's sign-in is a saved
// key's username and password, sent only where the person allowed it to go
// unencrypted.
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/local_program_failure.dart';
import 'package:zestssh/services/proxy_dialer.dart';
import 'package:zestssh/services/proxy_failure_text.dart';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late SharedPreferences prefs;
  late ProviderContainer container;
  late ActiveSessionsNotifier sessions;
  late List<String> asked;
  late bool answer;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    asked = [];
    answer = true;
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
      proxyCommandConfirmProvider.overrideWithValue((host, command) async {
        asked.add(command);
        return answer;
      }),
    ]);
    container.read(databaseSessionProvider.notifier).seed(db);
    sessions = container.read(activeSessionsProvider.notifier);
    ActiveSessionsNotifier.debugProxyProgramFound = (name) => name == 'nc' ? '/usr/bin/nc' : null;
  });

  tearDown(() async {
    ActiveSessionsNotifier.debugProxyProgramFound = null;
    debugProxyCommandOnComputer = null;
    container.dispose();
    await db.close();
  });

  const command = ProxySetting(kind: ProxyKind.command, command: 'nc -X connect -x proxy.example:3128 %h %p');

  group('a proxy command', () {
    test('is asked about before it first runs here, once; a change is asked about again', () async {
      final route = await sessions.proxyRouteForTest(hostId: 'h1', label: 'web', setting: command);
      expect(asked, [command.command]);
      expect(route, isA<CommandProxyRoute>().having((r) => r.program, 'program', '/usr/bin/nc'));
      expect(prefs.getString(LocalProgramTrust.key), contains(proxyCommandTrustKey('h1')));

      await sessions.proxyRouteForTest(hostId: 'h1', label: 'web', setting: command);
      expect(asked, hasLength(1), reason: 'agreed to on this device');

      const changed = ProxySetting(kind: ProxyKind.command, command: 'nc -X 5 -x other.example:1080 %h %p');
      await sessions.proxyRouteForTest(hostId: 'h1', label: 'web', setting: changed);
      expect(asked, hasLength(2), reason: 'what runs changed');

      // Another host's same command is its own question.
      await sessions.proxyRouteForTest(hostId: 'h2', label: 'db', setting: command);
      expect(asked, hasLength(3));
    });

    // One approval per host: the host's own command and its network rule's
    // took each other's place, so a device moving between networks was asked
    // about each of them again every time.
    test("the host's own command and a network rule's are each asked about once, whichever runs in between",
        () async {
      const office = ProxySetting(kind: ProxyKind.command, command: 'nc -X 5 -x 10.50.0.9:1080 %h %p');
      await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
          id: 'h1',
          label: 'web',
          host: '192.168.10.20',
          proxy: Value(command.encode()),
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026)));
      for (var round = 0; round < 3; round++) {
        await sessions.proxyRouteForTest(hostId: 'h1', label: 'web', setting: command);
        await sessions.proxyRouteForTest(hostId: 'h1', label: 'web', setting: office);
      }
      expect(asked, [command.command, office.command]);

      // A rule's command that changes is asked about again, as the host's own is.
      const moved = ProxySetting(kind: ProxyKind.command, command: 'nc -X 5 -x 10.50.0.10:1080 %h %p');
      await sessions.proxyRouteForTest(hostId: 'h1', label: 'web', setting: moved);
      expect(asked, hasLength(3));

      // And all of it goes with the host.
      await container.read(connectionCrudProvider).delete('h1');
      expect(prefs.getString(LocalProgramTrust.key) ?? '', isNot(contains('h1')));
    });

    test('a no runs nothing, and is asked again next time', () async {
      answer = false;
      await expectLater(sessions.proxyRouteForTest(hostId: 'h1', label: 'web', setting: command),
          throwsA(isA<ConnectionCancelledException>()));
      expect(prefs.getString(LocalProgramTrust.key), isNull);
      answer = true;
      await sessions.proxyRouteForTest(hostId: 'h1', label: 'web', setting: command);
      expect(asked, hasLength(2));
    });

    test('a program that is not on this device is said as that, after the question', () async {
      const missing = ProxySetting(kind: ProxyKind.command, command: 'corkscrew proxy.example 8080 %h %p');
      await expectLater(
          sessions.proxyRouteForTest(hostId: 'h1', label: 'web', setting: missing),
          throwsA(isA<ProxyFailure>()
              .having((f) => f.kind, 'kind', ProxyFailureKind.commandDidNotStart)
              .having((f) => f.program, 'program', 'corkscrew')));
    });

    test('never on a phone or a tablet, and asks nothing there', () async {
      debugProxyCommandOnComputer = false;
      await expectLater(sessions.proxyRouteForTest(hostId: 'h1', label: 'web', setting: command),
          throwsA(isA<ProxyFailure>().having((f) => f.kind, 'kind', ProxyFailureKind.commandNotHere)));
      expect(asked, isEmpty);
    });

    test('what it agreed to goes with a deleted host', () async {
      await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
          id: 'h1', label: 'web', host: 'web.example', createdAt: DateTime.utc(2026), updatedAt: DateTime.utc(2026)));
      await sessions.proxyRouteForTest(hostId: 'h1', label: 'web', setting: command);
      expect(prefs.getString(LocalProgramTrust.key), contains(proxyCommandTrustKey('h1')));
      await container.read(connectionCrudProvider).delete('h1');
      expect(prefs.getString(LocalProgramTrust.key) ?? '', isNot(contains('h1')));
    });
  });

  group("a proxy's sign-in", () {
    Future<String> key() => container
        .read(identityCrudProvider)
        .create(label: 'proxy sign-in', username: 'alice', authMethod: 'password', password: 'proxy-hunter2');

    test('is held back unless it may go unencrypted', () async {
      final id = await key();
      final held = await sessions.proxyRouteForTest(
          label: 'web',
          setting: ProxySetting(kind: ProxyKind.http, host: 'proxy.example', port: 3128, identityId: id));
      expect(held, isA<HttpProxyRoute>());
      final h = held! as HttpProxyRoute;
      expect((h.username, h.password, h.signInHeldBack), (null, null, true));

      final sent = await sessions.proxyRouteForTest(
          label: 'web',
          setting: ProxySetting(kind: ProxyKind.socks5, host: 'socks.example', identityId: id, plainSignIn: true));
      final s = sent! as Socks5ProxyRoute;
      expect((s.host, s.port, s.username, s.password, s.signInHeldBack), ('socks.example', 1080, 'alice', 'proxy-hunter2', false));
    });

    test('a key that is gone sends none, and nothing fails before the proxy is asked', () async {
      final route = await sessions.proxyRouteForTest(
          label: 'web',
          setting: const ProxySetting(
              kind: ProxyKind.http, host: 'proxy.example', identityId: 'gone', plainSignIn: true));
      final h = route! as HttpProxyRoute;
      expect((h.username, h.password, h.signInHeldBack), (null, null, false));
    });

    test('none is no proxy', () async {
      expect(await sessions.proxyRouteForTest(label: 'web', setting: ProxySetting.none), isNull);
      expect(await sessions.proxyRouteForTest(label: 'web', setting: null), isNull);
    });
  });

  // A proxy that was set and cannot be read here (damaged, or of a kind a later version made): the
  // host is not connected to, with ZS-1028, never dialled past it. (It was read as no proxy.)
  group('a proxy that cannot be read', () {
    const damaged = '{"type":"tunnel-of-a-later-version","host":"proxy.example"}';
    final socks = const ProxySetting(kind: ProxyKind.socks5, host: 'proxy.example').encode();

    test("is what the host is told it goes through, its own or its network rule's", () {
      expect(ConnectionResolver.effectiveProxy(damaged, null), same(ProxySetting.unreadableValue));
      expect(ConnectionResolver.effectiveProxy('not json', null), same(ProxySetting.unreadableValue));
      expect(ConnectionResolver.effectiveProxy(socks, damaged), same(ProxySetting.unreadableValue),
          reason: "the rule's, which would stand in for the host's");
      expect(ConnectionResolver.effectiveProxy(damaged, ProxySetting.inherit.encode()), same(ProxySetting.unreadableValue));
      // A rule that sets None on this network: what it says stands.
      expect(ConnectionResolver.effectiveProxy(damaged, ProxySetting.none.encode()), isNull);
      // Nothing set, or set to none: no proxy, as before.
      expect(ConnectionResolver.effectiveProxy(null, null), isNull);
      expect(ConnectionResolver.effectiveProxy('', '  '), isNull);
      expect(ConnectionResolver.effectiveProxy(ProxySetting.none.encode(), null), isNull);
      expect(ConnectionResolver.effectiveProxy(socks, null)?.kind, ProxyKind.socks5);
    });

    test('refuses the connection with ZS-1028 before anything is dialled', () async {
      await expectLater(sessions.proxyRouteForTest(label: 'web', setting: ProxySetting.unreadableValue),
          throwsA(isA<ProxyFailure>().having((f) => f.kind, 'kind', ProxyFailureKind.unreadable)));
      final en = lookupAppLocalizations(const Locale('en'));
      final said = proxyFailureText(en, const ProxyFailure(ProxyFailureKind.unreadable));
      expect(said, contains('ZS-1028'));
      expect(said, contains(en.proxyFailUnreadable));
    });

    test("a session to a host whose proxy cannot be read: refused, and the host's address never dialled", () async {
      final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(listener.close);
      var dialled = false;
      listener.listen((s) {
        dialled = true;
        s.destroy();
      });
      final keyId = await container.read(identityCrudProvider).create(
          label: 'deploy', username: 'deploy', authMethod: 'password', password: 'demo-only', allowUnattended: true);
      await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
          id: 'h1',
          label: 'web',
          host: '127.0.0.1',
          port: Value(listener.port),
          identityId: Value(keyId),
          proxy: const Value(damaged),
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026)));
      final host = (await db.connectionsDao.getById('h1'))!;
      Object? failed;
      try {
        final run = await sessions.openRunClient(host, unattended: true);
        await run.ssh.disconnect();
      } catch (e) {
        failed = e;
      }
      expect(failed, isA<ProxyFailure>().having((f) => f.kind, 'kind', ProxyFailureKind.unreadable));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(dialled, isFalse, reason: 'the host was dialled directly, past its proxy');
    });
  });
}
