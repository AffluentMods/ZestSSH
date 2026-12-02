import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/scripting/script_runs.dart';
import 'package:zestssh/features/scripting/script_service.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/ui/widgets/command_palette.dart';

import '../features/scripting/script_test_support.dart';

/// The command palette's Run script (5.0, step 3): with Squeezed, it lists the person's scripts
/// alone (as `!` first does), as the snippets are listed, and a script picked runs as every
/// script runs (its plan first); without Squeezed, no script is listed and Run script opens the
/// upgrade page. Esc takes the filter off first. Hosts and scripts are made up.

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

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  final script = SavedScript(
    id: 'sc1',
    name: 'Uptime report',
    source: "const s = await zest.session.open('h1');\nawait s.run('uptime');",
    description: 'How long each web host has been up',
    createdAt: DateTime.utc(2026, 11, 23),
    updatedAt: DateTime.utc(2026, 11, 23),
  );

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Finder row(String id) => find.byKey(ValueKey('palette-row-$id'));
  final query = find.byKey(const ValueKey('palette-query'));

  /// The palette opened over an app with [script] kept; [pro]: Squeezed.
  Future<AppDatabase> open(WidgetTester tester, {required bool pro}) async {
    L10nGlobal.update(en);
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    SharedPreferences.setMockInitialValues(const {});
    final prefs = (await tester.runAsync(SharedPreferences.getInstance))!;
    late BuildContext at;
    late WidgetRef refAt;
    final router = GoRouter(routes: [
      GoRoute(
          path: '/',
          builder: (context, _) => Scaffold(body: Consumer(builder: (context, ref, _) {
                at = context;
                refAt = ref;
                return const SizedBox.expand();
              }))),
      GoRoute(path: Routes.upgrade, builder: (context, _) => const Scaffold(body: Text('the upgrade page'))),
    ]);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        databaseProvider.overrideWithValue(db),
        treeDatabaseProvider.overrideWithValue(db),
        dbReadyProvider.overrideWithValue(true),
        isAppLockedProvider.overrideWith((ref) => _Lock()),
        isProProvider.overrideWith((ref) => _Pro(pro)),
        savedScriptsProvider.overrideWith((ref) => Stream.value([script])),
        scriptHostsProvider.overrideWithValue(TestHosts([kWeb])),
        scriptConnectorProvider.overrideWithValue(TestConnector((_) async => ScriptedShell())),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
      ),
    ));
    await settle(tester);
    showCommandPalette(at, refAt).ignore();
    await settle(tester);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 10));
      await tester.runAsync(db.close);
    });
    return db;
  }

  testWidgets('with Squeezed: Run script lists the scripts alone, and keeps the palette open', (tester) async {
    await open(tester, pro: true);
    // The empty search says what it finds, and the sign that lists the scripts alone (a design decision:
    // the footer keeps its four).
    expect(find.text(en.zestPaletteHintScripts), findsOneWidget);
    // Found as any action is; the script found with it, under its own header.
    await tester.enterText(query, 'run script');
    await settle(tester);
    expect(find.descendant(of: row('action_run_script'), matching: find.text(en.paletteRunScript)), findsOneWidget);
    await tester.enterText(query, 'uptime');
    await settle(tester);
    expect(row('script_sc1'), findsOneWidget);
    expect(find.text(en.zestPaletteScripts.toUpperCase()), findsOneWidget);

    await tester.enterText(query, 'run script');
    await settle(tester);
    await tester.tap(row('action_run_script'));
    await settle(tester);
    expect(query, findsOneWidget, reason: 'the palette stays open');
    expect(tester.widget<TextField>(query).controller!.text, '!');
    expect(row('script_sc1'), findsOneWidget);
    expect(row('action_run_script'), findsNothing, reason: 'the scripts alone');
    expect(find.descendant(of: row('script_sc1'), matching: find.text('How long each web host has been up')), findsOneWidget);

    // Found by what was typed after the sign; Esc takes the sign off, then closes.
    await tester.enterText(query, '!uptime');
    await settle(tester);
    expect(row('script_sc1'), findsOneWidget);
    await tester.enterText(query, '!nothing-like-it');
    await settle(tester);
    expect(row('script_sc1'), findsNothing);
    await tester.enterText(query, '!');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(tester.widget<TextField>(query).controller!.text, '');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(query, findsNothing);
  });

  testWidgets('a script picked runs as every script runs: its plan comes first', (tester) async {
    await open(tester, pro: true);
    await tester.enterText(query, '!');
    await settle(tester);
    await tester.tap(row('script_sc1'));
    final end = DateTime.now().add(const Duration(seconds: 30));
    while (find.text(en.scriptPlanTitle).evaluate().isEmpty) {
      if (DateTime.now().isAfter(end)) fail('no plan');
      await settle(tester);
    }
    expect(query, findsNothing, reason: 'the palette closed');
    await tester.tap(find.text(en.cancel));
    await settle(tester);
    expect(find.text(en.scriptPlanTitle), findsNothing);
  });

  testWidgets('without Squeezed: no script is listed, and Run script opens the upgrade page', (tester) async {
    await open(tester, pro: false);
    expect(find.text(en.zestPaletteHint), findsOneWidget, reason: 'no scripts to name');
    expect(row('script_sc1'), findsNothing);
    await tester.enterText(query, '!');
    await settle(tester);
    expect(row('script_sc1'), findsNothing);
    await tester.enterText(query, 'run script');
    await settle(tester);
    await tester.tap(row('action_run_script'));
    await settle(tester);
    await tester.pumpAndSettle();
    expect(query, findsNothing);
    expect(find.text('the upgrade page'), findsOneWidget);
  });
}
