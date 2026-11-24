// Remote screens (4.2): the mouse's buttons and wheel for fingers, in Mouse
// pointer mode on a phone or a tablet. Left, Middle and Right under the
// picture click at the pointer, a button held while another finger moves the
// pointer drags with it, and a strip turns the wheel. Touch had no middle
// click at all and no drag with the right or the middle button (a
// suggestion from a user, 21 November 2026).
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_native/screen.dart';
import 'package:zest_native/screen_testing.dart';
import 'package:zestssh/features/screens/model/screen_action.dart';
import 'package:zestssh/features/screens/phone/screen_mouse_bar.dart';
import 'package:zestssh/features/screens/view/screen_controller.dart';
import 'package:zestssh/features/screens/view/screen_pointer.dart';
import 'package:zestssh/features/screens/view/screen_touch.dart';
import 'package:zestssh/features/screens/view/screen_viewport.dart' show ScreenFit;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart' show sharedPreferencesProvider;

import 'screen_view_fixture.dart';

Future<(FakeScreenSession, ScreenController)> _connect(WidgetTester tester) async {
  final native = FakeScreenNative();
  final session = ScreenSession.open(const ScreenConnectOptions.rdp(), native: native);
  final engine = native.sessions.single;
  engine.emitJson(ScreenEventKind.connected, {'protocol': 'rdp', 'width': 800, 'height': 500});
  await tester.pump();
  final controller = ScreenController(session, decodeTile: syncDecode, capture: FakeCapture());
  addTearDown(() {
    controller.dispose();
    session.close();
  });
  await tester.pump();
  await pumpView(tester, controller, size: const Size(800, 500));
  controller.touchMode = ScreenTouchMode.mousePointer;
  controller.touch.placePointer(100, 80);
  engine.pointers.clear();
  return (engine, controller);
}

