// Keys typed on this computer's own keyboard reach a remote screen: the app's
// runner, the Flutter engine's key events, the app's view (ScreenView) and
// keyboard, the Rust engine, a real VNC server. A person's keystrokes are
// stood in for by the operating system's own input (another process, with
// SendInput, the hardware's scan codes), so the key events are the ones a
// real keyboard gives the app, not ones a test makes.
//
//   flutter test integration_test/screen_keys_run_test.dart -d windows \
//     --dart-define=ZS_KEYS_VNC=<host>:<port> --dart-define=ZS_KEYS_DIR=<folder>
//
// The server: tool/vnc_keys_lab.sh in WSL. The typist: tool/vnc_keys_typist.ps1
// with -Dir the same folder, started first; it says what the server got after
// each phase. ZS_KEYS_DIR is where the test and the typist meet: the test
// writes `ready-<phase>` once the picture is there, the typist answers with
// `typed-<phase>` once it has typed. Every key event the view got is printed
// as a `ZSKEY` line, and where the keyboard was as `ZSFOCUS`. Without
// ZS_KEYS_VNC and ZS_KEYS_DIR the test does nothing.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_native/screen.dart';
import 'package:zestssh/features/screens/model/screen_options.dart';
import 'package:zestssh/features/screens/session/screen_shell_service.dart';
import 'package:zestssh/features/screens/session/screen_target.dart';
import 'package:zestssh/features/screens/view/screen_controller.dart';
import 'package:zestssh/features/screens/view/screen_view.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/services/ssh_service.dart';

const _server = String.fromEnvironment('ZS_KEYS_VNC');
const _dir = String.fromEnvironment('ZS_KEYS_DIR');

// Through an SSH host, as a screen with Connect via is opened: ZS_KEYS_VNC is
// then the server as that host sees it (127.0.0.1:5920).
const _sshHost = String.fromEnvironment('ZS_KEYS_SSH_HOST');
const _sshPort = int.fromEnvironment('ZS_KEYS_SSH_PORT', defaultValue: 2240);
const _sshUser = String.fromEnvironment('ZS_KEYS_SSH_USER', defaultValue: 'alex');
const _sshPassword = String.fromEnvironment('ZS_KEYS_SSH_PASSWORD');

/// The phases the typist types in, as ZS_KEYS_PHASES lists them: connected (no
/// click), clicked, and system (the system keys taken, as full screen with
/// Send system keys has them, the computer's keyboard hook installed).
const _phases = String.fromEnvironment('ZS_KEYS_PHASES', defaultValue: 'connected,clicked');

class _NoCertificates implements ScreenTrust {
  @override
  Future<String?> pinned() async => null;
  @override
  Future<bool> ask(ScreenCertificate presented, {String? previous}) async => false;
  @override
  Future<void> remember(ScreenCertificate cert) async {}
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('keys from the keyboard reach the remote, before and after a click on the picture', (tester) async {
    if (_server.isEmpty || _dir.isEmpty) {
      debugPrint('ZS_KEYS_VNC and ZS_KEYS_DIR are not set: nothing to run');
      return;
    }
    SharedPreferences.setMockInitialValues({});
    final (host, port) = (_server.split(':').first, int.parse(_server.split(':').last));
    final ScreenSession session;
    ScreenShellService? carried;
    if (_sshHost.isEmpty) {
      session = await ScreenSession.connectTrusting(
        ScreenConnectOptions.vnc(encodings: screenEncodingsFor(ScreenQuality.auto)),
        openChannel: () => openDirectScreenSocket(host, port, const Duration(seconds: 5)),
        trust: _NoCertificates(),
      );
    } else {
      carried = ScreenShellService(
        target: TcpTarget(host, port),
        trust: _NoCertificates(),
        carrier: SshService(
          host: _sshHost,
          port: _sshPort,
          username: _sshUser,
          password: _sshPassword,
          onHostKeyVerify: (_, _, _) async => true,
        ),
        carrierLabel: 'wsl-test',
      );
      await carried.connect();
      session = carried.session!;
      // ignore: avoid_print
      print('ZSFOCUS carried through SSH: ${carried.isEncryptedSsh}');
    }
    final controller = ScreenController(session);
    bool seen(KeyEvent e) {
      // ignore: avoid_print
      print('ZSKEY ${e.runtimeType} physical=0x${e.physicalKey.usbHidUsage.toRadixString(16)} '
          'logical=0x${e.logicalKey.keyId.toRadixString(16)} character=${e.character?.codeUnits} '
          'synthesized=${e.synthesized}');
      return false;
    }

    HardwareKeyboard.instance.addHandler(seen);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: ScreenView(controller: controller)),
    ));
    final sw = Stopwatch()..start();
    while (controller.framesShown == 0 && sw.elapsed < const Duration(seconds: 15)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    Future<void> phase(String name) async {
      final f = FocusManager.instance.primaryFocus;
      // ignore: avoid_print
      print('ZSFOCUS $name ${f?.debugLabel} texture=${controller.pictureTexture}');
      File('$_dir/ready-$name').writeAsStringSync('ready');
      final done = File('$_dir/typed-$name');
      final wait = Stopwatch()..start();
      while (!done.existsSync() && wait.elapsed < const Duration(seconds: 60)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
      // ignore: avoid_print
      print('ZSFOCUS $name after ${FocusManager.instance.primaryFocus?.debugLabel}');
    }

    for (final name in _phases.split(',')) {
      if (name == 'system') {
        controller.systemKeysWanted = true;
        final wait = Stopwatch()..start();
        while (!controller.keyGrab.grabbing && wait.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        // ignore: avoid_print
        print('ZSFOCUS system keys taken: ${controller.keyGrab.grabbing}');
      }
      await phase(name);
    }
    controller.systemKeysWanted = false;
    HardwareKeyboard.instance.removeHandler(seen);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    if (carried != null) {
      await carried.disconnect();
    } else {
      session.close();
    }
  }, timeout: const Timeout(Duration(minutes: 4)));
}
