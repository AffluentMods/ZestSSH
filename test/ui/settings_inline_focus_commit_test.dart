import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/ui/screens/desktop/widgets/settings_inline_view.dart';

void main() {
  testWidgets('SettingsInlineView number and text fields commit edits when focus leaves via keyboard', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({kSettingsLastSectionKey: 'terminal'});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
    ]);
    addTearDown(container.dispose);

    tester.view.physicalSize = const Size(1100, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: ThemeData(visualDensity: VisualDensity.compact),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: const Scaffold(body: SettingsInlineView()),
      ),
    ));
    await tester.pumpAndSettle();

    // As tall as the pickers beside them, on a computer's compact density too.
    for (final text in ['22', 'root']) {
      expect(tester.getSize(find.widgetWithText(TextField, text)).height, greaterThanOrEqualTo(34));
      expect(tester.getCenter(find.text(text)).dy,
          closeTo(tester.getCenter(find.widgetWithText(TextField, text)).dy, 0.6));
    }

    // Edit the Default Port (_NumberField, initial value '22') and move focus
    // away without tapping outside or pressing Enter (as Tab does).
    final portField = find.widgetWithText(TextField, '22');
    expect(portField, findsOneWidget);
    await tester.enterText(portField, '2222');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(container.read(defaultPortProvider), 2222,
        reason: 'losing focus via Tab/keyboard must commit _NumberField');

    // Edit the Default Username (_TextField, initial value 'root') and move
    // focus away via keyboard.
    final userField = find.widgetWithText(TextField, 'root');
    expect(userField, findsOneWidget);
    await tester.enterText(userField, 'deploy');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(container.read(defaultUsernameProvider), 'deploy',
        reason: 'losing focus via Tab/keyboard must commit _TextField');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
