import 'dart:convert';

import 'package:zestssh/services/hardware_token/ssh_agent_setup.dart' show encodePowerShellCommand;

// The ZestSSH Host's own screen server (version B, Windows): what the app reads to reach it. Kept apart
// from zest_host.dart, which finds a Host and keeps its screens, so that the screen session reads it
// with nothing of the database or the providers.

/// Where the Windows Host's own screen server (version B) writes what ZestSSH reads to reach it: its
/// port, its certificate's SHA-256 and a one-time secret, in a file only administrators and SYSTEM read,
/// written anew with the next secret as each is used. Read through SSH before every connection, never
/// kept. The app reads it from here and from nowhere a file names.
const kZestHostRdpConnectWindows = r'C:\ProgramData\ZestSSH Host\rdp-connect.json';

/// The Windows Host's folder: its host.json, its VNC password and its connect file are in it.
const kZestHostFolderWindows = r'C:\ProgramData\ZestSSH Host';

/// What [kZestHostFolderCheck] prints before the folder's security descriptor.
const _folderSaid = 'zestssh-host-folder';

/// What is asked of a Windows computer before anything in [kZestHostFolderWindows] is believed: the
/// folder's security descriptor, in SDDL (its owner and who may do what, by SID, the same in every
/// language Windows speaks). Any account can make a folder in ProgramData, so a folder of that name
/// where the Host is not installed may be another account's, with files that name its own screen
/// server. The Host makes the folder Administrators' and SYSTEM's alone when it installs, and moves
/// aside one that was there before and is not ([zestHostFolderIsOwn] holds to the same rule).
///
/// A fixed script, by -EncodedCommand so that cmd and PowerShell (either may be the SSH shell) take
/// it alike; it uses a cmdlet and a property only, which PowerShell allows in every language mode.
final kZestHostFolderCheck = 'powershell.exe -NoProfile -NonInteractive -EncodedCommand '
    '${encodePowerShellCommand("\$ProgressPreference = 'SilentlyContinue'; "
        "'$_folderSaid ' + (Get-Acl -LiteralPath '$kZestHostFolderWindows').Sddl")}';

/// Rights that change what is in a folder or who may: add a file or a folder, write extended
/// attributes, delete what is in it, write attributes, delete, change its rights, take it over, and
/// all or write as generic rights (the Host's own list).
const _folderWrites = 0x2 | 0x4 | 0x10 | 0x40 | 0x100 | 0x10000 | 0x40000 | 0x80000 | 0x10000000 | 0x40000000;

/// The two letter rights of SDDL, as a folder's mask.
const _sddlRights = {
  'GA': 0x10000000, 'GR': 0x80000000, 'GW': 0x40000000, 'GX': 0x20000000, //
  'RC': 0x20000, 'SD': 0x10000, 'WD': 0x40000, 'WO': 0x80000, //
  'CC': 0x1, 'DC': 0x2, 'LC': 0x4, 'SW': 0x8, 'RP': 0x10, 'WP': 0x20, 'DT': 0x40, 'LO': 0x80, 'CR': 0x100, //
  'FA': 0x1F01FF, 'FR': 0x120089, 'FW': 0x120116, 'FX': 0x1200A0, //
};

/// Administrators and SYSTEM, as SDDL writes them.
const _folderTrusted = {'BA', 'SY', 'S-1-5-32-544', 'S-1-5-18'};

