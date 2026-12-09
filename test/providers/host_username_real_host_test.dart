import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/core/theme/group_color.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/features/networks/models/network.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/known_hosts_service.dart';
import 'package:zestssh/services/ssh_service.dart' show SSHHostKey;

/// A host's own user name (5.4) through the app's own sign-in, against a
/// real SSH server: a host signs in as the user it names, with a key whose
/// own user is another; a host that names none signs in as its key's user,
/// as before; an account chosen with "Connect as" and a network rule's user
/// name stand above the host's; and each jump host signs in as the user its
/// own host names.
///
/// One key is used for every sign-in here, saved under two names: with the
/// user the server takes, and with a user it does not ("nobody"). Whether a
/// session connects therefore says which user name was sent.
///
/// The server is the WSL test sshd on 127.0.0.1:2299 (tool/test_sshd.sh
/// starts it); `client_ed25519` signs in as the user the tests run as. Skips
/// itself when the server is not there. Override the location with
/// ZESTSSH_TEST_SSHD_HOST / _PORT / _USER / _DIR.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final sshHost = env['ZESTSSH_TEST_SSHD_HOST'] ?? '127.0.0.1';
  final sshPort = int.tryParse(env['ZESTSSH_TEST_SSHD_PORT'] ?? '') ?? 2299;
  final user = env['ZESTSSH_TEST_SSHD_USER'] ?? env['USERNAME'] ?? env['USER'] ?? '';
  final dir = env['ZESTSSH_TEST_SSHD_DIR'] ?? '//wsl.localhost/Ubuntu/home/$user/zestssh-sshd-test';
  final en = lookupAppLocalizations(const Locale('en'));
  var up = false;
  String? keyPem;
  SSHHostKey? hostKey;
  late AppDatabase tree;
  late ProviderContainer container;

  setUpAll(() async {
    try {
      final file = File('$dir/client_ed25519');
      if (!file.existsSync()) return;
      keyPem = file.readAsStringSync();
      // The server's host key, as a person approves it once.
      final client = SSHClient(
        await SSHSocket.connect(sshHost, sshPort, timeout: const Duration(seconds: 2)),
        username: user,
        identities: SSHKeyPair.fromPem(keyPem!),
        onVerifyHostKey: (type, bytes) {
          hostKey = SSHHostKey(type: type, bytes: Uint8List.fromList(bytes));
          return true;
        },
      );
      await client.authenticated.timeout(const Duration(seconds: 20));
      client.close();
      up = true;
    } catch (_) {
      up = false;
    }
  });

  /// The app with two keys that are one key file: `id-right`, whose user the
  /// server takes, and `id-wrong`, whose user ("nobody") it does not.
  Future<void> start(ConnectionResolver resolver) async {
    FlutterSecureStorage.setMockInitialValues({
      'identity_key_id-right': keyPem!,
      'identity_key_id-wrong': keyPem!,
    });
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    L10nGlobal.update(en);
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
      connectionResolverProvider.overrideWithValue(resolver),
    ]);
    container.read(databaseSessionProvider.notifier).seed(tree);
    final at = DateTime(2026, 12, 7);
    for (final (id, username) in [('id-right', user), ('id-wrong', 'nobody')]) {
      await tree.into(tree.identities).insert(IdentitiesCompanion.insert(
            id: id,
            label: id,
            username: username,
            authMethod: 'publicKey',
            createdAt: at,
          ));
    }
    await KnownHostsService(tree.knownHostsDao).trustHost(sshHost, sshPort, hostKey!);
  }

  Future<Connection> host(String id, {required String key, String? username, String? via}) async {
    final at = DateTime(2026, 12, 7);
    await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: id,
          label: id,
          host: sshHost,
          port: Value(sshPort),
          identityId: Value(key),
          username: Value(username),
          connectViaId: Value(via),
          createdAt: at,
          updatedAt: at,
        ));
    return (await tree.connectionsDao.getById(id))!;
  }

  tearDown(() async {
    if (!up) return;
    container.dispose();
    await tree.close();
  });

  ActiveSessionsNotifier sessions() => container.read(activeSessionsProvider.notifier);
  SessionState? stateOf(String id) => container.read(activeSessionsProvider)[id];

  Future<SessionState> settled(String id) async {
    final clock = Stopwatch()..start();
    while (stateOf(id)?.status != SessionStatus.connected && stateOf(id)?.status != SessionStatus.error) {
      if (clock.elapsed > const Duration(seconds: 40)) fail('waited for the session: ${stateOf(id)?.connectionLog}');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    return stateOf(id)!;
  }

  Future<void> expectSignedInAs(String id, String who) async {
    final state = await settled(id);
    expect(state.status, SessionStatus.connected, reason: '${state.connectionLog}');
    expect(state.username, who);
    await sessions().endSession(id);
  }

  Future<SessionState> expectRefused(String id) async {
    final state = await settled(id);
    expect(state.status, SessionStatus.error, reason: 'the server takes no such user: ${state.connectionLog}');
    await sessions().endSession(id);
    return state;
  }

  bool skip() {
    if (!up) markTestSkipped('no test sshd at $sshHost:$sshPort');
    return !up;
  }

  test('a host that names a user signs in as it, with a key whose own user is another', () async {
    if (skip()) return;
    await start(_AsSaved());
    final web = await host('h-web', key: 'id-wrong', username: user);
    await expectSignedInAs(sessions().startSession(web), user);
  });

  test("a host that names no user signs in as its key's user, as before: the right one connects, the wrong one is "
      'refused; a name taken away is none', () async {
    if (skip()) return;
    await start(_AsSaved());
    await expectSignedInAs(sessions().startSession(await host('h-plain', key: 'id-right')), user);
    await expectSignedInAs(sessions().startSession(await host('h-taken', key: 'id-right', username: '')), user);
    await expectRefused(sessions().startSession(await host('h-other', key: 'id-wrong')));
  });

  test("the host's user name is the one sent, not the key's: a host that names a user the server does not take is "
      'refused though its key would sign in', () async {
    if (skip()) return;
    await start(_AsSaved());
    await expectRefused(sessions().startSession(await host('h-web', key: 'id-right', username: 'nobody')));
  });

  test('an account chosen with Connect as signs in as its own user, above the user the host names', () async {
    if (skip()) return;
    await start(_AsSaved());
    final web = await host('h-web', key: 'id-wrong', username: 'nobody');
    await tree.hostAccountsDao.setOtherAccounts('h-web', ['id-right']);
    await expectSignedInAs(sessions().startSession(web, asAccount: 'id-right'), user);
  });

  test("a network rule's user name stands above the user the host names", () async {
    if (skip()) return;
    await start(_OnTheOfficeNetwork(sshHost, sshPort, ruleUser: user));
    final web = await host('h-web', key: 'id-wrong', username: 'nobody');
    await expectSignedInAs(sessions().startSession(web), user);
  });

  test('on a network whose rule names no user, the host signs in as the user it names', () async {
    if (skip()) return;
    await start(_OnTheOfficeNetwork(sshHost, sshPort, ruleUser: null));
    final web = await host('h-web', key: 'id-wrong', username: user);
    await expectSignedInAs(sessions().startSession(web), user);
  });

  test('through a jump host, each signs in as the user its own host names', () async {
    if (skip()) return;
    await start(_AsSaved());
    // Both keys are saved under the user the server does not take: each
    // connects only as the user its host names.
    await host('h-jump', key: 'id-wrong', username: user);
    final web = await host('h-web', key: 'id-wrong', username: user, via: 'h-jump');
    await expectSignedInAs(sessions().startSession(web), user);
  });

  test("a jump host signs in as its own host's user, not the target's: one that names a user the server does not "
      'take is refused at the jump host, though the target names the right one', () async {
    if (skip()) return;
    await start(_AsSaved());
    await host('h-jump', key: 'id-right', username: 'nobody');
    final web = await host('h-web', key: 'id-wrong', username: user, via: 'h-jump');
    final state = await expectRefused(sessions().startSession(web));
    expect(state.connectionLog.join('\n'), contains('h-jump'));
    expect(state.connectionLog.where((l) => l.contains('target: Authenticated')), isEmpty,
        reason: 'it never got as far as the target');
  });

  test("and the target signs in as its own host's user, not the jump host's", () async {
    if (skip()) return;
    await start(_AsSaved());
    await host('h-jump', key: 'id-wrong', username: user);
    // The target names none: its key's user ("nobody") is refused, though the jump host named the right one.
    final web = await host('h-web', key: 'id-wrong', via: 'h-jump');
    await expectRefused(sessions().startSession(web));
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

/// No networks are set up: a host is reached as it is saved.
class _AsSaved implements ConnectionResolver {
  @override
  Future<ResolvedConnection> resolve(String hostId) async => throw StateError('no networks here');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The device is on a network that has a rule for the host: its address as
/// saved, its own key, and [ruleUser] as its user name (null: the rule names
/// none).
class _OnTheOfficeNetwork implements ConnectionResolver {
  _OnTheOfficeNetwork(this.host, this.port, {required this.ruleUser});

  final String host;
  final int port;
  final String? ruleUser;

  @override
  Future<ResolvedConnection> resolve(String hostId) async => ResolvedConnection(
        hostId: hostId,
        network: const Network(
          id: 'n-office',
          name: 'Office',
          color: GroupColor.blue,
          icon: LucideIcons.globe,
          triggers: [AlwaysTrigger()],
          isFallback: false,
        ),
        address: host,
        port: port,
        username: ruleUser ?? '',
        ruleUsername: ruleUser,
        identityKeyId: 'id-wrong',
        jumpChain: const [],
        bringUpVpnHostId: null,
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
