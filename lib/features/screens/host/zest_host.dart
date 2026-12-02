import 'dart:convert';

import 'package:zestssh/database/database.dart' show Connection;
import 'package:zestssh/database/daos/connections_dao.dart';
import 'package:zestssh/features/screens/host/zest_host_connect.dart';
import 'package:zestssh/features/screens/model/screen_options.dart';
import 'package:zestssh/models/enums.dart' show ConnectionProtocol;
import 'package:zestssh/providers/connection_providers.dart' show ConnectionCrudNotifier;
import 'package:zestssh/providers/identity_providers.dart' show IdentityCrudNotifier;
import 'package:zestssh/utils/type_name.dart';

/// The ZestSSH Host (5.0, step 6.1; docs/host/zestssh-host-design.md): a computer made ready so that its
/// screen opens in ZestSSH through SSH only. Finding it is the person's to ask ("Find its screen", on an
/// SSH host): nothing is read from a host they did not ask about. Its host.json is read through SSH, and
/// the screen it names is kept as a screen of that host (a VNC or RDP host whose carrier is the SSH host,
/// its target 127.0.0.1 and the port the file names), its VNC password read through SSH and kept as a
/// key, as a screen's password is kept. From then on the screen is one tap in the host's menu, as any
/// screen of a host is (screensOfHostProvider).
///
/// What the file says is not trusted further than that: a screen is only ever on the computer itself
/// (127.0.0.1), its port a port, and the password is read from the Host's own place for it, never from a
/// path the file names (a command is made of nothing the file says).

/// Where the Host keeps its file and its VNC password, on Windows and elsewhere.
const kZestHostFileWindows = r'C:\ProgramData\ZestSSH Host\host.json';
const kZestHostSecretWindows = r'C:\ProgramData\ZestSSH Host\vnc-password';
const kZestHostFileUnix = '/etc/zestssh-host/host.json';
const kZestHostSecretUnix = '/etc/zestssh-host/vnc-password';

/// Where the Linux Host's VNC server listens (6.2): a Unix socket in the folder of the account ZestSSH
/// signs in as, which only that account enters; reached through SSH (direct-streamlocal), VNC's security
/// None there. A socket anywhere else is not followed.
const kZestHostSocketUnix = '~/.zestssh-host/vnc.sock';

/// The most of host.json read: it is a few lines.
const kZestHostFileMax = 16 * 1024;

/// A screen the Host offers.
class ZestHostScreen {
  const ZestHostScreen(
      {required this.protocol, required this.port, required this.hasSecret, this.socket, this.ownServer = false});

  /// The Windows Host's own screen server (version B): an RDP screen whose port, certificate and
  /// one-time secret are read from its connect file before every connection ([ZestHostRdpConnect]).
  final bool ownServer;

  /// vnc or rdp ([ConnectionProtocol]'s names).
  final String protocol;
  final int port;

  /// The Unix socket it listens on, in place of [port] ([kZestHostSocketUnix], the Linux Host's).
  final String? socket;

  /// Its password is in the Host's place for it (a VNC screen on Windows).
  final bool hasSecret;
}

/// What a computer's ZestSSH Host says of itself.
class ZestHostInfo {
  const ZestHostInfo({required this.windows, required this.version, required this.attended, required this.screens});

  final bool windows;
  final String version;

  /// The person at the computer is asked first (attended mode).
  final bool attended;
  final List<ZestHostScreen> screens;

  /// The screen to open: the Host's own server where it offers one (IT turned it on), else VNC where
  /// there is one (it shows the console), else the first.
  ZestHostScreen? get preferred =>
      screens.where((s) => s.ownServer).firstOrNull ??
      screens.where((s) => s.protocol == 'vnc').firstOrNull ??
      screens.firstOrNull;

  /// [text] as the Host writes it, read on a computer that is Windows or not ([windows]); null where it is
  /// not the Host's file, or names no screen ZestSSH may open.
  static ZestHostInfo? parse(String text, {required bool windows}) {
    if (text.length > kZestHostFileMax) return null;
    final Object? json;
    try {
      // (Windows PowerShell may begin it with a byte order mark.)
      json = jsonDecode(text.trim().replaceFirst('\ufeff', ''));
    } catch (_) {
      return null;
    }
    if (json is! Map || json['zestsshHost'] != 1) return null;
    final version = json['version'];
    final secretPath = windows ? kZestHostSecretWindows : kZestHostSecretUnix;
    final screens = <ZestHostScreen>[];
    final attended = json['mode'] == 'attended';
    final listed = json['screens'];
    if (listed is List) {
      for (final s in listed) {
        if (s is! Map) continue;
        final kind = s['kind'];
        final port = s['port'];
        final host = s['host'];
        // The Linux Host's: its socket, at its own place only.
        if (!windows && kind == 'vnc' && s['socket'] == kZestHostSocketUnix) {
          screens.add(const ZestHostScreen(protocol: 'vnc', port: 5900, hasSecret: false, socket: kZestHostSocketUnix));
          continue;
        }
        if (kind != 'vnc' && kind != 'rdp' && kind != kZestHostOwnKind) continue;
        if (port is! int || port < 1 || port > 65535) continue;
        // Only the computer itself: a file that names another address is not followed.
        if (host != '127.0.0.1' && host != 'localhost' && host != '::1') continue;
        // The Host's own server: Windows only (its connect file is there).
        if (kind == kZestHostOwnKind) {
          if (windows) screens.add(ZestHostScreen(protocol: 'rdp', port: port, hasSecret: false, ownServer: true));
          continue;
        }
        // Windows' own Remote Desktop never asks the person at the screen: not a screen of an attended
        // Host (which refuses to offer it; a file that names it anyway is not followed).
        if (kind == 'rdp' && attended) continue;
        screens.add(ZestHostScreen(protocol: kind as String, port: port, hasSecret: kind == 'vnc' && s['secret'] == secretPath));
      }
    }
    if (screens.isEmpty) return null;
    return ZestHostInfo(
      windows: windows,
      version: version is String && version.length <= 32 ? version : '',
      attended: attended,
      screens: screens,
    );
  }
}

