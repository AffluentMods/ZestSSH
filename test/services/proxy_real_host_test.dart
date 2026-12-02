import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/services/proxy_dialer.dart';
import 'package:zestssh/services/ssh_service.dart';

/// A session through an HTTP CONNECT and a SOCKS5 proxy (5.0) to a REAL
/// OpenSSH server (the WSL test sshd on 127.0.0.1:2299; the tests skip
/// themselves when it is not running; ZESTSSH_TEST_SSHD_HOST / _PORT / _USER /
/// _DIR say where it is). The proxies are small ones in this test, which pass
/// the bytes on to the server once the way is asked for.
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

  /// Passes [client]'s bytes after [skip] to [host]:[port], with [answer]
  /// sent first, and the server's back.
  Future<void> pipe(Socket client, Stream<List<int>> input, List<int> rest, List<int> answer, String toHost, int toPort) async {
    final server = await Socket.connect(toHost, toPort);
    client.add(answer);
    if (rest.isNotEmpty) server.add(rest);
    input.listen(server.add, onDone: server.destroy, onError: (_) => server.destroy());
    server.listen(client.add, onDone: client.destroy, onError: (_) => client.destroy());
  }

  /// A proxy of [kind] on this machine; [asked] gets what each connection asked for.
  Future<ServerSocket> proxy(String kind, List<String> asked) async {
    final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    listener.listen((client) {
      final got = <int>[];
      final input = client.asBroadcastStream();
      late StreamSubscription<List<int>> sub;
      var done = false;
      sub = input.listen((data) async {
        if (done) return;
        got.addAll(data);
        if (kind == 'http') {
          final text = latin1.decode(got);
          final end = text.indexOf('\r\n\r\n');
          if (end < 0) return;
          done = true;
          await sub.cancel();
          asked.add(text.split('\r\n').first);
          final target = text.split('\r\n').first.split(' ')[1];
          final at = target.lastIndexOf(':');
          await pipe(client, input, got.sublist(end + 4), utf8.encode('HTTP/1.1 200 OK\r\n\r\n'),
              target.substring(0, at), int.parse(target.substring(at + 1)));
        } else {
          // Greeting, then the request (no sign-in).
          if (got.length < 3) return;
          if (got.length == 3 && got[0] == 5) {
            client.add([5, 0]);
            return;
          }
          if (got.length < 3 + 5) return;
          final req = got.sublist(3);
          final len = req[3] == 3 ? 1 + req[4] : (req[3] == 1 ? 4 : 16);
          if (req.length < 4 + len + 2) return;
          done = true;
          await sub.cancel();
          final name = req[3] == 3 ? utf8.decode(req.sublist(5, 5 + req[4])) : InternetAddress.fromRawAddress(Uint8List.fromList(req.sublist(4, 4 + len))).address;
          final p = (req[4 + len] << 8) | req[4 + len + 1];
          asked.add('$name:$p');
          await pipe(client, input, req.sublist(4 + len + 2), [5, 0, 0, 1, 127, 0, 0, 1, 0, 0], name, p);
        }
      });
    });
    return listener;
  }

  for (final kind in ['http', 'socks5']) {
    test('a session signs in through a $kind proxy, and its address is not taken for the server\'s', () async {
      if (!up) return markTestSkipped('no test sshd at $host:$port');
      final asked = <String>[];
      final listener = await proxy(kind, asked);
      addTearDown(listener.close);
      final route = kind == 'http'
          ? HttpProxyRoute('127.0.0.1', listener.port)
          : Socks5ProxyRoute('127.0.0.1', listener.port);
      final ssh = SshService(
        host: host,
        port: port,
        username: user,
        keyPairs: [key!],
        proxy: route,
        onHostKeyVerify: (_, _, _) async => true,
      );
      await ssh.connect();
      expect(ssh.isConnected, isTrue);
      expect(asked.single, kind == 'http' ? 'CONNECT $host:$port HTTP/1.1' : '$host:$port');
      expect(ssh.peerAddress, isNull, reason: "the proxy's address is no address of the server (Mosh's UDP goes there)");
      await ssh.disconnect();
    }, timeout: const Timeout(Duration(seconds: 60)));
  }
}
