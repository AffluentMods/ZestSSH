import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/monitoring/server_monitor_screen.dart';
import 'package:zestssh/ui/screens/purchase/desktop_upgrade_view.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import '../helpers/monitor_table_fixture.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.owned);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sync extends StateNotifier<bool> implements CloudSyncStatusNotifier {
  _Sync(super.owned);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Labels drawn in capitals take them from the code, and are said as words
/// (5.5.4, review item 15): their strings were ALL CAPS ("ACCOUNT", "SORT",
/// "FONT SIZE", "REC"), which a screen reader can spell out letter by letter
/// and a translator copies. The look keeps its capitals.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  /// The Text that draws [drawn], and what it is said as.
  String? saidAs(WidgetTester tester, String drawn) => tester.widget<Text>(find.text(drawn)).semanticsLabel;

  for (final locale in const [Locale('en'), Locale('de')]) {
    testWidgets('the upgrade page for one who owns both: the plans and the account in capitals, said as words '
        '(${locale.languageCode})', (tester) async {
      final l10n = lookupAppLocalizations(locale);
      tester.view.physicalSize = const Size(1400, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          isProProvider.overrideWith((ref) => _Pro(true)),
          isCloudSyncProvider.overrideWith((ref) => _Sync(true)),
          currentUserProvider.overrideWithValue(const UserProfile(uid: 'u-robin', email: 'robin@example.com')),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: locale,
          home: const Scaffold(body: DesktopUpgradeView()),
        ),
      ));
      await tester.pump(const Duration(seconds: 2));
      expect(l10n.deskUpgAccountLabel, isNot(l10n.deskUpgAccountLabel.toUpperCase()), reason: 'the string is a word');
      expect(saidAs(tester, l10n.deskUpgAccountLabel.toUpperCase()), l10n.deskUpgAccountLabel);
      expect(saidAs(tester, 'SQUEEZED'), 'Squeezed');
      expect(saidAs(tester, 'JUICED'), 'Juiced');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 1));
    });
  }

  testWidgets("a phone's Monitor: the sort menu's heading in capitals, said as a word", (tester) async {
    debugTouchLayout = true;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      debugTouchLayout = null;
      debugDefaultTargetPlatformOverride = null;
    });
    final en = lookupAppLocalizations(const Locale('en'));
    final theme = BuiltInThemes.getById('graphite');
    AppColors.applyTheme(theme.colorScheme);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fleet = MonitorFleet();
    final db = (await tester.runAsync(fleet.database))!;
    final prefs = (await tester.runAsync(fleet.preferences))!;
    await tester.pumpWidget(fleet.app(fleet.overrides(db, prefs), const ServerMonitorScreen(), theme: theme.toThemeData()));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(find.byTooltip(en.monitorSortAndFilter));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(en.monitorSortHeader, isNot(en.monitorSortHeader.toUpperCase()), reason: 'the string is a word');
    expect(saidAs(tester, en.monitorSortHeader.toUpperCase()), en.monitorSortHeader);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    await tester.runAsync(db.close);
  });
}