void main() {
  testWidgets('a button pressed is down where the pointer is, and up as it is let go', (tester) async {
    final (engine, c) = await _connect(tester);
    c.touch.barDown(ScreenButtons.middle);
    expect(engine.pointers, [(100, 80, ScreenButtons.middle)]);
    c.touch.barDown(ScreenButtons.middle);
    expect(engine.pointers.length, 1, reason: 'held once');
    c.touch.barUp(ScreenButtons.middle);
    expect(engine.pointers.last, (100, 80, 0));
    c.touch.barUp(ScreenButtons.middle);
    expect(engine.pointers.length, 2);
  });

  testWidgets('held while a finger moves the pointer: a drag with that button, let go where the pointer ended',
      (tester) async {
    final (engine, c) = await _connect(tester);
    c.touch.barDown(ScreenButtons.right);
    engine.pointers.clear();
    final finger = await tester.startGesture(const Offset(300, 200), kind: PointerDeviceKind.touch);
    await finger.moveBy(const Offset(30, 0));
    await finger.moveBy(const Offset(20, 10));
    await finger.up();
    await tester.pump();
    expect(engine.pointers, isNotEmpty);
    expect(engine.pointers.every((p) => p.$3 == ScreenButtons.right), isTrue, reason: 'the right button down all the way');
    final (x, y) = c.touch.pointerPosition;
    expect(x, greaterThan(100));
    c.touch.barUp(ScreenButtons.right);
    expect(engine.pointers.last, (x, y, 0));
  });

  testWidgets('the strip turns the wheel a notch for every 24 of the way, up for up, at the pointer', (tester) async {
    final (engine, c) = await _connect(tester);
    c.touch.barScroll(50);
    expect(engine.pointers, [
      (100, 80, ScreenButtons.wheelDown),
      (100, 80, 0),
      (100, 80, ScreenButtons.wheelDown),
      (100, 80, 0),
    ]);
    engine.pointers.clear();
    c.touch.barScrollEnd();
    c.touch.barScroll(-24);
    expect(engine.pointers, [(100, 80, ScreenButtons.wheelUp), (100, 80, 0)]);
    engine.pointers.clear();
    c.touch.barScroll(10);
    expect(engine.pointers, isEmpty, reason: 'less than a notch');
  });

  testWidgets('a screen that is only looked at sends nothing, and a button held is let go when the fingers are',
      (tester) async {
    final (engine, c) = await _connect(tester);
    c.touch.barDown(ScreenButtons.left);
    c.touch.cancel();
    expect(engine.pointers.last.$3, 0);
    expect(c.touch.barButtons, 0);
    engine.pointers.clear();
    c.viewOnly = true;
    c.touch.barDown(ScreenButtons.left);
    c.touch.barScroll(100);
    c.touch.barUp(ScreenButtons.left);
    expect(engine.pointers, isEmpty);
  });

  testWidgets('the bar and the strip: a finger down on Right is the right button down, up as it lifts; a slide '
      'along the strip turns the wheel', (tester) async {
    final (engine, c) = await _connect(tester);
    tester.view.physicalSize = const Size(430, 900);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Stack(children: [
          Positioned(left: 8, right: 8, bottom: 10, child: Center(child: ScreenMouseBar(touch: c.touch))),
          Positioned(
              right: 6,
              top: 0,
              bottom: 0,
              child: Center(child: SizedBox(height: 168, child: ScreenScrollStrip(touch: c.touch)))),
        ]),
      ),
    ));
    expect(tester.takeException(), isNull, reason: 'fits a phone upright');
    final en = lookupAppLocalizations(const Locale('en'));
    for (final name in [en.screenMouseLeft, en.screenMouseMiddle, en.screenMouseRight, en.screenMouseScroll]) {
      expect(find.bySemanticsLabel(name), findsOneWidget, reason: name);
    }
    for (final key in ['screen-mouse-left', 'screen-mouse-middle', 'screen-mouse-right']) {
      final size = tester.getSize(find.byKey(ValueKey(key)));
      expect(size.width, greaterThanOrEqualTo(48), reason: '$key is a finger wide');
      expect(size.height, greaterThanOrEqualTo(44));
    }
    expect(tester.getSize(find.byKey(const ValueKey('screen-scroll-strip'))).width, greaterThanOrEqualTo(48));

    engine.pointers.clear();
    final right = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('screen-mouse-right'))),
        kind: PointerDeviceKind.touch);
    await tester.pump();
    expect(engine.pointers, [(100, 80, ScreenButtons.right)]);
    await right.up();
    await tester.pump();
    expect(engine.pointers.last, (100, 80, 0));

    engine.pointers.clear();
    final slide = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('screen-scroll-strip'))),
        kind: PointerDeviceKind.touch);
    await slide.moveBy(const Offset(0, 30));
    await slide.moveBy(const Offset(0, 30));
    await slide.up();
    await tester.pump();
    expect(engine.pointers.where((p) => p.$3 == ScreenButtons.wheelDown).length, 2);
    expect(engine.pointers.any((p) => p.$3 == ScreenButtons.wheelUp), isFalse);
  });

  test('its switch: a phone in Mouse pointer mode only, with the session, on where it is', () {
    ScreenMenuState of({required bool phone, ScreenTouchMode? mode, bool on = false}) => ScreenMenuState.of(
        phone: phone, fit: ScreenFit.fit, viewOnly: false, touchMode: mode, mouseButtonsOn: on);
    expect(of(phone: true, mode: ScreenTouchMode.mousePointer).offers(ScreenAction.mouseButtons), isTrue);
    expect(of(phone: true, mode: ScreenTouchMode.touch).offers(ScreenAction.mouseButtons), isFalse,
        reason: 'a finger on a pixel is a place: no pointer to click at');
    expect(of(phone: false, mode: ScreenTouchMode.mousePointer).offers(ScreenAction.mouseButtons), isFalse);
    expect(of(phone: true, mode: ScreenTouchMode.mousePointer, on: true).isOn(ScreenAction.mouseButtons), isTrue);
    expect(of(phone: true, mode: ScreenTouchMode.mousePointer).isOn(ScreenAction.mouseButtons), isFalse);
    // A tablet in the computer layout: the computer's pane, with fingers.
    ScreenMenuState pane({ScreenTouchMode? mode}) =>
        ScreenMenuState.of(phone: false, fit: ScreenFit.fit, viewOnly: false, touchPane: true, touchMode: mode);
    expect(pane(mode: ScreenTouchMode.mousePointer).offers(ScreenAction.mouseButtons), isTrue);
    expect(pane(mode: ScreenTouchMode.touch).offers(ScreenAction.mouseButtons), isFalse);
    expect(pane(mode: ScreenTouchMode.touch).offers(ScreenAction.touchPointer), isTrue);
    expect(pane(mode: ScreenTouchMode.touch).isOn(ScreenAction.touchTouch), isTrue);
    expect(pane(mode: ScreenTouchMode.touch).offers(ScreenAction.sendText), isFalse, reason: "a phone's own");
    expect(of(phone: false, mode: null).offers(ScreenAction.touchPointer), isFalse, reason: 'a computer has no fingers');
    expect(ScreenAction.mouseButtons.kind, ScreenActionKind.toggle);
    expect(ScreenAction.mouseButtons.group, ScreenActionGroup.session);
  });

  group('moved where a hand wants them (a phone held in the left hand)', () {
    // A phone upright: the room the controls move in is the whole view.
    const room = Size(430, 900);

    Future<SharedPreferences> controls(WidgetTester tester, ScreenTouch touch, [Map<String, Object> saved = const {}]) async {
      tester.view.physicalSize = room;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues(saved);
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ScreenMouseControls(touch: touch)),
        ),
      ));
      await tester.pump();
      return prefs;
    }

    Rect barRect(WidgetTester tester) => tester.getRect(find.byKey(const ValueKey('screen-mouse-bar')));
    Rect stripRect(WidgetTester tester) => tester.getRect(find.byKey(const ValueKey('screen-scroll-strip')));

    testWidgets('at first: the buttons under the middle, the strip on the right; each grip a finger wide and named',
        (tester) async {
      final (_, c) = await _connect(tester);
      await controls(tester, c.touch);
      expect(tester.takeException(), isNull);
      expect(barRect(tester).center.dx, closeTo(room.width / 2, 1));
      expect(barRect(tester).bottom, closeTo(room.height, 1));
      expect(stripRect(tester).right, closeTo(room.width, 1));
      final en = lookupAppLocalizations(const Locale('en'));
      expect(find.bySemanticsLabel(en.screenMouseMoveBar), findsOneWidget);
      expect(find.bySemanticsLabel(en.screenMouseMoveStrip), findsOneWidget);
      for (final key in ['screen-mouse-bar-grip', 'screen-scroll-strip-grip']) {
        final size = tester.getSize(find.byKey(ValueKey(key)));
        expect(size.width, greaterThanOrEqualTo(48), reason: key);
        expect(size.height, greaterThanOrEqualTo(44), reason: key);
      }
    });

    testWidgets('the buttons dragged by their grip to the left and up: there, kept on this device, and still click',
        (tester) async {
      final (engine, c) = await _connect(tester);
      final prefs = await controls(tester, c.touch);
      await tester.drag(find.byKey(const ValueKey('screen-mouse-bar-grip')), const Offset(-400, -300));
      await tester.pump();
      expect(barRect(tester).left, closeTo(0, 1), reason: 'as far left as it goes');
      expect(barRect(tester).bottom, lessThan(room.height - 250));
      expect(prefs.getString(kScreenMouseBarAtKey), startsWith('0,'));
      // Kept: drawn again where it was left.
      final left = barRect(tester);
      await controls(tester, c.touch, {kScreenMouseBarAtKey: prefs.getString(kScreenMouseBarAtKey)!});
      expect(barRect(tester).topLeft.dx, closeTo(left.left, 1));
      expect(barRect(tester).top, closeTo(left.top, 1));
      // Its buttons click where it is.
      engine.pointers.clear();
      await tester.tap(find.byKey(const ValueKey('screen-mouse-right')));
      await tester.pump();
      expect(engine.pointers.map((p) => p.$3), [ScreenButtons.right, 0]);
    });

    testWidgets('a tap on the buttons\' grip: the next corner (the right, the left, the middle again)', (tester) async {
      final (_, c) = await _connect(tester);
      await controls(tester, c.touch);
      final grip = find.byKey(const ValueKey('screen-mouse-bar-grip'));
      await tester.tap(grip);
      await tester.pump();
      expect(barRect(tester).right, closeTo(room.width, 1));
      await tester.tap(grip);
      await tester.pump();
      expect(barRect(tester).left, closeTo(0, 1));
      await tester.tap(grip);
      await tester.pump();
      expect(barRect(tester).center.dx, closeTo(room.width / 2, 1));
      expect(barRect(tester).bottom, closeTo(room.height, 1));
    });

    testWidgets('the strip dragged toward the left: on the left side at the height it was left; a tap: the right again',
        (tester) async {
      final (_, c) = await _connect(tester);
      final prefs = await controls(tester, c.touch);
      final before = stripRect(tester);
      await tester.drag(find.byKey(const ValueKey('screen-scroll-strip-grip')), const Offset(-250, -200));
      await tester.pump();
      expect(stripRect(tester).left, closeTo(0, 1), reason: 'past the middle: the left side');
      expect(stripRect(tester).top, closeTo(before.top - 200, 2));
      expect(prefs.getString(kScreenScrollStripAtKey), startsWith('0,'));
      await tester.tap(find.byKey(const ValueKey('screen-scroll-strip-grip')));
      await tester.pump();
      expect(stripRect(tester).right, closeTo(room.width, 1));
      expect(stripRect(tester).top, closeTo(before.top - 200, 2), reason: 'the same height');
    });

    test('what is kept, read back: a place out of the room or unreadable is the first one', () {
      final c = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(_Prefs({kScreenMouseBarAtKey: '7000,-2', kScreenScrollStripAtKey: 'x'})),
      ]);
      addTearDown(c.dispose);
      final places = c.read(screenMousePlacesProvider);
      expect(places.bar, const Offset(1, 0), reason: 'held to the room');
      expect(places.strip, kScreenScrollStripAtFirst);
    });
  });
}

/// Saved values, read only.
class _Prefs implements SharedPreferences {
  _Prefs(this.values);

  final Map<String, Object> values;

  @override
  String? getString(String key) => values[key] as String?;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