/// Runs [command] on the SSH host and gives what it printed, or null where it failed.
typedef ZestHostRun = Future<String?> Function(String command);

/// A host.json was found on Windows in a folder that is not the Host's own ([zestHostFolderIsOwn]):
/// another account may have written it, so nothing in it is followed.
class ZestHostFolderNotOwn implements Exception, HasTypeName {
  const ZestHostFolderNotOwn();

  @override
  String get typeName => 'ZestHostFolderNotOwn';

  @override
  String toString() => "ZestHostFolderNotOwn: $kZestHostFolderWindows is not Administrators' and SYSTEM's alone";
}

/// The Host on the computer [run] reaches, or null where it has none: its file read as Windows' cmd
/// reads a file, then as a POSIX shell does (a computer answers one of them). On Windows the file is
/// believed only where its folder is the Host's own, and [ZestHostFolderNotOwn] is thrown where it is
/// not. (Elsewhere its place is in /etc, which only root changes.)
Future<ZestHostInfo?> findZestHost(ZestHostRun run) async {
  for (final windows in [true, false]) {
    final out = await run(windows ? 'type "$kZestHostFileWindows"' : 'cat $kZestHostFileUnix');
    if (out == null || out.isEmpty) continue;
    final info = ZestHostInfo.parse(out, windows: windows);
    if (info == null) continue;
    if (windows && !zestHostFolderIsOwn(await run(kZestHostFolderCheck))) throw const ZestHostFolderNotOwn();
    return info;
  }
  return null;
}

/// [screen]'s VNC password, read through SSH from the Host's place for it; null where it has none or what
/// was read is not one (a VNC password is 1 to 8 printable characters).
Future<String?> readZestHostSecret(ZestHostRun run, ZestHostInfo info, ZestHostScreen screen) async {
  if (!screen.hasSecret) return null;
  final out = await run(info.windows ? 'type "$kZestHostSecretWindows"' : 'cat $kZestHostSecretUnix');
  final password = out?.trim();
  if (password == null || password.isEmpty || password.length > 8) return null;
  if (!RegExp(r'^[\x21-\x7e]+$').hasMatch(password)) return null;
  return password;
}

/// Keeps [screen] as a screen of the SSH host [ssh], named [label], and gives its id: the one it has
/// already where there is one (the same kind, through the same host, to the same port), its password
/// kept anew where it changed; else a new one in [ssh]'s group, its password a key of its own.
Future<String> keepZestHostScreen({
  required Connection ssh,
  required ZestHostScreen screen,
  required String? password,
  required String label,
  required ConnectionsDao connections,
  required ConnectionCrudNotifier connectionCrud,
  required IdentityCrudNotifier identityCrud,
  required Future<String?> Function(String identityId) passwordOf,
}) async {
  final all = await connections.getAll();
  // (A socket screen is the one to that socket; a TCP one the one to that port and no socket.)
  bool sameTarget(Connection c) {
    final options = ScreenOptions.decode(c.screenOptions);
    final onSocket = options.target == ScreenTargetKind.unix && (options.socket ?? '').isNotEmpty;
    final socket = screen.socket;
    if (socket != null) return onSocket && options.socket == socket;
    // (The Host's own server is the one marked so; its port is read anew at each connection.)
    if (screen.ownServer || options.zestHost) return screen.ownServer && options.zestHost;
    return !onSocket && (c.host == '127.0.0.1' || c.host == 'localhost') && c.port == screen.port;
  }

  final existing =
      all.where((c) => c.connectViaId == ssh.id && c.protocol == screen.protocol && sameTarget(c)).firstOrNull;
  Future<String?> newKey() async => password == null
      ? null
      // (A key has a user name; VNC's password sign-in has none and reads none.)
      : identityCrud.create(label: 'VNC $label', username: 'vnc', authMethod: 'password', password: password);
  if (existing != null) {
    final kept = existing.identityId;
    if (password != null && (kept == null || await passwordOf(kept) != password)) {
      await connectionCrud.update(id: existing.id, identityId: await newKey());
    }
    return existing.id;
  }
  final socket = screen.socket;
  return connectionCrud.create(
    label: label,
    host: '127.0.0.1',
    port: screen.port,
    protocol: screen.protocol == 'rdp' ? ConnectionProtocol.rdp.name : ConnectionProtocol.vnc.name,
    connectViaId: ssh.id,
    groupId: ssh.groupId,
    identityId: await newKey(),
    // A new host's options, as the editor starts from: this device's clipboard goes to the remote
    // only on a paste, for each kind of the Host's screens.
    screenOptions: socket != null
        ? ScreenOptions.forNewHost.copyWith(target: ScreenTargetKind.unix, socket: socket).encode()
        : screen.ownServer
            ? ScreenOptions.forNewHost.copyWith(zestHost: true).encode()
            : null,
  );
}