/// Whether [said], what [kZestHostFolderCheck] printed, shows the Host's folder as the Host keeps it:
/// owned by Administrators or SYSTEM, and nobody else allowed to change what is in it or its rights
/// (CREATOR OWNER's rights go to whoever makes something in it, which then can only be one of them).
/// Anything not read as that is not: nothing printed, a rule not understood, and anything of the
/// descriptor not read to its end (a conditional entry, a kind of entry not known, text after it), so
/// that no rule can hide behind one this reads past.
bool zestHostFolderIsOwn(String? said) {
  final m = RegExp('$_folderSaid ' r'([^\r\n]*)').firstMatch(said ?? '');
  if (m == null) return false;
  // The whole descriptor, as Windows writes it, to its end: owner, group, DACL, then a SACL, every entry
  // a plain one (no parentheses inside it, which a conditional entry has).
  final whole = RegExp('^O:($_sddlSid)(?:G:$_sddlSid)?D:([A-Z_]*)($_sddlEntries)(?:S:[A-Z_]*$_sddlEntries)?\$')
      .firstMatch(m.group(1)!.trim());
  if (whole == null || !_folderTrusted.contains(whole.group(1))) return false;
  // The DACL's flags (protected, inherited); NO_ACCESS_CONTROL (a null DACL) lets everyone do everything.
  if (!RegExp(r'^(?:P|AI|AR)*$').hasMatch(whole.group(2)!)) return false;
  for (final entry in RegExp(r'\(([^()]*)\)').allMatches(whole.group(3)!)) {
    // Type, flags, rights, object, inherited object, SID: a part more (a condition, an attribute) or
    // less is an entry not understood.
    final parts = entry.group(1)!.split(';');
    if (parts.length != 6) return false;
    final [type, flags, rights, object, inheritedObject, sid] = parts;
    if (!RegExp(r'^(?:[A-Z]{2})*$').hasMatch(flags) || !RegExp('^$_sddlSid\$').hasMatch(sid)) return false;
    final objectEntry = type == 'OA' || type == 'OD';
    if (!objectEntry && (object.isNotEmpty || inheritedObject.isNotEmpty)) return false;
    if (objectEntry && !(_sddlGuid.hasMatch(object) && _sddlGuid.hasMatch(inheritedObject))) return false;
    // A denial takes nothing away from this rule; an allowing one is read for what it lets do; any other
    // kind of entry is not understood.
    if (type == 'D' || type == 'OD') continue;
    if (type != 'A' && type != 'OA') return false;
    final mask = _sddlMask(rights);
    if (mask == null) return false;
    if (_folderTrusted.contains(sid) || sid == 'CO' || sid == 'S-1-3-0') continue;
    if (mask & _folderWrites != 0) return false;
  }
  return true;
}

/// A SID as SDDL writes it: a full one or two letters.
const _sddlSid = r'(?:S-1-[0-9]+(?:-[0-9]+)*|[A-Z]{2})';

/// A list of plain SDDL entries, each in parentheses with none inside it.
const _sddlEntries = r'(?:\([^()]*\))*';

/// An object entry's GUID, or none.
final _sddlGuid = RegExp(r'^(?:[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})?$');

/// [rights] of an SDDL entry as a mask: a number, or two letter rights one after another; null where a
/// part of it is not known.
int? _sddlMask(String rights) {
  if (rights.startsWith('0x') || rights.startsWith('0X')) return int.tryParse(rights.substring(2), radix: 16);
  if (rights.isEmpty || rights.length.isOdd) return null;
  var mask = 0;
  for (var i = 0; i < rights.length; i += 2) {
    final bit = _sddlRights[rights.substring(i, i + 2)];
    if (bit == null) return null;
    mask |= bit;
  }
  return mask;
}

/// The name of the Host's own screen server in host.json's screens.
const kZestHostOwnKind = 'zestssh-rdp';

/// What is asked of the SSH host where the connect file was not read: the groups of the account signed
/// in as (Windows' whoami, which answers in cmd and in PowerShell alike).
const kZestHostAdminProbe = 'whoami /groups';

/// The Administrators group's SID, the same in every language Windows speaks.
const kAdministratorsSid = 'S-1-5-32-544';

/// The fewest and the most seconds the Host gives the person at the screen to answer (its helper holds a
/// question to them whatever it is told).
const kZestHostAskSecondsLeast = 5;
const kZestHostAskSecondsMost = 120;

/// What the Host's own screen server said of itself in its connect file, as far as it is taken: a port,
/// 64 hex digits and 64 hex digits, and whether the person at the screen is asked first. The server is
/// always this computer's (127.0.0.1).
class ZestHostRdpConnect {
  const ZestHostRdpConnect(
      {required this.port, required this.certificateSha256, required this.secret, this.attended, this.askSeconds});

