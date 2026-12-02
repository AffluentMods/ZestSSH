import 'dart:convert';
import 'dart:io';

import 'package:zestssh/database/daos/connections_dao.dart' show ConnectionWithDetails;
import 'package:zestssh/features/hosts/proxy_import.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/features/onboarding/data/display_text_sanitizer.dart';
import 'package:zestssh/providers/connection_providers.dart' show ConnectionCrudNotifier;
import 'package:zestssh/providers/identity_providers.dart' show IdentityCrudNotifier;
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/network_path.dart';
import 'package:zestssh/utils/ppk_converter.dart';
import 'package:zestssh/utils/windows_programs.dart';

/// How a saved PuTTY session signs in, as far as this computer can tell.
enum PuttySignIn {
  /// No key file named: a password (or whatever PuTTY's agent holds).
  password,

  /// Its key file is here and can be read.
  keyFound,

  /// Its key file is here and has a passphrase: it cannot be converted
  /// without it, so its path is kept in the host's note.
  keyLocked,

  /// Its key file is not where the session says.
  keyMissing,

  /// Its key file is on another computer (a network path): never opened,
  /// since opening one signs this computer in to that one.
  keyAway,
}

/// One of PuTTY's saved sessions, as the import shows it.
class PuttySession {
  const PuttySession({
    required this.name,
    required this.host,
    this.port = 22,
    this.user = '',
    this.protocol = 'ssh',
    this.keyFile,
    this.signIn = PuttySignIn.password,
    this.oldServer = false,
    this.proxy,
    this.proxyNote,
  });

  /// Its proxy (5.0, `ProxyMethod` and its fields): SOCKS5, HTTP or a local
  /// command, for an SSH session ([proxyFromPutty]). Its sign-in is never
  /// taken.
  final ProxySetting? proxy;

  /// A proxy the app does not take (SOCKS4, Telnet, through SSH, or any for a
  /// Telnet session), kept as a line of the host's note.
  final String? proxyNote;

  final String name;
  final String host;
  final int port;

  /// Empty where the session names none (PuTTY asks for it at sign-in).
  final String user;

  /// `ssh` or `telnet`.
  final String protocol;

  /// The key file the session names (`PublicKeyFile`), as written.
  final String? keyFile;
  final PuttySignIn signIn;

  /// Its settings call for algorithms that only old servers need: a weak
  /// cipher or key exchange moved above PuTTY's warning line, or one of the
  /// workarounds for old servers' bugs forced on.
  final bool oldServer;

  /// The key file's name without its folder (`ci.ppk`).
  String? get keyFileName {
    final f = keyFile;
    if (f == null) return null;
    final parts = f.split(RegExp(r'[\\/]'));
    return parts.isEmpty ? f : parts.last;
  }

  PuttySession withSignIn(PuttySignIn value) => PuttySession(
        name: name,
        host: host,
        port: port,
        user: user,
        protocol: protocol,
        keyFile: keyFile,
        signIn: value,
        oldServer: oldServer,
        // Its proxy goes with it, and the note of one not taken.
        proxy: proxy,
        proxyNote: proxyNote,
      );
}

/// A saved session with somewhere to go. Never a leading dash: it reads as an
/// option (-oProxyCommand) wherever it is passed later.
bool puttyTakesHost(String? host) => host != null && host.isNotEmpty && !host.startsWith('-');

/// Ciphers and key exchanges PuTTY keeps below its warning line by default,
/// for old servers alone.
const _kOldCiphers = {'des', 'blowfish', 'arcfour'};
const _kOldKex = {'dh-group1-sha1'};

/// PuTTY's workarounds for old servers' bugs (the SSH-2 ones); a value of 2
/// is one forced on.
const _kOldServerBugs = ['BugHMAC2', 'BugDeriveKey2', 'BugRSAPad2', 'BugPKSessID2', 'BugOldGex2'];

/// Whether PuTTY's settings for a session ([values], by name) call for older
/// algorithms: an old cipher or key exchange above the `WARN` line of its
/// list, or a workaround for an old server forced on.
bool puttyWantsOldAlgorithms(Map<String, String> values) {
  bool ahead(String? list, Set<String> old) {
    if (list == null) return false;
    for (final item in list.split(',')) {
      final t = item.trim().toLowerCase();
      if (t == 'warn') return false;
      if (old.contains(t)) return true;
    }
    return false;
  }

  if (ahead(values['Cipher'], _kOldCiphers) || ahead(values['KEX'], _kOldKex)) return true;
  return _kOldServerBugs.any((b) => _number(values[b]) == 2);
}

