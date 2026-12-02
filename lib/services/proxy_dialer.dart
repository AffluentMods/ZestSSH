import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:zest_ssh_core/dartssh2.dart' show SSHSocket;
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/utils/type_name.dart';

/// Why the way through a proxy was not opened (5.0).
enum ProxyFailureKind {
  /// Nothing answered at the proxy's address, or the connection to it was
  /// refused.
  unreachable,

  /// The proxy took the connection and did not answer in time.
  noAnswer,

  /// The proxy closed the connection before it answered, or answered with
  /// something that is no answer of its kind (not an HTTP or a SOCKS5
  /// proxy at that port).
  notAProxy,

  /// The proxy asks for a sign-in and none was sent: none is set, or the one
  /// set may not go unencrypted ([ProxyFailure.signInHeldBack]).
  signInNeeded,

  /// The proxy asks for a sign-in of a kind the app does not give (NTLM,
  /// Kerberos): [ProxyFailure.detail] names it.
  signInKindUnknown,

  /// The proxy did not accept the username and password sent.
  signInRefused,

  /// The proxy did not open the way to the host: [ProxyFailure.httpStatus]
  /// or [ProxyFailure.socksReply] says what it answered.
  refused,

  /// The proxy command did not start (not found, a batch file, not allowed).
  commandDidNotStart,

  /// The proxy command ended before the connection was made.
  commandEnded,

  /// A proxy command on a device that runs no programs (a phone, a tablet),
  /// or for a team's host.
  commandNotHere,

  /// The host's proxy (its own, or its network rule's) is set to a value
  /// that cannot be read here: damaged, or of a kind a later version made.
  /// Nothing is dialled, so that the host is never reached past it.
  unreadable,

  /// The host is set to go through a proxy and is opened with a client
  /// whose traffic cannot go through one: Mosh (its session is UDP to the
  /// host) or Eternal Terminal ([ProxyFailure.detail] names it). Nothing is
  /// sent, so that the host is never reached past the proxy.
  clientCannotGoThrough,
}

/// The way through a host's proxy was not opened (5.0). Its words never
/// hold the proxy's sign-in; its address is only in [proxyHost], which the
/// text a person reads shows as hosts are shown.
class ProxyFailure implements Exception, HasTypeName {
  const ProxyFailure(
    this.kind, {
    this.proxyHost = '',
    this.proxyPort = 0,
    this.http = false,
    this.httpStatus,
    this.socksReply,
    this.detail = '',
    this.signInHeldBack = false,
    this.exitCode,
    this.program = '',
  });

  final ProxyFailureKind kind;
  final String proxyHost;
  final int proxyPort;

  /// An HTTP proxy's (true) or a SOCKS5 proxy's (false); neither for a command.
  final bool http;

  /// What an HTTP proxy answered ([ProxyFailureKind.refused]).
  final int? httpStatus;

  /// What a SOCKS5 proxy replied ([ProxyFailureKind.refused]), 1 to 8 as RFC
  /// 1928 names them, or another number.
  final int? socksReply;

  /// A short word of the proxy's own, made safe to show: an HTTP status's
  /// reason, the kind of sign-in it asks for, or why a command did not start.
  final String detail;

  /// A sign-in is set for the proxy and was not sent: it may not go
  /// unencrypted ([ProxySetting.plainSignIn]).
  final bool signInHeldBack;

  /// How the proxy command ended ([ProxyFailureKind.commandEnded]).
  final int? exitCode;

  /// The program a proxy command names, where it was not found or is a
  /// batch file ([ProxyFailureKind.commandDidNotStart], [detail] `notFound`
  /// or `batch`).
  final String program;

  @override
  String toString() {
    final what = switch (kind) {
      ProxyFailureKind.refused when httpStatus != null => 'refused (HTTP $httpStatus)',
      ProxyFailureKind.refused when socksReply != null => 'refused (SOCKS5 reply $socksReply)',
      ProxyFailureKind.commandEnded when exitCode != null => 'commandEnded (exit $exitCode)',
      _ => kind.name,
    };
    return 'ProxyFailure: $what';
  }

