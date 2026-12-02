import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_native/screen.dart';
import 'package:zest_ssh_core/dartssh2.dart' show SSHKeyPair;
import 'package:zestssh/features/screens/model/screen_options.dart';
import 'package:zestssh/features/screens/session/screen_errors.dart';
import 'package:zestssh/features/screens/session/screen_shell_service.dart';
import 'package:zestssh/features/screens/session/screen_target.dart';
import 'package:zestssh/services/ssh_service.dart';

/// The ZestSSH Host's own screen server (the Host's version B) against a real Windows computer with the
/// Host installed (OWNSCREEN=1), on the path the app takes for such a screen: a ScreenShellService over an
/// SshService signed in with an admin's key and no terminal, the connect file read through it, the tunnel
/// to the port it names, and the Rust engine with TLS alone, the file's certificate and its one-time
/// secret. Nothing of the secret is kept or logged.
///
/// Runs only where ZESTSSH_TEST_HOST_RDP_HOST names that computer (a test VM, never a real person's), with
/// ZESTSSH_TEST_HOST_RDP_USER (an administrator there) and ZESTSSH_TEST_HOST_RDP_KEY (the path of a
/// throwaway private key the Host was installed with). ZESTSSH_TEST_HOST_RDP_MODE says what the Host
/// does and so what is checked:
///
///   unattended    the screen and its pictures, twice in a row (a new secret read each time)
///   attended-no   the person is asked; nobody answers: refused as theirs (ZS-1833)
///   attended-yes  the person is asked; Yes is said on the computer (the runner's part): the screen
///
/// tool/host/test_windows_host_app_vm.ps1 installs the Host on the test VM, puts the test account's
/// session on its console, runs this for each mode and uninstalls.
void main() {
  final env = Platform.environment;
  final host = env['ZESTSSH_TEST_HOST_RDP_HOST'];
  final user = env['ZESTSSH_TEST_HOST_RDP_USER'];
  final keyPath = env['ZESTSSH_TEST_HOST_RDP_KEY'];
  final mode = env['ZESTSSH_TEST_HOST_RDP_MODE'] ?? 'unattended';
  final port = int.tryParse(env['ZESTSSH_TEST_HOST_RDP_SSH_PORT'] ?? '') ?? 22;
  final skip = host == null || user == null || keyPath == null
      ? 'ZESTSSH_TEST_HOST_RDP_HOST, _USER and _KEY are not set (tool/host/test_windows_host_app_vm.ps1)'
      : null;

  late List<String> log;
  late List<int?> waits;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    log = [];
    waits = [];
  });

  ScreenShellService screen() => ScreenShellService(
        target: const TcpTarget('127.0.0.1', 3390),
        protocol: ScreenProtocol.rdp,
        // (Not asked: the Host's screen takes the certificate its file names, and no other.)
        trust: const XProgramScreenTrust(),
        carrier: SshService(
          host: host!,
          port: port,
          username: user!,
          keyPairs: SSHKeyPair.fromPem(File(keyPath!).readAsStringSync()),
          onHostKeyVerify: (_, _, _) async => true,
          onLog: log.add,
        ),
        carrierLabel: 'test-vm',
        options: const ScreenOptions(zestHost: true),
        onLog: log.add,
        onWaitingForPerson: waits.add,
      );

  Future<ScreenFrame> firstFrame(ScreenSession s) async {
    final sw = Stopwatch()..start();
    while (sw.elapsed < const Duration(seconds: 15)) {
      final f = s.takeFrame();
      if (f != null) return f;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    fail('no picture within 15 s');
  }

  Future<void> seesTheScreen(ScreenShellService shell) async {
    final sw = Stopwatch()..start();
    await shell.connect();
    final info = shell.connectedInfo!;
    expect(info.width, greaterThan(0));
    expect(info.tls, isNotNull, reason: 'TLS, its certificate the file\'s');
    final frame = await firstFrame(shell.session!);
    final area = frame.tiles.fold<int>(0, (n, t) => n + t.width * t.height);
    expect(area, greaterThan(0));
    expect(frame.tiles.any((t) => t.pixels.any((b) => b != 0)), isTrue, reason: 'not all black');
    frame.free();
    expect(log.any((l) => l.startsWith("screen: Connected (RDP, the ZestSSH Host's own server, TLS")), isTrue, reason: '$log');
    // ignore: avoid_print
    print('the Host\'s own screen: ${info.width}x${info.height}, connected and a picture in ${sw.elapsedMilliseconds} ms');
    await shell.disconnect();
  }

  tearDown(() {
    // Nothing said holds a secret of 64 hex digits (the certificate's fingerprint is said once, as the
    // file names it, which is no secret).
    final secretLike = RegExp(r'(?<![0-9a-f])[0-9a-f]{64}(?![0-9a-f])');
    for (final line in log) {
      for (final m in secretLike.allMatches(line)) {
        expect(line.substring(m.start - 9 < 0 ? 0 : m.start - 9, m.start), contains('sha256'), reason: line);
      }
    }
  });

  test('unattended: the screen through SSH, held to the file\'s certificate, with its secret; and again, with the '
      'next', () async {
    await seesTheScreen(screen());
    await seesTheScreen(screen());
    expect(waits, isEmpty, reason: 'nobody is asked');
  }, skip: skip ?? (mode == 'unattended' ? null : 'ZESTSSH_TEST_HOST_RDP_MODE is $mode'));

  test('attended, nobody answers: the tab waited for the person, then the refusal is said as theirs (ZS-1833)',
      () async {
    final shell = screen();
    final e = await shell.connect().then<Object?>((_) => null, onError: (Object e) => e);
    expect(e, isA<ScreenFailure>().having((f) => f.hint, 'hint', 'said_no'), reason: '$e\n${log.join('\n')}');
    expect((e as ScreenFailure).code?.code, 'ZS-1833');
    expect(waits.first, isNotNull, reason: 'it said it waits for the person');
    expect(waits.last, isNull, reason: 'and then that it waits no more');
    // ignore: avoid_print
    print('attended, no answer: waited for the person (${waits.first} s), then $e');
  }, skip: skip ?? (mode == 'attended-no' ? null : 'ZESTSSH_TEST_HOST_RDP_MODE is $mode'));

  test('attended, Yes at the computer: the tab waited for the person, then the screen', () async {
    await seesTheScreen(screen());
    expect(waits.first, isNotNull);
    expect(waits.last, isNull);
  }, skip: skip ?? (mode == 'attended-yes' ? null : 'ZESTSSH_TEST_HOST_RDP_MODE is $mode'), timeout: const Timeout(Duration(minutes: 3)));
}
