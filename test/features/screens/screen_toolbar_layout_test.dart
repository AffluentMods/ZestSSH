// Layout rules for the narrow remote screen toolbar (a tablet's split pane, a
// phone's width) at several widths, text sizes and both reading directions.
// No pixels are compared: the real bar is built and its geometry is asserted.
// The lock, Menu and Disconnect stay pinned and in view, the part that slides
// never runs under them, and nothing overflows.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/screens/desktop/screen_toolbar.dart';
import 'package:zestssh/features/screens/model/screen_action.dart' show ScreenAction;
import 'package:zestssh/features/screens/view/screen_viewport.dart' show ScreenFit;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

/// The app's own fonts, so that widths are the real ones.
Future<void> _loadFonts() async {
  for (final (family, files) in [
    ('GeistSans', ['GeistSans-Regular.ttf', 'GeistSans-Medium.ttf', 'GeistSans-SemiBold.ttf', 'GeistSans-Bold.ttf']),
    ('JetBrainsMono', ['JetBrainsMono-Regular.ttf', 'JetBrainsMono-Bold.ttf']),
  ]) {
    final loader = FontLoader(family);
    for (final file in files) {
      final bytes = File('assets/fonts/$file').readAsBytesSync();
      loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
    await loader.load().timeout(const Duration(seconds: 30));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => debugTouchLayout = null);

  /// The smallest pinned target seen over every run, for the report.
  var smallest = double.infinity;
  tearDownAll(() => debugPrint('screen toolbar: smallest Disconnect side seen = $smallest'));

  final actions = <ScreenAction>[];

  Future<void> pumpBar(WidgetTester tester, double width, double scale, TextDirection dir, {required bool touch}) async {
    await tester.runAsync(_loadFonts);
    debugTouchLayout = touch;
    tester.view.physicalSize = Size(width, 200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: Directionality(textDirection: dir, child: child!),
      ),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topCenter,
          child: ScreenToolbar(
            fit: ScreenFit.fit,
            viewOnly: false,
            fullScreen: false,
            security: 'TLS',
            onAction: actions.add,
            onMenu: (_) {},
            onToggleClipboard: () {},
            onToggleSoftKeyboard: () {},
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
  }

  final disconnect = find.byKey(const ValueKey('screen-toolbar-disconnect'));
  final menu = find.byKey(const ValueKey('screen-toolbar-menu'));
  final lock = find.byKey(const ValueKey('screen-toolbar-security'));
  final sliding = find.byKey(const ValueKey('screen-toolbar-fade'));

  bool overlaps(Rect a, Rect b) => a.overlaps(b) && a.intersect(b).width > 0.5;

  for (final width in [280.0, 360.0, 480.0]) {
    for (final scale in [1.0, 2.0]) {
      for (final dir in [TextDirection.ltr, TextDirection.rtl]) {
        for (final touch in [true, false]) {
          final name = '${width.toInt()} px, text x$scale, ${dir == TextDirection.rtl ? 'RTL' : 'LTR'}, '
              '${touch ? 'touch' : 'pointer'}: no overflow, Disconnect reachable, pinned parts clear of the sliding one';
          testWidgets(name, (tester) async {
            await pumpBar(tester, width, scale, dir, touch: touch);
            // An overflow is a FlutterError raised while laying out.
            expect(tester.takeException(), isNull, reason: 'no overflow');

            final bar = tester.getRect(find.byKey(const ValueKey('screen-toolbar')));
            expect(bar.width, closeTo(width, 0.5));
            final d = tester.getRect(disconnect);
            expect(disconnect.hitTestable(), findsOneWidget, reason: 'Disconnect is hit-testable');
            expect(d.left, greaterThanOrEqualTo(bar.left - 0.01));
            expect(d.right, lessThanOrEqualTo(bar.right + 0.01));
            expect(d.top, greaterThanOrEqualTo(0));
            final min = touch ? 44.0 : 24.0;
            expect(d.width, greaterThanOrEqualTo(min), reason: 'Disconnect is wide enough');
            // The button's box is 40 high on touch; the target above and below
            // it is the bar's (HitArea), so a tap there counts: the target is
            // what a finger can hit, not the drawn box.
            final slack = ((min - d.height) / 2).clamp(0.0, 20.0);
            for (final y in [d.center.dy, d.top - slack + 0.5, d.bottom + slack - 0.5]) {
              actions.clear();
              await tester.tapAt(Offset(d.center.dx, y));
              expect(actions, [ScreenAction.disconnect], reason: 'a tap at y=$y (target of $min) hits Disconnect');
            }
            final reach = d.height + 2 * slack;
            expect(reach, greaterThanOrEqualTo(min), reason: 'Disconnect is high enough');
            final side = d.width < reach ? d.width : reach;
            if (side < smallest) smallest = side;

            // Menu and the lock are in the bar too, and the part that slides
            // ends before any of the pinned ones begin.
            final slide = tester.getRect(sliding);
            for (final pinned in [lock, menu, disconnect]) {
              expect(pinned, findsOneWidget);
              final r = tester.getRect(pinned);
              expect(r.left, greaterThanOrEqualTo(bar.left - 0.01), reason: 'pinned part inside the bar');
              expect(r.right, lessThanOrEqualTo(bar.right + 0.01), reason: 'pinned part inside the bar');
              expect(overlaps(slide, r), isFalse, reason: 'the sliding part does not run under a pinned one');
            }
            expect(overlaps(tester.getRect(menu), tester.getRect(disconnect)), isFalse);
            expect(overlaps(tester.getRect(lock), tester.getRect(menu)), isFalse);
            expect(slide.width, greaterThan(0), reason: 'the sliding part keeps some room');
            // Disconnect is at the bar's end: right in LTR, left in RTL.
            if (dir == TextDirection.ltr) {
              expect(d.center.dx, greaterThan(slide.center.dx));
            } else {
              expect(d.center.dx, lessThan(slide.center.dx));
            }
          });
        }
      }
    }
  }
}
