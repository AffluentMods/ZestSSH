// A phone's More > Automation, without Squeezed (5.5): the "External
// automation" row was a switch greyed out, its icon faded, and a tap on it
// did nothing: nothing said why. It is now as the app's other rows of a
// plan are: the plan's chip after its name, a switch that shows off and
// looks as any other, and a tap that opens the plans. With Squeezed the
// row is as it was: no chip, and the switch asks first and turns it on.

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/automation_provider.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/ui/screens/purchase/plan_popover.dart' show PlanChip;
import 'package:zestssh/ui/screens/settings/automation_settings_screen.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  const chip = ValueKey('automation-tier-badge');

  /// A phone's Automation page over a router that has the plans page;
  /// [pro] says whether this account has Squeezed, [savedOn] whether the
  /// setting was left on (by a plan that has ended since).
  Future<ProviderContainer> page(WidgetTester tester, {required bool pro, bool savedOn = false}) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({if (savedOn) 'automation_enabled': true});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro(pro)),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
    ]);
    addTearDown(c.dispose);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, _) => const AutomationSettingsScreen()),
      GoRoute(path: Routes.upgrade, builder: (_, _) => const Scaffold(body: Text('the plans page'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        routerConfig: router,
      ),
    ));
    await tester.pumpAndSettle();
    // (What the page starts as it opens runs out: a timer of it was left
    // waiting where a test did nothing more.)
    await tester.pump(const Duration(seconds: 1));
    return c;
  }

  final row = find.byType(SwitchListTile);
  SwitchListTile tile(WidgetTester tester) => tester.widget<SwitchListTile>(row);

  /// Anything in the row drawn faded.
  Finder faded() => find.descendant(
      of: row, matching: find.byWidgetPredicate((w) => w is Opacity && w.opacity < 1, description: 'something faded'));

  testWidgets('without Squeezed: the row has the plan\'s chip, and nothing of it is greyed or faded', (tester) async {
    await page(tester, pro: false);
    expect(find.textContaining(en.settingsMobExternalAutomation, findRichText: true), findsOneWidget);
    expect(find.text(en.settingsMobExternalAutomationDesc), findsOneWidget);
    expect(find.descendant(of: row, matching: find.byKey(chip)), findsOneWidget);
    expect(tester.widget<PlanChip>(find.byKey(chip)).plan, AccountPlan.squeezed);
    expect(tile(tester).onChanged, isNotNull, reason: 'a switch out of use is drawn greyed, with no word why');
    expect(tile(tester).value, isFalse);
    expect(faded(), findsNothing, reason: 'the row\'s icon was faded');
  });

  testWidgets('without Squeezed: a tap on the row opens the plans, and turns nothing on', (tester) async {
    final c = await page(tester, pro: false);
    await tester.tap(find.text(en.settingsMobExternalAutomationDesc));
    await tester.pumpAndSettle();
    expect(find.text('the plans page'), findsOneWidget);
    expect(find.text(en.settingsMobEnableExternalAutomationTitle), findsNothing);
    expect((c.read(automationEnabledProvider), c.read(automationProvider).enabled), (false, false));
  });

  testWidgets('without Squeezed: a tap on the switch itself opens the plans too', (tester) async {
    final c = await page(tester, pro: false);
    await tester.tap(find.descendant(of: row, matching: find.byType(Switch)));
    await tester.pumpAndSettle();
    expect(find.text('the plans page'), findsOneWidget);
    expect(c.read(automationEnabledProvider), isFalse);
  });

  testWidgets('a setting left on by a plan that has ended: the switch shows off, and its tap opens the plans',
      (tester) async {
    final c = await page(tester, pro: false, savedOn: true);
    expect(tile(tester).value, isFalse, reason: 'nothing of it runs without Squeezed');
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('the plans page'), findsOneWidget);
    expect(c.read(automationEnabledProvider), isTrue, reason: 'what was saved is left as it is');
  });

  testWidgets('with Squeezed: no chip, and the switch works as before (asks first, then turns it on, and off again)',
      (tester) async {
    final c = await page(tester, pro: true);
    expect(find.byKey(chip), findsNothing);
    expect(find.byType(PlanChip), findsNothing);
    expect(tile(tester).onChanged, isNotNull);
    expect(tile(tester).value, isFalse);
    expect(faded(), findsNothing);

    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('the plans page'), findsNothing);
    expect(find.text(en.settingsMobEnableExternalAutomationTitle), findsOneWidget);
    await tester.tap(find.text(en.commonEnable));
    await tester.pumpAndSettle();
    expect((c.read(automationEnabledProvider), c.read(automationProvider).enabled), (true, true));
    expect(tile(tester).value, isTrue);

    await tester.tap(row);
    await tester.pumpAndSettle();
    expect((c.read(automationEnabledProvider), c.read(automationProvider).enabled), (false, false));
    expect(tile(tester).value, isFalse);
  });
}
