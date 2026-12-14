import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/core/theme/zest_colors.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/screens/purchase/desktop_upgrade_view.dart';

import 'a11y_checks.dart';
import 'hosts_a11y_harness.dart' hide a11yFailures;

class _Sync extends StateNotifier<bool> implements CloudSyncStatusNotifier {
  _Sync(super.owned);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A computer's upgrade page in every state (nothing owned, both picked,
/// Squeezed owned, Juiced owned, everything owned), held to the accessibility
/// pass's checks in Ember, Graphite and Daylight: every word reads at 4.5:1
/// on what is painted behind it, every icon at 3:1, every control has a name
/// and a mouse's target. It drew a fixed dark palette whatever the theme (a
/// black page on Daylight) with greys of 3.2:1 and 2.1:1 (#666666 and
/// #4A4A4A on #141414), under an aurora and a dot grid.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final l10n = lookupAppLocalizations(const Locale('en'));

  Future<void> pumpUpgrade(WidgetTester tester, String themeId, {required bool pro, required bool sync}) async {
    await pumpA11y(tester, const DesktopUpgradeView(), themeId: themeId, scaffold: false, overrides: [
      isProProvider.overrideWith((ref) => A11yPro(pro)),
      isCloudSyncProvider.overrideWith((ref) => _Sync(sync)),
    ]);
    await tester.pump(const Duration(seconds: 1));
  }

  for (final themeId in a11yThemes) {
    testWidgets('the upgrade page reads in every state ($themeId)', (tester) async {
      final handle = tester.ensureSemantics();
      final failures = <String>[];
      for (final (name, pro, sync) in const [
        ('nothing owned', false, false),
        ('Squeezed owned', true, false),
        ('Juiced owned', false, true),
        ('everything owned', true, true),
      ]) {
        await pumpUpgrade(tester, themeId, pro: pro, sync: sync);
        // The page follows the theme: its ground is the theme's pane.
        final page = tester.widget<Scaffold>(find.byType(Scaffold).first).backgroundColor;
        if (page != ZestTokens.surfaceBase) failures.add('$name ($themeId): the page is $page, not the theme pane');
        // With nothing picked, Continue is turned off (the app's own
        // turned-off button): WCAG asks nothing of its words.
        failures.addAll(await a11yCheck(tester,
            computer: true, where: '$name ($themeId)', except: {if (!pro && !sync) l10n.deskUpgContinue}));
        if (!pro && !sync) {
          // Both products picked: the selected cards and the armed summary.
          await tester.tap(find.text(l10n.deskUpgSqueezedTagline));
          await tester.tap(find.text(l10n.deskUpgJuicedTagline));
          await tester.pump(const Duration(seconds: 1));
          await tester.pump(const Duration(seconds: 1));
          failures.addAll(await a11yCheck(tester, computer: true, where: 'both picked ($themeId)'));
        }
        await finishA11y(tester);
      }
      expect(failures, isEmpty);
      handle.dispose();
    });
  }

  testWidgets('Daylight draws a light page, not the old fixed black one', (tester) async {
    await pumpUpgrade(tester, 'default_light', pro: false, sync: false);
    final page = tester.widget<Scaffold>(find.byType(Scaffold).first).backgroundColor!;
    expect(page.computeLuminance(), greaterThan(0.5));
    expect(ZestColors.contrast(page, ZestTokens.textPrimary), greaterThan(7));
    await finishA11y(tester);
  });
}
