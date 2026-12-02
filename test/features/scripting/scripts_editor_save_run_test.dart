import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/scripting/script_runs.dart';
import 'package:zestssh/features/scripting/widgets/scripts_view.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/router/routes.dart';

import 'script_test_support.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The Scripts editor's Save and Run: what is run is the text as it was just saved, a new script
/// is kept once however often Save or Run is pressed, and the editor holds the script it saved
/// (its id and its text as written), never a list read before the write. Names are made up.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  setUp(() => L10nGlobal.update(en));

  late AppDatabase db;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> until(WidgetTester tester, Finder f, {Duration limit = const Duration(seconds: 30)}) async {
    final end = DateTime.now().add(limit);
    while (f.evaluate().isEmpty) {
      if (DateTime.now().isAfter(end)) {
        final shown = [
          for (final t in find.byType(Text).evaluate()) (t.widget as Text).data ?? (t.widget as Text).textSpan?.toPlainText()
        ];
        fail('never shown: $f; on screen: $shown');
      }
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pump(WidgetTester tester, {Size size = const Size(1280, 800), String? source}) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final now = DateTime(2026, 11, 24, 9);
    if (source != null) {
      await tester.runAsync(() => db.scriptsDao.insertScript(ScriptsCompanion.insert(
            id: 's1',
            name: 'Count',
            source: source,
            createdAt: now,
            updatedAt: now,
          )));
    }
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, _) => const Scaffold(body: ScriptsView())),
      GoRoute(path: Routes.upgrade, builder: (_, _) => const Scaffold(body: Text('route upgrade'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        treeDatabaseProvider.overrideWithValue(db),
        dbReadyProvider.overrideWithValue(true),
        isProProvider.overrideWith((ref) => _Pro(true)),
        isAppLockedProvider.overrideWith((ref) => _Lock()),
        scriptHostsProvider.overrideWithValue(TestHosts([kWeb])),
        scriptConnectorProvider.overrideWithValue(TestConnector((_) async => ScriptedShell())),
      ],
      child: MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        routerConfig: router,
      ),
    ));
    await settle(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  }

  final run = find.byKey(const ValueKey('script-run'));
  final save = find.byKey(const ValueKey('script-save'));
  final sourceField = find.byKey(const ValueKey('script-source'));

  /// Says yes to the plan, waits for the panel to show what the run printed, and closes it.
  Future<void> runToItsEnd(WidgetTester tester, String printed) async {
    await until(tester, find.text(en.scriptPlanTitle));
    await tester.tap(find.text(en.snippetRunAction).last);
    // (The run's status, in its panel: the list's row says how the last run ended in the same words.)
    await until(tester, find.byKey(const ValueKey('script-run-status')));
    await until(
        tester,
        find.byWidgetPredicate((w) =>
            w is Text && w.key == const ValueKey('script-run-status') && (w.data ?? '').startsWith(en.scriptEndedOk)));
    expect(find.textContaining(printed), findsOneWidget, reason: 'what ran is the text as just saved');
    await tester.tap(find.text(en.close));
    await settle(tester);
  }

  testWidgets('a kept script, edited, then Run: the plan and the run are of the text in the editor', (tester) async {
    await pump(tester, source: "console.log('ran ' + (40 + 2));");
    await tester.tap(find.byKey(const ValueKey('script-s1')));
    await settle(tester);
    await tester.enterText(sourceField, "console.log('ran ' + (50 + 5));");
    await tester.tap(run);
    await runToItsEnd(tester, 'ran 55');
    expect(find.textContaining('ran 42'), findsNothing, reason: 'the text from before the edit ran');
    expect((await tester.runAsync(() => db.scriptsDao.getById('s1')))!.source, "console.log('ran ' + (50 + 5));");
    await finish(tester);
  });

  testWidgets('a new script, then Run: it runs, once, and one script is kept however often Run is pressed',
      (tester) async {
    await pump(tester);
    await tester.tap(find.text(en.scriptsNew));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('script-name')), 'Sum');
    await tester.enterText(sourceField, "console.log('sum ' + (3 + 4));");
    await tester.tap(run);
    await runToItsEnd(tester, 'sum 7');
    expect((await tester.runAsync(db.scriptsDao.getAll))!, hasLength(1));
    // Run again: the same script, not a copy of it.
    await tester.tap(run);
    await runToItsEnd(tester, 'sum 7');
    final kept = (await tester.runAsync(db.scriptsDao.getAll))!;
    expect(kept, hasLength(1), reason: 'each Run added a copy');
    expect((await tester.runAsync(() => db.scriptsDao.getRecords(kept.single.id)))!, hasLength(2));
    await finish(tester);
  });

  testWidgets('on a phone, a new script saved twice is one script, and the editor knows it is kept',
      (tester) async {
    await pump(tester, size: const Size(390, 844));
    await tester.tap(find.text(en.scriptsNew));
    await settle(tester);
    expect(find.byType(ScriptEditorPage), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('script-name')), 'Sum');
    await tester.enterText(sourceField, "console.log('sum ' + (3 + 4));");
    await tester.ensureVisible(save);
    await tester.tap(save);
    await settle(tester);
    expect(find.byKey(const ValueKey('script-delete')), findsOneWidget, reason: 'a kept script can be deleted');
    await tester.enterText(find.byKey(const ValueKey('script-about')), 'Adds two numbers');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await settle(tester);
    final kept = (await tester.runAsync(db.scriptsDao.getAll))!;
    expect(kept, hasLength(1), reason: 'the second Save added a copy');
    expect(kept.single.description, 'Adds two numbers');
    await finish(tester);
  });
}
