import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/automation/automation_tab.dart';
import 'package:zestssh/features/scripting/widgets/scripts_view.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/ui/screens/desktop/widgets/automation_view.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The Scripts page on a computer (5.0, queue item 8): Automation's fifth tab, after Triggers, picked by
/// its tab or by another part of the app naming it (as a refused API key's notice names Triggers).
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  Future<ProviderContainer> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(2000, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro(true)),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      dbReadyProvider.overrideWithValue(true),
    ]);
    addTearDown(c.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: const Scaffold(body: AutomationView()),
      ),
    ));
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 60));
    }
    return c;
  }

  // (A tab IndexedStack keeps but does not show is offstage, where a finder does not look.)
  bool scriptsShown(WidgetTester tester) {
    expect(find.byType(ScriptsView, skipOffstage: false), findsOneWidget, reason: 'kept, as every tab is');
    return find.byType(ScriptsView).evaluate().isNotEmpty;
  }

  testWidgets('Scripts is the tab after Triggers, and shows the Scripts page', (tester) async {
    await pump(tester);
    final triggers = find.text(en.zestAutoTabTriggers);
    final scripts = find.text(en.scriptsTitle);
    expect(scripts, findsOneWidget);
    expect(tester.getTopLeft(scripts).dx, greaterThan(tester.getTopLeft(triggers).dx));
    expect(scriptsShown(tester), isFalse, reason: 'Workflows first');
    await tester.tap(scripts);
    await tester.pump();
    expect(scriptsShown(tester), isTrue);
    expect(find.byKey(const ValueKey('scripts-empty')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('another part of the app can open it, as it opens Triggers', (tester) async {
    final c = await pump(tester);
    c.read(automationTabWantedProvider.notifier).state = AutomationTab.scripts;
    await tester.pump();
    await tester.pump();
    expect(scriptsShown(tester), isTrue);
    await tester.pumpWidget(const SizedBox());
  });
}