  @override
  String get typeName => 'ProxyFailure';
}

/// How the first connection of a host is made through its proxy, with what
/// it needs read already: the sign-in's username and password, the command
/// agreed to. Built where a host is connected to (`proxyRouteFor`).
sealed class ProxyRoute {
  const ProxyRoute();

  /// For a log: the kind, never the address, the sign-in or the command.
  String get logName;
}

class HttpProxyRoute extends ProxyRoute {
  const HttpProxyRoute(this.host, this.port, {this.username, this.password, this.signInHeldBack = false});
  final String host;
  final int port;
  final String? username;
  final String? password;

  /// A sign-in is set and may not go unencrypted, so none is sent.
  final bool signInHeldBack;

  @override
  String get logName => 'HTTP proxy';
}

class Socks5ProxyRoute extends ProxyRoute {
  const Socks5ProxyRoute(this.host, this.port, {this.username, this.password, this.signInHeldBack = false});
  final String host;
  final int port;
  final String? username;
  final String? password;
  final bool signInHeldBack;

  @override
  String get logName => 'SOCKS5 proxy';
}

/// A program whose input and output are the connection: [program] is the
/// one found on this device, [command] the line as kept, whose arguments are
/// filled in for each connection ([ProxyCommandLine.argv]); the first part of
/// it is what named [program].
class CommandProxyRoute extends ProxyRoute {
  const CommandProxyRoute(this.program, this.command);
  final String program;
  final String command;

  @override
  String get logName => 'proxy command';
}

/// How a test opens a TCP connection to a proxy; null in the app.
@visibleForTesting
Future<Socket> Function(String host, int port, Duration timeout)? debugProxyConnect;

/// Opens the way to [host]:[port] through [route], giving up after
/// [timeout] (the connection to the proxy and its answer together). The
/// socket given back reads and writes the host's own bytes; it is no
/// `SSHSocketPeer`, as its peer is the proxy and not the host.
Future<SSHSocket> dialThroughProxy(
  ProxyRoute route,
  String host,
  int port,
  Duration timeout, {
  String user = '',
  void Function(String line)? onLog,
}) {
  return switch (route) {
    HttpProxyRoute() => _dialTcpProxy(route.host, route.port, timeout, onLog, http: true,
        (reader, socket) => _httpConnect(reader, socket, route, host, port)),
    Socks5ProxyRoute() => _socks5SignInFits(route)
        ? _dialTcpProxy(route.host, route.port, timeout, onLog, http: false,
            (reader, socket) => _socks5Connect(reader, socket, route, host, port))
        : Future.error(ProxyFailure(ProxyFailureKind.signInRefused, proxyHost: route.host, proxyPort: route.port)),
    CommandProxyRoute() => _startCommand(route, host, port, user, onLog),
  };
}

