import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/ui/screens/desktop/widgets/snippets_library_view.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  testWidgets('picking Default in the Arrange color popup clears the category colorIndex', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    final now = DateTime(2026, 10, 1);
    await db.snippetsDao.insertSnippet(SnippetsCompanion.insert(
      id: 'sn-1',
      label: 'Check disk',
      command: 'df -h',
      category: const Value('Ops'),
      createdAt: now,
      updatedAt: now,
    ));
    await db.snippetCategoriesDao.setColor('Ops', 2);

    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
    ]);
    addTearDown(container.dispose);

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showSnippetArrangePanel(context),
              child: const Text('Open arrange'),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Open arrange'));
    await tester.pumpAndSettle();

    // Open the category color popup and pick Default.
    await tester.tap(find.byTooltip(en.snippetsCategoryColorLabel));
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.folderColorDefault));
    await tester.pumpAndSettle();

    final rows = await tester.runAsync(() => db.snippetCategoriesDao.getAll());
    final ops = rows!.firstWhere((c) => c.name == 'Ops');
    expect(ops.colorIndex, isNull, reason: 'Default must clear the custom colorIndex');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
