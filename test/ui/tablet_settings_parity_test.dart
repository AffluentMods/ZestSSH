import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart' show securityLockEnabledProvider;
import 'package:zestssh/providers/sync_health_provider.dart';
import 'package:zestssh/providers/update_providers.dart';
import 'package:zestssh/services/update_check_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/desktop/widgets/settings_inline_view.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import '../a11y/a11y_checks.dart' show settleA11y;

class _NoOrchards implements OrchardDatabaseStorage {
  @override
  Future<bool> exists(String orchardId) async => false;
  @override
  Future<AppDatabase> open(String orchardId, String keyHex) async => throw StateError('no team here');
  @override
  Future<void> delete(String orchardId) async {}
  @override
  Future<List<String>> list() async => const [];
}

/// A tablet's large screen shows the computer's Settings at touch size. The platform parity audit of
/// November 2026 found switches there that did nothing: "Lock when the computer locks" (nothing tells a
/// tablet), and "Update available" (a tablet's store keeps it up to date, and no check runs there, nor in
/// a store's build on a computer). They are shown only where they do something.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  tearDown(() => debugTouchLayout = null);

  Future<void> pump(WidgetTester tester, String section, {required bool touch, required bool checksForUpdates}) async {
    debugTouchLayout = touch;
    L10nGlobal.update(en);
    final t = BuiltInThemes.getById('default_dark');
    AppColors.applyTheme(t.colorScheme);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({kSettingsLastSectionKey: section});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    tester.view.physicalSize = const Size(1274, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final updates = UpdateCheckService(
        storeBuild: !checksForUpdates, manifestUrl: 'https://example.invalid/latest.json', trustedKeys: const ['a made-up key']);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseSessionProvider.overrideWith((ref) => DatabaseSessionNotifier()..seed(db)),
      orchardDatabaseStorageProvider.overrideWithValue(_NoOrchards()),
      syncHealthClockProvider.overrideWith((ref) => Stream.value(DateTime(2026, 11, 24, 12))),
      securityLockEnabledProvider.overrideWith((ref) => true),
      updateCheckServiceProvider.overrideWithValue(updates),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: t.toThemeData(compact: touch ? false : null),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: const Scaffold(body: SettingsInlineView()),
      ),
    ));
    await settleA11y(tester);
  }

  Future<void> takeDown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  }

  testWidgets('"Lock when the computer locks": a computer\'s, not on a tablet', (tester) async {
    for (final touch in [false, true]) {
      await pump(tester, 'security', touch: touch, checksForUpdates: true);
      expect(find.byKey(const ValueKey('settings-lock-with-computer')), touch ? findsNothing : findsOneWidget,
          reason: 'touch: $touch');
      await takeDown(tester);
    }
  });

  testWidgets('"Update available": where this build looks for updates only', (tester) async {
    for (final checks in [true, false]) {
      await pump(tester, 'notifications', touch: false, checksForUpdates: checks);
      expect(find.byKey(const ValueKey('settings-notify-update')), checks ? findsOneWidget : findsNothing,
          reason: 'checks: $checks');
      await takeDown(tester);
    }
  });

  // The audit: the session log folder's Open folder did nothing on a tablet (its folder is the app's own,
  // which no file manager opens), and the phone's Browse logs was not there.
  testWidgets("the session logs: a computer's folder, a tablet's Browse logs page", (tester) async {
    for (final touch in [false, true]) {
      await pump(tester, 'terminal', touch: touch, checksForUpdates: true);
      expect(find.byKey(const ValueKey('settings-session-log-folder')), touch ? findsNothing : findsOneWidget);
      expect(find.byKey(const ValueKey('settings-session-logs-browse')), touch ? findsOneWidget : findsNothing);
      await takeDown(tester);
    }
  });

  // The audit: the large screen showed the keys row with nothing to change it, and no keyboard settings
  // (volume keys, keyboard incognito, the compact keyboard; Option as Meta on an iPad).
  testWidgets("Keyboard and mouse: a tablet's way to the phone's keyboard page, not a computer's", (tester) async {
    for (final touch in [false, true]) {
      await pump(tester, 'keyboard', touch: touch, checksForUpdates: true);
      expect(find.byKey(const ValueKey('settings-keyboard-row-page')), touch ? findsOneWidget : findsNothing);
      await takeDown(tester);
    }
  });

  // The audit: the large screen had no hardware-backed vault switch (a tablet has its Keystore or Secure
  // Enclave, as the phone's screen offers) and said "BitLocker" in a computer's disk note.
  testWidgets("Security: the hardware-backed vault on a tablet too; the disk note a computer's", (tester) async {
    for (final touch in [false, true]) {
      await pump(tester, 'security', touch: touch, checksForUpdates: true);
      expect(find.text(en.secSetHwEncryption), findsOneWidget, reason: 'touch: $touch');
      expect(find.byKey(const ValueKey('settings-disk-note')), touch ? findsNothing : findsOneWidget);
      await takeDown(tester);
    }
  });
}
