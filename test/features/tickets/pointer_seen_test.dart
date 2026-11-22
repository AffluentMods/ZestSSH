import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/tickets/pointer_seen.dart';

/// Which kinds of pointer a run of the app was handed, for support's Setup
/// details (a ticket: an iPad with a mouse, nobody could tell whether iPadOS
/// gave the app a mouse or a finger). Kinds and yes or no, in memory, never a
/// position.
void main() {
  final seen = PointerSeen.instance;
  setUp(seen.reset);
  tearDown(() {
    seen.uninstall();
    seen.reset();
  });

  test('nothing is seen before a pointer comes', () {
    expect(seen.facts, const PointerFacts());
    expect(seen.facts.lines().first, 'Pointers in this run: none yet');
  });

  test('a mouse, a finger, a secondary press and a scroll signal each show up after the matching event', () {
    seen.record(const PointerHoverEvent(kind: PointerDeviceKind.mouse, position: Offset(10, 10)));
    expect(seen.facts.hovered, {PointerDeviceKind.mouse});
    expect(seen.facts.pressed, isEmpty);

    seen.record(const PointerDownEvent(kind: PointerDeviceKind.touch, position: Offset(20, 20)));
    expect(seen.facts.pressed, {PointerDeviceKind.touch});
    expect(seen.facts.secondary, isFalse);

    seen.record(const PointerDownEvent(
        kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton, position: Offset(30, 30)));
    expect(seen.facts.pressed, {PointerDeviceKind.touch, PointerDeviceKind.mouse});
    expect(seen.facts.secondary, isTrue);
    expect(seen.facts.middle, isFalse);

    expect(seen.facts.scrolled, isEmpty);
    seen.record(const PointerScrollEvent(
        kind: PointerDeviceKind.mouse, position: Offset(40, 40), scrollDelta: Offset(0, 120)));
    expect(seen.facts.scrolled, {PointerDeviceKind.mouse});

    seen.record(const PointerDownEvent(
        kind: PointerDeviceKind.mouse, buttons: kMiddleMouseButton, position: Offset(50, 50)));
    expect(seen.facts.middle, isTrue);
    seen.record(const PointerPanZoomStartEvent(position: Offset(60, 60)));
    expect(seen.facts.panZoom, isTrue);

    expect(seen.facts.lines(), [
      'Pointers in this run: mouse (pressed, moved without pressing, scrolled); touch (pressed)',
      'Secondary button press (right click): seen',
      'Middle button press: seen',
      'Scroll signal (a wheel): seen',
      'Trackpad pan or zoom: seen',
    ]);
  });

  test('it keeps no position: the same events at other places leave the very same facts', () {
    void play(Offset at) {
      seen.record(PointerHoverEvent(kind: PointerDeviceKind.mouse, position: at));
      seen.record(PointerDownEvent(kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton, position: at));
      seen.record(PointerMoveEvent(kind: PointerDeviceKind.mouse, position: at + const Offset(3, 4)));
      seen.record(PointerUpEvent(kind: PointerDeviceKind.mouse, position: at));
      seen.record(PointerScrollEvent(kind: PointerDeviceKind.mouse, position: at, scrollDelta: const Offset(0, 120)));
      seen.record(PointerDownEvent(kind: PointerDeviceKind.touch, position: at));
    }

    play(const Offset(123.25, 456.75));
    final here = seen.facts;
    seen.reset();
    play(const Offset(987.5, 654.5));
    final there = seen.facts;
    expect(there, here);
    final text = there.lines().join('\n');
    for (final digits in ['123', '456', '987', '654']) {
      expect(text, isNot(contains(digits)));
    }
  });

  testWidgets("fed from the gesture binding's global route: what the app is handed shows up, a widget's own "
      'handling aside', (tester) async {
    seen.install();
    seen.install(); // once
    await tester.pumpWidget(const Directionality(textDirection: TextDirection.ltr, child: SizedBox.expand()));

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await mouse.addPointer(location: const Offset(200, 200));
    await mouse.moveTo(const Offset(210, 210));
    await mouse.down(const Offset(210, 210));
    await mouse.up();
    await tester.sendEventToBinding(const PointerScrollEvent(
        kind: PointerDeviceKind.mouse, position: Offset(210, 210), scrollDelta: Offset(0, 120)));
    await tester.tapAt(const Offset(100, 100));
    await mouse.removePointer();

    expect(seen.facts.pressed, {PointerDeviceKind.mouse, PointerDeviceKind.touch});
    expect(seen.facts.hovered, {PointerDeviceKind.mouse});
    expect(seen.facts.secondary, isTrue);
    expect(seen.facts.scrolled, {PointerDeviceKind.mouse});

    seen.uninstall();
    seen.reset();
    await tester.tapAt(const Offset(100, 100));
    expect(seen.facts, const PointerFacts(), reason: 'not listening once taken off');
  });
}
