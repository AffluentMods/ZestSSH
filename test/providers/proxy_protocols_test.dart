import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';

/// A host's proxy (5.0) on the hosts that are not opened with SSH itself.
/// The host form offers a proxy for SSH (and SFTP only, and from now on a
/// serial console); one reaches a Mosh or an Eternal Terminal host from
/// another device, from a network rule, or from before its protocol changed.
///
/// * Serial over SSH signs in to its console server through the proxy, as
///   an SSH host does. (It dialled the console server directly.)
/// * Mosh's session is UDP straight to the host, and the Eternal Terminal
///   program makes connections of its own: neither goes through a proxy. A
///   host of theirs set to go through one is not opened (ZS-1029), and
///   nothing is sent to it. (Mosh started mosh-server through the proxy and
///   then sent its UDP straight to the host, whose name it resolved here.)
/// * Telnet is a connection of its own straight to the host: a Telnet host
///   set to go through a proxy is not opened either (ZS-1029). (It was
///   dialled directly.)
/// * One whose proxy cannot be read is refused with ZS-1028.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  final keyPem = File('packages/zest_ssh_core/test/fixtures/ssh-ed25519/id_ed25519').readAsStringSync();
  late AppDatabase tree;
  late ProviderContainer container;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({'identity_key_id-deploy': keyPem});
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    L10nGlobal.update(en);
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
    ]);
    container.read(databaseSessionProvider.notifier).seed(tree);
    await tree.into(tree.identities).insert(IdentitiesCompanion.insert(
          id: 'id-deploy',
          label: 'deploy-key',
          username: 'deploy',
          authMethod: 'publicKey',
          allowUnattended: const Value(true),
          createdAt: DateTime(2026, 11, 26),
        ));
  });

  tearDown(() async {
    container.dispose();
    await tree.close();
  });

  ActiveSessionsNotifier sessions() => container.read(activeSessionsProvider.notifier);
  SessionState? stateOf(String id) => container.read(activeSessionsProvider)[id];
  bool over(String id) =>
      stateOf(id)?.status == SessionStatus.error || stateOf(id)?.status == SessionStatus.disconnected;

  Future<void> until(bool Function() check, String what) async {
    final clock = Stopwatch()..start();
    while (!check()) {
      if (clock.elapsed > const Duration(seconds: 30)) fail('waited for $what');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  /// A listener on the loopback address standing for the host, and whether
  /// anything dialled it.
  Future<(ServerSocket, bool Function())> hostListener() async {
    final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(listener.close);
    var dialled = false;
    listener.listen((s) {
      dialled = true;
      s.destroy();
    });
    return (listener, () => dialled);
  }

  /// An HTTP proxy that records what it is asked for, and refuses it.
  Future<(ServerSocket, List<String>)> recordingProxy() async {
    final asked = <String>[];
    final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(proxy.close);
    proxy.listen((client) {
      final got = <int>[];
      client.listen((data) {
        got.addAll(data);
        final text = latin1.decode(got);
        if (!text.contains('\r\n\r\n')) return;
        asked.add(text.split('\r\n').first);
        client.add(latin1.encode('HTTP/1.1 403 Forbidden\r\n\r\n'));
        unawaited(client.close());
      }, onError: (_) {});
    });
    return (proxy, asked);
  }

  Future<void> saveHost(String id, int port, {required String protocol, String? proxy}) async {
    final at = DateTime(2026, 11, 26);
    await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: id,
          label: id,
          host: '127.0.0.1',
          port: Value(port),
          identityId: const Value('id-deploy'),
          protocol: Value(protocol),
          proxy: Value(proxy),
          createdAt: at,
          updatedAt: at,
        ));
  }

  Future<String> opened(String hostId) async =>
      sessions().startSession((await tree.connectionsDao.getById(hostId))!, unattended: true)!;

  final socks = const ProxySetting(kind: ProxyKind.socks5, host: '127.0.0.1', port: 9).encode();

  for (final (protocol, client) in [('mosh', 'Mosh'), ('et', 'Eternal Terminal'), ('telnet', 'Telnet')]) {
    test('a $client host set to go through a proxy: not opened (ZS-1029), and nothing sent to it', () async {
      final (host, dialled) = await hostListener();
      await saveHost('h-$protocol', host.port, protocol: protocol, proxy: socks);
      final id = await opened('h-$protocol');
      await until(() => over(id), 'the refusal');
      expect(stateOf(id)?.errorMessage, contains(ErrorCodes.proxyNotForThisClient.code));
      expect(stateOf(id)?.errorMessage, contains(en.proxyFailClientCannotGoThrough(client)));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(dialled(), isFalse);
    });
  }

  test('a Mosh host whose proxy cannot be read: ZS-1028, and nothing sent to it', () async {
    final (host, dialled) = await hostListener();
    await saveHost('h-mosh', host.port, protocol: 'mosh', proxy: '{"type":"tunnel-of-a-later-version"}');
    final id = await opened('h-mosh');
    await until(() => over(id), 'the refusal');
    expect(stateOf(id)?.errorMessage, contains(ErrorCodes.proxyUnreadable.code));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(dialled(), isFalse);
  });

  test('a Telnet host whose proxy cannot be read: ZS-1028, and nothing sent to it', () async {
    final (host, dialled) = await hostListener();
    await saveHost('h-telnet', host.port, protocol: 'telnet', proxy: '{"type":"tunnel-of-a-later-version"}');
    final id = await opened('h-telnet');
    await until(() => over(id), 'the refusal');
    expect(stateOf(id)?.errorMessage, contains(ErrorCodes.proxyUnreadable.code));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(dialled(), isFalse);
  });

  test('a Telnet host with no proxy is not refused for one: it dials the host', () async {
    final (host, dialled) = await hostListener();
    await saveHost('h-telnet', host.port, protocol: 'telnet', proxy: ProxySetting.none.encode());
    final id = await opened('h-telnet');
    await until(() => dialled() || over(id), 'the host dialled');
    expect(dialled(), isTrue, reason: '${stateOf(id)?.errorMessage}');
    await sessions().endSession(id);
  });

  test('a Mosh host with no proxy is not refused for one: its SSH part dials the host', () async {
    final (host, dialled) = await hostListener();
    await saveHost('h-mosh', host.port, protocol: 'mosh', proxy: ProxySetting.none.encode());
    final id = await opened('h-mosh');
    await until(() => dialled() || over(id), 'the host dialled');
    expect(dialled(), isTrue, reason: '${stateOf(id)?.errorMessage}');
    expect(stateOf(id)?.errorMessage ?? '', isNot(contains(ErrorCodes.proxyNotForThisClient.code)));
    await sessions().endSession(id);
  });

  test('a serial console server set to go through an HTTP proxy: signed in to through it, never dialled directly',
      () async {
    final (host, dialled) = await hostListener();
    final (proxy, asked) = await recordingProxy();
    await saveHost('h-console', host.port,
        protocol: 'serial',
        proxy: ProxySetting(kind: ProxyKind.http, host: '127.0.0.1', port: proxy.port).encode());
    final id = await opened('h-console');
    await until(() => over(id), 'the proxy refusing it');
    expect(asked, ['CONNECT 127.0.0.1:${host.port} HTTP/1.1'], reason: '${stateOf(id)?.errorMessage}');
    expect(stateOf(id)?.errorMessage, contains(ErrorCodes.proxyRefused.code));
    expect(dialled(), isFalse);
  });
}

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