  final int port;

  /// The SHA-256 of the server's certificate (lowercase hex): the only certificate the session takes.
  final String certificateSha256;

  /// Good for one sign-in. Never logged, never kept.
  final String secret;

  /// Whether the person at the screen is asked before the screen is sent (attended mode); null where
  /// the file does not say (a server from before it did).
  final bool? attended;

  /// Attended: how many seconds the person has to answer ([kZestHostAskSecondsLeast] to
  /// [kZestHostAskSecondsMost]); null where the file does not say.
  final int? askSeconds;

  static final _hex64 = RegExp(r'^[0-9a-fA-F]{64}$');

  /// [text] as the Host writes it; null where it is not that (anything else in it is not looked at).
  static ZestHostRdpConnect? parse(String text) {
    if (text.length > 1024) return null;
    final Object? json;
    try {
      json = jsonDecode(text.trim().replaceFirst('\ufeff', ''));
    } catch (_) {
      return null;
    }
    if (json is! Map || json['zestsshHostRdp'] != 1) return null;
    final port = json['port'];
    final sha = json['certificateSha256'];
    final secret = json['secret'];
    if (port is! int || port < 1 || port > 65535) return null;
    if (sha is! String || !_hex64.hasMatch(sha) || secret is! String || !_hex64.hasMatch(secret)) return null;
    final attended = json['attended'];
    final ask = json['askSeconds'];
    return ZestHostRdpConnect(
      port: port,
      certificateSha256: sha.toLowerCase(),
      secret: secret,
      attended: attended is bool ? attended : null,
      askSeconds: ask is int ? ask.clamp(kZestHostAskSecondsLeast, kZestHostAskSecondsMost) : null,
    );
  }

  @override
  String toString() => 'ZestHostRdpConnect(127.0.0.1:$port, certificate $certificateSha256'
      '${attended == true ? ', attended ${askSeconds ?? '?'} s' : ''})';
}

/// Why the connect file was not read.
enum ZestHostRdpUnread {
  /// It is not there, or not one: the server is not running (not turned on, nobody at the console), or
  /// the account's group list could not be read.
  notThere,

  /// The account ZestSSH signs in as is not an administrator there, and only administrators read it.
  notAdmin,

  /// The Host's folder is not the Host's own ([zestHostFolderIsOwn]): another account may have written
  /// the file, so nothing in it is used.
  notOwn,
}

/// The connect file as it was read, or why it was not.
class ZestHostRdpRead {
  const ZestHostRdpRead.read(ZestHostRdpConnect this.connect) : unread = null;
  const ZestHostRdpRead.unread(ZestHostRdpUnread this.unread) : connect = null;

  final ZestHostRdpConnect? connect;
  final ZestHostRdpUnread? unread;
}

/// The Host's own screen server's connect file, read through [run] from its one place
/// ([kZestHostRdpConnectWindows]). Where it is not read, the account's groups are asked for
/// ([kZestHostAdminProbe]): an account that is not in Administrators cannot read it, whatever runs.
/// A file that was read is used only where its folder is the Host's own ([kZestHostFolderCheck]).
Future<ZestHostRdpRead> readZestHostRdpConnect(Future<String?> Function(String command) run) async {
  final out = await run('type "$kZestHostRdpConnectWindows"');
  final connect = out == null || out.isEmpty ? null : ZestHostRdpConnect.parse(out);
  if (connect != null) {
    if (!zestHostFolderIsOwn(await run(kZestHostFolderCheck))) return const ZestHostRdpRead.unread(ZestHostRdpUnread.notOwn);
    return ZestHostRdpRead.read(connect);
  }
  final groups = await run(kZestHostAdminProbe);
  // (Nothing said: not known, said as not there, whose words name the admin as well.)
  if (groups != null && groups.trim().isNotEmpty && !groups.contains(kAdministratorsSid)) {
    return const ZestHostRdpRead.unread(ZestHostRdpUnread.notAdmin);
  }
  return const ZestHostRdpRead.unread(ZestHostRdpUnread.notThere);
}
