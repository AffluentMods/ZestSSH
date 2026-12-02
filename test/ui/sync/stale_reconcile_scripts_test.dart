import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/services/sync_data_service.dart';
import 'package:zestssh/ui/screens/sync/stale_reconcile_dialog.dart';

/// A security review: the reconcile after a long time offline listed no scripts
/// (no icon, so their row was left out), and "Adopt cloud" dropped them unseen.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  testWidgets('the scripts only on this device are listed with the rest', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showStaleReconcileDialog(context,
                  report: const StaleReconcileReport({
                    'connections': ['c1'],
                    'scripts': ['sc1', 'sc2'],
                  })),
              child: const Text('reconcile'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('reconcile'));
    await tester.pumpAndSettle();
    expect(find.text(en.staleReconcileScriptCount(2)), findsOneWidget);
    expect(find.text(en.staleReconcileConnectionCount(1)), findsOneWidget);
  });
}
