import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:zestssh/features/hosts/local_program.dart';

/// How a host is reached through a proxy (5.0).
enum ProxyKind {
  /// A network rule's word only: the host's own setting stands.
  inherit,

  /// No proxy: the host is dialled directly. Kept where a proxy was set and
  /// taken away, so that the change travels to other devices.
  none,

  /// An HTTP proxy that opens the way with CONNECT.
  http,

  /// A SOCKS5 proxy (RFC 1928), the host name resolved by the proxy.
  socks5,

  /// A program on this computer whose input and output are the connection
  /// (OpenSSH's ProxyCommand, without a shell). Computers only.
  command,
}

/// A host's proxy (5.0): how the first connection the app makes for it, to
/// the host or to its first jump host, is made. Kept as JSON in the host's
/// `proxy` column and in a network rule's, null while nothing was ever set,
/// so every host from before it travels as it did.
///
/// A sign-in for the proxy is a saved key's username and password
/// ([identityId]): its password is kept, synced and backed up as every
/// key's is, and is never in this JSON. HTTP and SOCKS5 proxies receive a
/// sign-in unencrypted, so it is sent only where the person said it may be
/// ([plainSignIn]).
@immutable
class ProxySetting {
  const ProxySetting({
    required this.kind,
    this.host = '',
    this.port = 0,
    this.identityId,
    this.plainSignIn = false,
    this.command = '',
  }) : unreadable = false;

  const ProxySetting._unreadable()
      : kind = ProxyKind.none,
        host = '',
        port = 0,
        identityId = null,
        plainSignIn = false,
        command = '',
        unreadable = true;

  static const inherit = ProxySetting(kind: ProxyKind.inherit);
  static const none = ProxySetting(kind: ProxyKind.none);

  /// A proxy that was set and whose value cannot be read here (damaged, or
  /// of a kind a later version made): never kept, only what a connection is
  /// told it goes through (`ConnectionResolver.effectiveProxy`), which then
  /// refuses to connect rather than go past it.
  static const unreadableValue = ProxySetting._unreadable();

  /// Whether this stands for a value that cannot be read ([unreadableValue]).
  final bool unreadable;

  final ProxyKind kind;

  /// The proxy's address (HTTP, SOCKS5).
  final String host;

  /// The proxy's port (HTTP, SOCKS5); 0 is its kind's usual one.
  final int port;

  /// The saved key whose username and password sign in to the proxy. Null:
  /// none is sent.
  final String? identityId;

  /// Whether the sign-in may be sent to the proxy unencrypted, as HTTP Basic
  /// and SOCKS5's username and password always are.
  final bool plainSignIn;

  /// The program and its arguments ([ProxyKind.command]), with `%h`, `%p`,
  /// `%r` and `%%` filled in as it starts ([ProxyCommandLine]).
  final String command;

  static const maxHost = 255;
  static const maxCommand = 2048;

  /// The port its kind uses where none is set.
  static int defaultPortOf(ProxyKind kind) => switch (kind) {
        ProxyKind.http => 8080,
        ProxyKind.socks5 => 1080,
        _ => 0,
      };

  /// The port the proxy is dialled at.
  int get effectivePort => port > 0 && port <= 65535 ? port : defaultPortOf(kind);

  /// Whether the host goes through something: a proxy or a program, or one
  /// whose value cannot be read ([unreadable]).
  bool get isProxy => unreadable || kind == ProxyKind.http || kind == ProxyKind.socks5 || kind == ProxyKind.command;

  /// Whether it is a network proxy with an address (not a program).
  bool get isNetworkProxy => kind == ProxyKind.http || kind == ProxyKind.socks5;

  /// Whether a sign-in is set for the proxy.
  bool get hasSignIn => isNetworkProxy && identityId != null && identityId!.isNotEmpty;

  ProxySetting copyWith({
    ProxyKind? kind,
    String? host,
    int? port,
    Object? identityId = _unset,
    bool? plainSignIn,
    String? command,
  }) =>
      ProxySetting(
        kind: kind ?? this.kind,
        host: host ?? this.host,
        port: port ?? this.port,
        identityId: identical(identityId, _unset) ? this.identityId : identityId as String?,
        plainSignIn: plainSignIn ?? this.plainSignIn,
        command: command ?? this.command,
      );

