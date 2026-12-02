// A phone's remote screen made as easy as the remote desktop apps people know:
// the hidden bar comes back from a small round button that can be put on any
// edge (and held for the keyboard), the display picker keeps the bar shown,
// a short phone's picture moves up out from under Screen options, and the
// Logged chip keeps clear of a first-time hint. Names are made up.
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_native/screen.dart';
import 'package:zest_native/screen_testing.dart';
import 'package:zestssh/features/orchards/sessionlogs/team_session_logs.dart';
import 'package:zestssh/features/screens/model/screen_options.dart';
import 'package:zestssh/features/screens/phone/phone_screen_view.dart';
import 'package:zestssh/features/screens/view/screen_controller.dart';
import 'package:zestssh/features/screens/view/screen_view.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/utils/redactor.dart';

import '../features/screens/view/screen_view_fixture.dart';

const _phone = Size(390, 844);

Future<(ScreenSession, FakeScreenSession)> _connect(WidgetTester tester) async {
  final native = FakeScreenNative();
  final session = ScreenSession.open(const ScreenConnectOptions.vnc(), native: native);
  final engine = native.sessions.single;
  engine.connect(width: 800, height: 500);
  await tester.pump();
  addTearDown(session.close);
  return (session, engine);
}

void main() {
  late SharedPreferences prefs;
  final en = lookupAppLocalizations(const Locale('en'));
  final barButton = find.byKey(const ValueKey('screen-phone-bar-button'));
  final showBar = find.byKey(const ValueKey('screen-phone-show-toolbar'));
  final barShown = find.byKey(const ValueKey('bar-shown'));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  Future<void> pumpPhone(
    WidgetTester tester, {
    required ScreenSession session,
    Size size = _phone,
    FakeViewPadding padding = const FakeViewPadding(top: 47, bottom: 34),
    bool rdp = false,
    ScreenOptions options = ScreenOptions.defaults,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    tester.view.padding = padding;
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

  Future<void> letBarHide(WidgetTester tester) async {
    await tester.pump(PhoneScreenView.toolbarStays);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  testWidgets("a phone: the hidden bar comes back from a small round button at the screen's edge, a finger's 48, "
      'said to a screen reader, never the pill at the top centre', (tester) async {
    final handle = tester.ensureSemantics();
    final (session, _) = await _connect(tester);
    await pumpPhone(tester, session: session);
    expect(barButton, findsNothing, reason: 'the bar is shown');
    await letBarHide(tester);

    expect(barButton, findsOneWidget);
    final r = tester.getRect(barButton);
    expect(r.size, const Size(48, 48));
    expect(r.top, greaterThanOrEqualTo(47 + 40), reason: 'off the top, where the pill was');
    expect(r.bottom, lessThanOrEqualTo(_phone.height - 34));
    expect(_phone.width - r.right, lessThanOrEqualTo(16), reason: 'at the end edge, in reach of a thumb');
    expect(r.center.dy, greaterThan(_phone.height / 2), reason: 'the lower half, one-handed');

    final node = tester.getSemantics(showBar).getSemanticsData();
    expect(node.label, en.screenPhoneShowToolbar);
    expect(node.hasAction(SemanticsAction.tap), isTrue);
    expect(node.hasAction(SemanticsAction.longPress), isTrue, reason: 'held: the keyboard');

    await tester.tap(showBar);
    await tester.pump(const Duration(milliseconds: 300));
    expect(barShown, findsOneWidget);
    expect(barButton, findsNothing);
    handle.dispose();
    await finish(tester);
  });

  testWidgets('a tablet keeps the pull tab at the top centre', (tester) async {
    final (session, _) = await _connect(tester);
    await pumpPhone(tester, session: session, size: const Size(800, 1280), padding: const FakeViewPadding(top: 24));
    await letBarHide(tester);
    expect(barButton, findsNothing);
    expect(showBar, findsOneWidget);
    final r = tester.getRect(showBar);
    expect(r.center.dx, closeTo(400, 1));
    expect(r.top, lessThan(60));
    await finish(tester);
  });

  testWidgets('the round button is dragged anywhere, snaps to the nearest edge, is kept there on this device, stays '
      'clear of the system insets on its side too, and never covers the keyboard', (tester) async {
    final (session, _) = await _connect(tester);
    await pumpPhone(tester, session: session);
    await letBarHide(tester);

    // Dragged to the middle left: it goes to the left edge, at that height.
    await tester.dragFrom(tester.getCenter(barButton), const Offset(-260, -230));
    await tester.pumpAndSettle();
    var r = tester.getRect(barButton);
    expect(r.left, lessThanOrEqualTo(16));
    expect(r.left, greaterThanOrEqualTo(0));
    final leftY = r.center.dy;
    expect(barShown, findsNothing, reason: 'a drag is not a tap');
    expect(prefs.getString('screen_bar_button_at'), isNotNull, reason: 'kept on this device');

    // The next screen opened: where it was left.
    await tester.pumpWidget(const SizedBox());
    final (next, _) = await _connect(tester);
    await pumpPhone(tester, session: next);
    await letBarHide(tester);
    r = tester.getRect(barButton);
    expect(r.left, lessThanOrEqualTo(16));
    expect(r.center.dy, closeTo(leftY, 2));

    // On its side, with the camera's cutout on the left: still on the left edge, clear of it.
    tester.view.physicalSize = Size(_phone.height, _phone.width);
    tester.view.padding = const FakeViewPadding(left: 47, right: 47, bottom: 21);
    await tester.pump();
    await tester.pumpAndSettle();
    r = tester.getRect(barButton);
    expect(r.left, greaterThanOrEqualTo(47));
    expect(r.left, lessThanOrEqualTo(47 + 16));
    expect(r.bottom, lessThanOrEqualTo(_phone.width - 21));
    expect(r.top, greaterThanOrEqualTo(0));

    // Upright again, dragged to the bottom: along the bottom edge.
    tester.view.physicalSize = _phone;
    tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    await tester.pump();
    await tester.dragFrom(tester.getCenter(barButton), Offset(150, _phone.height - 20 - tester.getCenter(barButton).dy));
    await tester.pumpAndSettle();
    r = tester.getRect(barButton);
    expect(_phone.height - 34 - r.bottom, inInclusiveRange(0, 16), reason: 'on the bottom edge, over the home indicator');

    // The keyboard up (held), the bar then hidden by a finger on the picture: the button rides above the keys.
    await tester.longPress(showBar);
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('screen-key-bar')), findsOneWidget);
    await tester.tapAt(const Offset(100, 380));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(barButton, findsOneWidget);
    final keysTop = tester.getTopLeft(find.byKey(const ValueKey('screen-key-bar'))).dy;
    expect(tester.getRect(barButton).bottom, lessThanOrEqualTo(keysTop));
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    await finish(tester);
  });

  testWidgets('holding the round button opens the keyboard at once (one gesture, not two taps), its tooltip says '
      'so, and the first-time hint tells of it', (tester) async {
    // (The hold for a right click was told on an earlier screen: one hint each time a screen opens.)
    await prefs.setStringList('screen_hints_seen', ['holdForRightClick']);
    final (session, _) = await _connect(tester);
    await pumpPhone(tester, session: session);
    final hint = find.byKey(const ValueKey('screen-hint-barButton'));
    expect(hint, findsOneWidget, reason: "the next screen opened: the round button's hint");
    expect(find.descendant(of: hint, matching: find.textContaining('Hold it for the keyboard')), findsOneWidget);
    await letBarHide(tester);

    final tip = tester.widget<Tooltip>(find.ancestor(of: showBar, matching: find.byType(Tooltip)).first);
    expect(tip.message, 'Show the toolbar. Hold for the keyboard.');

    await tester.longPress(showBar);
    await tester.pump();
    expect(find.byKey(const ValueKey('screen-key-bar')), findsOneWidget, reason: 'the keys are up');
    expect(barShown, findsOneWidget, reason: 'with the bar, whose button puts them away');
    await tester.tap(find.byKey(const ValueKey('screen-phone-keyboard')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    await finish(tester);
  });

  testWidgets("the display picker opened from the bar's display button with its words (a wider phone) keeps the bar "
      'shown, as the icon version does', (tester) async {
    final (session, engine) = await _connect(tester);
    await pumpPhone(tester, session: session, size: const Size(440, 900));
    engine
      ..emit(ScreenEventKind.resize, a: (1600 << 32) | 500)
      ..displays(const [
        [0, 0, 800, 500],
        [800, 0, 800, 500],
      ]);
    await tester.pump();
    await tester.pump();
    expect(find.text('All'), findsOneWidget, reason: 'the button with its words');
    await tester.tap(find.byKey(const ValueKey('screen-display-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('screen-display-picker')), findsOneWidget);
    await tester.pump(PhoneScreenView.toolbarStays * 3);
    await tester.pumpAndSettle();
    expect(barShown, findsOneWidget, reason: 'kept while the picker is open');
    await tester.tap(find.byKey(const ValueKey('screen-display-picker-1')));
    await tester.pumpAndSettle();
    expect(barShown, findsOneWidget, reason: 'there once it closed');
    await tester.pump(PhoneScreenView.toolbarStays + const Duration(seconds: 1));
    await tester.pumpAndSettle();
    await finish(tester);
  });

  testWidgets('a short phone: while Screen options is open the fitted picture moves up with the sheet so its bottom '
      'is not under it, and back down as it closes', (tester) async {
    final (session, _) = await _connect(tester);
    const short = Size(360, 640);
    await pumpPhone(tester, session: session, size: short, padding: const FakeViewPadding(top: 24, bottom: 16));
    final c = controllerOf(tester);
    final before = c.viewport.pictureRect;

    await tester.tap(find.byKey(const ValueKey('screen-phone-more')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final midway = c.viewport.pictureRect;
    expect(midway.top, lessThan(before.top), reason: 'moving with the sheet');
    await tester.pumpAndSettle();
    final panel = tester.getRect(find.byKey(const ValueKey('screen-panel')));
    expect(before.bottom, greaterThan(panel.top), reason: 'it would have been under the sheet');
    final open = c.viewport.pictureRect;
    expect(open.bottom, lessThanOrEqualTo(panel.top + 0.5), reason: 'its bottom in view above the sheet');
    expect(open.size, before.size, reason: 'the same size: moved, not shrunk');
    expect(midway.top, greaterThan(open.top), reason: 'it animated');

    await tester.tap(find.byKey(const ValueKey('screen-panel-close')));
    await tester.pumpAndSettle();
    expect(c.viewport.pictureRect, before, reason: 'back where it was');
    await tester.pump(const Duration(seconds: 10));
    await finish(tester);
  });

  testWidgets('the Logged chip under the shown bar never lies over a first-time hint', (tester) async {
    TeamSessionLogs.reset();
    addTearDown(TeamSessionLogs.reset);
    final (session, _) = await _connect(tester);
    await pumpPhone(tester, session: session, rdp: true);
    TeamSessionLogs.expect('s1');
    await tester.pump();
    final chip = find.byKey(const ValueKey('team-logged-s1'));
    final note = find.byKey(const ValueKey('screen-hint-rdpTakesOver'));
    expect(chip, findsOneWidget);
    expect(note, findsOneWidget);
    expect(barShown, findsOneWidget);
    expect(tester.getRect(chip).overlaps(tester.getRect(note)), isFalse);
    expect(tester.getRect(chip).top, greaterThanOrEqualTo(tester.getRect(find.byKey(const ValueKey('screen-phone-toolbar'))).bottom));
    await tester.tap(find.descendant(of: note, matching: find.byKey(const ValueKey('screen-hint-got-it'))));
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    await finish(tester);
  });
}
