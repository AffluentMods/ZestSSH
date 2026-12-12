// The narrow remote screen toolbar (a tablet's split pane): the buttons on the
// left slide sideways and fade at the edge where more of them wait beyond it
// (ZestScrollFade, the other way round in a language read from right to left),
// while the lock, Menu and Disconnect stay pinned and in view.
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/screens/desktop/screen_toolbar.dart';
import 'package:zestssh/features/screens/view/screen_viewport.dart' show ScreenFit;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => debugTouchLayout = null);

  Future<void> pumpBar(WidgetTester tester, TextDirection dir) async {
    debugTouchLayout = true;
    tester.view.physicalSize = const Size(320, 200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => Directionality(textDirection: dir, child: child!),
      home: Scaffold(
        body: ScreenToolbar(
          fit: ScreenFit.fit,
          viewOnly: false,
          fullScreen: false,
          security: 'TLS',
          onAction: (_) {},
          onMenu: (_) {},
          onToggleClipboard: () {},
          onToggleSoftKeyboard: () {},
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
  }

  /// The mask's opacity (0 to 255) at [x] across a bar [width] wide.
  Future<int> maskAlpha(WidgetTester tester, TextDirection dir, double width, int x) async {
    final mask = tester.widget<ShaderMask>(find.descendant(
        of: find.byKey(const ValueKey('screen-toolbar-fade')), matching: find.byType(ShaderMask)));
    final rect = Rect.fromLTWH(0, 0, width, 10);
    final shader = mask.shaderCallback(rect);
    return (await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(rect, Paint()..shader = shader);
      final image = await recorder.endRecording().toImage(width.toInt(), 10);
      final data = (await image.toByteData())!;
      return data.getUint8((5 * width.toInt() + x) * 4 + 3);
    }))!;
  }

  Future<void> scrollToEnd(WidgetTester tester) async {
    final scroll = tester.state<ScrollableState>(
        find.descendant(of: find.byKey(const ValueKey('screen-toolbar-scroll')), matching: find.byType(Scrollable)));
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    await tester.pump();
  }

  final disconnect = find.byKey(const ValueKey('screen-toolbar-disconnect'));

  for (final dir in [TextDirection.ltr, TextDirection.rtl]) {
    final rtl = dir == TextDirection.rtl;
    testWidgets('narrow, ${rtl ? 'right to left' : 'left to right'}: fades where buttons wait, Disconnect stays in view',
        (tester) async {
      await pumpBar(tester, dir);
      expect(tester.takeException(), isNull, reason: 'no overflow');
      // The scrolling part is the faded one; Disconnect is not inside it.
      expect(find.descendant(of: find.byKey(const ValueKey('screen-toolbar-fade')), matching: disconnect), findsNothing);
      final width = tester.getSize(find.byKey(const ValueKey('screen-toolbar-fade'))).width;
      final left = 1, right = width.toInt() - 2;
      // At the start of the bar: its own edge is whole, the far one faded.
      final startEdge = rtl ? right : left, endEdge = rtl ? left : right;
      expect(await maskAlpha(tester, dir, width, startEdge), 255, reason: 'the start is not cut');
      expect(await maskAlpha(tester, dir, width, endEdge), lessThan(60), reason: 'the end fades: more waits there');
      expect(disconnect.hitTestable(), findsOneWidget);
      expect(tester.getRect(disconnect).right, lessThanOrEqualTo(320));
      expect(tester.getRect(disconnect).left, greaterThanOrEqualTo(0));

      await scrollToEnd(tester);
      expect(await maskAlpha(tester, dir, width, startEdge), lessThan(60), reason: 'the start fades once scrolled');
      expect(await maskAlpha(tester, dir, width, endEdge), 255, reason: 'the end is whole at the end');
      expect(disconnect.hitTestable(), findsOneWidget, reason: 'pinned, still in view');
    });
  }
}
