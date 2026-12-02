// Remote screens: the account a team's session log names in its header
// before anything is dialled (ScreenShellService.keyAccount) is the one that
// really signs in. The ZestSSH Host's own screen server is signed in to as the
// Host's viewer with a one-time secret, never with the host's key: its header
// named the key's account all the same.
import 'package:flutter_test/flutter_test.dart';
import 'package:zest_native/screen.dart';
import 'package:zestssh/features/screens/model/screen_options.dart';
import 'package:zestssh/features/screens/session/screen_shell_service.dart';
import 'package:zestssh/features/screens/session/screen_target.dart';

class _Trust implements ScreenTrust {
  @override
  Future<String?> pinned() async => null;
  @override
  Future<bool> ask(ScreenCertificate presented, {String? previous}) async => true;
  @override
  Future<void> remember(ScreenCertificate cert) async {}
}

ScreenShellService _shell({ScreenProtocol protocol = ScreenProtocol.rdp, ScreenOptions options = ScreenOptions.defaults}) =>
    ScreenShellService(
      target: const DirectTlsTarget('192.168.10.30', 3389),
      trust: _Trust(),
      protocol: protocol,
      username: 'alex',
      domain: 'OFFICE',
      options: options,
    );

void main() {
  test("an RDP host with NLA: its key's account", () {
    expect(_shell().keyAccount, isNotNull);
    expect(_shell().keyAccount, contains('alex'));
  });

  test('without NLA, and for VNC: none (the server asks, not the app)', () {
    expect(_shell(options: const ScreenOptions(nla: false)).keyAccount, isNull);
    expect(_shell(protocol: ScreenProtocol.vnc).keyAccount, isNull);
  });

  test("the ZestSSH Host's own screen server: none, since its viewer signs in with a one-time secret, not the key",
      () {
    expect(_shell(options: const ScreenOptions(zestHost: true)).keyAccount, isNull);
  });
}
