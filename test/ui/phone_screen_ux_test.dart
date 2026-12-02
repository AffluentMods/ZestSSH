// A phone's remote screen, as a person compares it with other remote desktop
// apps: the session panel shows the scaling in use however long it was open,
// fingers zoom and pan the picture, and the zoom and the panel's Fit agree.
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_native/screen.dart';
import 'package:zest_native/screen_testing.dart';
import 'package:zestssh/features/screens/model/screen_options.dart';
import 'package:zestssh/features/screens/phone/phone_screen_view.dart';
import 'package:zestssh/features/screens/view/screen_controller.dart';
import 'package:zestssh/features/screens/view/screen_view.dart';
import 'package:zestssh/features/screens/view/screen_viewport.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/utils/redactor.dart';

import '../features/screens/view/screen_view_fixture.dart';

const _phone = Size(390, 844);

Future<(ScreenSession, FakeScreenSession)> _connect(WidgetTester tester, {int width = 800, int height = 500}) async {
  final native = FakeScreenNative();
  final session = ScreenSession.open(const ScreenConnectOptions.vnc(), native: native);
  final engine = native.sessions.single;
  engine.connect(width: width, height: height);
  await tester.pump();
  addTearDown(session.close);
  return (session, engine);
}

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  Future<void> pumpPhone(
    WidgetTester tester, {
    required ScreenSession session,
    ScreenOptions options = ScreenOptions.defaults,
    bool rdp = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = _phone;
    tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        recordingModeProvider.overrideWith((ref) => false),
        recordingRedactLevelProvider.overrideWith((ref) => RedactLevel.layout),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: PhoneScreenView(
          sessionId: 's1',
          connectionId: 'c1',
          label: 'build box',
          session: session,
          options: options,
          rdp: rdp,
          onBack: () {},
          onDisconnect: () {},
          decodeTile: syncDecode,
        ),
      ),
    ));
    await tester.pump();
  }

  ScreenController controllerOf(WidgetTester tester) => tester.widget<ScreenView>(find.byType(ScreenView)).controller;

  Finder list() => find.descendant(of: find.byKey(const ValueKey('screen-panel-list')), matching: find.byType(Scrollable));

  Finder dotOf(String action) => find.descendant(
      of: find.byKey(ValueKey('screen-panel-$action')), matching: find.byIcon(LucideIcons.circleDot));

  /// Lets the bar's own timer and the double tap's window run out.
  Future<void> settle(WidgetTester tester) async {
    await settleFrames(tester);
    await tester.pump(const Duration(milliseconds: 600));
  }

  testWidgets(
      'the panel left open past the time the bar hides itself still shows the scaling and the switches as they are',
      (tester) async {
    final (session, _) = await _connect(tester);
    await pumpPhone(tester, session: session);
    await tester.tap(find.byKey(const ValueKey('screen-phone-more')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.byKey(const ValueKey('screen-panel-fit')), -150, scrollable: list());
    await tester.pumpAndSettle();
    expect(dotOf('fit'), findsOneWidget);

    // Read for a while: the bar under the panel hides itself meanwhile.
    await tester.pump(PhoneScreenView.toolbarStays * 2);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('screen-panel-fill')));
    await tester.pumpAndSettle();
    expect(controllerOf(tester).fit, ScreenFit.fill);
    expect(dotOf('fill'), findsOneWidget, reason: 'Fill is the one in use');
    expect(dotOf('fit'), findsNothing);

    await tester.pump(PhoneScreenView.toolbarStays * 2);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('screen-panel-oneToOne')));
    await tester.pumpAndSettle();
    expect(controllerOf(tester).fit, ScreenFit.oneToOne);
    expect(dotOf('oneToOne'), findsOneWidget);
    expect(dotOf('fill'), findsNothing);

    // A switch of the panel follows too: View only.
    await tester.pump(PhoneScreenView.toolbarStays * 2);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.byKey(const ValueKey('screen-panel-viewOnly')), 150, scrollable: list());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('screen-panel-viewOnly')));
    await tester.pumpAndSettle();
    expect(controllerOf(tester).viewOnly, isTrue);
    expect(
        tester.widget<Switch>(find.descendant(
            of: find.byKey(const ValueKey('screen-panel-viewOnly')), matching: find.byType(Switch))).value,
        isTrue);

    await tester.tap(find.byKey(const ValueKey('screen-panel-close')));
    await tester.pumpAndSettle();
    await settle(tester);
  });

  testWidgets('a pinch on the picture zooms it: the bar offers the whole screen again, the panel shows no scaling '
      'in use while zoomed, and Fit picked again brings the whole screen back', (tester) async {
    final (session, _) = await _connect(tester);
    await pumpPhone(tester, session: session);
    final c = controllerOf(tester);
    expect(find.byKey(const ValueKey('screen-phone-whole')), findsNothing);

    final a = await tester.startGesture(const Offset(150, 420), kind: PointerDeviceKind.touch, pointer: 1);
    final b = await tester.startGesture(const Offset(240, 420), kind: PointerDeviceKind.touch, pointer: 2);
    for (var i = 0; i < 10; i++) {
      await a.moveBy(const Offset(-8, 0));
      await b.moveBy(const Offset(8, 0));
    }
    await a.up();
    await b.up();
    await tester.pump();
    expect(c.viewport.isZoomed, isTrue);

    // The bar (hidden by the fingers) brought back: it offers the whole screen.
    await tester.tap(find.byKey(const ValueKey('screen-phone-show-toolbar')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('screen-phone-whole')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('screen-phone-more')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.byKey(const ValueKey('screen-panel-fit')), -150, scrollable: list());
    await tester.pumpAndSettle();
    expect(dotOf('fit'), findsNothing, reason: 'zoomed: the picture is not at Fit');
    await tester.tap(find.byKey(const ValueKey('screen-panel-fit')));
    await tester.pumpAndSettle();
    expect(c.viewport.isZoomed, isFalse, reason: 'Fit again: the whole screen');
    expect(c.fit, ScreenFit.fit);
    expect(dotOf('fit'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('screen-panel-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('screen-phone-whole')), findsNothing);
    await settle(tester);
  });

  testWidgets('the first RDP screen on this device says once that Windows Remote Desktop takes the computer over, '
      'with what shows the screen instead; never for VNC or the ZestSSH Host\'s own screen', (tester) async {
    final en = lookupAppLocalizations(const Locale('en'));
    final note = find.byKey(const ValueKey('screen-hint-rdpTakesOver'));

    // VNC, and the ZestSSH Host's own screen: nothing to say.
    final (vnc, _) = await _connect(tester);
    await pumpPhone(tester, session: vnc);
    expect(note, findsNothing);
    final (own, _) = await _connect(tester);
    await pumpPhone(tester, session: own, rdp: true, options: const ScreenOptions(zestHost: true));
    expect(note, findsNothing);

    final (rdp, _) = await _connect(tester);
    await pumpPhone(tester, session: rdp, rdp: true);
    expect(note, findsOneWidget);
    expect(find.text(en.screenHintRdpTakesOver), findsOneWidget);
    expect(find.descendant(of: note, matching: find.text(en.screenHintLearnMore)), findsOneWidget);
    expect(tester.getSize(find.descendant(of: note, matching: find.byType(TextButton)).first).height,
        greaterThanOrEqualTo(48));
    // A few lines over the top of the picture, its buttons on the screen.
    expect(tester.getRect(note).bottom, lessThan(_phone.height / 2));
    // The connection waits for nothing.
    expect(rdp.isClosed, isFalse);
    await tester.tap(find.descendant(of: note, matching: find.text(en.screenHintGotIt)));
    await tester.pump();
    expect(note, findsNothing);
    expect(prefs.getStringList('screen_hints_seen'), contains('rdpTakesOver'));

    // Once on this device.
    await tester.pumpWidget(const SizedBox());
    final (later, _) = await _connect(tester);
    await pumpPhone(tester, session: later, rdp: true);
    expect(note, findsNothing);
    await settle(tester);
  });

  Rect panelRect(WidgetTester tester) => tester.getRect(find.byKey(const ValueKey('screen-panel')));

  /// The scrim under the open panel.
  Color? scrimOf(WidgetTester tester) =>
      tester.widgetList<ModalBarrier>(find.byType(ModalBarrier)).map((b) => b.color).nonNulls.lastOrNull;

  testWidgets('Screen options on an upright phone is a short sheet along the bottom over a faint scrim: the picture '
      'stays in view above it, Fit, Fill and 1:1 are there without scrolling and show their effect behind it',
      (tester) async {
    final (session, _) = await _connect(tester);
    await pumpPhone(tester, session: session);
    final c = controllerOf(tester);
    await tester.tap(find.byKey(const ValueKey('screen-phone-more')));
    await tester.pumpAndSettle();

    final panel = panelRect(tester);
    expect(panel.width, _phone.width, reason: 'a sheet across the width');
    expect(panel.bottom, _phone.height, reason: 'along the bottom');
    expect(panel.top, greaterThanOrEqualTo(_phone.height / 2), reason: 'the top half and more is the picture');
    expect(c.viewport.pictureRect.center.dy, lessThan(panel.top), reason: 'the fitted picture is seen above it');
    expect(scrimOf(tester)!.a, lessThanOrEqualTo(0.1), reason: 'a faint scrim, the picture not darkened');

    for (final id in ['fit', 'fill', 'oneToOne']) {
      expect(find.byKey(ValueKey('screen-panel-$id')).hitTestable(), findsOneWidget, reason: '$id without scrolling');
    }
    for (final id in ['screen-panel-close', 'screen-panel-disconnect']) {
      final size = tester.getSize(find.byKey(ValueKey(id)));
      expect(size.width >= 48 && size.height >= 48, isTrue, reason: "$id: a finger's 48");
    }

    final fitted = c.viewport.pictureRect;
    await tester.tap(find.byKey(const ValueKey('screen-panel-oneToOne')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('screen-panel')), findsOneWidget, reason: 'a choice keeps it open');
    expect(c.fit, ScreenFit.oneToOne);
    expect(c.viewport.pictureRect.size, isNot(fitted.size), reason: 'the picture changed behind the sheet');
    expect(c.viewport.pictureRect.top, lessThan(panel.top), reason: 'and is seen changed');

    // A tap above the sheet, on the faint scrim, closes it.
    await tester.tapAt(const Offset(195, 200));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('screen-panel')), findsNothing);
    await settle(tester);
  });

  testWidgets('Screen options on a phone on its side is a narrow column at the end edge, the picture beside it',
      (tester) async {
    final (session, _) = await _connect(tester);
    await pumpPhone(tester, session: session);
    tester.view.physicalSize = Size(_phone.height, _phone.width);
    tester.view.padding = const FakeViewPadding(left: 47, right: 47);
    await tester.pump();
    final c = controllerOf(tester);
    await tester.tap(find.byKey(const ValueKey('screen-phone-more')));
    await tester.pumpAndSettle();

    final panel = panelRect(tester);
    expect(panel.right, _phone.height, reason: 'at the end edge');
    expect(panel.width, lessThanOrEqualTo(340), reason: 'narrow');
    expect(panel.height, _phone.width, reason: 'the whole height');
    expect(c.viewport.pictureRect.center.dx, lessThan(panel.left), reason: 'the picture seen beside it');
    expect(scrimOf(tester)!.a, lessThanOrEqualTo(0.1));
    await tester.tap(find.byKey(const ValueKey('screen-panel-close')));
    await tester.pumpAndSettle();
    await settle(tester);
  });

  testWidgets('the bar stays shown while Screen options or the touch question is open, and for its usual time once '
      'it closed, so it is there to use, not hidden behind its tab', (tester) async {
    final (session, _) = await _connect(tester);
    await pumpPhone(tester, session: session);
    final shown = find.byKey(const ValueKey('bar-shown'));

    await tester.tap(find.byKey(const ValueKey('screen-phone-more')));
    await tester.pumpAndSettle();
    await tester.pump(PhoneScreenView.toolbarStays * 3);
    await tester.pumpAndSettle();
    expect(shown, findsOneWidget, reason: 'kept while the panel is open');
    await tester.tap(find.byKey(const ValueKey('screen-panel-close')));
    await tester.pumpAndSettle();
    expect(shown, findsOneWidget, reason: 'there once the panel closed');
    await tester.pump(PhoneScreenView.toolbarStays - const Duration(seconds: 1));
    expect(shown, findsOneWidget, reason: 'for its usual time');
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(shown, findsNothing, reason: 'then it hides itself as always');

    // The touch question too.
    await tester.tap(find.byKey(const ValueKey('screen-phone-show-toolbar')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('screen-phone-mode')));
    await tester.pumpAndSettle();
    await tester.pump(PhoneScreenView.toolbarStays * 3);
    await tester.pumpAndSettle();
    expect(shown, findsOneWidget, reason: 'kept while the question is open');
    await tester.tapAt(const Offset(195, 200));
    await tester.pumpAndSettle();
    expect(shown, findsOneWidget);
    await settle(tester);
    await tester.pump(PhoneScreenView.toolbarStays);
    await tester.pumpAndSettle();
  });

  testWidgets("the bar's first button reads as Back (an arrow, the screen stays connected), not a handle; the touch "
      'button names the way a finger works now', (tester) async {
    final en = lookupAppLocalizations(const Locale('en'));
    final (session, _) = await _connect(tester);
    await pumpPhone(tester, session: session);
    final back = find.byKey(const ValueKey('screen-phone-back'));
    expect(find.descendant(of: back, matching: find.byIcon(LucideIcons.arrowLeft)), findsOneWidget);
    expect(find.descendant(of: back, matching: find.byIcon(LucideIcons.chevronLeft)), findsNothing);
    expect(tester.widget<IconButton>(back).tooltip, en.screenPhoneBack);
    expect(en.screenPhoneBack, contains('stays connected'));

    final mode = find.byKey(const ValueKey('screen-phone-mode'));
    expect(tester.widget<IconButton>(mode).tooltip, en.screenPhoneTouchModeNow(en.settingsScreenTouchModeTouch),
        reason: 'it asks which way: it names the one in use, not the other');
    await settle(tester);
  });

  testWidgets("one first-time hint each time a screen opens: a phone's first RDP screen shows the lock screen note "
      'alone, and the hold for a right click waits for the next screen', (tester) async {
    final hold = find.byKey(const ValueKey('screen-hint-holdForRightClick'));
    final note = find.byKey(const ValueKey('screen-hint-rdpTakesOver'));
    final (rdp, _) = await _connect(tester);
    await pumpPhone(tester, session: rdp, rdp: true);
    expect(note, findsOneWidget);
    await tester.tap(find.descendant(of: note, matching: find.byKey(const ValueKey('screen-hint-got-it'))));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(note, findsNothing);
    expect(hold, findsNothing, reason: 'not a second hint straight after the first');

    // The next screen opened: its turn.
    await tester.pumpWidget(const SizedBox());
    final (next, _) = await _connect(tester);
    await pumpPhone(tester, session: next, rdp: true);
    expect(hold, findsOneWidget);
    expect(note, findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });
}
