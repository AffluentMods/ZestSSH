import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
// The proposal of a key exchange is not in the package's barrel.
// ignore: implementation_imports
import 'package:zest_ssh_core/src/message/msg_kex.dart';
// ignore: implementation_imports
import 'package:zest_ssh_core/src/message/msg_userauth.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/terminal_providers.dart' show connectionFailureText, hostKeyDeclinedByItsPerson;
import 'package:zestssh/services/reconnect_cannot_help.dart';
import 'package:zestssh/services/ssh_auth_prompts.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/services/worker/worker_protocol.dart' show ConnectParams;
import 'package:zestssh/services/worker/worker_ssh_service.dart';

import '../../packages/zest_ssh_core/test/src/played_server.dart';
import '../helpers/played_sign_in.dart';

/// A terminal's connection on the connection worker (off by default) fails the way the same
/// connection on the main isolate does: what the worker's SSH client failed with crosses to the
/// main isolate as its kind and fields, not as text, so the session says the same thing, offers
/// Compatibility mode for an old key exchange, ends quietly for a host key its person turned
/// down, and is not connected to again where that cannot help. The host's key, the password and
/// the server's questions are decided on the main isolate, and a question goes to the person with
/// the dialog the main isolate's sign-in uses.
///
/// Each host is played by the test; the worker runs on this isolate
/// ([WorkerSshService.debugInProcess]) so the played host's connection reaches it.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  const host = 'web-01.example.com';
  const patience = Duration(seconds: 20);

  setUp(() {
    L10nGlobal.update(en);
    AuthDeadline.debugPatience = const Duration(seconds: 1);
    WorkerSshService.debugInProcess = true;
  });
  tearDown(() {
    AuthDeadline.debugPatience = null;
    WorkerSshService.debugInProcess = false;
    SshService.debugOpenSocket = null;
  });

  Future<bool> trusted(String _, int _, SSHHostKey _) async => true;

  WorkerSshService onWorker(PlayedServer server,
      {String? password, HostKeyVerifyCallback? verify, ServerQuestionAsker? ask}) {
    SshService.debugOpenSocket = (host, port, timeout) async => server.socket;
    final ssh = WorkerSshService(
      params: const ConnectParams(host: host, port: 22, username: 'deploy'),
      keyPems: const [],
      passphrase: null,
      password: password,
      forwardAgent: false,
      onHostKeyVerify: verify ?? trusted,
      onServerQuestion: ask,
      fallbackFactory: () => throw StateError('the worker started: no fallback'),
    );
    addTearDown(ssh.disconnect);
    return ssh;
  }

  SshService onMain(PlayedServer server, {String? password, HostKeyVerifyCallback? verify}) {
    final ssh = SshService(
      host: host,
      port: 22,
      username: 'deploy',
      password: password,
      keepAliveSeconds: 0,
      onHostKeyVerify: verify ?? trusted,
      tunnelSocket: server.socket,
    );
    addTearDown(ssh.disconnect);
    return ssh;
  }

  /// What [connecting] failed with.
  Future<Object> failureOf(Future<void> connecting) async {
    Object? failure;
    await connecting.timeout(patience).then((_) {}, onError: (Object e) {
      failure = e;
    });
    expect(failure, isNotNull, reason: 'it connected');
    return failure!;
  }

  /// The two paths' failures are the same to everything that looks at one.
  void sameFailure(Object worker, Object main) {
    expect(worker, isNot(isA<WorkerConnectionException>()), reason: 'crossed as text only: $worker');
    expect(worker.runtimeType, main.runtimeType);
    expect(connectionFailureText(worker), connectionFailureText(main));
    expect(reconnectCannotHelp(worker), reconnectCannotHelp(main));
    expect(refusedForOldKeyExchange(worker), refusedForOldKeyExchange(main));
    expect(hostRefusedSignIn(worker), hostRefusedSignIn(main));
    expect(hostKeyDeclinedByItsPerson(worker), hostKeyDeclinedByItsPerson(main));
  }

  test('a key exchange with nothing in common: the same error, words and Compatibility mode offer', () async {
    // A server that speaks only a cipher Compatibility mode adds.
    Uint8List proposal() => SSH_Message_KexInit(
          kexAlgorithms: const ['curve25519-sha256', 'kex-strict-s-v00@openssh.com'],
          serverHostKeyAlgorithms: const ['ssh-ed25519'],
          encryptionClientToServer: const ['aes256-cbc'],
          encryptionServerToClient: const ['aes256-cbc'],
          macClientToServer: const ['hmac-sha2-256'],
          macServerToClient: const ['hmac-sha2-256'],
          compressionClientToServer: const ['none'],
          compressionServerToClient: const ['none'],
          firstKexPacketFollows: false,
        ).encode();
    Future<Object> tried(Future<void> Function(PlayedServer server) connect) async {
      final server = PlayedServer();
      unawaited(server.exchangeKeys(first: [proposal()]).then((_) {}, onError: (Object _) {}));
      return failureOf(connect(server));
    }

    final main = await tried((s) => onMain(s, password: 'not-a-real-one').connect());
    final worker = await tried((s) => onWorker(s, password: 'not-a-real-one').connect());
    expect(refusedForOldKeyExchange(main), isTrue);
    sameFailure(worker, main);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a sign-in the server refused: the same refusal, with what was tried and what it takes', () async {
    Future<Object> tried(Future<void> Function(PlayedServer server) connect) async {
      final server = PlayedServer();
      var over = false;
      final signIn = PlayedSignIn(ways: const ['password'], password: 'the-right-one');
      unawaited(server.greet().then((_) => signIn.play(server, over: () => over)).then((_) {}, onError: (Object _) {}));
      final failure = await failureOf(connect(server));
      over = true;
      return failure;
    }

    final main = await tried((s) => onMain(s, password: 'a-wrong-one').connect());
    final worker = await tried((s) => onWorker(s, password: 'a-wrong-one').connect());
    expect(hostRefusedSignIn(main), isTrue);
    sameFailure(worker, main);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a host key its person turned down: the same refusal, which ends the try quietly', () async {
    Future<bool> declined(String host, int port, SSHHostKey _) async =>
        throw HostKeyNotAccepted(HostKeyRefusal.declinedNew, host: host, port: port);
    Future<Object> tried(Future<void> Function(PlayedServer server) connect) async {
      final server = PlayedServer();
      unawaited(server.exchangeKeys().then((_) {}, onError: (Object _) {}));
      return failureOf(connect(server));
    }

    final main = await tried((s) => onMain(s, verify: declined).connect());
    final worker = await tried((s) => onWorker(s, verify: declined).connect());
    expect(hostKeyDeclinedByItsPerson(main), isTrue);
    expect(hostKeyDeclinedByItsPerson(worker), isTrue);
    expect(connectionFailureText(worker), connectionFailureText(main));
    expect(reconnectCannotHelp(worker), isTrue);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a host that goes quiet at sign-in: the same time-out', () async {
    Future<Object> tried(Future<void> Function(PlayedServer server) connect) async {
      final server = PlayedServer();
      unawaited(server
          .greet()
          .then((_) => server.next(SSH_Message_Userauth_Request.messageId))
          .then((_) {}, onError: (Object _) {}));
      return failureOf(connect(server));
    }

    final main = await tried((s) => onMain(s, password: 'not-a-real-one').connect());
    final worker = await tried((s) => onWorker(s, password: 'not-a-real-one').connect());
    expect(main, isA<SignInTimedOut>());
    sameFailure(worker, main);
  }, timeout: const Timeout(Duration(seconds: 60)));
  group('a server\'s questions (a 2FA code)', () {
    /// A host that asks [rounds] by keyboard-interactive and lets in the answer [code]; the
    /// shell is opened once it has.
    ({PlayedServer server, PlayedSignIn signIn, void Function() done}) asking(List<List<(String, bool)>> rounds,
        {String code = '482913'}) {
      final server = PlayedServer();
      var over = false;
      final signIn = PlayedSignIn(ways: const ['keyboard-interactive'], password: code, rounds: rounds);
      unawaited(server.greet().then((_) => signIn.play(server, over: () => over)).then((letIn) async {
        if (letIn) await PlayedSignIn.openShell(server);
      }, onError: (Object _) {}));
      return (server: server, signIn: signIn, done: () => over = true);
    }

    test('with no saved password: put to the person, and the session opens with their answer', () async {
      final (:server, :signIn, :done) = asking(const [
        [('Verification code: ', false)],
      ]);
      final asked = <ServerQuestion>[];
      final ssh = onWorker(server, ask: (question) async {
        asked.add(question);
        return ['482913'];
      });
      await ssh.connect().timeout(patience);
      done();
      expect(ssh.isConnected, isTrue);
      expect(asked, hasLength(1));
      expect(asked.single.prompts.single.text, 'Verification code:');
      expect(asked.single.prompts.single.echo, isFalse);
      expect(signIn.seen, ['questions', 'answers:482913']);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('with a saved password: the password goes to the password prompt only, the code is asked', () async {
      final (:server, :signIn, :done) = asking(const [
        [('Password: ', false)],
        [('Verification code: ', false)],
      ]);
      final asked = <String>[];
      final ssh = onWorker(server, password: 'demo-password', ask: (question) async {
        asked.addAll(question.prompts.map((p) => p.text));
        return ['482913'];
      });
      await ssh.connect().timeout(patience);
      done();
      expect(ssh.isConnected, isTrue);
      expect(asked, ['Verification code:'], reason: 'the password prompt is answered without asking');
      expect(signIn.seen, ['questions', 'answers:demo-password', 'answers:482913']);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('cancelled by the person: the sign-in ends as a cancel, as on the main isolate', () async {
      final (:server, signIn: _, :done) = asking(const [
        [('Verification code: ', false)],
      ]);
      final ssh = onWorker(server, ask: (_) async => null);
      final failure = await failureOf(ssh.connect());
      done();
      expect(failure, isA<SshPromptCancelled>());
    }, timeout: const Timeout(Duration(seconds: 60)));
  });
}