/// A number as `reg query` writes a DWORD (`0x16`) or as text.
int? _number(String? value) {
  if (value == null) return null;
  final v = value.trim();
  if (v.toLowerCase().startsWith('0x')) return int.tryParse(v.substring(2), radix: 16);
  return int.tryParse(v);
}

/// The values of one session in `reg query`'s output, by name.
Map<String, String> puttyRegValues(String regOutput) {
  final out = <String, String>{};
  // (Spaces only: a value left empty must not run on into the next line.)
  final line = RegExp(r'^[ \t]+(\S+)[ \t]+REG_(?:SZ|EXPAND_SZ|DWORD)[ \t]*(.*?)\r?$', multiLine: true);
  for (final m in line.allMatches(regOutput)) {
    out[m.group(1)!] = m.group(2)!.trim();
  }
  return out;
}

/// The session [name] from `reg query`'s output for its key: null where it
/// has no address that can be taken, or is a kind other than SSH or Telnet
/// (serial, raw, rlogin). PuTTY takes `user@host` in its host field.
PuttySession? puttySessionFromValues(String name, Map<String, String> values) {
  var host = (values['HostName'] ?? '').trim();
  final protocol = switch ((values['Protocol'] ?? 'ssh').toLowerCase()) {
    'ssh' => 'ssh',
    'telnet' => 'telnet',
    _ => null,
  };
  if (protocol == null) return null;
  var user = (values['UserName'] ?? '').trim();
  final at = host.lastIndexOf('@');
  if (at > 0) {
    if (user.isEmpty) user = host.substring(0, at);
    host = host.substring(at + 1);
  }
  if (!puttyTakesHost(host)) return null;
  final port = _number(values['PortNumber']);
  final key = (values['PublicKeyFile'] ?? '').trim();
  final proxied = proxyFromPutty(values);
  // A Telnet session's proxy is not one the app dials through: kept in the note.
  final telnetProxy = protocol == 'telnet' && proxied.proxy != null;
  final proxyNote = telnetProxy ? 'PuTTY proxy: ${proxied.proxy!.kind.name}' : proxied.noteLine;
  return PuttySession(
    proxy: telnetProxy ? null : proxied.proxy,
    proxyNote: proxyNote == null ? null : sanitizeDisplayText(proxyNote, maxLen: 512),
    name: sanitizeDisplayText(name, maxLen: 255),
    host: host,
    port: port == null || port < 1 || port > 65535 ? (protocol == 'telnet' ? 23 : 22) : port,
    user: sanitizeDisplayText(user, maxLen: 255),
    protocol: protocol,
    keyFile: key.isEmpty ? null : key,
    oldServer: protocol == 'ssh' && puttyWantsOldAlgorithms(values),
  );
}

/// The most of a file read as a key: a key is a few kilobytes.
const _kMaxKeyBytes = 64 * 1024;

/// The text of the key file at [path] where it is a regular file on this
/// computer no larger than a key; null otherwise. Never a network path.
/// (Read when the sessions are listed, before anything is imported: a key
/// file named by PuTTY's own settings on this computer.)
Future<String?> _readKeyFile(String path) async {
  if (isNetworkPath(path)) return null;
  final stat = await FileStat.stat(path);
  if (stat.type != FileSystemEntityType.file || stat.size > _kMaxKeyBytes) return null;
  final bytes = <int>[];
  await for (final chunk in File(path).openRead(0, _kMaxKeyBytes + 1)) {
    bytes.addAll(chunk);
  }
  if (bytes.length > _kMaxKeyBytes) return null;
  // (A byte order mark or blank lines before the key are passed over.)
  final text = utf8.decode(bytes, allowMalformed: true);
  return (text.startsWith('\u{FEFF}') ? text.substring(1) : text).trimLeft();
}

