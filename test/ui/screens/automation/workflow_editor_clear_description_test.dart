import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/workflow.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/workflow_provider.dart';
import 'package:zestssh/ui/screens/automation/workflow_editor_screen.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  testWidgets('clearing workflow description saves null instead of keeping the old description', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
    ]);
    addTearDown(container.dispose);

    final existing = Workflow.create(name: 'Nightly', description: 'Old notes').copyWith(id: 'wf-1');
    await tester.runAsync(() => container.read(workflowsProvider.notifier).addWorkflow(existing));

    var closedWithSaved = false;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: WorkflowEditorScreen(
            workflow: existing,
            embedded: true,
            onClose: (saved) => closedWithSaved = saved,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // Clear the description text field and save.
    final descField = find.widgetWithText(TextField, 'Old notes');
    expect(descField, findsOneWidget);
    await tester.enterText(descField, '');
    await tester.tap(find.text(en.save));
    await tester.pumpAndSettle();

    expect(closedWithSaved, isTrue);
    final updated = container.read(workflowsProvider.notifier).getById('wf-1')!;
    expect(updated.description, isNull);
  });
}
