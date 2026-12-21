import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/services/wol_remote_command.dart';

/// The command Wake through (5.5) runs on the host that sends the packet:
/// made only of a MAC address written again as AA:BB:CC:DD:EE:FF, an IPv4
/// address written again from its numbers, and a port number. Anything else
/// in any of them is refused before anything connects.
void main() {
  const mac = '00:00:5E:00:53:01'; // The documentation range of MAC addresses (RFC 7042).

  String command({String m = mac, String address = '192.0.2.255', int port = 9}) {
    final built = WolRemoteCommand.build(macAddress: m, address: address, port: port);
    expect(built.problem, isNull, reason: 'built for $m $address $port');
    return built.command!;
  }

  test('the whole command, as the other host is given it', () {
    expect(
      command(),
      "sh -c 'f=0; "
      'if command -v wakeonlan >/dev/null 2>&1; then f=1; '
      'wakeonlan -i 192.0.2.255 -p 9 00:00:5E:00:53:01 </dev/null && { echo zestssh-wol:wakeonlan; exit 0; }; fi; '
      'if command -v etherwake >/dev/null 2>&1 && [ "\$(id -u)" = 0 ]; then f=1; '
      'etherwake -b 00:00:5E:00:53:01 </dev/null && { echo zestssh-wol:etherwake; exit 0; }; fi; '
      'if command -v python3 >/dev/null 2>&1; then f=1; '
      'python3 -c "import socket as s;k=s.socket(s.AF_INET,s.SOCK_DGRAM);'
      'k.setsockopt(s.SOL_SOCKET,s.SO_BROADCAST,1);'
      'k.sendto(bytes([255]*6+[0,0,94,0,83,1]*16),(s.inet_ntoa(bytes([192,0,2,255])),9))" </dev/null '
      '&& { echo zestssh-wol:python3; exit 0; }; fi; '
      'if [ \$f = 0 ]; then echo zestssh-wol:none; exit 3; fi; '
      "exit 1'",
    );
  });

  test('the programs are tried in their order: wakeonlan, then etherwake, then python3', () {
    final c = command();
    final wakeonlan = c.indexOf('wakeonlan -i');
    final etherwake = c.indexOf('etherwake -b');
    final python = c.indexOf('python3 -c');
    expect(wakeonlan, greaterThan(0));
    expect(etherwake, greaterThan(wakeonlan));
    expect(python, greaterThan(etherwake));
    // Each only where it is there.
    for (final tool in WolRemoteCommand.tools) {
      expect(c, contains('command -v $tool >/dev/null 2>&1'));
    }
  });

  test('etherwake runs only for an account that is root already: never sudo, never a password', () {
    final c = command();
    expect(c, contains('command -v etherwake >/dev/null 2>&1 && [ "\$(id -u)" = 0 ]'));
    expect(c, isNot(contains('sudo')));
    expect(c, isNot(contains('su ')));
    expect(c, isNot(contains('-S')));
    expect(c.toLowerCase(), isNot(contains('password')));
    // No program can wait at a prompt: each reads nothing.
    expect('</dev/null'.allMatches(c), hasLength(3));
  });

  test('python3 broadcasts, with the address and the packet as numbers, so its program holds no quote', () {
    final c = command(address: '198.51.100.255', port: 7);
    expect(c, contains('s.SO_BROADCAST,1'));
    expect(c, contains('bytes([255]*6+[0,0,94,0,83,1]*16)'));
    expect(c, contains('s.inet_ntoa(bytes([198,51,100,255])),7)'));
    expect(c, contains('wakeonlan -i 198.51.100.255 -p 7 00:00:5E:00:53:01'));
  });

  test('every way of writing a MAC address gives the same command, with AA:BB:CC:DD:EE:FF in it', () {
    final expected = command(m: 'AA:BB:CC:0D:0E:0F');
    expect(expected, contains(' AA:BB:CC:0D:0E:0F '));
    for (final spelling in [
      'aa:bb:cc:0d:0e:0f',
      'AA-BB-CC-0D-0E-0F',
      'aa-bb-cc-0d-0e-0f',
      'aabb.cc0d.0e0f',
      'AABBCC0D0E0F',
      'aabbcc0d0e0f',
      'aa bb cc 0d 0e 0f',
      '  AA:BB:CC:0D:0E:0F  ',
      'Aa:bB:cC:0d:0E:0f',
    ]) {
      expect(command(m: spelling), expected, reason: spelling);
      expect(WolRemoteCommand.normalizedMac(spelling), 'AA:BB:CC:0D:0E:0F', reason: spelling);
    }
  });

  group('refused before anything connects', () {
    test('a MAC address with anything in it but its digits and the marks between them', () {
      for (final bad in [
        'AA:BB:CC:DD:EE:FF; reboot',
        r'$(reboot)AABBCCDDEEFF',
        'AABBCCDDEEFF`id`',
        "AA:BB:CC:DD:EE:FF' ; id ; '",
        'AA:BB:CC:DD:EE:FF\nid',
        'AA:BB:CC:DD:EE:FF\rid',
        'AA:BB:CC:DD:EE:FF && id',
        'AA:BB:CC:DD:EE:FF|id',
        'AA:BB:CC:DD:EE:FF > /tmp/x',
        r'AA:BB:CC:DD:EE:FF\',
        'AA:BB:CC:DD:EE',
        'AA:BB:CC:DD:EE:FF:00',
        'GG:BB:CC:DD:EE:FF',
        '',
        '   ',
      ]) {
        final built = WolRemoteCommand.build(macAddress: bad);
        expect(built.problem, WolRemoteProblem.badMacAddress, reason: bad);
        expect(built.command, isNull, reason: bad);
      }
    });

    test('where to send to that is not an IPv4 address: a name is never passed on', () {
      for (final bad in [
        'wake.example.com',
        'localhost',
        '192.0.2.255; reboot',
        r'$(id)',
        '`id`',
        '192.0.2.255 -p 1',
        '192.0.2.255\nid',
        "192.0.2.255'",
        '::1',
        'ff02::1',
        '256.1.1.1',
        '192.0.2',
        '192.0.2.1.5',
        '0x7f.0.0.1',
        '1e2.0.0.1',
        '-192.0.2.1',
      ]) {
        final built = WolRemoteCommand.build(macAddress: mac, address: bad);
        expect(built.problem, WolRemoteProblem.notAnIpv4Address, reason: bad);
        expect(built.command, isNull, reason: bad);
      }
    });

    test('a port that is not one', () {
      for (final bad in [0, -1, 65536, 1 << 40]) {
        final built = WolRemoteCommand.build(macAddress: mac, port: bad);
        expect(built.problem, WolRemoteProblem.badPort, reason: '$bad');
        expect(built.command, isNull);
      }
      expect(WolRemoteCommand.build(macAddress: mac, port: 1).ok, isTrue);
      expect(WolRemoteCommand.build(macAddress: mac, port: 65535).ok, isTrue);
    });
  });

  test('an IPv4 address is written again from its numbers; none is every machine on the network', () {
    expect(command(address: ''), contains('wakeonlan -i 255.255.255.255 -p 9 '));
    expect(command(address: '   '), contains('wakeonlan -i 255.255.255.255 -p 9 '));
    // A leading zero is not read as octal by anyone: it is not written.
    expect(command(address: '192.168.001.005'), contains('wakeonlan -i 192.168.1.5 -p 9 '));
    expect(command(address: ' 192.0.2.44 '), contains('wakeonlan -i 192.0.2.44 -p 9 '));
    expect(WolRemoteCommand.build(macAddress: mac, address: '192.168.001.005').address, '192.168.1.5');
  });

  test('the command is one line with no quote, backslash or control character inside the script', () {
    for (final address in ['255.255.255.255', '192.0.2.1', '0.0.0.0']) {
      for (final port in [1, 9, 7, 65535]) {
        final c = command(address: address, port: port);
        expect(c, startsWith("sh -c '"));
        expect(c, endsWith("'"));
        final body = c.substring(7, c.length - 1);
        expect(body, isNot(contains("'")));
        expect(body, isNot(contains(r'\')));
        expect(body, isNot(contains('`')));
        expect(RegExp(r'[\x00-\x1f\x7f]').hasMatch(c), isFalse);
      }
    }
  });

  group('what the run came to', () {
    test('sent only where it ended with 0 and said which program sent it', () {
      for (final tool in WolRemoteCommand.tools) {
        final end = WolRemoteCommand.endOf(exitCode: 0, output: 'Sending magic packet\nzestssh-wol:$tool\n');
        expect(end.end, WolRemoteEnd.sent);
        expect(end.tool, tool);
      }
    });

    test('0 with nothing said is not sent: the host ran something else', () {
      expect(WolRemoteCommand.endOf(exitCode: 0, output: '').end, WolRemoteEnd.notRun);
      expect(WolRemoteCommand.endOf(exitCode: 0, output: 'This account is restricted.').end, WolRemoteEnd.notRun);
      expect(WolRemoteCommand.endOf(exitCode: 0, output: 'zestssh-wol:none').end, WolRemoteEnd.notRun);
    });

    test('none of the programs there', () {
      expect(WolRemoteCommand.endOf(exitCode: 3, output: 'zestssh-wol:none\n').end, WolRemoteEnd.noTool);
      // 3 from something else is a failure like any other.
      expect(WolRemoteCommand.endOf(exitCode: 3, output: '').end, WolRemoteEnd.failed);
    });

    test('any other exit status, or none, is not sent', () {
      for (final code in [1, 2, 4, 126, 127, 255, null]) {
        final end = WolRemoteCommand.endOf(exitCode: code, output: 'zestssh-wol:python3');
        expect(end.end, WolRemoteEnd.failed, reason: '$code');
        expect(end.tool, isNull);
      }
    });
  });
}
