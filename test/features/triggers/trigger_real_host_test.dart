import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/database/database.dart' show TerminalTrigger;
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/triggers/trigger_act_target.dart';
import 'package:zestssh/features/triggers/trigger_action.dart';
import 'package:zestssh/features/triggers/trigger_actor.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart';
import 'package:zestssh/features/triggers/trigger_runtime.dart';
import 'package:zestssh/services/ssh_service.dart';

/// Triggers that act (5.0) against a REAL OpenSSH server's shell (the WSL
/// test sshd on 127.0.0.1:2299; the test skips itself when it is not running;
/// ZESTSSH_TEST_SSHD_HOST / _PORT / _USER / _DIR say where it is):
/// - a pager's "--More--" (no line end, waiting for a key) is answered with a
///   space, once a page, until the pages end;
/// - a host that prints back what is typed (`cat`) cannot loop with the reply:
///   the trigger stops at its cap.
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

  /// A shell on the test host, the runtime with [rule], and what the host printed.
  Future<({SshService ssh, _Target target, StringBuffer printed})> open(TerminalTrigger rule) async {
    final ssh = SshService(
      host: host,
      port: port,
      username: user,
      keyPairs: [key!],
      onHostKeyVerify: (_, _, _) async => true,
    );
    final target = _Target(ssh);
    final container = ProviderContainer(overrides: [triggerActTargetProvider.overrideWithValue(target)]);
    addTearDown(container.dispose);
    final runtime = container.read(Provider((ref) => TriggerRuntime.forTesting(ref)));
    runtime.debugSetRules([rule]);
    final printed = StringBuffer();
    final sub = ssh.stdout.listen((data) {
      final text = utf8.decode(data, allowMalformed: true);
      printed.write(text);
      runtime.processOutput('s1', 'h1', text);
    });
    addTearDown(sub.cancel);
    await ssh.connect();
    addTearDown(ssh.disconnect);
    return (ssh: ssh, target: target, printed: printed);
  }

  Future<void> until(bool Function() done, Duration within) async {
    final end = DateTime.now().add(within);
    while (!done() && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  TerminalTrigger rule(String pattern, TriggerAct act) => TerminalTrigger(
        id: 't1',
        name: 'Pager',
        pattern: pattern,
        caseSensitive: false,
        notify: false,
        highlight: false,
        playSound: false,
        enabled: true,
        sortOrder: 0,
        createdAt: DateTime(2026, 11, 24),
        triggerAction: act.encode(),
      );

  void type(SshService ssh, String text) => ssh.write(Uint8List.fromList(utf8.encode(text)));

  test('a pager waiting at "--More--" is answered with a space a page, until its pages end', () async {
    if (!up) return markTestSkipped('no test sshd at $host:$port');
    final (:ssh, :target, :printed) =
        await open(rule('--More--', const TriggerAct(action: ZestAction.text(' '), cooldownMs: 200)));
    await until(() => RegExp(r'[$#>] ?$').hasMatch(printed.toString().trimRight()), const Duration(seconds: 20));
    // Three pages, each waiting for one key at a prompt with no line end. The
    // command itself never shows the prompt's text: its echo would match.
    type(ssh, r"for i in 1 2 3; do printf 'page %s\n--%s-- ' $i More; read -rsn1 k; printf '\n'; done; echo zest-paged-$((6*7))" '\r');
    await until(() => printed.toString().contains('zest-paged-42'), const Duration(seconds: 30));
    expect(printed.toString(), contains('zest-paged-42'), reason: 'printed: $printed');
    expect(target.typed, [' ', ' ', ' '], reason: 'one space a page');
    type(ssh, 'exit\r');
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('a host that prints back what is typed cannot loop with the reply: it stops at the cap', () async {
    if (!up) return markTestSkipped('no test sshd at $host:$port');
    final (:ssh, :target, :printed) = await open(rule(
        'zest-ping', const TriggerAct(action: ZestAction.text('zest-ping', enter: true), cooldownMs: 200, perMinute: 5)));
    await until(() => RegExp(r'[$#>] ?$').hasMatch(printed.toString().trimRight()), const Duration(seconds: 20));
    // cat prints every line typed back (and the terminal echoes it too).
    type(ssh, 'cat\r');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    type(ssh, 'zest-ping\r');
    await until(() => target.typed.length >= 5, const Duration(seconds: 20));
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(target.typed, List.filled(5, 'zest-ping\r'), reason: 'its cap, and nothing after');
    expect(target.said, [TriggerActStop.capped]);
    type(ssh, '\x04exit\r');
  }, timeout: const Timeout(Duration(seconds: 90)));
}

/// Types into the real shell, as the app's target types into a session.
class _Target implements TriggerActTarget {
  _Target(this._ssh);

  final SshService _ssh;
  final typed = <String>[];
  final said = <TriggerActStop>[];

  @override
  bool get locked => false;

  @override
  Future<String> agreement(CompiledTrigger trigger) async => trigger.actFingerprint!;

  @override
  bool agreed(CompiledTrigger trigger, String agreement) => true;

  @override
  Future<void> agree(CompiledTrigger trigger, String agreement) async {}

  @override
  Future<bool> ask(CompiledTrigger trigger) async => true;

  @override
  Future<TriggerActOutcome> run(
    CompiledTrigger trigger,
    ZestAction action, {
    required String sessionId,
    required String agreement,
    bool Function()? stillThere,
  }) async {
    final text = action.enter ? '${action.text}\r' : action.text;
    typed.add(text);
    _ssh.write(Uint8List.fromList(utf8.encode(text)));
    return TriggerActOutcome.done;
  }

  @override
  void note(CompiledTrigger trigger, {required String? connectionId, required TriggerActOutcome outcome, required bool asked}) {}

  @override
  void say(CompiledTrigger trigger, TriggerActStop why) => said.add(why);
}