Future<SSHSocket> _dialTcpProxy(
  String proxyHost,
  int proxyPort,
  Duration timeout,
  void Function(String line)? onLog,
  Future<void> Function(_Reader reader, Socket socket) handshake, {
  required bool http,
}) async {
  final watch = Stopwatch()..start();
  Duration left() {
    final rest = timeout - watch.elapsed;
    return rest > Duration.zero ? rest : const Duration(milliseconds: 1);
  }

  ProxyFailure fail(ProxyFailureKind kind) =>
      ProxyFailure(kind, proxyHost: proxyHost, proxyPort: proxyPort, http: http);

  final Socket socket;
  try {
    final open = debugProxyConnect;
    socket = open != null
        ? await open(proxyHost, proxyPort, timeout)
        : await Socket.connect(proxyHost, proxyPort, timeout: timeout);
  } on SocketException catch (e) {
    final timedOut = e.message.toLowerCase().contains('timed out') || e.osError == null && watch.elapsed >= timeout;
    onLog?.call('proxy: The proxy could not be reached (${timedOut ? 'no answer in time' : 'refused or no route'})');
    throw fail(ProxyFailureKind.unreachable);
  } on TimeoutException {
    onLog?.call('proxy: The proxy could not be reached (no answer in time)');
    throw fail(ProxyFailureKind.unreachable);
  }
  try {
    socket.setOption(SocketOption.tcpNoDelay, true);
  } catch (_) {
    // (A stand-in socket of a test.)
  }
  final reader = _Reader(socket);
  try {
    await handshake(reader, socket).timeout(left());
  } on TimeoutException {
    reader.cancel();
    socket.destroy();
    onLog?.call('proxy: The proxy did not answer in time');
    throw fail(ProxyFailureKind.noAnswer);
  } on ProxyFailure {
    reader.cancel();
    socket.destroy();
    rethrow;
  } on _ClosedEarly {
    reader.cancel();
    socket.destroy();
    onLog?.call('proxy: The proxy closed the connection before it answered');
    throw fail(ProxyFailureKind.notAProxy);
  } on SocketException {
    reader.cancel();
    socket.destroy();
    onLog?.call('proxy: The proxy closed the connection before it answered');
    throw fail(ProxyFailureKind.notAProxy);
  } catch (e) {
    reader.cancel();
    socket.destroy();
    rethrow;
  }
  return _ProxiedSocket(socket, reader.handOff());
}

// ── HTTP CONNECT ─────────────────────────────────────────────────────────

/// The address as a request line names it: an IPv6 address in brackets.
String _authority(String host, int port) {
  final h = host.contains(':') && !host.startsWith('[') ? '[$host]' : host;
  return '$h:$port';
}

Future<void> _httpConnect(_Reader reader, Socket socket, HttpProxyRoute route, String host, int port) async {
  ProxyFailure fail(ProxyFailureKind kind, {int? status, String detail = '', bool heldBack = false}) => ProxyFailure(
        kind,
        proxyHost: route.host,
        proxyPort: route.port,
        http: true,
        httpStatus: status,
        detail: detail,
        signInHeldBack: heldBack,
      );

  final authority = _authority(host, port);
  // The address goes into the request's lines: one with a blank or a control
  // character (a line break would add a header of its own) is never sent.
  if (authority.codeUnits.any((c) => c <= 0x20 || c == 0x7f)) {
    throw fail(ProxyFailureKind.refused, detail: 'address');
  }
  final sendsSignIn = route.username != null && route.password != null;
  final request = StringBuffer()
    ..write('CONNECT $authority HTTP/1.1\r\n')
    ..write('Host: $authority\r\n')
    ..write('User-Agent: ZestSSH\r\n');
  if (sendsSignIn) {
    final token = base64.encode(utf8.encode('${route.username}:${route.password}'));
    request.write('Proxy-Authorization: Basic $token\r\n');
  }
  request.write('\r\n');
  socket.add(utf8.encode(request.toString()));

  final head = await reader.readUntil(const [13, 10, 13, 10], max: 16 * 1024);
  if (head == null) throw fail(ProxyFailureKind.notAProxy);
  final text = latin1.decode(head);
  final lines = text.split('\r\n');
  final status = RegExp(r'^HTTP/1\.[01] (\d{3})(?: (.*))?$').firstMatch(lines.first);
  if (status == null) throw fail(ProxyFailureKind.notAProxy);
  final code = int.parse(status[1]!);
  if (code >= 200 && code < 300) return;
  final reason = safeProxyWord(status[2] ?? '', max: 80);
  if (code == 407) {
    final schemes = <String>[
      for (final line in lines.skip(1))
        if (line.toLowerCase().startsWith('proxy-authenticate:'))
          line.substring(line.indexOf(':') + 1).trim().split(' ').first,
    ];
    final basic = schemes.isEmpty || schemes.any((s) => s.toLowerCase() == 'basic');
    if (sendsSignIn) {
      if (!basic) throw fail(ProxyFailureKind.signInKindUnknown, detail: safeProxyWord(schemes.join(', '), max: 60));
      throw fail(ProxyFailureKind.signInRefused, status: code);
    }
    if (!basic) throw fail(ProxyFailureKind.signInKindUnknown, detail: safeProxyWord(schemes.join(', '), max: 60));
    throw fail(ProxyFailureKind.signInNeeded, status: code, heldBack: route.signInHeldBack);
  }
  throw fail(ProxyFailureKind.refused, status: code, detail: reason);
}

