import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/features/orchards/spaces.dart' show TreeSpace;
import 'package:zestssh/features/scripting/saved_host_connector.dart';
import 'package:zestssh/features/scripting/script_api.dart';
import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/features/scripting/script_runs.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/fido/fido_key_pair.dart';
import 'package:zestssh/services/fido/fido_signer.dart';
import 'package:zestssh/services/hardware_token/os_agent_key_pair.dart';
import 'package:zestssh/services/known_hosts_service.dart';
import 'package:zestssh/services/ssh_service.dart';

import '../../../packages/zest_ssh_core/test/src/played_server.dart';
import '../../helpers/played_sign_in.dart';
import 'script_test_support.dart';

/// A script's sessions on the person's saved hosts (5.0, step 2), signed in as the app signs in
/// (SavedHostScriptConnector over ActiveSessionsNotifier.openRunClient): a saved key, a saved
/// password, a password asked with the app's own question, a host's key asked about and answered
/// yes or no, an unknown host refused. The script gets a shell and never a credential.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  late AppDatabase db;
  late ProviderContainer container;
  // Whether this test started the app's state: a test that skips (no test server) never does, and
  // its tearDown has nothing to close.
  var started = false;

  Future<void> start(Map<String, String> secrets) async {
    started = true;
    FlutterSecureStorage.setMockInitialValues(secrets);
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    L10nGlobal.update(en);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
      connectionResolverProvider.overrideWithValue(_AsSaved()),
    ]);
    container.read(databaseSessionProvider.notifier).seed(db);
  }

  tearDown(() async {
    SshService.debugOpenSocket = null;
    if (!started) return;
    started = false;
    container.dispose();
    await db.close();
  });

  Future<void> saveHost(String id, String label, String host, int port, {String? identityId}) =>
      db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: id,
            label: label,
            host: host,
            port: Value(port),
            identityId: Value(identityId),
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026),
          ));

  Future<void> saveIdentity(String id, String username, String authMethod) =>
      db.into(db.identities).insert(IdentitiesCompanion.insert(
            id: id,
            label: id,
            username: username,
            authMethod: authMethod,
            createdAt: DateTime(2026, 11, 23),
          ));

  /// Every host key question is answered [yes]; how many there were.
  List<String> answerHostKeys(bool yes) {
    final asked = <String>[];
    container.listen(hostKeyVerificationQueueProvider, (_, queue) {
      if (queue.isEmpty) return;
      final q = queue.first;
      asked.add('${q.host}:${q.port}');
      container.read(hostKeyVerificationQueueProvider.notifier).resolve(q, yes);
    });
    return asked;
  }

  Future<ScriptRunOutcome> runIt(String source) => runScriptOnSavedHosts(
        container.read,
        source,
        approvePlan: (plan, _) async => true,
        ask: (q) async => true,
        timeout: const Duration(seconds: 60),
      );

  group('the WSL test server', () {
    final env = Platform.environment;
    final sshHost = env['ZESTSSH_TEST_SSHD_HOST'] ?? '127.0.0.1';
    final sshPort = int.tryParse(env['ZESTSSH_TEST_SSHD_PORT'] ?? '') ?? 2299;
    final user = env['ZESTSSH_TEST_SSHD_USER'] ?? env['USERNAME'] ?? env['USER'] ?? '';
    final dir = env['ZESTSSH_TEST_SSHD_DIR'] ?? '//wsl.localhost/Ubuntu/home/$user/zestssh-sshd-test';
    String? clientPem;
    SSHHostKey? hostKey;

    setUpAll(() async {
      try {
        final file = File('$dir/client_ed25519');
        if (!file.existsSync()) return;
        final pem = file.readAsStringSync();
        final client = SSHClient(
          await SSHSocket.connect(sshHost, sshPort, timeout: const Duration(seconds: 2)),
          username: user,
          identities: SSHKeyPair.fromPem(pem),
          onVerifyHostKey: (type, bytes) {
            hostKey = SSHHostKey(type: type, bytes: Uint8List.fromList(bytes));
            return true;
          },
        );
        await client.authenticated.timeout(const Duration(seconds: 20));
        client.close();
        clientPem = pem;
      } catch (_) {
        clientPem = null;
      }
    });

    /// The test server saved as a host with its client key, its host key trusted or not.
    Future<void> saved({required bool trusted}) async {
      await start({'identity_key_id-k': clientPem!});
      await saveIdentity('id-k', user, 'publicKey');
      await saveHost('wsl', 'test server', sshHost, sshPort, identityId: 'id-k');
      if (trusted) await KnownHostsService(db.knownHostsDao).trustHost(sshHost, sshPort, hostKey!);
    }

    const script = r'''
const [h] = await zest.hosts.list({ query: 'test server' });
const s = await zest.session.open(h.id);
await s.send("exec bash --norc --noprofile -i\nPS1='READY> '\n");
await s.waitFor(/^READY> $/m, { timeoutMs: 15000 });
const r = await s.run('echo signed-in-as-$(whoami)', { timeoutMs: 15000 });
r.output
''';

    test('a saved key: opened and run as the app signs in, nothing asked, and no session on screen', () async {
      if (clientPem == null) return markTestSkipped('no test sshd at $sshHost:$sshPort');
      await saved(trusted: true);
      final keys = answerHostKeys(true);
      var asked = false;
      container.listen(passphrasePromptProvider, (_, next) => asked = asked || next != null);
      container.listen(passwordPromptProvider, (_, next) => asked = asked || next != null);
      final out = await runIt(script);
      expect(out.result!.status, ScriptRunStatus.ok, reason: '${out.result!.error}');
      expect(out.result!.value, 'signed-in-as-$user');
      expect(keys, isEmpty);
      expect(asked, isFalse);
      expect(container.read(activeSessionsProvider), isEmpty, reason: 'a script\'s session is no terminal on screen');
      expect(out.record.calls.firstWhere((c) => c.call == 'session.open').hostName, 'test server');
    }, timeout: const Timeout(Duration(seconds: 90)));

    // The second review's 8: the agent was forwarded to a script's session where the host forwards
    // it, so the host could use the person's keys while the script ran.
    test("the agent is not forwarded to a script's session, though the host forwards it", () async {
      if (clientPem == null) return markTestSkipped('no test sshd at $sshHost:$sshPort');
      await saved(trusted: true);
      await (db.update(db.connections)..where((c) => c.id.equals('wsl')))
          .write(const ConnectionsCompanion(forwardAgent: Value(true)));
      final sessions = container.read(activeSessionsProvider.notifier);
      final info = (await TreeScriptHosts(db).list()).single;
      final shell = await SavedHostScriptConnector(db: db, sessions: sessions).connect(info) as SshService;
      expect(shell.forwardAgent, isFalse);
      await shell.disconnect();
      // The same host opened as Run on hosts opens it forwards the agent (so the test can tell).
      final run = await sessions.openRunClient((await db.connectionsDao.getById('wsl'))!, space: const TreeSpace());
      expect(run.ssh.forwardAgent, isTrue);
      await run.ssh.disconnect();
    }, timeout: const Timeout(Duration(seconds: 90)));

    test("a host's key not trusted yet is asked about; yes opens it and trusts the key", () async {
      if (clientPem == null) return markTestSkipped('no test sshd at $sshHost:$sshPort');
      await saved(trusted: false);
      final keys = answerHostKeys(true);
      final out = await runIt(script);
      expect(out.result!.status, ScriptRunStatus.ok, reason: '${out.result!.error}');
      expect(keys, ['$sshHost:$sshPort']);
      final outcome = await KnownHostsService(db.knownHostsDao).verify(sshHost, sshPort, hostKey!);
      expect(outcome.result, HostKeyVerifyResult.trusted);
    }, timeout: const Timeout(Duration(seconds: 90)));

    test("a host's key answered no: the script gets connect_failed, nothing is trusted, and it may go on", () async {
      if (clientPem == null) return markTestSkipped('no test sshd at $sshHost:$sshPort');
      await saved(trusted: false);
      final keys = answerHostKeys(false);
      final out = await runIt('''
let failed = null;
try { await zest.session.open('wsl'); } catch (e) { failed = [e.name, e.code, e.message]; }
failed
''');
      expect(out.result!.status, ScriptRunStatus.ok, reason: '${out.result!.error}');
      expect(keys, ['$sshHost:$sshPort']);
      final failed = out.result!.value as List;
      expect(failed[0], 'ZestError');
      expect(failed[1], 'connect_failed');
      expect(failed[2], 'zest.session.open(hostId): could not connect to test server (host_key_not_accepted).');
      final outcome = await KnownHostsService(db.knownHostsDao).verify(sshHost, sshPort, hostKey!);
      expect(outcome.result, HostKeyVerifyResult.newHost);
    }, timeout: const Timeout(Duration(seconds: 90)));
  });

  group('a host played by the test', () {
    late PlayedServer server;
    var sockets = 0;

    setUp(() {
      server = PlayedServer();
      sockets = 0;
      SshService.debugOpenSocket = (host, port, timeout) async {
        sockets++;
        return server.socket;
      };
    });

    /// Plays the host: the sign-in [signIn] says, then a shell that shows a prompt.
    Future<bool> play(PlayedSignIn signIn) async {
      await server.greet();
      if (!await signIn.play(server)) return false;
      final channel = await server.confirmChannel();
      expect((await channel.nextRequest()).requestType, 'pty-req');
      server.send([channel.success]);
      expect((await channel.nextRequest()).requestType, 'shell');
      server.send([channel.success, channel.data('deploy@web-01:~\$ ')]);
      return true;
    }

    const script = r'''
const s = await zest.session.open('web');
const m = await s.waitFor('$ ', { timeoutMs: 15000 });
JSON.stringify(await zest.hosts.list()) + m.text
''';

    test('a saved password: signed in with it, and the script never sees it', () async {
      await start({'identity_password_id-p': 'correct-horse-77'});
      await saveIdentity('id-p', 'deploy', 'password');
      await saveHost('web', 'web-01', 'web-01.example.com', 22, identityId: 'id-p');
      answerHostKeys(true);
      final signIn = PlayedSignIn(ways: ['password'], password: 'correct-horse-77');
      final played = play(signIn);
      final out = await runIt(script);
      expect(await played, isTrue);
      expect(signIn.seen, ['password:correct-horse-77']);
      expect(out.result!.status, ScriptRunStatus.ok, reason: '${out.result!.error}');
      expect(out.result!.value as String, endsWith('deploy@web-01:~\$ '));
      expect(out.result!.value as String, isNot(contains('correct-horse')));
      expect(out.record.toPrettyJson(), isNot(contains('correct-horse')));
    }, timeout: const Timeout(Duration(seconds: 60)));

    test("no password saved: the app's own question asks for it, and the script never sees it", () async {
      await start(const {});
      await saveHost('web', 'web-01', 'web-01.example.com', 22);
      answerHostKeys(true);
      var asked = 0;
      container.listen(passwordPromptProvider, (_, next) {
        if (next == null) return;
        asked++;
        next.completer.complete(const PasswordPromptResult(password: 'typed-at-question'));
      });
      final signIn = PlayedSignIn(ways: ['password'], password: 'typed-at-question');
      final played = play(signIn);
      final out = await runIt(script);
      expect(await played, isTrue);
      expect(asked, 1);
      expect(signIn.seen, ['password:typed-at-question']);
      expect(out.result!.status, ScriptRunStatus.ok, reason: '${out.result!.error}');
      expect('${out.result!.value}${out.record.toPrettyJson()}', isNot(contains('typed-at-question')));
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('a password question answered with Cancel: connect_failed (cancelled)', () async {
      await start(const {});
      await saveHost('web', 'web-01', 'web-01.example.com', 22);
      answerHostKeys(true);
      container.listen(passwordPromptProvider, (_, next) => next?.completer.complete(null));
      unawaited(server.greet().then((_) => PlayedSignIn(ways: ['password']).play(server, patience: const Duration(seconds: 5))));
      final out = await runIt('''
let code = null;
try { await zest.session.open('web'); } catch (e) { code = [e.code, e.message]; }
code
''');
      expect(out.result!.value, ['connect_failed', 'zest.session.open(hostId): could not connect to web-01 (cancelled).']);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('an unknown host is refused before anything is dialled', () async {
      await start(const {});
      await saveHost('web', 'web-01', 'web-01.example.com', 22);
      final out = await runIt('''
let code = null;
try { await zest.session.open('not-a-saved-host'); } catch (e) { code = e.code; }
code
''');
      expect(out.result!.value, 'unknown_host');
      expect(sockets, 0);
      // And the connector itself opens nothing for a host that is not saved in your Tree.
      final connector = SavedHostScriptConnector(db: db, sessions: container.read(activeSessionsProvider.notifier));
      await expectLater(
        connector.connect(const ScriptHostInfo(id: 'gone', name: 'gone', address: 'x', port: 22, protocol: 'ssh')),
        throwsA(isA<ScriptConnectFailure>().having((e) => e.reason, 'reason', 'host_not_saved')),
      );
      expect(sockets, 0);
    });
  });

  test('a failure is said by its kind, never by its text', () {
    expect(scriptConnectFailureOf(ConnectionCancelledException()).reason, 'cancelled');
    expect(scriptConnectFailureOf(const SSHAuthFailedException('the key with passphrase hunter2 is not here')).reason,
        'sign_in_not_possible');
    final refused = scriptConnectFailureOf(const SocketException('hunter2', osError: OSError('Connection refused', 111)));
    expect(refused.code, 'connect_failed');
    expect('$refused', isNot(contains('hunter2')));
  });

  // A design decision: where a terminal shows one of the app's codes for the failure, the
  // script's error carries it as zsCode beside connect_failed.
  test("a failure a terminal shows with the app's code carries it as zsCode; any other, none", () {
    for (final (failure, code) in [
      (FidoSignInAborted(const FidoFailure(FidoFailureKind.keyLeft, 'hunter2')), ErrorCodes.fidoKeyLeft.code),
      (FidoSignInAborted(const FidoFailure(FidoFailureKind.misbehaved)), ErrorCodes.fidoAnswerNotTrusted.code),
      (AgentSignInAborted.pipeNotYours('hunter2'), ErrorCodes.agentPipeNotYours.code),
      (FidoSignInAborted(const FidoFailure(FidoFailureKind.timedOut)), null),
      (AgentSignInAborted.keyNotLoaded(), null),
      (const SSHAuthFailedException('(ZS-1602) said by a server'), null),
      (const SocketException('ZS-1602', osError: OSError('Connection refused', 111)), null),
    ]) {
      final said = scriptConnectFailureOf(failure);
      expect(said.code, 'connect_failed');
      expect(said.zsCode, code, reason: '$failure');
      expect('$said', isNot(contains('hunter2')));
    }
    // And on to the script: the error's toJson the engine reads (zsCode only where there is one).
    expect(const ScriptCallError('connect_failed', 'x', zsCode: 'ZS-1602').toJson(), containsPair('zsCode', 'ZS-1602'));
    expect(const ScriptCallError('connect_failed', 'x').toJson().containsKey('zsCode'), isFalse);
  });

  test('a script reads zsCode from the error of an open that failed so (the engine passes it on)', () async {
    final host = SshScriptHost(
      hosts: TestHosts([kWeb]),
      connector: TestConnector((_) async => throw const ScriptConnectFailure('connect_failed', 'failed', zsCode: 'ZS-1602')),
    );
    final r = await ScriptRunner()
        .start("try { await zest.session.open('h1'); 'opened' } catch (e) { [e.code, e.zsCode].join('|') }", host)
        .done;
    expect(r.value, 'connect_failed|ZS-1602', reason: '${r.error}');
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

class _AsSaved implements ConnectionResolver {
  @override
  Future<ResolvedConnection> resolve(String hostId) async => throw StateError('no networks here');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
