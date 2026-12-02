import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/features/session_logs/host_log_setting.dart';
import 'package:zestssh/services/session_log_service.dart';
import 'package:zestssh/services/ssh_service.dart';

/// Session logs per host (5.0) against a REAL OpenSSH server's shell (the WSL
/// test sshd on 127.0.0.1:2299; the test skips itself when it is not running;
/// ZESTSSH_TEST_SSHD_HOST / _PORT / _USER / _DIR say where it is): a plain and
/// a raw log of the same output, fed as the session feeds them, and a
/// password typed at a prompt that does not echo it in neither.
void main() {
  final env = Platform.environment;
  final host = env['ZESTSSH_TEST_SSHD_HOST'] ?? '127.0.0.1';
  final port = int.tryParse(env['ZESTSSH_TEST_SSHD_PORT'] ?? '') ?? 2299;
  final user = env['ZESTSSH_TEST_SSHD_USER'] ?? env['USERNAME'] ?? env['USER'] ?? '';
  final dir = env['ZESTSSH_TEST_SSHD_DIR'] ?? '//wsl.localhost/Ubuntu/home/$user/zestssh-sshd-test';
  late bool up;
  SSHKeyPair? key;
  late Directory tmp;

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

  setUp(() => tmp = Directory.systemTemp.createTempSync('zestssh_real_log_'));
  tearDown(() async {
    await SessionLogService.endAll();
    SessionLogService.forget('real-plain');
    SessionLogService.forget('real-raw');
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('a real session writes a plain and a raw log; a password typed without echo is in neither', () async {
    if (!up) return markTestSkipped('no test sshd at $host:$port');
    final ssh = SshService(
      host: host,
      port: port,
      username: user,
      keyPairs: [key!],
      onHostKeyVerify: (_, _, _) async => true,
    );
    final values = LogNameValues(host: host, label: 'test sshd', user: user, session: 'test sshd');
    Future<String> open(String id, {required bool raw}) async => (await SessionLogService.start(id,
        label: 'test sshd',
        target: '$user@$host:$port',
        directory: tmp.path,
        timestamps: false,
        options: SessionLogOptions(
          template: raw ? '{label}_{user}_raw' : '{label}_{user}',
          values: values,
          raw: raw,
          onConnect: 'connected to {host} as {user}',
          onDisconnect: 'bye from {label}',
        )))!;
    final plain = await open('real-plain', raw: false);
    final raw = await open('real-raw', raw: true);

    final printed = StringBuffer();
    final done = Completer<void>();
    final sub = ssh.stdout.listen((data) {
      for (final id in ['real-plain', 'real-raw']) {
        SessionLogService.appendBytes(id, data);
        SessionLogService.append(id, utf8.decode(data, allowMalformed: true));
      }
      printed.write(utf8.decode(data, allowMalformed: true));
      if (printed.toString().contains('zest-log-2-done') && !done.isCompleted) done.complete();
    });
    addTearDown(sub.cancel);
    await ssh.connect();
    addTearDown(ssh.disconnect);
    void type(String text) => ssh.write(Uint8List.fromList(utf8.encode(text)));

    type("printf '\\033[31mzest-red\\033[0m\\n'; read -s -p 'Secret: ' pw; echo; echo zest-got-\${#pw}\r");
    await Future<void>.delayed(const Duration(seconds: 2));
    type('hunter2-not-logged\r');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    // What is checked is what the shell prints, never the echo of what was
    // typed (the arithmetic is done by the shell).
    type(r'echo zest-log-$((40+2)); echo zest-log-$((1+1))-done' '\r');
    await done.future.timeout(const Duration(seconds: 30));
    await SessionLogService.end('real-plain');
    await SessionLogService.end('real-raw');

    expect(p.basename(plain), 'test sshd_${LogFileName.safePart(user)}.log');
    final plainText = File(plain).readAsStringSync();
    final rawText = utf8.decode(File(raw).readAsBytesSync(), allowMalformed: true);
    for (final text in [plainText, rawText]) {
      expect(text, contains('connected to $host as $user'));
      expect(text, contains('zest-red'));
      expect(text, contains('Secret: '));
      expect(text, contains('zest-got-18'));
      expect(text, contains('zest-log-42'));
      expect(text, contains('bye from test sshd'));
      expect(text, isNot(contains('hunter2-not-logged')), reason: 'typed at a prompt that does not echo it');
    }
    expect(plainText, isNot(contains('\x1b[31m')));
    expect(rawText, contains('\x1b[31mzest-red\x1b[0m'));
  }, timeout: const Timeout(Duration(seconds: 90)));
}