  /// The JSON kept with the host: only what its kind uses.
  String encode() => jsonEncode({
        'type': kind.name,
        if (isNetworkProxy) ...{
          'host': host.trim(),
          if (port > 0 && port <= 65535) 'port': port,
          if (hasSignIn) 'identityId': identityId,
          if (hasSignIn && plainSignIn) 'plainSignIn': true,
        },
        if (kind == ProxyKind.command) 'command': command.trim(),
      });

  /// What [json] says, or null where it says nothing that reads as a proxy
  /// (empty, damaged, a kind this version does not know, or a value out of
  /// bounds). A value that is null reads as null too.
  static ProxySetting? decode(String? json) {
    if (json == null || json.isEmpty) return null;
    try {
      final v = jsonDecode(json);
      if (v is! Map) return null;
      final kind = ProxyKind.values.where((k) => k.name == v['type']).firstOrNull;
      if (kind == null) return null;
      switch (kind) {
        case ProxyKind.inherit || ProxyKind.none:
          return ProxySetting(kind: kind);
        case ProxyKind.http || ProxyKind.socks5:
          final host = v['host'];
          if (host is! String || proxyHostProblem(host) != null) return null;
          final port = v['port'];
          final id = v['identityId'];
          final hasId = id is String && id.isNotEmpty && id.length <= 128;
          return ProxySetting(
            kind: kind,
            host: host.trim(),
            port: port is int && port > 0 && port <= 65535 ? port : 0,
            identityId: hasId ? id : null,
            plainSignIn: hasId && v['plainSignIn'] == true,
          );
        case ProxyKind.command:
          final command = v['command'];
          if (command is! String || ProxyCommandLine.problemOf(command) != null) return null;
          return ProxySetting(kind: kind, command: command.trim());
      }
    } on FormatException {
      return null;
    }
  }

  /// A value from a synced blob, a restore, a team's record or an import, as
  /// it may be kept: the JSON of what [decode] reads from it, or null.
  static String? sanitize(Object? value) => value is String ? decode(value)?.encode() : null;

  /// The longest value kept as it came where it cannot be read here
  /// ([keepFromOutside]).
  static const maxUnreadableLength = 8192;

  /// Whether [value] is a proxy of a kind this version does not know (one a
  /// later version made): an object whose `type` is none of [ProxyKind].
  static bool isOfLaterKind(String? value) {
    if (value == null || value.isEmpty || value.length > maxUnreadableLength) return false;
    try {
      final v = jsonDecode(value);
      if (v is! Map) return false;
      final type = v['type'];
      return type is String && type.isNotEmpty && !ProxyKind.values.any((k) => k.name == type);
    } catch (_) {
      return false;
    }
  }

  /// A value as sync (or a team's record) brings it: what [sanitize] keeps,
  /// and one of a kind this version does not know ([isOfLaterKind]) kept as
  /// it came, so that a connection refuses the host
  /// (`ConnectionResolver.effectiveProxy`, ZS-1028) instead of dialling it
  /// directly, and the value travels on unchanged to the devices that can
  /// read it. A known kind that does not read (a command with a shell's
  /// marks, an address that would read as an option) is none, as before.
  static String? keepFromOutside(Object? value) {
    if (value is! String) return null;
    return sanitize(value) ?? (isOfLaterKind(value) ? value : null);
  }

  /// A value as a team's host may keep it: an HTTP or a SOCKS5 proxy with
  /// no sign-in (a team key's password would go to an address that is not
  /// the host's), `none` or `inherit`; never a command, which would run a
  /// program on every member's device.
  ///
  /// One of a kind this version does not know is kept as it came
  /// ([isOfLaterKind]): this device never acts on it (a connection refuses
  /// the host), and the members whose version reads it apply their own rules
  /// to it.
  static String? forTeam(Object? value) {
    if (value is String && isOfLaterKind(value)) return value;
    final p = value is String ? decode(value) : null;
    if (p == null || p.kind == ProxyKind.command) return null;
    return p.copyWith(identityId: null, plainSignIn: false).encode();
  }

  /// What a host keeps after its form is saved with [chosen] where it had
  /// [before] (its column as it was): nothing while nothing was ever set and
  /// none is chosen, so a host that never had a proxy travels as it did;
  /// [none] once a proxy it had is taken away, so that its other devices
  /// take it away too (a value missing from what syncs changes nothing).
  static String? toKeep(ProxySetting chosen, String? before) {
    if (chosen.isProxy) return chosen.encode();
    if (before == null) return null;
    return chosen.kind == ProxyKind.inherit ? inherit.encode() : none.encode();
  }

