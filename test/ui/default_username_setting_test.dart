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

  testWidgets("a phone's Terminal and SSH page has the default port, the connection timeout and auto reconnect",
      (tester) async {
    tester.view.physicalSize = const Size(420, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // A timeout that is none of the choices, as a computer can set it.
    SharedPreferences.setMockInitialValues({'connection_timeout': 25});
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

    final port = find.byKey(const ValueKey('settings-default-port'));
    await tester.scrollUntilVisible(port, 200);
    expect(find.descendant(of: port, matching: find.text('22')), findsOneWidget);
    await tester.tap(port);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '70000');
    await tester.tap(find.text(en.save));
    await tester.pumpAndSettle();
    expect(find.text(en.connectionEditPortRange1To65535), findsOneWidget);
    expect(container.read(defaultPortProvider), 22);
    await tester.enterText(find.byType(TextField).last, '2222');
    await tester.tap(find.text(en.save));
    await tester.pumpAndSettle();
    expect(container.read(defaultPortProvider), 2222);
    expect(prefs.getInt('default_port'), 2222);

    final timeout = find.byKey(const ValueKey('settings-connection-timeout'));
    await tester.scrollUntilVisible(timeout, 200);
    expect(find.descendant(of: timeout, matching: find.text(en.settingsInlineSecondsOption(25))), findsOneWidget);
    await tester.tap(timeout);
    await tester.pumpAndSettle();
    expect(find.text(en.settingsInlineSecondsOption(25)), findsNWidgets(2), reason: 'the one in use is a choice');
    await tester.tap(find.text(en.settingsInlineSecondsOption(60)));
    await tester.pumpAndSettle();
    expect(prefs.getInt('connection_timeout'), 60);

    final reconnect = find.byKey(const ValueKey('settings-auto-reconnect'));
    await tester.scrollUntilVisible(reconnect, 200);
    final before = container.read(autoReconnectEnabledProvider);
    await tester.tap(reconnect);
    await tester.pumpAndSettle();
    expect(container.read(autoReconnectEnabledProvider), !before);
    expect(prefs.getBool('auto_reconnect'), !before);
  });

  test("a phone's settings search finds it on that page", () {
    final found = searchPhoneSettings('default username', en, largeScreen: false);
    expect(found.map((s) => s.page), contains(PhoneSettingsPage.terminal));
  });
}
