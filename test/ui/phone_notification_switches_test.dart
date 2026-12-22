// A phone's switches of what it tells of (found while comparing
// the five versions): security alerts had no switch on a phone, and sync did
// not carry a computer's, so a phone told of every certificate running out
// always. Now a phone has the switch of security alerts, and those of finished
// and failed transfers, which its files page tells of as a computer's does;
// and sync carries each.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/ui/screens/settings/notification_settings_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = lookupAppLocalizations(const Locale('en'));

  testWidgets("a phone's notification switches: security alerts, and transfers that "
      'finished or failed, each of which it can turn off', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: Locale('en'),
        home: NotificationSettingsScreen(),
      ),
    ));
    await tester.pumpAndSettle();

    final alerts = find.byKey(const ValueKey('settings-security-alerts'));
    await tester.ensureVisible(alerts);
    await tester.pumpAndSettle();
    expect(find.text(en.notifPrefsSecurityAlerts), findsOneWidget);
    // What it does is behind its More (4.0).
    expect(find.text(en.notifPrefsSecurityAlertsDesc), findsNothing);
    await tester.tap(find.byKey(ValueKey('settings-row-more-${en.notifPrefsSecurityAlerts}')));
    await tester.pumpAndSettle();
    expect(find.text(en.notifPrefsSecurityAlertsDesc), findsOneWidget);
    expect(tester.widget<SwitchListTile>(alerts).value, isTrue, reason: 'on until turned off');

    await tester.tap(alerts);
    await tester.pumpAndSettle();
    expect(container.read(notifySecurityAlertsProvider), isFalse);
    expect(tester.widget<SwitchListTile>(alerts).value, isFalse, reason: 'and the switch says so');
    expect(prefs.getBool('notify_security_alerts'), isFalse);

    // A transfer that finished or failed: each its own switch.
    for (final (key, provider, stored) in [
      ('settings-transfer-complete', notifyTransferCompleteProvider, 'notify_transfer_complete'),
      ('settings-transfer-failed', notifyTransferFailedProvider, 'notify_transfer_failed'),
    ]) {
      final row = find.byKey(ValueKey(key));
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(row).value, isTrue);
      await tester.tap(find.descendant(of: row, matching: find.byType(Switch)));
      await tester.pumpAndSettle();
      expect(container.read(provider), isFalse, reason: key);
      expect(prefs.getBool(stored), isFalse, reason: key);
    }
    // What else a phone tells of.
    expect(find.text(en.settingsConnectionLost), findsOneWidget);
    expect(find.text(en.notificationsResourceAlerts), findsOneWidget);
  });

  test('sync carries the switches of security alerts and of failed transfers, as those beside them', () {
    for (final key in ['notify_security_alerts', 'notify_transfer_failed', 'notify_transfer_complete', 'notify_connection_lost']) {
      expect(SettingsService.isSyncedSettingKey(key), isTrue, reason: key);
    }
  });
}
