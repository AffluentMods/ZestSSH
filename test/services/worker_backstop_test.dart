import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/services/worker/worker_protocol.dart';
import 'package:zestssh/services/worker/worker_ssh_service.dart';

/// A terminal's connection on a worker isolate has a backstop on the main
/// isolate for a worker that never reports. A host key put to the person
/// stops it, as it stops the worker's own clock: a person reading a
/// fingerprint for longer than the backstop timed the connection out under
/// the question. Without a question it still runs out. The connection
/// timeout of Settings crosses to the worker with the rest of what it dials.
void main() {
  const backstop = Duration(milliseconds: 100);
  const person = Duration(milliseconds: 400);

  WorkerSshService service() => WorkerSshService(
        params: const ConnectParams(host: '10.50.0.5', port: 22, username: 'demo'),
        keyPems: const [],
        passphrase: null,
        password: null,
        forwardAgent: false,
        onHostKeyVerify: (_, _, _) => Future.delayed(person, () => true),
        fallbackFactory: () => throw StateError('no fallback here'),
      );

  test('a host key answered later than the backstop: the connection waits for it', () async {
    final worker = service();
    final connecting = worker.debugAwaitConnect(backstop);
    worker.debugHandle(WorkerHostKeyRequest(1, 'ssh-ed25519', Uint8List(32)));
    await Future<void>.delayed(person + const Duration(milliseconds: 50));
    worker.debugHandle(const WorkerConnectionState(true));
    await expectLater(connecting, completes);
  });

  test('once the host key is answered, the backstop runs again in full', () async {
    final worker = service();
    final connecting = worker.debugAwaitConnect(backstop);
    worker.debugHandle(WorkerHostKeyRequest(1, 'ssh-ed25519', Uint8List(32)));
    await expectLater(connecting, throwsA(isA<WorkerConnectionException>()));
  });

  test('without a question, a worker that never reports runs out the backstop', () async {
    final worker = service();
    await expectLater(worker.debugAwaitConnect(backstop), throwsA(isA<WorkerConnectionException>()));
  });

  test('the connection timeout crosses to the worker', () {
    const params = ConnectParams(host: '10.50.0.5', port: 22, username: 'demo', connectTimeoutSeconds: 40);
    expect(ConnectParams.fromWire(params.toWire()).connectTimeoutSeconds, 40);
  });
}