/// [text] as it may be shown: printable ASCII only, at most [max] long.
String safeProxyWord(String text, {int max = 80}) {
  final kept = String.fromCharCodes(text.codeUnits.where((c) => c >= 0x20 && c < 0x7f)).trim();
  return kept.length > max ? kept.substring(0, max) : kept;
}

// ── SOCKS5 (RFC 1928, RFC 1929) ──────────────────────────────────────────

/// Whether a SOCKS5 sign-in fits what RFC 1929 carries: a username of at
/// least one and at most 255 bytes, a password of at most 255. One that does
/// not is never sent, and nothing is dialled.
bool _socks5SignInFits(Socks5ProxyRoute route) {
  if (route.username == null || route.password == null) return true;
  final user = utf8.encode(route.username!).length;
  return user > 0 && user <= 255 && utf8.encode(route.password!).length <= 255;
}

Future<void> _socks5Connect(_Reader reader, Socket socket, Socks5ProxyRoute route, String host, int port) async {
  ProxyFailure fail(ProxyFailureKind kind, {int? reply, bool heldBack = false}) => ProxyFailure(
        kind,
        proxyHost: route.host,
        proxyPort: route.port,
        socksReply: reply,
        signInHeldBack: heldBack,
      );

  final user = route.username == null ? null : utf8.encode(route.username!);
  final pass = route.password == null ? null : utf8.encode(route.password!);
  final sendsSignIn = user != null && pass != null;
  if (sendsSignIn && (user.isEmpty || user.length > 255 || pass.length > 255)) {
    // RFC 1929 carries each in at most 255 bytes, and a username of none.
    throw fail(ProxyFailureKind.signInRefused);
  }
  socket.add(sendsSignIn ? const [5, 2, 0, 2] : const [5, 1, 0]);
  final chosen = await reader.read(2);
  if (chosen[0] != 5) throw fail(ProxyFailureKind.notAProxy);
  switch (chosen[1]) {
    case 0:
      break;
    case 2 when sendsSignIn:
      socket.add([1, user.length, ...user, pass.length, ...pass]);
      final said = await reader.read(2);
      if (said[0] != 1) throw fail(ProxyFailureKind.notAProxy);
      if (said[1] != 0) throw fail(ProxyFailureKind.signInRefused);
    case 0xff:
      // None of the ways offered: without a sign-in, it wants one.
      throw sendsSignIn
          ? fail(ProxyFailureKind.signInKindUnknown)
          : fail(ProxyFailureKind.signInNeeded, heldBack: route.signInHeldBack);
    default:
      throw fail(ProxyFailureKind.notAProxy);
  }

  // The address: an IP address as itself, a name as a name, resolved by the
  // proxy (so this device asks no DNS server for it).
  final List<int> address;
  final ip = InternetAddress.tryParse(host);
  if (ip != null && ip.type == InternetAddressType.IPv4) {
    address = [1, ...ip.rawAddress];
  } else if (ip != null && ip.type == InternetAddressType.IPv6) {
    address = [4, ...ip.rawAddress];
  } else {
    final name = utf8.encode(host);
    if (name.isEmpty || name.length > 255) throw fail(ProxyFailureKind.refused, reply: 4);
    address = [3, name.length, ...name];
  }
  socket.add([5, 1, 0, ...address, (port >> 8) & 0xff, port & 0xff]);
  final reply = await reader.read(4);
  if (reply[0] != 5) throw fail(ProxyFailureKind.notAProxy);
  if (reply[1] != 0) throw fail(ProxyFailureKind.refused, reply: reply[1]);
  final int bound = switch (reply[3]) {
    1 => 4,
    4 => 16,
    3 => (await reader.read(1))[0],
    _ => throw fail(ProxyFailureKind.notAProxy),
  };
  await reader.read(bound + 2);
}

