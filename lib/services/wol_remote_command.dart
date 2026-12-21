import 'dart:typed_data';

import 'package:zestssh/services/wol_service.dart';

/// Why the command that sends a Wake-on-LAN packet from another host was not
/// made. Each is found before anything connects anywhere.
enum WolRemoteProblem {
  /// The address to wake is not a MAC address, or holds something besides
  /// its 12 hexadecimal digits and the marks written between them.
  badMacAddress,

  /// Where to send it is not an IPv4 address written as one. A name is never
  /// handed to the other host's shell, nor looked up for it.
  notAnIpv4Address,

  /// The port is not one (1 to 65535).
  badPort,
}

/// What the other host's command came to.
enum WolRemoteEnd {
  /// It ended well (exit status 0) and said which program sent the packet.
  sent,

  /// It found none of the programs that send one.
  noTool,

  /// It ended well but did not say it sent anything: the host ran something
  /// else (a forced command, a restricted shell).
  notRun,

  /// It ended with another exit status, or none.
  failed,
}

/// The command, or why there is none.
class WolRemoteCommandResult {
  const WolRemoteCommandResult._(this.command, this.problem, this.mac, this.address, this.port);

  /// The one line the other host's shell is given; null where [problem].
  final String? command;
  final WolRemoteProblem? problem;

  /// What went into it: the MAC address as `AA:BB:CC:DD:EE:FF`, the IPv4
  /// address as its four numbers, and the port.
  final String? mac;
  final String? address;
  final int? port;

  bool get ok => command != null;
}

/// Sending a Wake-on-LAN packet from another host (5.5, Wake through): an
/// always-on machine on the sleeping one's network (a Raspberry Pi, a NAS, a
/// router) that a device away from that network signs in to over SSH, where a
/// broadcast of the device's own would not get there (a VPN passes none).
///
/// The command is built here, and only from three values, each checked before
/// it is put in: the MAC address, as [WolService.macBytes] reads it and
/// written again as `AA:BB:CC:DD:EE:FF`; where to send to, an IPv4 address
/// read as its four numbers and written again from them (a name is refused,
/// never passed on); and the port, a number from 1 to 65535. Nothing else of
/// any host's settings goes into it, so it holds no character but letters,
/// digits and the fixed marks of the script, and never a quote of its own
/// that could end the one around the script.
///
/// It is one line, `sh -c '...'`, so that whatever shell the account has
/// (bash, zsh, fish, tcsh) hands the script to a POSIX sh. The script tries,
/// in this order, the first that is there: `wakeonlan`; `etherwake`, only
/// where the account is root already (it needs root, and nothing here ever
/// asks for a password or runs sudo); and `python3`, with a socket allowed to
/// broadcast. Each reads nothing (its input is /dev/null, and no terminal is
/// asked for), so none can wait at a prompt. A program that fails passes on
/// to the next. The script prints which program sent the packet
/// ([marker] and its name) and ends with 0; with none of them there it prints
/// [marker] `none` and ends with [noToolExit]; else it ends with 1.
abstract final class WolRemoteCommand {
  /// What the script prints before the name of the program that sent the
  /// packet, or `none`.
  static const marker = 'zestssh-wol:';

  /// The exit status of the script where none of the programs is there.
  static const noToolExit = 3;

  /// The programs it tries, in their order.
  static const tools = ['wakeonlan', 'etherwake', 'python3'];

  /// What a MAC address may be written with: its hexadecimal digits and the
  /// marks people put between them (`:`, `-`, `.`, a space).
  static final _macWriting = RegExp(r'^[0-9A-Fa-f:.\- ]+$');

  /// An IPv4 address as four numbers and three dots, nothing else.
  static final _ipv4 = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$');

  /// Every character the finished command may hold. A last check: the
  /// values that go into it can only hold digits, `A` to `F`, `:` and `.`.
  static final _commandCharacters = RegExp(r'''^sh -c '[A-Za-z0-9 ,.:;=&|<>/()\[\]{}*"$_+\-]+'$''');

  /// The MAC address [mac] as `AA:BB:CC:DD:EE:FF`, or null where it is not
  /// one, or holds anything but its digits and the marks between them.
  static String? normalizedMac(String mac) {
    final text = mac.trim();
    if (!_macWriting.hasMatch(text)) return null;
    final bytes = WolService.macBytes(text);
    if (bytes == null) return null;
    return [for (final b in bytes) b.toRadixString(16).padLeft(2, '0').toUpperCase()].join(':');
  }

