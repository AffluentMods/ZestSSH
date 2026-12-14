import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/screens/home/home_screen.dart';
import 'package:zestssh/ui/screens/identity/identity_list_screen.dart';
import 'package:zestssh/ui/widgets/zest_bottom_nav.dart';
import 'package:zestssh/utils/platform_utils.dart';

import '../helpers/quick_wins_fixture.dart';

/// The phone's 5.5.4 fixes from the 5.5.3 review (item 14): the tab bar's
/// active pill and its height that grows with the text, Quick connect's clear
/// button, and the Keys list's small text and its last card under the +.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  mockQuickWinsChannels();

  void phone(String name, Future<void> Function(WidgetTester tester) body) {
    testWidgets(name, (tester) async {
      debugTouchLayout = true;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        await body(tester);
      } finally {
        debugTouchLayout = null;
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  phone('the tab on screen has its icon on a pill of the accent\'s fill, one pill in the bar', (tester) async {
    await pumpQuickWins(tester, const HomeScreen(), quickWinsPhone);
    final pill = find.byKey(const ValueKey('phone-tab-pill'));
    expect(pill, findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('phone-tab-0')), matching: pill), findsOneWidget,
        reason: 'Hosts is on screen');
    final box = tester.widget<AnimatedContainer>(pill).decoration! as BoxDecoration;
    expect(box.color, ZestTokens.brandFill);
    await unpumpQuickWins(tester);
  });

  phone('at twice the text size the tab bar grows instead of overflowing; at the usual size it is 58', (tester) async {
    await pumpQuickWins(tester, const HomeScreen(), quickWinsPhone);
    final bar = find.byKey(const ValueKey('phone-tab-bar'));
    expect(tester.getSize(bar).height, closeTo(ZestBottomNav.barHeight + 1, 0.01), reason: '58 and its top line');
    await unpumpQuickWins(tester);

    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpQuickWins(tester, const HomeScreen(), quickWinsPhone);
    expect(tester.takeException(), isNull, reason: 'no overflow');
    expect(tester.getSize(bar).height, greaterThan(ZestBottomNav.barHeight + 1));
    await unpumpQuickWins(tester);
  });

  phone('Quick connect: a clear button once something is typed, which empties the field and the search', (tester) async {
    final r = await pumpQuickWins(tester, const HomeScreen(), quickWinsPhone);
    final clear = find.byKey(const ValueKey('quick-connect-clear'));
    expect(clear, findsNothing, reason: 'nothing to clear');
    await tester.enterText(find.byKey(const ValueKey('quick-connect-bar-field')), 'deploy@web');
    await tester.pump();
    expect(r.container.read(connectionSearchQueryProvider), 'deploy@web');
    expect(clear, findsOneWidget);
    expect(tester.getSize(clear).height, greaterThanOrEqualTo(44));
    await tester.tap(clear);
    await tester.pump();
    expect(tester.widget<TextField>(find.byKey(const ValueKey('quick-connect-bar-field'))).controller!.text, isEmpty);
    expect(r.container.read(connectionSearchQueryProvider), isEmpty);
    expect(clear, findsNothing);
    await unpumpQuickWins(tester);
  });

  phone('the Keys list: no words under 11, and the last card is clear of the +', (tester) async {
    await pumpQuickWins(tester, const IdentityListScreen(), const Size(430, 400));
    final list = find.byType(ListView);
    for (final p in tester.renderObjectList<RenderParagraph>(find.descendant(of: list, matching: find.byType(RichText)))) {
      p.text.visitChildren((span) {
        final size = span.style?.fontSize;
        final icon = span.style?.fontFamily?.toLowerCase().contains('lucide') ?? false;
        if (span is TextSpan && span.text != null && !icon && size != null) {
          expect(size, greaterThanOrEqualTo(11), reason: '"${span.text}"');
        }
        return true;
      });
    }
    // Scrolled to its end, the last card ends above the +.
    await tester.drag(list, const Offset(0, -3000));
    await settleQuickWins(tester);
    final cards = find.descendant(of: list, matching: find.byType(InkWell));
    final fab = tester.getRect(find.byType(FloatingActionButton));
    expect(tester.getRect(cards.last).bottom, lessThanOrEqualTo(fab.top));
    await unpumpQuickWins(tester);
  });
}
