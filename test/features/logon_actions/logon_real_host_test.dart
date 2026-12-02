import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/features/logon_actions/logon_actions.dart';
import 'package:zestssh/features/logon_actions/logon_run.dart';
import 'package:zestssh/services/ssh_service.dart';

/// Logon actions (5.0) against a REAL OpenSSH server's shell (the WSL test
/// sshd on 127.0.0.1:2299; the test skips itself when it is not running;
/// ZESTSSH_TEST_SSHD_HOST / _PORT / _USER / _DIR say where it is): the steps
/// wait for the shell's real prompt and for what a command prints, which only
/// the host can print (the command typed reads otherwise), across however
/// many pieces the server sends.
void main() {
  final env = Platform.environment;
  final host = env['ZESTSSH_TEST_SSHD_HOST'] ?? '127.0.0.1';
  final port = int.tryParse(env['ZESTSSH_TEST_SSHD_PORT'] ?? '') ?? 2299;
  final user = env['ZESTSSH_TEST_SSHD_USER'] ?? env['USERNAME'] ?? env['USER'] ?? '';
  final dir = env['ZESTSSH_TEST_SSHD_DIR'] ?? '//wsl.localhost/Ubuntu/home/$user/zestssh-sshd-test';
  late bool up;
  SSHKeyPair? key;

  setUpAll(() async {
    try {
      final s = await Socket.connect(host, port, timeout: const Duration(seconds: 2));
      s.destroy();
      final file = File('$dir/client_ed25519');
      up = file.existsSync();
      if (up) key = SSHKeyPair.fromPem(file.readAsStringSync()).single;
    } catch (_) {
      up = false;
    }
  });

  test('the steps wait for the real prompt and for what a command prints, then type', () async {
    if (!up) return markTestSkipped('no test sshd at $host:$port');
    final ssh = SshService(
      host: host,
      port: port,
      username: user,
      keyPairs: [key!],
      onHostKeyVerify: (_, _, _) async => true,
    );
    final printed = StringBuffer();
    final views = <LogonRunView>[];
    final target = _Shell(ssh);
    final run = LogonRun(
      actions: const LogonActions(steps: [
        LogonStep.wait(r'[$#>] ?$', regex: true, timeoutSeconds: 20),
        LogonStep.send(r'echo zest-logon-$((6*7))'),
        LogonStep.wait('zest-logon-42', timeoutSeconds: 20),
        LogonStep.send('exit'),
      ]),
      target: target,
      onView: views.add,
    );
    final sub = ssh.stdout.listen((data) {
      final text = utf8.decode(data, allowMalformed: true);
      printed.write(text);
      run.output(text);
    });
    addTearDown(sub.cancel);
    // (Listened to first: the prompt may come at once.)
    await ssh.connect();
    addTearDown(ssh.disconnect);
    run.start();
    final end = await run.finished.timeout(const Duration(seconds: 45));
    expect(end.phase, LogonRunPhase.done, reason: 'printed: $printed');
    expect(target.typed, [r'echo zest-logon-$((6*7))', '\r', 'exit', '\r']);
    expect(views.where((v) => v.phase == LogonRunPhase.waiting), isNotEmpty);
  }, timeout: const Timeout(Duration(seconds: 90)));
}

/// The SSH shell as a run types into it.
class _Shell implements LogonTarget {
  _Shell(this._ssh);

  final SshService _ssh;
  final typed = <String>[];

  @override
  bool get locked => false;

  @override
  bool get recording => false;

  @override
  String screenLine() => '';

  void _write(String text) {
    typed.add(text);
    _ssh.write(Uint8List.fromList(utf8.encode(text)));
  }

  @override
  bool typeText(String text) {
    _write(text);
    return true;
  }

  @override
  bool pressEnter() {
    _write('\r');
    return true;
  }

  @override
  Future<LogonPasswordTyped> typePassword(String name, {required bool enter, required bool Function() stillGoing}) async => LogonPasswordTyped.refused;
}