  /// The four numbers of the IPv4 address [address], or null where it is not
  /// one written as such (a name, an IPv6 address, a number over 255). An
  /// empty one is every machine on the network, [WolService.defaultBroadcast].
  static List<int>? ipv4Of(String address) {
    final text = address.trim();
    final m = _ipv4.firstMatch(text.isEmpty ? WolService.defaultBroadcast : text);
    if (m == null) return null;
    final parts = [for (var i = 1; i <= 4; i++) int.parse(m.group(i)!)];
    return parts.every((p) => p <= 255) ? parts : null;
  }

  /// The command that sends the packet for [macAddress] to [address] on
  /// [port] from the host it runs on, or why there is none.
  static WolRemoteCommandResult build({
    required String macAddress,
    String address = WolService.defaultBroadcast,
    int port = WolService.defaultPort,
  }) {
    final mac = normalizedMac(macAddress);
    if (mac == null) return const WolRemoteCommandResult._(null, WolRemoteProblem.badMacAddress, null, null, null);
    final ip = ipv4Of(address);
    if (ip == null) return WolRemoteCommandResult._(null, WolRemoteProblem.notAnIpv4Address, mac, null, null);
    if (port < 1 || port > 65535) return WolRemoteCommandResult._(null, WolRemoteProblem.badPort, mac, ip.join('.'), null);
    final command = _script(WolService.macBytes(mac)!, mac, ip, port);
    return WolRemoteCommandResult._(command, null, mac, ip.join('.'), port);
  }

  static String _script(Uint8List macBytes, String mac, List<int> ip, int port) {
    final dotted = ip.join('.');
    // Python with no quote in it: the packet's bytes and the address as
    // lists of numbers (inet_ntoa makes the address's text).
    final python = 'import socket as s;k=s.socket(s.AF_INET,s.SOCK_DGRAM);'
        'k.setsockopt(s.SOL_SOCKET,s.SO_BROADCAST,1);'
        'k.sendto(bytes([255]*6+[${macBytes.join(',')}]*16),(s.inet_ntoa(bytes([${ip.join(',')}])),$port))';
    final body = [
      'f=0',
      'if command -v wakeonlan >/dev/null 2>&1; then f=1; '
          'wakeonlan -i $dotted -p $port $mac </dev/null && { echo ${marker}wakeonlan; exit 0; }; fi',
      'if command -v etherwake >/dev/null 2>&1 && [ "\$(id -u)" = 0 ]; then f=1; '
          'etherwake -b $mac </dev/null && { echo ${marker}etherwake; exit 0; }; fi',
      'if command -v python3 >/dev/null 2>&1; then f=1; '
          'python3 -c "$python" </dev/null && { echo ${marker}python3; exit 0; }; fi',
      'if [ \$f = 0 ]; then echo ${marker}none; exit $noToolExit; fi',
      'exit 1',
    ].join('; ');
    final command = "sh -c '$body'";
    // Never reached with the values above; kept so that no later change can
    // put a quote, a backslash or a line end into what a shell is given.
    if (!_commandCharacters.hasMatch(command)) {
      throw StateError('The Wake-on-LAN command holds a character it may not');
    }
    return command;
  }

  /// What the script's run came to, from its exit status [exitCode] (null:
  /// none was given) and what it printed ([output]); [tool] is the program
  /// that sent the packet, where it was [WolRemoteEnd.sent].
  static ({WolRemoteEnd end, String? tool}) endOf({required int? exitCode, required String output}) {
    final said = {
      for (final line in output.split(RegExp(r'\r?\n')))
        if (line.trim().startsWith(marker)) line.trim().substring(marker.length),
    };
    if (exitCode == 0) {
      for (final tool in tools) {
        if (said.contains(tool)) return (end: WolRemoteEnd.sent, tool: tool);
      }
      return (end: WolRemoteEnd.notRun, tool: null);
    }
    if (exitCode == noToolExit && said.contains('none')) return (end: WolRemoteEnd.noTool, tool: null);
    return (end: WolRemoteEnd.failed, tool: null);
  }
}
