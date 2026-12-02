import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/services/proxy_dialer.dart';

/// A proxy on this machine that answers each connection with [answer]: it
/// is given what the client sent so far and the socket, and returns once
/// the way is open (or never, or closes).
class FakeProxy {
  FakeProxy._(this._server);

  final ServerSocket _server;
  final received = <List<int>>[];

  int get port => _server.port;

  static Future<FakeProxy> start(Future<void> Function(Stream<List<int>> input, Socket socket, List<int> all) answer) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final proxy = FakeProxy._(server);
    server.listen((socket) {
      // A write after the client has gone fails here (Broken pipe on Linux and macOS): the test is
      // about what the client sends and reads, not about this proxy's writes.
      socket.done.then<void>((_) {}, onError: (Object _) {});
      final all = <int>[];
      proxy.received.add(all);
      final input = socket.map((d) {
        all.addAll(d);
        return d;
      }).asBroadcastStream();
      unawaited(answer(input, socket, all).catchError((_) {}));
    });
    return proxy;
  }

  Future<void> stop() => _server.close();
}

/// Reads from [input] until [all] holds [ends] (or [count] bytes).
Future<void> waitFor(Stream<List<int>> input, List<int> all, {String? ends, int? count}) async {
  bool done() => ends != null ? latin1.decode(all).contains(ends) : all.length >= count!;
  if (done()) return;
  await for (final _ in input) {
    if (done()) return;
  }
}

/// After the way is open: the host's version line at once (in the same
/// write as the proxy's answer, where [withAnswer]), then an echo.
void beHost(Stream<List<int>> input, Socket socket, List<int> answer, {bool withAnswer = true}) {
  final banner = utf8.encode('SSH-2.0-FakeHost\r\n');
  socket.add(withAnswer ? [...answer, ...banner] : answer);
  if (!withAnswer) socket.add(banner);
  input.listen((d) => socket.add(d), onDone: () => socket.destroy(), onError: (_) {});
}

Future<String> firstLine(Stream<Uint8List> stream) async {
  final got = <int>[];
  await for (final d in stream) {
    got.addAll(d);
    final s = latin1.decode(got);
    if (s.contains('\r\n')) return s.substring(0, s.indexOf('\r\n'));
  }
  return latin1.decode(got);
}

Future<ProxyFailure> failureOf(Future<Object?> f) async {
  try {
    await f;
  } on ProxyFailure catch (e) {
    return e;
  }
  fail('no ProxyFailure');
}

