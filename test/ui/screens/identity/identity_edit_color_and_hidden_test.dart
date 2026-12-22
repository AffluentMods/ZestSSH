import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/ui/screens/identity/identity_edit_screen.dart';
import 'package:zestssh/ui/widgets/zest_color_picker.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('picking None in IdentityEditScreen clears custom colorValue in the database', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await db.into(db.identities).insert(IdentitiesCompanion.insert(
      id: 'id-1',
      label: 'Deploy',
      username: 'ops',
      authMethod: 'password',
      colorValue: const Value(0xFF123456),
      createdAt: DateTime(2026, 10, 1),
    ));

    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
    ]);
    addTearDown(container.dispose);

    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    var closed = false;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: IdentityEditScreen(
            identityId: 'id-1',
            embedded: true,
            onClose: (_) => closed = true,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // Pick None in the color picker and save.
    final picker = tester.widget<ZestColorPicker>(find.byType(ZestColorPicker));
    picker.onNoneSelected!();
    await tester.pump();

    final saveBtn = find.widgetWithText(FilledButton, en.save);
    await tester.ensureVisible(saveBtn);
    await tester.tap(saveBtn);
    await tester.pumpAndSettle();

    expect(closed, isTrue);
    final updated = (await tester.runAsync(() => db.identitiesDao.getById('id-1')))!;
    expect(updated.colorValue, isNull, reason: 'selecting None must clear stored colorValue');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
