import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/ui/screens/purchase/desktop_upgrade_view.dart';
import 'package:zestssh/ui/screens/purchase/plan_popover.dart';
import 'package:zestssh/ui/screens/purchase/pricing_modal.dart';
import 'package:zestssh/ui/screens/purchase/upgrade_screen.dart';

import '../visual/shots_util.dart';

/// The paid plans are shown by their full names (Personal Pro - Squeezed,
/// Hosted Sync - Juiced, Personal Complete - Bundle), longer than the brands
/// alone. In every language, on the narrowest places they stand (the plan
/// chip in the rail's foot, the plan popover and the upgrade pages on a small
/// phone, a computer's upgrade page in a small window), nothing runs over and
/// no name is cut: a name that does not fit goes on to a second line.

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Cloud extends StateNotifier<bool> implements CloudSyncStatusNotifier {
  _Cloud(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _plans = [AccountPlan.free, AccountPlan.squeezed, AccountPlan.juiced, AccountPlan.bundle];

bool _pro(AccountPlan plan) => plan == AccountPlan.squeezed || plan == AccountPlan.bundle;
bool _cloud(AccountPlan plan) => plan == AccountPlan.juiced || plan == AccountPlan.bundle;

void main() {
  Future<void> pump(WidgetTester tester, Widget home,
      {required Locale locale, required AccountPlan plan, required Size size}) async {
    await tester.runAsync(loadShotFonts);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        isProProvider.overrideWith((_) => _Pro(_pro(plan))),
        isCloudSyncProvider.overrideWith((_) => _Cloud(_cloud(plan))),
        teamSeatProvider.overrideWith((_) => false),
        currentUserProvider.overrideWithValue(const UserProfile(uid: 'u-demo', email: 'demo@example.com')),
        offeringsProvider.overrideWith((ref) => Completer<Offerings>().future),
        planPageOpenerProvider.overrideWithValue((_) async {}),
        planPurchaseOpenerProvider.overrideWithValue((_) {}),
      ],
      child: MaterialApp(
        theme: ThemeData(fontFamily: 'GeistSans', brightness: Brightness.dark),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: locale,
        home: home,
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// Every line of text on screen that holds a plan's full name is laid out
  /// whole: no ellipsis, no line limit reached, and no word of the name
  /// broken across two lines.
  void namesWhole(WidgetTester tester, AppLocalizations l10n, String where, {bool words = true}) {
    final names = [l10n.narrowSidebarTierSqueezed, l10n.narrowSidebarTierJuiced, l10n.pricingTierBundle];
    var seen = 0;
    for (final paragraph in tester.renderObjectList<RenderParagraph>(find.byType(RichText))) {
      final text = paragraph.text.toPlainText();
      if (!names.any(text.contains)) continue;
      seen++;
      expect(paragraph.didExceedMaxLines, isFalse, reason: '$where: "$text" is cut');
      if (!words) continue;
      for (final name in names.where(text.contains)) {
        final at = text.indexOf(name);
        // Words as a line may break them: at a space, or after a hyphen
        // ("Sync-|Hosting").
        for (final word in RegExp(r'[^\s-]+-?').allMatches(name)) {
          if (word.end - word.start > 1) {
            double lineOf(int offset) => paragraph.getOffsetForCaret(TextPosition(offset: offset), Rect.zero).dy;
            expect(lineOf(at + word.end - 1), lineOf(at + word.start),
                reason: '$where: "${word.group(0)}" broken in "$text"');
          }
        }
      }
    }
    expect(seen, greaterThan(0), reason: '$where: a plan is named');
  }

  Future<void> done(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  for (final locale in AppLocalizations.supportedLocales) {
    final l10n = lookupAppLocalizations(locale);

    testWidgets('$locale: the plan chip as wide as the rail foot\'s tile shows each name whole', (tester) async {
      for (final plan in _plans.skip(1)) {
        for (final scale in [1.0, 1.25]) {
          await pump(
            tester,
            Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
                child: const Scaffold(
                  body: Align(
                    alignment: Alignment.bottomLeft,
                    // The tile in a computer's rail, 200 wide: the rail less
                    // its border, the foot's and the tile's padding and
                    // Discord.
                    child: SizedBox(
                      width: 135,
                      child: Align(alignment: Alignment.centerLeft, child: PlanChip(fitWords: true)),
                    ),
                  ),
                ),
              ),
            ),
            locale: locale,
            plan: plan,
            size: const Size(800, 600),
          );
          expect(tester.takeException(), isNull, reason: '$locale $plan $scale');
          namesWhole(tester, l10n, '$locale $plan chip at $scale');
        }
      }
      await done(tester);
    });

    testWidgets('$locale: the plan popover on a phone 320 wide', (tester) async {
      for (final plan in _plans) {
        await pump(
          tester,
          const Scaffold(body: SingleChildScrollView(child: PlanPopover())),
          locale: locale,
          plan: plan,
          size: const Size(320, 900),
        );
        expect(tester.takeException(), isNull, reason: '$locale $plan');
        namesWhole(tester, l10n, '$locale $plan popover');
      }
      await done(tester);
    });

    testWidgets('$locale: a phone\'s upgrade page 320 wide, for each plan held', (tester) async {
      UpgradeScreen.debugDesktop = false;
      addTearDown(() => UpgradeScreen.debugDesktop = null);
      for (final plan in _plans) {
        await pump(tester, const UpgradeScreen(), locale: locale, plan: plan, size: const Size(320, 2400));
        expect(tester.takeException(), isNull, reason: '$locale $plan');
        namesWhole(tester, l10n, '$locale $plan upgrade page');
      }
      await done(tester);
    });

    testWidgets('$locale: the pricing dialog, on a phone 360 wide and at its own 780', (tester) async {
      for (final plan in _plans) {
        // On a phone its three cards are narrower than many a word in any
        // language (they were before the full names): nothing runs over and
        // no name is cut short.
        await pump(tester, const Scaffold(body: PricingModal()), locale: locale, plan: plan, size: const Size(360, 1600));
        expect(tester.takeException(), isNull, reason: '$locale $plan');
        namesWhole(tester, l10n, '$locale $plan pricing 360', words: false);
        await pump(tester, const Scaffold(body: PricingModal()), locale: locale, plan: plan, size: const Size(860, 1200));
        expect(tester.takeException(), isNull, reason: '$locale $plan');
        namesWhole(tester, l10n, '$locale $plan pricing 780');
      }
      await done(tester);
    });

    testWidgets('$locale: a computer\'s upgrade page in a small window', (tester) async {
      for (final plan in _plans.take(3)) {
        await pump(tester, const Scaffold(body: DesktopUpgradeView()), locale: locale, plan: plan, size: const Size(900, 1400));
        expect(tester.takeException(), isNull, reason: '$locale $plan');
        namesWhole(tester, l10n, '$locale $plan desktop upgrade');
      }
      await done(tester);
    });
  }
}
