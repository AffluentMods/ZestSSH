// A remote screen's tab zoomed in on a tablet's large screen (a pinch) and on
// a computer (a trackpad's pinch): the toolbar offers the whole screen again
// in one tap, as a phone's bar does, and so does full screen's bar; with no
// zoom there is no such button. Names and addresses are made up.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zest_native/screen.dart';
import 'package:zest_native/screen_testing.dart';
import 'package:zestssh/features/screens/desktop/screen_pane.dart';
import 'package:zestssh/features/screens/session/screen_shell_service.dart';
import 'package:zestssh/features/screens/session/screen_target.dart';
import 'package:zestssh/features/screens/view/screen_controller.dart';
import 'package:zestssh/features/screens/view/screen_view.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import '../../features/screens/screen_clipboard_test.dart' show FakeClipboardIo;
import '../../features/screens/view/screen_view_fixture.dart';

class _Trust implements ScreenTrust {
  @override
  Future<String?> pinned() async => null;
  @override
  Future<bool> ask(ScreenCertificate presented, {String? previous}) async => true;
  @override
  Future<void> remember(ScreenCertificate cert) async {}
}

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  late FakeScreenNative native;
  late SharedPreferences prefs;
  final whole = find.byKey(const ValueKey('screen-toolbar-whole'));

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
    debugTouchLayout = null;
  });

  Future<ScreenShellService> connectScreen(WidgetTester tester) async {
    final toServer = StreamController<List<int>>();
    final fromServer = StreamController<Uint8List>();
    addTearDown(() {
      // (toServer is closed by the session, which has it until it ends.)
      unawaited(fromServer.close());
    });
    final shell = ScreenShellService(
      target: const DirectTlsTarget('192.0.2.40', 5900),
      trust: _Trust(),
      native: native,
      connectionId: 'c-tab',
      openDirect: (_, _) async => ScreenChannel(fromServer.stream, toServer.sink),
    );
    final connecting = shell.connect();
    for (var i = 0; i < 5; i++) {
      await tester.pump();
      if (native.sessions.isNotEmpty) break;
    }
    native.sessions.single.connect(name: 'demo-desktop', width: 800, height: 500);
    await tester.pump();
    await connecting;
    return shell;
  }

  Future<void> pumpPane(WidgetTester tester, ScreenShellService shell, {required bool touch}) async {
    debugTouchLayout = touch;
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = SessionState(
      status: SessionStatus.connected,
      connectionId: 'c-tab',
      connectionLabel: 'Demo desktop',
      session: TerminalSession(
        id: 's1',
        connectionId: 'c-tab',
        terminal: Terminal(),
        shell: shell,
        startedAt: DateTime(2026, 11, 24),
      ),
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: ScreenPane(sessionId: 's1', sessionState: state, front: true)),
      ),
    ));
    await tester.pump();
    await tester.pump();
  }

  ScreenController controllerOf(WidgetTester tester) => tester.widget<ScreenView>(find.byType(ScreenView)).controller;

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  testWidgets("a tablet's large screen: a pinch zooms the picture in and the toolbar offers the whole screen again, "
      'a finger-sized button that brings it back in one tap', (tester) async {
    final shell = await connectScreen(tester);
    await pumpPane(tester, shell, touch: true);
    final c = controllerOf(tester);
    expect(whole, findsNothing, reason: 'nothing to undo yet');

    final centre = tester.getCenter(find.byType(ScreenView));
    final a = await tester.startGesture(centre - const Offset(40, 0), kind: PointerDeviceKind.touch, pointer: 1);
    final b = await tester.startGesture(centre + const Offset(40, 0), kind: PointerDeviceKind.touch, pointer: 2);
    for (var i = 0; i < 10; i++) {
      await a.moveBy(const Offset(-12, 0));
      await b.moveBy(const Offset(12, 0));
    }
    await a.up();
    await b.up();
    await tester.pump();
    expect(c.viewport.isZoomed, isTrue);

    expect(whole, findsOneWidget);
    expect(tester.widget<Tooltip>(find.descendant(of: whole, matching: find.byType(Tooltip)).first).message,
        en.screenViewWholeScreen);
    final size = tester.getSize(find.descendant(of: whole, matching: find.byType(InkWell)));
    expect(size.width, greaterThanOrEqualTo(48), reason: "a finger's width");

    await tester.tap(whole);
    await tester.pump();
    expect(c.viewport.isZoomed, isFalse, reason: 'the whole screen again');
    expect(whole, findsNothing);
    await finish(tester);
  });

  testWidgets("a computer: a trackpad's pinch zooms in and the toolbar offers the whole screen again; full screen's "
      'bar does too', (tester) async {
    final shell = await connectScreen(tester);
    await pumpPane(tester, shell, touch: false);
    final c = controllerOf(tester);
    expect(whole, findsNothing);

    final pad = TestPointer(7, PointerDeviceKind.trackpad);
    Future<void> pinch() async {
      final at = tester.getCenter(find.byType(ScreenView));
      await tester.sendEventToBinding(pad.panZoomStart(at));
      await tester.sendEventToBinding(pad.panZoomUpdate(at, scale: 2));
      await tester.sendEventToBinding(pad.panZoomEnd());
      await tester.pump();
    }

    await pinch();
    expect(c.viewport.isZoomed, isTrue);
    expect(whole, findsOneWidget);

    await tester.tap(whole);
    await tester.pump();
    expect(c.viewport.isZoomed, isFalse);
    expect(whole, findsNothing);

    // Full screen: its bar at the top edge has it while zoomed.
    ScreenPane.debugSetWindowFullScreen = (_) async {};
    addTearDown(() => ScreenPane.debugSetWindowFullScreen = null);
    await tester.tap(find.byKey(const ValueKey('screen-toolbar-fullScreen')));
    await tester.pump();
    await tester.pump();
    await pinch();
    expect(c.viewport.isZoomed, isTrue);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(700, 450));
    addTearDown(mouse.removePointer);
    await mouse.moveTo(const Offset(700, 1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final barWhole = find.byKey(const ValueKey('screen-full-screen-whole'));
    expect(find.descendant(of: barWhole, matching: find.text(en.screenViewWholeScreen)), findsOneWidget);
    await tester.tap(barWhole);
    await tester.pump();
    expect(c.viewport.isZoomed, isFalse);
    await tester.pump(const Duration(seconds: 6));
    await finish(tester);
  });
}
