import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/services/wol_remote_command.dart';

/// Wake through's command (5.5) on a real OpenSSH server, run as the app runs
/// it (one exec, no terminal) by the account's own login shell: that it is
/// read as written, tries its programs in their order, passes over one that
/// fails, runs etherwake only as root, says when none is there, and that its
/// python3 program puts the right 102 bytes on the wire.
///
/// The server is the WSL test sshd on 127.0.0.1:2299 (as
/// test/services/command_line_ends_real_shell_test.dart); its own client key
/// logs in. Skips itself when the server is not running. Override the
/// location with ZESTSSH_TEST_SSHD_HOST / _PORT / _USER / _DIR.
void main() {
  final env = Platform.environment;
  final host = env['ZESTSSH_TEST_SSHD_HOST'] ?? '127.0.0.1';
  final port = int.tryParse(env['ZESTSSH_TEST_SSHD_PORT'] ?? '') ?? 2299;
  final user = env['ZESTSSH_TEST_SSHD_USER'] ?? env['USERNAME'] ?? env['USER'] ?? '';
  final dir = env['ZESTSSH_TEST_SSHD_DIR'] ?? '//wsl.localhost/Ubuntu/home/$user/zestssh-sshd-test';
  var up = false;
  SSHKeyPair? key;

  // The documentation range of MAC addresses (RFC 7042).
  const mac = '00:00:5E:00:53:01';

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

  Future<T> withClient<T>(Future<T> Function(SSHClient client) body) async {
    final client = SSHClient(await SSHSocket.connect(host, port), username: user, identities: [key!]);
    try {
      await client.authenticated;
      return await body(client);
    } finally {
      client.close();
      await client.done;
    }
  }

  /// Runs [line] as one exec and gives its exit status and what it printed.
  Future<({int? code, String out, String err})> run(SSHClient client, String line) async {
    final session = await client.execute(line);
    unawaited(session.stdin.close());
    final out = utf8.decodeStream(session.stdout);
    final err = utf8.decodeStream(session.stderr);
    await session.done.timeout(const Duration(seconds: 20));
    return (code: session.exitCode, out: await out, err: await err);
  }

  /// A folder of its own on the server holding [links] (programs of the
  /// server, linked) and [scripts] (name: body, made runnable); the PATH the
  /// command is run with is that folder alone.
  Future<String> folder(SSHClient client, {List<String> links = const [], Map<String, String> scripts = const {}}) async {
    final made = await run(client, 'mktemp -d');
    final d = made.out.trim();
    expect(d, startsWith('/'));
    final parts = <String>[
      for (final l in ['sh', 'id', ...links]) 'ln -s "\$(command -v $l)" $d/$l',
      for (final e in scripts.entries) ...[
        "printf '%s\\n' '#!/bin/sh' '${e.value.replaceAll('DIR', d)}' > $d/${e.key}",
        'chmod +x $d/${e.key}',
      ],
    ];
    final r = await run(client, parts.join(' && '));
    expect(r.code, 0, reason: r.err);
    return d;
  }

  Future<({int? code, String out, String err})> wake(SSHClient client, String d, {String address = '127.0.0.1', int p = 9}) {
    final built = WolRemoteCommand.build(macAddress: mac, address: address, port: p);
    return run(client, 'PATH=$d; export PATH; ${built.command!}');
  }

  Future<String> read(SSHClient client, String path) async => (await run(client, 'cat $path 2>/dev/null')).out;

  test('none of the programs there: it says so and ends with 3', () async {
    if (!up) return markTestSkipped('test sshd not running');
    await withClient((client) async {
      final d = await folder(client);
      final r = await wake(client, d);
      expect(r.code, WolRemoteCommand.noToolExit, reason: r.err);
      expect(WolRemoteCommand.endOf(exitCode: r.code, output: r.out).end, WolRemoteEnd.noTool);
    });
  });

  test('wakeonlan first, given the address, the port and the MAC address as written', () async {
    if (!up) return markTestSkipped('test sshd not running');
    await withClient((client) async {
      final d = await folder(client, scripts: {
        'wakeonlan': 'printf "%s\\n" "\$@" > DIR/wakeonlan.args',
        'python3': 'echo ran > DIR/python3.args',
      });
      final r = await wake(client, d, address: '192.0.2.255', p: 7);
      expect(r.code, 0, reason: r.err);
      final end = WolRemoteCommand.endOf(exitCode: r.code, output: r.out);
      expect(end.end, WolRemoteEnd.sent);
      expect(end.tool, 'wakeonlan');
      expect(await read(client, '$d/wakeonlan.args'), '-i\n192.0.2.255\n-p\n7\n$mac\n');
      expect(await read(client, '$d/python3.args'), isEmpty, reason: 'the first that sends ends it');
    });
  });

  test('a program that fails passes on to the next; all failing ends with 1', () async {
    if (!up) return markTestSkipped('test sshd not running');
    await withClient((client) async {
      var d = await folder(client, scripts: {
        'wakeonlan': 'exit 2',
        'python3': 'printf "%s\\n" "\$@" > DIR/python3.args',
      });
      var r = await wake(client, d);
      expect(r.code, 0, reason: r.err);
      expect(WolRemoteCommand.endOf(exitCode: r.code, output: r.out).tool, 'python3');
      final args = (await read(client, '$d/python3.args')).split('\n');
      expect(args.first, '-c');
      expect(args[1], contains('s.SO_BROADCAST,1'));

      d = await folder(client, scripts: {'wakeonlan': 'exit 2', 'python3': 'exit 1'});
      r = await wake(client, d);
      expect(r.code, 1);
      expect(WolRemoteCommand.endOf(exitCode: r.code, output: r.out).end, WolRemoteEnd.failed);
    });
  });

  test('etherwake is not run by an account that is not root, and nothing asks for a password', () async {
    if (!up) return markTestSkipped('test sshd not running');
    await withClient((client) async {
      final uid = (await run(client, 'id -u')).out.trim();
      if (uid == '0') return markTestSkipped('the test account is root');
      final d = await folder(client, scripts: {'etherwake': 'echo ran > DIR/etherwake.args', 'sudo': 'echo ran > DIR/sudo.args'});
      final r = await wake(client, d);
      expect(await read(client, '$d/etherwake.args'), isEmpty);
      expect(await read(client, '$d/sudo.args'), isEmpty);
      expect(WolRemoteCommand.endOf(exitCode: r.code, output: r.out).end, WolRemoteEnd.noTool);
    });
  });

  test('the real python3 puts the magic packet on the wire: six 0xFF, then the MAC address sixteen times', () async {
    if (!up) return markTestSkipped('test sshd not running');
    await withClient((client) async {
      if ((await run(client, 'command -v python3')).code != 0) return markTestSkipped('no python3 on the test host');
      const listenPort = 40909;
      // A listener on the server's own loopback, started first.
      final listener = await client.execute('python3 -c "import socket;s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);'
          "s.bind(('127.0.0.1',$listenPort));s.settimeout(10);print(s.recv(512).hex())\"");
      final heard = utf8.decodeStream(listener.stdout);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      final d = await folder(client, links: ['python3']);
      final r = await wake(client, d, p: listenPort);
      expect(r.code, 0, reason: r.err);
      expect(WolRemoteCommand.endOf(exitCode: r.code, output: r.out).tool, 'python3');
      await listener.done.timeout(const Duration(seconds: 15));
      expect((await heard).trim(), 'ff' * 6 + '00005e005301' * 16);
    });
  });
}
