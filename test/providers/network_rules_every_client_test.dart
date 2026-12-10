import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale, ValueNotifier;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/core/theme/group_color.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/data/host_network_overrides_repository.dart';
import 'package:zestssh/features/hosts/models/host_network_override.dart';
import 'package:zestssh/features/networks/data/network_repository.dart';
import 'package:zestssh/features/networks/engine/network_detector.dart';
import 'package:zestssh/features/networks/models/network.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/jump_host_gate_notice.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/jump_host_failure.dart';
import 'package:zestssh/services/ssh_connection_factory.dart';

import '../services/ftps/fake_ftps_native.dart';

/// A host's rule for the network the device is on, read by every client
/// that opens it, and what happens where it cannot be read.
///
/// * Telnet, Eternal Terminal and a serial console's SSH dial the address
///   and port of the rule, and do not open a host set to skip on this
///   network. (They dialled the address the host is saved with, whatever
///   its rule said: a Telnet host set to skip on a network was opened there,
///   in plain text.)
/// * None of them goes through a jump host: where the host is reached
///   through one on this network (its own, a rule's, or the network's
///   "Reach via" host), it is not opened (ZS-1030), and nothing is sent to
///   it. (It was dialled directly.) Without Squeezed, which dials no jump
///   host, it is connected to directly, as an SSH host is.
/// * Two rows for one host and network: the one written last is the rule.
///   (Reading it threw, and the host was dialled as saved.)
/// * A network or a rule that cannot be read: a host that has a rule for
///   any network, or that a network's "Reach via" host could apply to, is
///   not dialled (ZS-1031), and the connection log says why; a host with
///   neither connects as saved, and the log says that. (Every such host was
///   dialled as saved, with nothing in the log.)
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  final keyPem = File('packages/zest_ssh_core/test/fixtures/ssh-ed25519/id_ed25519').readAsStringSync();
  late AppDatabase tree;
  late ProviderContainer container;

  /// The device is on the Office network, chosen by hand; with [broken],
  /// nothing is chosen and the system cannot say which network it is on.
  Future<void> start({bool pro = true, bool broken = false}) async {
    FlutterSecureStorage.setMockInitialValues({
      'identity_key_id-deploy': keyPem,
      'identity_password_id-ftp': 'demo-files-1',
      'identity_password_id-ftp-office': 'alex-files-2',
    });
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    L10nGlobal.update(en);
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro(pro)),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
      if (broken)
        networkDetectorProvider.overrideWith((ref) => _NoDetector(ref.watch(networkRepositoryProvider)))
      else
        manualNetworkOverrideProvider.overrideWith((ref) => ValueNotifier<String?>('n-office')),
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
    for (final (id, user) in [('id-ftp', 'demo'), ('id-ftp-office', 'alex')]) {
      await tree.into(tree.identities).insert(IdentitiesCompanion.insert(
            id: id,
            label: '$user-files',
            username: user,
            authMethod: 'password',
            allowUnattended: const Value(true),
            createdAt: DateTime(2026, 11, 26),
          ));
    }
    await NetworkRepository(tree.networksDao).create(const Network(
      id: 'n-office',
      name: 'Office',
      color: GroupColor.blue,
      icon: LucideIcons.globe,
      triggers: [AlwaysTrigger()],
      isFallback: false,
    ));
  }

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

  /// A listener on the loopback address standing for a host, and whether
  /// anything dialled it.
  Future<(ServerSocket, bool Function())> listener() async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    var dialled = false;
    server.listen((s) {
      dialled = true;
      s.destroy();
    });
    return (server, () => dialled);
  }

  Future<void> saveHost(String id, int port,
      {required String protocol, String? via, String identity = 'id-deploy', String? proxy}) async {
    final at = DateTime(2026, 11, 26);
    await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: id,
          label: id,
          host: '127.0.0.1',
          port: Value(port),
          identityId: Value(identity),
          protocol: Value(protocol),
          connectViaId: Value(via),
          proxy: Value(proxy),
          createdAt: at,
          updatedAt: at,
        ));
  }

  Future<void> rule(String hostId,
          {String? address,
          int? port,
          bool skip = false,
          List<String>? jump,
          String? username,
          String? identity,
          String? proxy}) =>
      HostNetworkOverridesRepository(tree.networksDao).create(HostNetworkOverride(
        id: 'o-$hostId',
        hostId: hostId,
        networkId: 'n-office',
        address: address,
        port: port,
        username: username,
        identityKeyId: identity,
        skipHost: skip ? true : null,
        jumpHostChain: jump,
        proxy: proxy,
      ));

  Future<String> opened(String hostId) async =>
      sessions().startSession((await tree.connectionsDao.getById(hostId))!, unattended: true);

  Future<void> quiet() => Future<void>.delayed(const Duration(milliseconds: 200));

  const clients = [('telnet', 'Telnet'), ('et', 'Eternal Terminal'), ('serial', 'Serial')];

  for (final (protocol, client) in clients) {
    test('a $client host set to skip on this network is not opened, and nothing is sent to it', () async {
      await start();
      final (host, dialled) = await listener();
      await saveHost('h-$protocol', host.port, protocol: protocol);
      await rule('h-$protocol', skip: true);
      final id = await opened('h-$protocol');
      await until(() => over(id), 'the refusal');
      expect(stateOf(id)?.errorMessage, contains(en.connectHostSkippedOnNetwork('h-$protocol', 'Office')));
      await quiet();
      expect(dialled(), isFalse);
    });

    test('a $client host whose rule for this network names a jump host: not opened (ZS-1030), nothing sent',
        () async {
      await start();
      final (host, dialled) = await listener();
      await saveHost('h-jump', 22, protocol: 'ssh');
      await saveHost('h-$protocol', host.port, protocol: protocol);
      await rule('h-$protocol', jump: ['h-jump']);
      final id = await opened('h-$protocol');
      await until(() => over(id), 'the refusal');
      expect(stateOf(id)?.errorMessage, contains(ErrorCodes.jumpHostNotForThisClient.code));
      expect(stateOf(id)?.errorMessage, contains(en.routeFailClientCannotJump(client)));
      await quiet();
      expect(dialled(), isFalse);
    });
  }

  test('a Telnet host whose rule names another port on this network is dialled there, not where it is saved',
      () async {
    await start();
    final (saved, savedDialled) = await listener();
    final (office, officeDialled) = await listener();
    await saveHost('h-telnet', saved.port, protocol: 'telnet');
    await rule('h-telnet', port: office.port);
    final id = await opened('h-telnet');
    await until(() => officeDialled() || savedDialled() || over(id), 'a dial');
    expect(officeDialled(), isTrue, reason: '${stateOf(id)?.errorMessage}');
    await quiet();
    expect(savedDialled(), isFalse);
    await sessions().endSession(id);
  });

  test('a serial console whose rule names another port on this network is signed in to there', () async {
    await start();
    final (saved, savedDialled) = await listener();
    final (office, officeDialled) = await listener();
    await saveHost('h-console', saved.port, protocol: 'serial');
    await rule('h-console', port: office.port);
    final id = await opened('h-console');
    await until(() => officeDialled() || savedDialled() || over(id), 'a dial');
    expect(officeDialled(), isTrue, reason: '${stateOf(id)?.errorMessage}');
    await quiet();
    expect(savedDialled(), isFalse);
    await sessions().endSession(id);
  });

  test('a Telnet host on a network with a Reach via host: not opened (ZS-1030), nothing sent', () async {
    await start();
    final (host, dialled) = await listener();
    await saveHost('h-gate', 22, protocol: 'ssh');
    await saveHost('h-telnet', host.port, protocol: 'telnet');
    await (tree.update(tree.networks)..where((n) => n.id.equals('n-office')))
        .write(const NetworksCompanion(bringUpVpn: Value('h-gate')));
    final id = await opened('h-telnet');
    await until(() => over(id), 'the refusal');
    expect(stateOf(id)?.errorMessage, contains(ErrorCodes.jumpHostNotForThisClient.code));
    await quiet();
    expect(dialled(), isFalse);
  });

  test('a Telnet host that keeps a jump host of its own from when it was an SSH host: not opened (ZS-1030)',
      () async {
    await start();
    final (host, dialled) = await listener();
    await saveHost('h-jump', 22, protocol: 'ssh');
    await saveHost('h-telnet', host.port, protocol: 'telnet', via: 'h-jump');
    final id = await opened('h-telnet');
    await until(() => over(id), 'the refusal');
    expect(stateOf(id)?.errorMessage, contains(ErrorCodes.jumpHostNotForThisClient.code));
    await quiet();
    expect(dialled(), isFalse);
  });

  test('without Squeezed no jump host is dialled: a Telnet host behind one connects directly, as an SSH host does',
      () async {
    await start(pro: false);
    final (host, dialled) = await listener();
    await saveHost('h-jump', 22, protocol: 'ssh');
    await saveHost('h-telnet', host.port, protocol: 'telnet');
    await rule('h-telnet', jump: ['h-jump']);
    final id = await opened('h-telnet');
    await until(() => dialled() || over(id), 'the host dialled');
    expect(dialled(), isTrue, reason: '${stateOf(id)?.errorMessage}');
    expect(container.read(jumpHostGateNoticeProvider)?.networkName, 'Office');
    await sessions().endSession(id);
  });

  test('a Telnet host with no rule and no jump host dials the address it is saved with', () async {
    await start();
    final (host, dialled) = await listener();
    await saveHost('h-telnet', host.port, protocol: 'telnet');
    final id = await opened('h-telnet');
    await until(() => dialled() || over(id), 'the host dialled');
    expect(dialled(), isTrue, reason: '${stateOf(id)?.errorMessage}');
    await sessions().endSession(id);
  });

  group('FTPS', () {
    // FTPS speaks through the native library: a stand-in records each
    // connection asked of it, with the address, port and sign-in.
    late FakeFtpsNative native;
    setUp(() {
      native = FakeFtpsNative(byAuthority: true);
      ActiveSessionsNotifier.debugFtpsNative = native;
    });
    tearDown(() => ActiveSessionsNotifier.debugFtpsNative = null);

    List<Map<String, Object?>> connects() => [for (final r in native.requests) if (r['op'] == 'connect') r];

    Future<void> saveFtps(String id, {String? via, String? proxy}) =>
        saveHost(id, 21, protocol: 'ftps', identity: 'id-ftp', via: via, proxy: proxy);

    test('a host set to skip on this network is not opened, and nothing is sent to it', () async {
      await start();
      await saveFtps('h-files');
      await rule('h-files', skip: true);
      final id = await opened('h-files');
      await until(() => over(id), 'the refusal');
      expect(stateOf(id)?.errorMessage, contains(en.connectHostSkippedOnNetwork('h-files', 'Office')));
      await quiet();
      expect(native.opened, isEmpty);
    });

    test('the rule\'s address, port, user name and key for this network are the ones signed in with', () async {
      await start();
      await saveFtps('h-files');
      await rule('h-files', address: '192.168.10.40', port: 2121, identity: 'id-ftp-office', username: 'deploy');
      final id = await opened('h-files');
      await until(() => connects().isNotEmpty || over(id), 'a connection');
      expect(connects(), isNotEmpty, reason: '${stateOf(id)?.errorMessage}');
      final first = connects().first;
      expect(first['host'], '192.168.10.40');
      expect(first['port'], 2121);
      expect(first['user'], 'deploy');
      expect(first['password'], 'alex-files-2');
      await sessions().endSession(id);
    });

    test('with no rule it signs in as saved', () async {
      await start();
      await saveFtps('h-files');
      final id = await opened('h-files');
      await until(() => connects().isNotEmpty || over(id), 'a connection');
      expect(connects(), isNotEmpty, reason: '${stateOf(id)?.errorMessage}');
      expect(connects().first['host'], '127.0.0.1');
      expect(connects().first['port'], 21);
      expect(connects().first['user'], 'demo');
      await sessions().endSession(id);
    });

    for (final (what, setUpRoute) in <(String, Future<void> Function())>[
      ('its rule names a jump host', () async {
        await saveHost('h-jump', 22, protocol: 'ssh');
        await saveFtps('h-files');
        await rule('h-files', jump: ['h-jump']);
      }),
      ('it keeps a Connect via from when it was an SSH host', () async {
        await saveHost('h-jump', 22, protocol: 'ssh');
        await saveFtps('h-files', via: 'h-jump');
      }),
      ('the network has a Reach via host', () async {
        await saveHost('h-gate', 22, protocol: 'ssh');
        await saveFtps('h-files');
        await (tree.update(tree.networks)..where((n) => n.id.equals('n-office')))
            .write(const NetworksCompanion(bringUpVpn: Value('h-gate')));
      }),
    ]) {
      test('a host where $what: not opened (ZS-1030), nothing sent', () async {
        await start();
        await setUpRoute();
        final id = await opened('h-files');
        await until(() => over(id), 'the refusal');
        expect(stateOf(id)?.errorMessage, contains(ErrorCodes.jumpHostNotForThisClient.code));
        expect(stateOf(id)?.errorMessage, contains(en.routeFailClientCannotJump('FTPS')));
        await quiet();
        expect(native.opened, isEmpty);
      });
    }

    const socks = '{"type":"socks5","host":"192.168.10.5","port":1080}';
    for (final (what, inRule) in [('its own proxy', false), ('its rule\'s proxy', true)]) {
      test('a host set to go through $what: not opened (ZS-1029), nothing sent', () async {
        await start();
        await saveFtps('h-files', proxy: inRule ? null : socks);
        if (inRule) await rule('h-files', proxy: socks);
        final id = await opened('h-files');
        await until(() => over(id), 'the refusal');
        expect(stateOf(id)?.errorMessage, contains(ErrorCodes.proxyNotForThisClient.code));
        await quiet();
        expect(native.opened, isEmpty);
      });
    }

    test('a host with a rule, where the network cannot be read: not opened (ZS-1031)', () async {
      await start(broken: true);
      await saveFtps('h-files');
      await rule('h-files', port: 2121);
      final id = await opened('h-files');
      await until(() => over(id), 'the refusal');
      expect(stateOf(id)?.errorMessage, contains(ErrorCodes.networkRulesNotRead.code));
      await quiet();
      expect(native.opened, isEmpty);
    });
  });

  group('two rows for one host and network', () {
    Future<void> twoRows({required bool newestSkips}) async {
      final at = DateTime(2026, 11, 20);
      for (final (id, skip, day) in [('o-old', !newestSkips, 0), ('o-new', newestSkips, 1)]) {
        await tree.into(tree.hostNetworkOverrides).insert(HostNetworkOverridesCompanion.insert(
              id: id,
              connectionId: 'h-web',
              networkId: 'n-office',
              skipHost: Value(skip ? true : null),
              // The row that does not skip names the host's own port, so it is a rule.
              port: Value(skip ? null : 22),
              createdAt: at.add(Duration(days: day)),
              updatedAt: at.add(Duration(days: day)),
            ));
      }
    }

    test('the row written last is the rule: a host it sets to skip is not dialled', () async {
      await start();
      final (host, dialled) = await listener();
      await saveHost('h-web', host.port, protocol: 'ssh');
      await twoRows(newestSkips: true);
      final id = await opened('h-web');
      await until(() => over(id), 'the refusal');
      expect(stateOf(id)?.errorMessage, contains(en.connectHostSkippedOnNetwork('h-web', 'Office')));
      await quiet();
      expect(dialled(), isFalse);
    });

    test('the same row is read each time, whatever order the rows were made in', () async {
      await start();
      await saveHost('h-web', 22, protocol: 'ssh');
      await twoRows(newestSkips: false);
      for (var i = 0; i < 3; i++) {
        final row = await tree.networksDao.getOverride(hostId: 'h-web', networkId: 'n-office');
        expect(row?.id, 'o-new');
      }
      expect((await tree.networksDao.getOverridesForHost('h-web')).first.id, 'o-new');
    });

    test('saving the host\'s rules keeps the row that was read and removes the other', () async {
      await start();
      await saveHost('h-web', 22, protocol: 'ssh');
      await twoRows(newestSkips: true);
      final repo = HostNetworkOverridesRepository(tree.networksDao);
      final shown = (await repo.listForHost('h-web')).first;
      expect(shown.id, 'o-new');
      await repo.replaceForHost('h-web', [shown.copyWith(skipHost: false, port: 2022)]);
      final rows = await tree.networksDao.getOverridesForHost('h-web');
      expect(rows.map((r) => r.id), ['o-new']);
      expect(rows.single.port, 2022);
    });
  });

  group('the network this device is on cannot be read', () {
    test('a host with a rule for a network is not dialled as saved (ZS-1031), and the log says why', () async {
      await start(broken: true);
      final (host, dialled) = await listener();
      await saveHost('h-web', host.port, protocol: 'ssh');
      await rule('h-web', jump: ['h-web-jump']);
      final id = await opened('h-web');
      await until(() => over(id), 'the refusal');
      expect(stateOf(id)?.errorMessage, contains(ErrorCodes.networkRulesNotRead.code));
      expect(stateOf(id)?.errorMessage, contains(en.connectRouteNotRead('h-web')));
      expect(stateOf(id)?.connectionLog.join('\n'), contains('it is not dialled as saved'));
      await quiet();
      expect(dialled(), isFalse);
    });

    test('a host that a network\'s Reach via host could apply to is not dialled as saved (ZS-1031)', () async {
      await start(broken: true);
      final (host, dialled) = await listener();
      await saveHost('h-gate', 22, protocol: 'ssh');
      await saveHost('h-web', host.port, protocol: 'ssh');
      await (tree.update(tree.networks)..where((n) => n.id.equals('n-office')))
          .write(const NetworksCompanion(bringUpVpn: Value('h-gate')));
      final id = await opened('h-web');
      await until(() => over(id), 'the refusal');
      expect(stateOf(id)?.errorMessage, contains(ErrorCodes.networkRulesNotRead.code));
      await quiet();
      expect(dialled(), isFalse);
    });

    for (final protocol in ['ssh', 'telnet']) {
      test('a $protocol host with no rule, where no network has a Reach via host, connects as saved, and the log says so',
          () async {
        await start(broken: true);
        final (host, dialled) = await listener();
        await saveHost('h-plain', host.port, protocol: protocol);
        final id = await opened('h-plain');
        await until(() => dialled() || over(id), 'the host dialled');
        expect(dialled(), isTrue, reason: '${stateOf(id)?.errorMessage}');
        expect(stateOf(id)?.connectionLog.join('\n'), contains('connecting to it as saved'));
        await sessions().endSession(id);
      });
    }

    test('a Telnet host with a rule for a network is not dialled as saved (ZS-1031)', () async {
      await start(broken: true);
      final (host, dialled) = await listener();
      await saveHost('h-telnet', host.port, protocol: 'telnet');
      await rule('h-telnet', skip: true);
      final id = await opened('h-telnet');
      await until(() => over(id), 'the refusal');
      expect(stateOf(id)?.errorMessage, contains(ErrorCodes.networkRulesNotRead.code));
      await quiet();
      expect(dialled(), isFalse);
    });

    test('Server Monitor does not poll a host with a rule as saved: it fails with the code', () async {
      await start(broken: true);
      final (host, dialled) = await listener();
      await saveHost('h-web', host.port, protocol: 'ssh');
      await rule('h-web', skip: true);
      final result = await sessions().openExecClient((await tree.connectionsDao.getById('h-web'))!);
      expect(result.outcome, MonitorExecOutcome.error);
      expect(result.failedWith, isA<HostRouteRefused>());
      expect('${result.failedWith}', contains(ErrorCodes.networkRulesNotRead.code));
      await quiet();
      expect(dialled(), isFalse);
    });
  });
}

/// A device that cannot say which network it is on.
class _NoDetector extends NetworkDetector {
  _NoDetector(super.repo);

  @override
  Future<List<NetworkMatch>> detectActive({bool useSsid = false}) async => throw StateError('the network state cannot be read');

  @override
  Future<Network> detect({bool useSsid = false}) async => throw StateError('the network state could not be read');
}

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.pro);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