// ── A proxy command ──────────────────────────────────────────────────────

/// How a test starts a proxy command; null in the app.
@visibleForTesting
Future<Process> Function(String executable, List<String> arguments)? debugStartProxyCommand;

Future<SSHSocket> _startCommand(
    CommandProxyRoute route, String host, int port, String user, void Function(String line)? onLog) async {
  final List<String> args;
  try {
    args = ProxyCommandLine.argv(route.command, host: host, port: port, user: user).sublist(1);
  } on ArgumentError {
    onLog?.call('proxy: The proxy command could not be filled in for this address');
    throw const ProxyFailure(ProxyFailureKind.commandDidNotStart, detail: 'value');
  }
  final Process process;
  try {
    final start = debugStartProxyCommand;
    process = start != null
        ? await start(route.program, args)
        : await Process.start(route.program, args, runInShell: false);
  } on ProcessException {
    onLog?.call('proxy: The proxy command did not start');
    throw const ProxyFailure(ProxyFailureKind.commandDidNotStart);
  }
  onLog?.call('proxy: The proxy command started');
  return _CommandSocket(process, onLog);
}

/// A proxy command's input and output as a socket. Where it ends before it
/// gave anything, the stream ends with a [ProxyFailure] that says how it
/// ended, and the last of what it wrote to its error output is logged.
class _CommandSocket implements SSHSocket {
  _CommandSocket(this._process, this._onLog) {
    _out = StreamController<Uint8List>(
      onListen: _listen,
      onPause: () => _sub?.pause(),
      onResume: () => _sub?.resume(),
      onCancel: () => _sub?.cancel(),
    );
    _process.stderr.listen((data) {
      _errTail.addAll(data);
      if (_errTail.length > 2048) _errTail.removeRange(0, _errTail.length - 2048);
    }, onError: (_) {});
    _process.exitCode.then((code) {
      _exit = code;
      _maybeEnd();
    });
  }

  final Process _process;
  final void Function(String line)? _onLog;
  late final StreamController<Uint8List> _out;
  StreamSubscription<List<int>>? _sub;
  final _errTail = <int>[];
  final _done = Completer<void>();
  bool _gotAny = false;
  bool _outDone = false;
  int? _exit;
  bool _closed = false;

  void _listen() {
    _sub = _process.stdout.listen(
      (data) {
        _gotAny = true;
        _out.add(data is Uint8List ? data : Uint8List.fromList(data));
      },
      onError: (Object e) => _out.addError(e),
      onDone: () {
        _outDone = true;
        _maybeEnd();
      },
    );
  }

  void _maybeEnd() {
    if (!_outDone || _exit == null || _out.isClosed) return;
    if (!_gotAny && !_closed) {
      final said = utf8.decode(_errTail, allowMalformed: true).trim();
      if (said.isNotEmpty) {
        final last = said.split('\n').last.trim();
        _onLog?.call('proxy: The proxy command said: ${safeProxyWord(last, max: 200)}');
      }
      _onLog?.call('proxy: The proxy command ended (exit code $_exit) before the connection was made');
      _out.addError(ProxyFailure(ProxyFailureKind.commandEnded, exitCode: _exit));
    }
    _out.close();
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Stream<Uint8List> get stream => _out.stream;

  @override
  StreamSink<List<int>> get sink => _process.stdin;

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> flush() => _process.stdin.flush();

  @override
  Future<void> close() async {
    _closed = true;
    try {
      await _process.stdin.close();
    } catch (_) {}
    // The program is given a moment to end by itself, then ended.
    unawaited(_process.exitCode.timeout(const Duration(seconds: 2), onTimeout: () {
      _process.kill();
      return -1;
    }));
    if (!_done.isCompleted) _done.complete();
  }

  @override
  void destroy() {
    _closed = true;
    _process.kill();
    if (!_done.isCompleted) _done.complete();
  }
}

// ── Reading a proxy's answer ─────────────────────────────────────────────

class _ClosedEarly implements Exception, HasTypeName {
  const _ClosedEarly();