  /// What is wrong with [host] as a proxy's address, or null.
  static String? proxyHostProblem(String host) {
    final h = host.trim();
    if (h.isEmpty) return 'empty';
    if (h.length > maxHost) return 'long';
    if (h.startsWith('-')) return 'dash';
    if (h.codeUnits.any((c) => c <= 0x20 || c == 0x7f)) return 'blank';
    if (h.contains('/') || h.contains('@')) return 'form';
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is ProxySetting &&
      other.kind == kind &&
      other.host == host &&
      other.port == port &&
      other.identityId == identityId &&
      other.plainSignIn == plainSignIn &&
      other.command == command &&
      other.unreadable == unreadable;

  @override
  int get hashCode => Object.hash(kind, host, port, identityId, plainSignIn, command, unreadable);

  /// For logs: the kind and, of a network proxy, its port. Never its
  /// address, sign-in or command.
  @override
  String toString() => unreadable
      ? 'ProxySetting(unreadable)'
      : isNetworkProxy
          ? 'ProxySetting(${kind.name}, port $effectivePort)'
          : 'ProxySetting(${kind.name})';
}

const Object _unset = Object();

/// A proxy command as it is run (5.0): the program and its arguments, split
/// as a local host's are ([LocalProgram.splitArguments]), with `%h` (the
/// host's address), `%p` (its port), `%r` (the username) and `%%` filled in
/// each argument. No shell reads it, so nothing in an address can run as a
/// command, and what a shell would do (a pipe, a variable, `$(...)`) is not
/// done: such a command is refused where it is saved and where it is run.
abstract final class ProxyCommandLine {
  /// What is wrong with [command], or null: one of `empty`, `long`,
  /// `control` (a line break or another control character), `shell` (a
  /// pipe, `;`, `&`, a redirection, a backtick or `$` outside quotes),
  /// `token` (a `%` with a letter after it that is not one of h, p, r, %).
  static String? problemOf(String command) {
    final c = command.trim();
    if (c.isEmpty) return 'empty';
    if (c.length > ProxySetting.maxCommand) return 'long';
    if (c.codeUnits.any((u) => (u < 0x20 && u != 0x09) || u == 0x7f)) return 'control';
    String? quote;
    for (var i = 0; i < c.length; i++) {
      final ch = c[i];
      if (quote != null) {
        if (ch == quote) quote = null;
        continue;
      }
      if (ch == '"' || ch == "'") {
        quote = ch;
      } else if ('|;&<>`\$'.contains(ch)) {
        return 'shell';
      }
    }
    for (var i = 0; i < c.length; i++) {
      if (c[i] != '%') continue;
      if (i + 1 >= c.length || !'hpr%'.contains(c[i + 1])) return 'token';
      i++;
    }
    return null;
  }

  /// The program and its arguments for a connection to [host]:[port] as
  /// [user]. Throws [ArgumentError] where [command] has a problem
  /// ([problemOf]), or where a value filled in could read as an option or
  /// break an argument (it starts with a dash, or holds a blank or a
  /// control character).
  static List<String> argv(String command, {required String host, required int port, required String user}) {
    final problem = problemOf(command);
    if (problem != null) throw ArgumentError('proxy command: $problem');
    for (final v in [host, user]) {
      if (v.startsWith('-') || v.codeUnits.any((u) => u <= 0x20 || u == 0x7f)) {
        throw ArgumentError('proxy command: a value to fill in is not one');
      }
    }
    final parts = LocalProgram.splitArguments(command.trim());
    return [
      for (final part in parts)
        part.replaceAllMapped(RegExp('%([hpr%])'), (m) => switch (m[1]) {
              'h' => host,
              'p' => '$port',
              'r' => user,
              _ => '%',
            }),
    ];
  }

  /// What stands for "this command was agreed to run" on this device: a
  /// change to it is another fingerprint, and is asked about again.
  static String fingerprint(String command) =>
      sha256.convert(utf8.encode(jsonEncode(['zestssh-proxy-command-v1', command.trim()]))).toString();
}
