import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/services/ssh_auth_prompts.dart';
import 'package:zestssh/services/worker/worker_transport.dart';

/// A worker's sign-in (a terminal's connection on its own isolate) has the
/// server's clock, as the main isolate's does, and its questions for the main
/// isolate stop it: the host key, the password and the server's questions can
/// each wait on a person. The worker passed them on unwrapped, so a person
/// reading a fingerprint ran out the server's 15 seconds and the connection
/// closed under the question. The worker's own SSH client is proven against a
/// real host only; these are the hooks it hands that client.
void main() {
  const limit = Duration(milliseconds: 80);
  const person = Duration(milliseconds: 300);

  WorkerTransportHooks hooks() => WorkerTransportHooks(
        verifyHostKey: (type, keyBlob) => Future.delayed(person, () => true),
        passwordRequest: () => Future.delayed(person, () => 'demo-password'),
        userInfoRequest: (name, prompts, [instruction = '']) => Future.delayed(person, () => ['123456']),
        log: (_) {},
        state: (_) {},
        stdout: (_) {},
        stderr: (_) {},
        exited: (_) {},
        error: (_) {},
        signInNotice: (_, _) async => false,
      );

  for (final (what, ask) in <(String, Future<Object?> Function(WorkerTransportHooks h))>[
    ('the host key', (h) => h.verifyHostKey('ssh-ed25519', Uint8List(32))),
    ('the password', (h) => h.passwordRequest()),
    ("the server's questions", (h) => h.userInfoRequest('', const [(promptText: 'Code: ', echo: false)])),
  ]) {
    test('$what, answered later than the server is given: the clock waits for it', () async {
      final deadline = AuthDeadline(limit);
      final signedIn = Completer<void>();
      final waiting = deadline.wait(signedIn.future);
      await ask(hooks().offTheClock(deadline));
      signedIn.complete();
      await expectLater(waiting, completes);
    });
  }

  test('without a question, a silent server still runs out the clock', () async {
    final deadline = AuthDeadline(limit);
    await expectLater(deadline.wait(Completer<void>().future), throwsA(isA<SignInTimedOut>()));
  });
}
