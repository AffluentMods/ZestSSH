// A remote screen on a computer takes the keyboard once its picture is there.
// Where a question of the app was open over the page as the screen connected
// (one asked in the main window while a screen reached through an SSH host
// connects), the picture asked for the keyboard under it, was refused, and
// never asked again: keys typed after the question closed went nowhere until
// the picture was clicked. The pane on the fake engine.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zest_native/screen.dart';
import 'package:zest_native/screen_testing.dart';
import 'package:zestssh/features/screens/desktop/screen_pane.dart';
import 'package:zestssh/features/screens/session/screen_shell_service.dart';
import 'package:zestssh/features/screens/session/screen_target.dart';
import 'package:zestssh/features/screens/view/screen_view.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';

import '../features/screens/screen_clipboard_test.dart' show FakeClipboardIo;
import '../features/screens/view/screen_view_fixture.dart';

class _Trust implements ScreenTrust {
  @override
  Future<String?> pinned() async => null;
  @override
  Future<bool> ask(ScreenCertificate presented, {String? previous}) async => true;
  @override
  Future<void> remember(ScreenCertificate cert) async {}
}

void main() {
  late FakeScreenNative native;
  late SharedPreferences prefs;

  setUp(() async {
    native = FakeScreenNative();
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    ScreenPane.debugDecodeTile = syncDecode;
    ScreenPane.debugClipboard = FakeClipboardIo();
  });
  tearDown(() {
    ScreenPane.debugDecodeTile = null;
    ScreenPane.debugClipboard = null;
  });

  SessionState state(ScreenShellService shell, SessionStatus status) => SessionState(
        status: status,
        connectionId: 'c-desk',
        connectionLabel: 'Demo desktop',
        session: TerminalSession(
          id: 's1',
          connectionId: 'c-desk',
          terminal: Terminal(),
          shell: shell,
          startedAt: DateTime(2026, 11, 8),
        ),
      );

  bool pictureHasKeyboard() =>
      FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<ScreenView>() != null;

  for (final closed in ['before', 'after']) {
    testWidgets('a question open as the screen connects, closed $closed: the picture has the keyboard, and keys go',
        (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final toServer = StreamController<List<int>>();
      final fromServer = StreamController<Uint8List>();
      addTearDown(() {
        // (toServer is closed by the session, which has it until it ends.)
        unawaited(fromServer.close());
      });
      final shell = ScreenShellService(
        target: const DirectTlsTarget('192.0.2.30', 5900),
        trust: _Trust(),
        native: native,
        inTeam: false,
        connectionId: 'c-desk',
        openDirect: (_, _) async => ScreenChannel(fromServer.stream, toServer.sink),
      );
      final session = ValueNotifier(state(shell, SessionStatus.connecting));
      addTearDown(session.dispose);
      final page = GlobalKey();
      await tester.pumpWidget(ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            key: page,
            body: ValueListenableBuilder<SessionState>(
              valueListenable: session,
              builder: (_, s, _) => ScreenPane(sessionId: 's1', sessionState: s, front: true, visible: true),
            ),
          ),
        ),
      ));
      await tester.pump();

      // The question (a password asked in the main window), its field holding the keyboard.
      final answered = showDialog<void>(
        context: page.currentContext!,
        builder: (c) => AlertDialog(
          content: const TextField(autofocus: true),
          actions: [TextButton(onPressed: () => Navigator.of(c).pop(), child: const Text('OK'))],
        ),
      );
      await tester.pumpAndSettle();
      Future<void> answer() async {
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        await answered;
      }

      if (closed == 'before') await answer();
      final connecting = shell.connect();
      for (var i = 0; i < 5; i++) {
        await tester.pump();
        if (native.sessions.isNotEmpty) break;
      }
      final engine = native.sessions.single;
      engine.connect(name: 'demo-desktop', width: 800, height: 500);
      await tester.pump();
      await connecting;
      session.value = state(shell, SessionStatus.connected);
      await tester.pump();
      await tester.pump();
      if (closed == 'after') await answer();
      await tester.pump();

      expect(pictureHasKeyboard(), isTrue, reason: 'the picture takes the keyboard once nothing is over it');
      engine.keys.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      expect(engine.keys, [(0x61, 0x1e, true), (0x61, 0x1e, false)]);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 1));
    });
  }
}
