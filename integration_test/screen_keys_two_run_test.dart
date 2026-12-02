// Two remote screens in the app's own panes (ScreenPane, as a computer's tabs
// show them), each reached through an SSH host as Connect via opens it, and
// keys typed on this computer's own keyboard (tool/vnc_keys_typist.ps1): the
// first screen, the second, the first again, the first again after a click.
// Each phase says where the keyboard was and what the server got.
//
//   flutter test integration_test/screen_keys_two_run_test.dart -d windows \
//     --dart-define=ZS_KEYS_VNC=127.0.0.1:5920 --dart-define=ZS_KEYS_DIR=<folder> \
//     --dart-define=ZS_KEYS_SSH_HOST=<wsl address> --dart-define-from-file=<the password's file>
//
// The typist with -Phases a,b,a2,a2-clicked. ZS_KEYS_LAYOUT=split shows both
// screens side by side, the one in front with the keyboard, as a split tab.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zest_native/screen.dart';
import 'package:zestssh/features/screens/desktop/screen_pane.dart';
import 'package:zestssh/features/screens/session/screen_clipboard.dart';
import 'package:zestssh/features/screens/session/screen_shell_service.dart';
import 'package:zestssh/features/screens/session/screen_target.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_service.dart';

const _server = String.fromEnvironment('ZS_KEYS_VNC');
const _dir = String.fromEnvironment('ZS_KEYS_DIR');
const _sshHost = String.fromEnvironment('ZS_KEYS_SSH_HOST');
const _sshPort = int.fromEnvironment('ZS_KEYS_SSH_PORT', defaultValue: 2240);
const _sshUser = String.fromEnvironment('ZS_KEYS_SSH_USER', defaultValue: 'alex');
const _sshPassword = String.fromEnvironment('ZS_KEYS_SSH_PASSWORD');
const _layout = String.fromEnvironment('ZS_KEYS_LAYOUT', defaultValue: 'tabs');

/// Each screen goes to full screen (the system keys taken, as Settings has
/// them by default) before the next phase: phases a-full and b-full.
const _full = bool.fromEnvironment('ZS_KEYS_FULL');

class _NoCertificates implements ScreenTrust {
  @override
  Future<String?> pinned() async => null;
  @override
  Future<bool> ask(ScreenCertificate presented, {String? previous}) async => false;
  @override
  Future<void> remember(ScreenCertificate cert) async {}
}

/// No clipboard of this computer's is read or written by the test.
class _Clipboard implements ScreenClipboardIo {
  @override
  Future<String?> read() async => null;
  @override
  Future<void> write(String text) async {}
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('two screens: keys reach each in turn, and the first again', (tester) async {
    if (_server.isEmpty || _dir.isEmpty || _sshHost.isEmpty) {
      debugPrint('ZS_KEYS_VNC, ZS_KEYS_DIR and ZS_KEYS_SSH_HOST are not set: nothing to run');
      return;
    }
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    ScreenPane.debugClipboard = _Clipboard();
    final (host, port) = (_server.split(':').first, int.parse(_server.split(':').last));

    Future<SessionState> open(String id) async {
      final shell = ScreenShellService(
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
        connectionId: 'c-$id',
      );
      await shell.connect();
      return SessionState(
        status: SessionStatus.connected,
        connectionId: 'c-$id',
        connectionLabel: 'screen $id',
        session: TerminalSession(
          id: 's-$id',
          connectionId: 'c-$id',
          terminal: Terminal(),
          shell: shell,
          startedAt: DateTime.now(),
        ),
      );
    }

    final inFront = ValueNotifier<String>('a');
    final sessions = ValueNotifier<Map<String, SessionState>>({'a': await open('a')});
    bool seen(KeyEvent e) {
      // ignore: avoid_print
      print('ZSKEY ${e.runtimeType} logical=0x${e.logicalKey.keyId.toRadixString(16)} '
          'character=${e.character?.codeUnits} synthesized=${e.synthesized} '
          'focus=${FocusManager.instance.primaryFocus?.debugLabel}');
      return false;
    }

    HardwareKeyboard.instance.addHandler(seen);
    Widget pane(String id, Map<String, SessionState> s, String front) => ScreenPane(
          key: ValueKey('pane-$id'),
          sessionId: 's-$id',
          sessionState: s[id]!,
          front: front == id,
          visible: _layout == 'split' || front == id,
        );
    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ValueListenableBuilder<Map<String, SessionState>>(
            valueListenable: sessions,
            builder: (_, s, _) => ValueListenableBuilder<String>(
              valueListenable: inFront,
              builder: (_, front, _) => _layout == 'split'
                  ? Row(children: [for (final id in s.keys) Expanded(child: pane(id, s, front))])
                  // As tabs: every pane kept, the one in front shown.
                  : IndexedStack(
                      index: s.keys.toList().indexOf(front),
                      children: [for (final id in s.keys) pane(id, s, front)],
                    ),
            ),
          ),
        ),
      ),
    ));
    await Future<void>.delayed(const Duration(seconds: 2));

    Future<void> phase(String name) async {
      // ignore: avoid_print
      print('ZSFOCUS $name front=${inFront.value} focus=${FocusManager.instance.primaryFocus?.debugLabel} '
          'pressed=${HardwareKeyboard.instance.logicalKeysPressed.map((k) => k.debugName).toList()}');
      File('$_dir/ready-$name').writeAsStringSync('ready');
      final done = File('$_dir/typed-$name');
      final wait = Stopwatch()..start();
      while (!done.existsSync() && wait.elapsed < const Duration(seconds: 60)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
      // ignore: avoid_print
      print('ZSFOCUS $name after focus=${FocusManager.instance.primaryFocus?.debugLabel}');
    }

    Future<void> fullScreen(String id) async {
      await tester.tap(find.descendant(
        of: find.byKey(ValueKey('pane-$id')),
        matching: find.byKey(const ValueKey('screen-toolbar-fullScreen')),
      ));
      await Future<void>.delayed(const Duration(seconds: 2));
    }

    await phase('a');
    if (_full) {
      await fullScreen('a');
      await phase('a-full');
    }
    // The second screen opens in a tab of its own, in front.
    sessions.value = {...sessions.value, 'b': await open('b')};
    inFront.value = 'b';
    await Future<void>.delayed(const Duration(seconds: 2));
    await phase('b');
    if (_full) {
      await fullScreen('b');
      await phase('b-full');
    }
    inFront.value = 'a';
    await Future<void>.delayed(const Duration(seconds: 1));
    await phase('a2');
    await phase('a2-clicked');

    HardwareKeyboard.instance.removeHandler(seen);
    await tester.pumpWidget(const SizedBox());
    await Future<void>.delayed(const Duration(milliseconds: 500));
    for (final s in sessions.value.values) {
      await (s.session!.shell as ScreenShellService).disconnect();
    }
    ScreenPane.debugClipboard = null;
  }, timeout: const Timeout(Duration(minutes: 5)));
}