void main() {
  const timeout = Duration(seconds: 5);

  group('HTTP CONNECT', () {
    test('opens the way, and what came with the answer is read first', () async {
      String? request;
      final proxy = await FakeProxy.start((input, socket, all) async {
        await waitFor(input, all, ends: '\r\n\r\n');
        request = latin1.decode(all);
        beHost(input, socket, utf8.encode('HTTP/1.1 200 Connection established\r\nVia: fake\r\n\r\n'));
      });
      addTearDown(proxy.stop);
      final socket = await dialThroughProxy(HttpProxyRoute('127.0.0.1', proxy.port), 'db.example.internal', 2222, timeout);
      final lines = socket.stream.asBroadcastStream();
      expect(await firstLine(lines), 'SSH-2.0-FakeHost');
      expect(request, startsWith('CONNECT db.example.internal:2222 HTTP/1.1\r\n'));
      expect(request, contains('Host: db.example.internal:2222\r\n'));
      expect(request, isNot(contains('Proxy-Authorization')));
      // An echo through it.
      socket.sink.add(utf8.encode('ping\r\n'));
      expect(await firstLine(lines), 'ping');
      socket.destroy();
    });

    test('an IPv6 address goes in brackets', () async {
      String? request;
      final proxy = await FakeProxy.start((input, socket, all) async {
        await waitFor(input, all, ends: '\r\n\r\n');
        request = latin1.decode(all);
        beHost(input, socket, utf8.encode('HTTP/1.0 200 OK\r\n\r\n'), withAnswer: false);
      });
      addTearDown(proxy.stop);
      final socket = await dialThroughProxy(HttpProxyRoute('127.0.0.1', proxy.port), '2001:db8::10', 22, timeout);
      expect(await firstLine(socket.stream), 'SSH-2.0-FakeHost');
      expect(request, startsWith('CONNECT [2001:db8::10]:22 HTTP/1.1\r\n'));
    });

    test('a sign-in goes as Basic', () async {
      String? request;
      final proxy = await FakeProxy.start((input, socket, all) async {
        await waitFor(input, all, ends: '\r\n\r\n');
        request = latin1.decode(all);
        beHost(input, socket, utf8.encode('HTTP/1.1 200 OK\r\n\r\n'));
      });
      addTearDown(proxy.stop);
      final socket = await dialThroughProxy(
          HttpProxyRoute('127.0.0.1', proxy.port, username: 'alice', password: 'pässword'), 'h', 22, timeout);
      expect(await firstLine(socket.stream), 'SSH-2.0-FakeHost');
      expect(request, contains('Proxy-Authorization: Basic ${base64.encode(utf8.encode('alice:pässword'))}\r\n'));
    });

    test('a host address with a line break is never written into the request', () async {
      final proxy = await FakeProxy.start((input, socket, all) async {
        await waitFor(input, all, ends: '\r\n\r\n');
        socket.add(latin1.encode('HTTP/1.1 200 OK\r\n\r\n'));
      });
      addTearDown(proxy.stop);
      final e = await failureOf(
          dialThroughProxy(HttpProxyRoute('127.0.0.1', proxy.port), 'h\r\nX-Injected: 1', 22, timeout));
      expect(e.kind, ProxyFailureKind.refused);
      expect(proxy.received.expand((r) => r), isEmpty, reason: 'nothing is sent to the proxy');
    });

    Future<FakeProxy> answering(String head, {bool close = true}) => FakeProxy.start((input, socket, all) async {
          await waitFor(input, all, ends: '\r\n\r\n');
          socket.add(latin1.encode(head));
          if (close) await socket.close();
        });

    test('407 with no sign-in: a sign-in is needed', () async {
      final proxy = await answering('HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm="x"\r\n\r\n');
      addTearDown(proxy.stop);
      final e = await failureOf(dialThroughProxy(HttpProxyRoute('127.0.0.1', proxy.port), 'h', 22, timeout));
      expect(e.kind, ProxyFailureKind.signInNeeded);
      expect(e.httpStatus, 407);
      expect(e.signInHeldBack, isFalse);
    });

    test('407 where the sign-in was held back says so', () async {
      final proxy = await answering('HTTP/1.1 407 Proxy Authentication Required\r\n\r\n');
      addTearDown(proxy.stop);
      final e = await failureOf(
          dialThroughProxy(HttpProxyRoute('127.0.0.1', proxy.port, signInHeldBack: true), 'h', 22, timeout));
      expect(e.kind, ProxyFailureKind.signInNeeded);
      expect(e.signInHeldBack, isTrue);
    });

    test('407 after a sign-in: refused', () async {
      final proxy = await answering('HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic\r\n\r\n');
      addTearDown(proxy.stop);
      final e = await failureOf(
          dialThroughProxy(HttpProxyRoute('127.0.0.1', proxy.port, username: 'a', password: 'b'), 'h', 22, timeout));
      expect(e.kind, ProxyFailureKind.signInRefused);
    });

    test('407 asking for NTLM only: a kind of sign-in the app does not give', () async {
      final proxy = await answering('HTTP/1.1 407 Nope\r\nProxy-Authenticate: NTLM\r\nProxy-Authenticate: Negotiate\r\n\r\n');
      addTearDown(proxy.stop);
      final e = await failureOf(dialThroughProxy(HttpProxyRoute('127.0.0.1', proxy.port), 'h', 22, timeout));
      expect(e.kind, ProxyFailureKind.signInKindUnknown);
      expect(e.detail, 'NTLM, Negotiate');
    });

    test('403: refused, with the status and its reason', () async {
      final proxy = await answering('HTTP/1.1 403 Forbidden by policy\r\n\r\n');
      addTearDown(proxy.stop);
      final e = await failureOf(dialThroughProxy(HttpProxyRoute('127.0.0.1', proxy.port), 'h', 22, timeout));
      expect(e.kind, ProxyFailureKind.refused);
      expect(e.httpStatus, 403);
      expect(e.detail, 'Forbidden by policy');
      expect(e.http, isTrue);
    });

    test('a reason with control characters is shown without them', () async {
      final proxy = await answering('HTTP/1.1 502 Bad\x1b[31m Gateway\r\n\r\n');
      addTearDown(proxy.stop);
      final e = await failureOf(dialThroughProxy(HttpProxyRoute('127.0.0.1', proxy.port), 'h', 22, timeout));
      expect(e.detail, 'Bad[31m Gateway');
    });

    test('closed before it answered: not a proxy', () async {
      final proxy = await FakeProxy.start((input, socket, all) async {
        await waitFor(input, all, ends: '\r\n\r\n');
        await socket.close();
      });
      addTearDown(proxy.stop);
      final e = await failureOf(dialThroughProxy(HttpProxyRoute('127.0.0.1', proxy.port), 'h', 22, timeout));
      expect(e.kind, ProxyFailureKind.notAProxy);
    });

    test('an SSH server at the proxy port: not a proxy', () async {
      final proxy = await answering('SSH-2.0-OpenSSH_9.6\r\nProtocol mismatch.\r\n\r\n');
      addTearDown(proxy.stop);
      final e = await failureOf(dialThroughProxy(HttpProxyRoute('127.0.0.1', proxy.port), 'h', 22, timeout));
      expect(e.kind, ProxyFailureKind.notAProxy);
    });

    test('an answer that never ends: not a proxy, read no further than 16 KB', () async {
      final proxy = await FakeProxy.start((input, socket, all) async {
        await waitFor(input, all, ends: '\r\n\r\n');
        socket.add(latin1.encode('HTTP/1.1 200 OK\r\n'));
        socket.add(List.filled(20000, 0x41));
      });
      addTearDown(proxy.stop);
      final e = await failureOf(dialThroughProxy(HttpProxyRoute('127.0.0.1', proxy.port), 'h', 22, timeout));
      expect(e.kind, ProxyFailureKind.notAProxy);
    });

    test('no answer in time', () async {
      final proxy = await FakeProxy.start((input, socket, all) async {});
      addTearDown(proxy.stop);
      final watch = Stopwatch()..start();
      final e = await failureOf(
          dialThroughProxy(HttpProxyRoute('127.0.0.1', proxy.port), 'h', 22, const Duration(milliseconds: 400)));
      expect(e.kind, ProxyFailureKind.noAnswer);
      expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
    });

    test('nothing at the proxy address: unreachable', () async {
      final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = free.port;
      await free.close();
      final e = await failureOf(dialThroughProxy(HttpProxyRoute('127.0.0.1', port), 'h', 22, timeout));
      expect(e.kind, ProxyFailureKind.unreachable);
      expect(e.proxyPort, port);
    });
  });

  group('SOCKS5', () {
    /// A SOCKS5 proxy: greeting, an optional sign-in, then [reply].
    Future<FakeProxy> socks({
      bool wantSignIn = false,
      int signInStatus = 0,
      List<int> reply = const [5, 0, 0, 1, 127, 0, 0, 1, 0, 22],
      void Function(List<int> greeting, List<int>? signIn, List<int> request)? saw,
      int? method,
    }) =>
        FakeProxy.start((input, socket, all) async {
          await waitFor(input, all, count: 2);
          await waitFor(input, all, count: 2 + all[1]);
          final greeting = all.sublist(0, 2 + all[1]);
          final chosen = method ?? (wantSignIn ? (greeting.sublist(2).contains(2) ? 2 : 0xff) : 0);
          socket.add([5, chosen]);
          if (chosen == 0xff) {
            await socket.close();
            return;
          }
          var at = greeting.length;
          List<int>? signIn;
          if (chosen == 2) {
            await waitFor(input, all, count: at + 2);
            final ulen = all[at + 1];
            await waitFor(input, all, count: at + 2 + ulen + 1);
            final plen = all[at + 2 + ulen];
            await waitFor(input, all, count: at + 3 + ulen + plen);
            signIn = all.sublist(at, at + 3 + ulen + plen);
            at += signIn.length;
            socket.add([1, signInStatus]);
            if (signInStatus != 0) {
              await socket.close();
              return;
            }
          }
          await waitFor(input, all, count: at + 5);
          final atyp = all[at + 3];
          final len = atyp == 1 ? 4 : atyp == 4 ? 16 : 1 + all[at + 4];
          await waitFor(input, all, count: at + 4 + len + 2);
          final request = all.sublist(at, at + 4 + len + 2);
          saw?.call(greeting, signIn, request);
          if (reply[1] != 0) {
            socket.add(reply);
            await socket.close();
            return;
          }
          beHost(input, socket, reply);
        });

    test('a host name goes to the proxy to resolve (domain ATYP), with no sign-in', () async {
      late List<int> greeting, request;
      final proxy = await socks(saw: (g, _, r) {
        greeting = g;
        request = r;
      });
      addTearDown(proxy.stop);
      final socket = await dialThroughProxy(Socks5ProxyRoute('127.0.0.1', proxy.port), 'db.example.internal', 2222, timeout);
      expect(await firstLine(socket.stream), 'SSH-2.0-FakeHost');
      expect(greeting, [5, 1, 0]);
      final name = utf8.encode('db.example.internal');
      expect(request, [5, 1, 0, 3, name.length, ...name, 2222 >> 8, 2222 & 0xff]);
    });

    test('an IPv4 address goes as one', () async {
      late List<int> request;
      final proxy = await socks(saw: (_, _, r) => request = r);
      addTearDown(proxy.stop);
      final socket = await dialThroughProxy(Socks5ProxyRoute('127.0.0.1', proxy.port), '192.0.2.7', 22, timeout);
      expect(await firstLine(socket.stream), 'SSH-2.0-FakeHost');
      expect(request, [5, 1, 0, 1, 192, 0, 2, 7, 0, 22]);
    });

    test('an IPv6 address goes as one', () async {
      late List<int> request;
      final proxy = await socks(saw: (_, _, r) => request = r);
      addTearDown(proxy.stop);
      final socket = await dialThroughProxy(Socks5ProxyRoute('127.0.0.1', proxy.port), '2001:db8::1', 22, timeout);
      expect(await firstLine(socket.stream), 'SSH-2.0-FakeHost');
      expect(request.sublist(0, 4), [5, 1, 0, 4]);
      expect(request.length, 4 + 16 + 2);
    });

    test('a sign-in (RFC 1929)', () async {
      late List<int> greeting;
      List<int>? signIn;
      final proxy = await socks(wantSignIn: true, saw: (g, s, _) {
        greeting = g;
        signIn = s;
      });
      addTearDown(proxy.stop);
      final socket = await dialThroughProxy(
          Socks5ProxyRoute('127.0.0.1', proxy.port, username: 'alice', password: 'hunter2'), 'h', 22, timeout);
      expect(await firstLine(socket.stream), 'SSH-2.0-FakeHost');
      expect(greeting, [5, 2, 0, 2]);
      expect(signIn, [1, 5, ...utf8.encode('alice'), 7, ...utf8.encode('hunter2')]);
    });

    test('a sign-in refused', () async {
      final proxy = await socks(wantSignIn: true, signInStatus: 1);
      addTearDown(proxy.stop);
      final e = await failureOf(dialThroughProxy(
          Socks5ProxyRoute('127.0.0.1', proxy.port, username: 'alice', password: 'wrong'), 'h', 22, timeout));
      expect(e.kind, ProxyFailureKind.signInRefused);
    });

    test('a proxy that wants a sign-in, none sent', () async {
      final proxy = await socks(wantSignIn: true);
      addTearDown(proxy.stop);
      final e = await failureOf(dialThroughProxy(Socks5ProxyRoute('127.0.0.1', proxy.port), 'h', 22, timeout));
      expect(e.kind, ProxyFailureKind.signInNeeded);
      expect(e.http, isFalse);
    });

    for (final code in [1, 2, 3, 4, 5, 6, 7, 8]) {
      test('reply $code: refused, with the code', () async {
        final proxy = await socks(reply: [5, code, 0, 1, 0, 0, 0, 0, 0, 0]);
        addTearDown(proxy.stop);
        final e = await failureOf(dialThroughProxy(Socks5ProxyRoute('127.0.0.1', proxy.port), 'h', 22, timeout));
        expect(e.kind, ProxyFailureKind.refused);
        expect(e.socksReply, code);
      });
    }

    test('a reply with a bound name, and the host\'s bytes in the same write', () async {
      final bound = utf8.encode('proxy.example');
      final proxy = await socks(reply: [5, 0, 0, 3, bound.length, ...bound, 0, 80]);
      addTearDown(proxy.stop);
      final socket = await dialThroughProxy(Socks5ProxyRoute('127.0.0.1', proxy.port), 'h', 22, timeout);
      expect(await firstLine(socket.stream), 'SSH-2.0-FakeHost');
    });

    test('a method the client did not offer: not a proxy', () async {
      final proxy = await socks(method: 2);
      addTearDown(proxy.stop);
      final e = await failureOf(dialThroughProxy(Socks5ProxyRoute('127.0.0.1', proxy.port), 'h', 22, timeout));
      expect(e.kind, ProxyFailureKind.notAProxy);
    });

    test('an HTTP proxy at the port: not a SOCKS5 proxy', () async {
      final proxy = await FakeProxy.start((input, socket, all) async {
        await waitFor(input, all, count: 3);
        socket.add(latin1.encode('HTTP/1.1 400 Bad Request\r\n\r\n'));
        await socket.close();
      });
      addTearDown(proxy.stop);
      final e = await failureOf(dialThroughProxy(Socks5ProxyRoute('127.0.0.1', proxy.port), 'h', 22, timeout));
      expect(e.kind, ProxyFailureKind.notAProxy);
    });

    test('closed early: not a proxy', () async {
      final proxy = await FakeProxy.start((input, socket, all) async {
        await waitFor(input, all, count: 3);
        socket.add([5]);
        await socket.close();
      });
      addTearDown(proxy.stop);
      final e = await failureOf(dialThroughProxy(Socks5ProxyRoute('127.0.0.1', proxy.port), 'h', 22, timeout));
      expect(e.kind, ProxyFailureKind.notAProxy);
    });

    test('no answer in time', () async {
      final proxy = await FakeProxy.start((input, socket, all) async {});
      addTearDown(proxy.stop);
      final e = await failureOf(
          dialThroughProxy(Socks5ProxyRoute('127.0.0.1', proxy.port), 'h', 22, const Duration(milliseconds: 400)));
      expect(e.kind, ProxyFailureKind.noAnswer);
    });

    test('a username longer than RFC 1929 carries is not sent', () async {
      final proxy = await socks(wantSignIn: true);
      addTearDown(proxy.stop);
      final e = await failureOf(dialThroughProxy(
          Socks5ProxyRoute('127.0.0.1', proxy.port, username: 'a' * 256, password: 'p'), 'h', 22, timeout));
      expect(e.kind, ProxyFailureKind.signInRefused);
      expect(proxy.received, isEmpty);
    });
  });

  group('proxy command', () {
    test('%h %p %r are filled into each argument, quotes keep an argument whole', () {
      expect(
        ProxyCommandLine.argv('nc -X connect -x "proxy one:8080" %h %p', host: 'db.internal', port: 2222, user: 'deploy'),
        ['nc', '-X', 'connect', '-x', 'proxy one:8080', 'db.internal', '2222'],
      );
      expect(
        ProxyCommandLine.argv("ssh -W %h:%p -l %r 'bastion host' 100%%", host: 'h', port: 22, user: 'me'),
        ['ssh', '-W', 'h:22', '-l', 'me', 'bastion host', '100%'],
      );
    });

    test('an address cannot become an option or another argument', () {
      expect(() => ProxyCommandLine.argv('nc %h %p', host: '-e/bin/sh', port: 22, user: 'u'), throwsArgumentError);
      expect(() => ProxyCommandLine.argv('nc %h %p', host: 'a b', port: 22, user: 'u'), throwsArgumentError);
      expect(() => ProxyCommandLine.argv('nc %h %p -l %r', host: 'h', port: 22, user: '-oProxyCommand=x'),
          throwsArgumentError);
    });

    test('what only a shell does is refused; quoted, it is an argument', () {
      expect(ProxyCommandLine.problemOf('nc %h %p | tee log'), 'shell');
      expect(ProxyCommandLine.problemOf(r'nc $HOST %p'), 'shell');
      expect(ProxyCommandLine.problemOf('nc %h %p; rm -rf x'), 'shell');
      expect(ProxyCommandLine.problemOf('nc `id` %p'), 'shell');
      expect(ProxyCommandLine.problemOf('nc %h %p > out'), 'shell');
      expect(ProxyCommandLine.problemOf('nc %h %p &'), 'shell');
      expect(ProxyCommandLine.problemOf('tool "a|b" %h %p'), isNull);
      expect(ProxyCommandLine.problemOf('nc %h\n%p'), 'control');
      expect(ProxyCommandLine.problemOf('nc %h %d'), 'token');
      expect(ProxyCommandLine.problemOf('nc %h %'), 'token');
      expect(ProxyCommandLine.problemOf('   '), 'empty');
      expect(ProxyCommandLine.problemOf('x' * 2049), 'long');
    });

    test('its fingerprint changes with the command', () {
      expect(ProxyCommandLine.fingerprint('nc %h %p'), ProxyCommandLine.fingerprint(' nc %h %p '));
      expect(ProxyCommandLine.fingerprint('nc %h %p'), isNot(ProxyCommandLine.fingerprint('nc %h 22')));
    });

    tearDown(() => debugStartProxyCommand = null);

    test('its output is the stream, its input the sink', () async {
      final process = FakeProcess();
      String? started;
      List<String>? args;
      debugStartProxyCommand = (exe, a) async {
        started = exe;
        args = a;
        return process;
      };
      final socket =
          await dialThroughProxy(const CommandProxyRoute('/usr/bin/nc', 'nc -w 5 %h %p'), 'db.internal', 2222, timeout);
      expect(started, '/usr/bin/nc', reason: 'the program found on this device, never looked up again');
      expect(args, ['-w', '5', 'db.internal', '2222']);
      final got = <int>[];
      final sub = socket.stream.listen(got.addAll);
      process.out.add(utf8.encode('SSH-2.0-X\r\n'));
      socket.sink.add(utf8.encode('hello'));
      await pumpEventQueue();
      expect(latin1.decode(got), 'SSH-2.0-X\r\n');
      expect(latin1.decode(process.written), 'hello');
      await sub.cancel();
      socket.destroy();
      expect(process.killed, isTrue);
    });

    test('a command that ends before it gave anything: commandEnded with its exit code, its last words logged', () async {
      final process = FakeProcess();
      debugStartProxyCommand = (_, _) async => process;
      final log = <String>[];
      final socket =
          await dialThroughProxy(const CommandProxyRoute('ssh', 'ssh -W %h:%p gw'), 'h', 22, timeout, onLog: log.add);
      final ended = Completer<Object?>();
      socket.stream.listen((_) {}, onError: (Object e) => ended.complete(e), onDone: () {
        if (!ended.isCompleted) ended.complete(null);
      });
      process.err.add(utf8.encode('ssh: Could not resolve hostname gw\n'));
      await process.err.close();
      await process.out.close();
      process.exit.complete(255);
      final e = await ended.future;
      expect(e, isA<ProxyFailure>().having((f) => f.kind, 'kind', ProxyFailureKind.commandEnded).having((f) => f.exitCode, 'exit', 255));
      expect(log.join('\n'), contains('Could not resolve hostname gw'));
      expect(log.join('\n'), contains('exit code 255'));
    });

    test('a command that is not there: commandDidNotStart', () async {
      debugStartProxyCommand = (_, _) async => throw const ProcessException('nope', [], 'not found');
      final e = await failureOf(dialThroughProxy(const CommandProxyRoute('nope', 'nope %h'), 'h', 22, timeout));
      expect(e.kind, ProxyFailureKind.commandDidNotStart);
    });

    test('an address that would read as an option starts nothing', () async {
      var started = false;
      debugStartProxyCommand = (_, _) async {
        started = true;
        return FakeProcess();
      };
      final e = await failureOf(dialThroughProxy(const CommandProxyRoute('nc', 'nc %h %p'), '-oProxyCommand=x', 22, timeout));
      expect(e.kind, ProxyFailureKind.commandDidNotStart);
      expect(started, isFalse);
    });
  });

  group('ProxySetting', () {
    test('round trip, and only what its kind uses is kept', () {
      const http = ProxySetting(kind: ProxyKind.http, host: 'proxy.corp', port: 3128, identityId: 'k1', plainSignIn: true);
      expect(ProxySetting.decode(http.encode()), http);
      const socksNoSignIn = ProxySetting(kind: ProxyKind.socks5, host: 'p', plainSignIn: true);
      expect(ProxySetting.decode(socksNoSignIn.encode())!.plainSignIn, isFalse);
      const cmd = ProxySetting(kind: ProxyKind.command, command: 'nc %h %p', host: 'ignored');
      expect(jsonDecode(cmd.encode()), {'type': 'command', 'command': 'nc %h %p'});
      expect(ProxySetting.decode(ProxySetting.none.encode()), ProxySetting.none);
      expect(http.effectivePort, 3128);
      expect(const ProxySetting(kind: ProxyKind.socks5, host: 'p').effectivePort, 1080);
      expect(const ProxySetting(kind: ProxyKind.http, host: 'p').effectivePort, 8080);
    });

    test('a damaged or hostile value reads as nothing', () {
      expect(ProxySetting.decode('{'), isNull);
      expect(ProxySetting.decode('{"type":"ftp","host":"x"}'), isNull);
      expect(ProxySetting.decode('{"type":"http","host":"-oProxyCommand=x"}'), isNull);
      expect(ProxySetting.decode('{"type":"http","host":"a b"}'), isNull);
      expect(ProxySetting.decode('{"type":"command","command":"nc %h %p | sh"}'), isNull);
      expect(ProxySetting.sanitize(42), isNull);
      expect(ProxySetting.sanitize('{"type":"socks5","host":"p","port":99999}'), '{"type":"socks5","host":"p"}');
    });

    test('a host that never had one keeps nothing; one taken away keeps none, so the change travels', () {
      expect(ProxySetting.toKeep(ProxySetting.none, null), isNull);
      expect(ProxySetting.toKeep(ProxySetting.none, '{"type":"http","host":"p"}'), '{"type":"none"}');
      expect(ProxySetting.toKeep(ProxySetting.inherit, '{"type":"none"}'), '{"type":"inherit"}');
      expect(ProxySetting.toKeep(ProxySetting.inherit, null), isNull);
    });

    test('its words for a log name no address and no sign-in', () {
      const http = ProxySetting(kind: ProxyKind.http, host: 'secret-proxy.corp', identityId: 'k');
      expect('$http', isNot(contains('secret-proxy')));
      expect('$http', isNot(contains('k')));
    });
  });
}

/// A program that does what a test says.
class FakeProcess implements Process {
  final out = StreamController<List<int>>();
  final err = StreamController<List<int>>();
  final exit = Completer<int>();
  final written = <int>[];
  bool killed = false;
  late final IOSink _stdin = IOSink(_Collect(written));

  @override
  Stream<List<int>> get stdout => out.stream;

  @override
  Stream<List<int>> get stderr => err.stream;

  @override
  IOSink get stdin => _stdin;

  @override
  Future<int> get exitCode => exit.future;

  @override
  int get pid => 1;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    if (!exit.isCompleted) exit.complete(-1);
    return true;
  }
}

class _Collect implements StreamConsumer<List<int>> {
  _Collect(this.into);
  final List<int> into;

  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.forEach(into.addAll);

  @override
  Future<void> close() async {}
}
