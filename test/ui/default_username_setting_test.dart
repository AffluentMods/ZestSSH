// Settings' default user: whom a host with no key chosen signs in as. A
// phone could not change it (only a computer's Settings had it), and a name
// cleared left a session signing in as no one (a report from an iPad,
// 23 November 2026: "by default it's at root").
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/ui/screens/settings/phone_settings_search.dart';
import 'package:zestssh/ui/screens/settings/terminal_settings_screen.dart';

void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  test('root where none is set, and where the one set was cleared; a name set as it is, its spaces trimmed',
      () async {
    Future<String> read(Map<String, Object> values) async {
      SharedPreferences.setMockInitialValues(values);
      return SettingsService(await SharedPreferences.getInstance()).defaultUsername;
    }

    expect(await read({}), 'root');
    expect(await read({'default_username': ''}), 'root');
    expect(await read({'default_username': '   '}), 'root');
    expect(await read({'default_username': ' ubuntu '}), 'ubuntu');
  });

  testWidgets("a phone's Terminal and SSH page has Default username, and changes it", (tester) async {
    tester.view.physicalSize = const Size(420, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: Locale('en'),
        home: TerminalSettingsScreen(),
      ),
    ));
    await tester.pump();
    final row = find.byKey(const ValueKey('settings-default-username'));
    await tester.scrollUntilVisible(row, 200);
    expect(find.descendant(of: row, matching: find.text(en.settingsInlineDefaultUsername)), findsOneWidget);
    expect(find.descendant(of: row, matching: find.text('root')), findsOneWidget);

    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'ubuntu');
    await tester.tap(find.text(en.save));
    await tester.pumpAndSettle();
    expect(container.read(defaultUsernameProvider), 'ubuntu');
    expect(prefs.getString('default_username'), 'ubuntu');
    expect(find.descendant(of: row, matching: find.text('ubuntu')), findsOneWidget);

    // Emptied: not taken (no one to sign in as).
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '   ');
    await tester.tap(find.text(en.save));
    await tester.pumpAndSettle();
    expect(find.text(en.identityUsernameRequired), findsOneWidget);
    expect(container.read(defaultUsernameProvider), 'ubuntu');
  });

  test("a phone's settings search finds it on that page", () {
    final found = searchPhoneSettings('default username', en, largeScreen: false);
    expect(found.map((s) => s.page), contains(PhoneSettingsPage.terminal));
  });
}