/// How [session] signs in: whether its key file is here, and can be read
/// without a passphrase.
Future<PuttySignIn> puttyKeyState(PuttySession session) async {
  final path = session.keyFile;
  if (path == null) return PuttySignIn.password;
  if (isNetworkPath(path)) return PuttySignIn.keyAway;
  try {
    final text = await _readKeyFile(path);
    if (text == null) return PuttySignIn.keyMissing;
    if (text.startsWith('PuTTY-User-Key-File-')) {
      return PpkConverter.isEncrypted(text) ? PuttySignIn.keyLocked : PuttySignIn.keyFound;
    }
    // PuTTY reads only its own format; an OpenSSH key here is taken as it is.
    if (RegExp(r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----').hasMatch(text)) {
      return text.contains('ENCRYPTED') ? PuttySignIn.keyLocked : PuttySignIn.keyFound;
    }
    return PuttySignIn.keyMissing;
  } catch (_) {
    return PuttySignIn.keyMissing;
  }
}

/// [session]'s key as OpenSSH writes it, converted from PuTTY's format; null
/// where it is not here, has a passphrase or cannot be read.
Future<String?> puttyKeyPem(PuttySession session) async {
  final path = session.keyFile;
  if (path == null || session.signIn != PuttySignIn.keyFound) return null;
  try {
    final text = await _readKeyFile(path);
    if (text == null) return null;
    if (text.startsWith('PuTTY-User-Key-File-')) return PpkConverter.toPem(text);
    if (RegExp(r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----').hasMatch(text)) return text;
    return null;
  } catch (_) {
    return null;
  }
}

const _kSessionsKey = r'HKEY_CURRENT_USER\Software\SimonTatham\PuTTY\Sessions\';

/// PuTTY's saved sessions in this computer's registry (Windows), each with
/// how it signs in; empty where PuTTY has none.
Future<List<PuttySession>> readPuttyRegistrySessions() async {
  final result = await Process.run(windowsSystemProgram('reg.exe'), [
    'query',
    r'HKCU\Software\SimonTatham\PuTTY\Sessions',
  ]);
  if (result.exitCode != 0) return const [];
  final sessions = <PuttySession>[];
  for (final line in (result.stdout as String).split('\n')) {
    final key = line.trim();
    // Only the sessions' own keys are queried, nothing else.
    if (!key.startsWith(_kSessionsKey)) continue;
    final raw = key.substring(_kSessionsKey.length);
    if (raw.isEmpty || raw.contains(r'\') || raw == 'Default%20Settings') continue;
    String name;
    try {
      name = Uri.decodeComponent(raw);
    } catch (_) {
      name = raw;
    }
    final one = await Process.run(windowsSystemProgram('reg.exe'), ['query', key]);
    if (one.exitCode != 0) continue;
    final session = puttySessionFromValues(name, puttyRegValues(one.stdout as String));
    if (session != null) sessions.add(session.withSignIn(await puttyKeyState(session)));
  }
  return sessions;
}

/// The saved host [session] is already, where there is one: the same address
/// (in any case) and port, signed in to as the same user. A user that one of
/// them does not name (asked for at sign-in) is the same as any.
ConnectionWithDetails? puttySessionHere(PuttySession session, List<ConnectionWithDetails> saved) {
  final host = session.host.toLowerCase();
  for (final s in saved) {
    final c = s.connection;
    if (c.host.toLowerCase() != host || c.port != session.port) continue;
    final user = s.identity?.username ?? '';
    if (user.isEmpty || session.user.isEmpty || user == session.user) return s;
  }
  return null;
}

/// A session chosen to import, with Compatibility mode on or off for it.
typedef PuttyChoice = ({PuttySession session, bool compatibility});

/// Makes a host for each of [chosen], in [groupId] where given: its user in an
/// identity named [identityLabel] of the session's name, with its key where
/// the key file was read (converted from PuTTY's format, and kept encrypted as
/// every key is); a key that could not be read keeps its path in the host's
/// note. Returns how many were made, and each that failed with what kind of
/// error stopped it.
Future<({int added, List<({String name, String error})> failures})> importPuttySessions({
  required ConnectionCrudNotifier connections,
  required IdentityCrudNotifier identities,
  required List<PuttyChoice> chosen,
  required String Function(String name) identityLabel,
  String? groupId,
}) async {
  var added = 0;
  final failures = <({String name, String error})>[];
  for (final (:session, :compatibility) in chosen) {
    try {
      final pem = await puttyKeyPem(session);
      String? identityId;
      if (session.user.isNotEmpty) {
        identityId = await identities.create(
          label: identityLabel(session.name),
          username: session.user,
          authMethod: session.keyFile != null ? 'publicKey' : 'password',
          privateKeyPem: pem,
        );
      }
      final noteLines = [
        if (session.keyFile != null && (pem == null || identityId == null))
          'PuTTY key file: ${sanitizeDisplayText(session.keyFile!, maxLen: 512)}',
        if (session.proxyNote != null) session.proxyNote!,
      ];
      await connections.create(
        label: session.name,
        host: session.host,
        port: session.port,
        protocol: session.protocol,
        identityId: identityId,
        groupId: groupId,
        compatibilityMode: compatibility,
        note: noteLines.isEmpty ? null : noteLines.join('\n'),
        // Its proxy (5.0); a sign-in for it is chosen in the app.
        proxy: session.proxy?.encode(),
      );
      added++;
    } catch (e) {
      failures.add((name: session.name, error: errorKind(e)));
    }
  }
  return (added: added, failures: failures);
}
