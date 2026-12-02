// Remote screens: fingers that zoom and pan the picture as a phone's people
// expect, whatever order the fingers land in and however they pinch.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/screens/view/screen_pointer.dart' show ScreenButtons;

import 'screen_view_fixture.dart';

/// A finger down at [at] at [time] (startGesture takes no time).
Future<TestGesture> downAt(WidgetTester tester, Offset at, int pointer, Duration time) async {
  final g = await tester.createGesture(kind: PointerDeviceKind.touch, pointer: pointer);
  await g.down(at, timeStamp: time);
  return g;
}

void main() {
  Future<ScreenRig> touchRig(WidgetTester tester) async {
    final rig = await ScreenRig.connect(tester, width: 800, height: 500);
    await pumpView(tester, rig.controller, size: const Size(400, 250));
    return rig;
  }

  testWidgets('a pinch whose first finger moved before the second landed still zooms, and its drag lets go where '
      'it began', (tester) async {
    final rig = await touchRig(tester);
    final v = rig.controller.viewport;
    final a = await tester.startGesture(const Offset(100, 100), kind: PointerDeviceKind.touch, pointer: 1);
    // Past the slop: in Touch mode a left drag has started.
    await a.moveBy(const Offset(25, 0));
    final b = await downAt(tester, const Offset(250, 100), 2, const Duration(milliseconds: 90));
    final drag = rig.takePointers();
    expect(drag.first, (200, 200, 0));
    expect(drag.last, (200, 200, 0), reason: 'the drag let go back where it began: $drag');
    for (var i = 0; i < 10; i++) {
      await a.moveBy(const Offset(-8, 0));
      await b.moveBy(const Offset(8, 0));
    }
    expect(v.isZoomed, isTrue);
    await a.up();
    await b.up();
    expect(rig.takePointers(), isEmpty, reason: 'the pinch sends nothing to the remote');
  });

  testWidgets('a pinch with one finger still and the other moving zooms, the fingers wide apart', (tester) async {
    final rig = await touchRig(tester);
    final v = rig.controller.viewport;
    final a = await tester.startGesture(const Offset(20, 125), kind: PointerDeviceKind.touch, pointer: 1);
    final b = await tester.startGesture(const Offset(300, 125), kind: PointerDeviceKind.touch, pointer: 2);
    // Only the second finger moves: the middle goes half as far as the span grows.
    for (var i = 0; i < 9; i++) {
      await b.moveBy(const Offset(10, 0));
    }
    expect(v.zoom, closeTo(370 / 280, 1e-6), reason: 'a pinch, not a scroll');
    await a.up();
    await b.up();
    expect(rig.takePointers().where((p) => p.$3 != 0), isEmpty, reason: 'no wheel turned');
  });

  testWidgets('zoomed in, two fingers dragged together pan the picture and turn no wheel; at the whole screen they '
      'scroll', (tester) async {
    final rig = await touchRig(tester);
    final v = rig.controller.viewport;
    v.zoomTo(3, const Offset(400, 250), const Offset(200, 125));
    final before = v.origin;
    final a = await tester.startGesture(const Offset(150, 60), kind: PointerDeviceKind.touch, pointer: 1);
    final b = await tester.startGesture(const Offset(250, 60), kind: PointerDeviceKind.touch, pointer: 2);
    for (var i = 0; i < 10; i++) {
      await a.moveBy(const Offset(0, 10));
      await b.moveBy(const Offset(0, 10));
    }
    await a.up();
    await b.up();
    expect(v.zoom, closeTo(3, 1e-9));
    expect(v.origin.dy - before.dy, closeTo(100, 1e-6), reason: 'the picture went down with the fingers');
    expect(rig.takePointers(), isEmpty);

    rig.controller.resetZoom();
    final c = await tester.startGesture(const Offset(150, 20), kind: PointerDeviceKind.touch, pointer: 3);
    final d = await tester.startGesture(const Offset(250, 20), kind: PointerDeviceKind.touch, pointer: 4);
    for (var i = 0; i < 10; i++) {
      await c.moveBy(const Offset(0, 10));
      await d.moveBy(const Offset(0, 10));
    }
    await c.up();
    await d.up();
    expect(rig.takePointers().where((p) => p.$3 == ScreenButtons.wheelUp), isNotEmpty);
  });

  testWidgets('only looking: a double tap zooms in at the tapped point, another brings the whole screen back',
      (tester) async {
    final rig = await touchRig(tester);
    final v = rig.controller.viewport;
    rig.controller.viewOnly = true;
    final at = v.toRemoteOffset(const Offset(302, 81));
    final t1 = await tester.startGesture(const Offset(300, 80), kind: PointerDeviceKind.touch);
    await t1.up(timeStamp: const Duration(milliseconds: 40));
    final t2 = await downAt(tester, const Offset(302, 81), 9, const Duration(milliseconds: 200));
    await t2.up(timeStamp: const Duration(milliseconds: 240));
    expect(v.isZoomed, isTrue);
    expect((v.toRemoteOffset(const Offset(302, 81)) - at).distance, lessThan(1), reason: 'zoomed about the tap');

    final t3 = await downAt(tester, const Offset(100, 100), 10, const Duration(milliseconds: 1000));
    await t3.up(timeStamp: const Duration(milliseconds: 1040));
    final t4 = await downAt(tester, const Offset(100, 100), 11, const Duration(milliseconds: 1200));
    await t4.up(timeStamp: const Duration(milliseconds: 1240));
    expect(v.isZoomed, isFalse);
    expect(rig.takePointers(), isEmpty);
  });
}