  @override
  String get typeName => '_ClosedEarly';

  @override
  String toString() => 'The proxy closed the connection before it answered';
}

/// Reads a socket's bytes for a proxy's answer, then hands what came after
/// it, and the rest, on as one stream ([handOff]).
class _Reader {
  _Reader(Socket socket) {
    _sub = socket.listen(
      (data) {
        _buffer.addAll(data);
        _wake();
      },
      onError: (Object e) {
        _error = e;
        _wake();
      },
      onDone: () {
        _ended = true;
        _wake();
      },
    );
  }

  late final StreamSubscription<Uint8List> _sub;
  final _buffer = <int>[];
  Completer<void>? _waiting;
  bool _ended = false;
  Object? _error;
  StreamController<Uint8List>? _out;

  void _wake() {
    final w = _waiting;
    _waiting = null;
    if (w != null && !w.isCompleted) w.complete();
  }

  Future<void> _more() {
    if (_error != null) throw _error!;
    if (_ended) throw const _ClosedEarly();
    return (_waiting ??= Completer<void>()).future;
  }

  /// The next [n] bytes.
  Future<Uint8List> read(int n) async {
    while (_buffer.length < n) {
      await _more();
    }
    final out = Uint8List.fromList(_buffer.sublist(0, n));
    _buffer.removeRange(0, n);
    return out;
  }

  /// The bytes up to and with [end], or null where [max] came first.
  Future<Uint8List?> readUntil(List<int> end, {required int max}) async {
    var from = 0;
    while (true) {
      for (var i = from; i + end.length <= _buffer.length; i++) {
        var match = true;
        for (var j = 0; j < end.length; j++) {
          if (_buffer[i + j] != end[j]) {
            match = false;
            break;
          }
        }
        if (match) {
          final out = Uint8List.fromList(_buffer.sublist(0, i + end.length));
          _buffer.removeRange(0, i + end.length);
          return out;
        }
      }
      if (_buffer.length >= max) return null;
      from = _buffer.length - end.length + 1 < 0 ? 0 : _buffer.length - end.length + 1;
      await _more();
    }
  }

  void cancel() => _sub.cancel();

  /// What is left of the answer and everything after it, as one stream.
  Stream<Uint8List> handOff() {
    _sub.pause();
    final out = _out = StreamController<Uint8List>(
      onListen: () {
        if (_buffer.isNotEmpty) {
          _out!.add(Uint8List.fromList(_buffer));
          _buffer.clear();
        }
        if (_error != null) {
          _out!.addError(_error!);
        }
        if (_ended) {
          _out!.close();
          return;
        }
        _sub.resume();
      },
      onPause: () => _sub.pause(),
      onResume: () => _sub.resume(),
      onCancel: () => _sub.cancel(),
    );
    _sub
      ..onData(out.add)
      ..onError(out.addError)
      ..onDone(out.close);
    return out.stream;
  }
}

/// A TCP socket to a proxy that opened the way: the host's bytes, those that
/// came with the proxy's answer first.
class _ProxiedSocket implements SSHSocket {
  _ProxiedSocket(this._socket, this._stream);

  final Socket _socket;
  final Stream<Uint8List> _stream;

  @override
  Stream<Uint8List> get stream => _stream;

  @override
  StreamSink<List<int>> get sink => _socket;

  @override
  Future<void> get done => _socket.done;

  @override
  Future<void> flush() => _socket.flush();

  @override
  Future<void> close() async {
    await _socket.close();
  }

  @override
  void destroy() => _socket.destroy();

  @override
  String toString() => '_ProxiedSocket';
}
