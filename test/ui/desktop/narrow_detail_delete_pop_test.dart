import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/core/theme/group_color.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/networks/models/network.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart';
import 'package:zestssh/features/networks/pages/networks_screen.dart';
import 'package:zestssh/features/networks/widgets/network_detail_pane.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/network_providers.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  testWidgets('deleting a network in narrow single-column mode pops the detail route', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity_status'), (call) async => null);
    tester.view.physicalSize = const Size(700, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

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

    await tester.runAsync(() => container.read(networkRepositoryProvider).create(const Network(
          id: 'net-office',
          name: 'Office',
          color: GroupColor.blue,
          icon: LucideIcons.wifi,
          triggers: [SubnetTrigger('10.50.0.0/24')],
          isFallback: false,
        )));

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: const Scaffold(body: NetworksScreen()),
      ),
    ));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 50));
    }

    // Tap the Office row in narrow mode to push the detail route.
    await tester.tap(find.text('Office'));
    await tester.pumpAndSettle();
    expect(find.byType(NetworkDetailPane), findsOneWidget);

    // Invoke the detail pane's Delete button and confirm.
    final pane = tester.widget<NetworkDetailPane>(find.byType(NetworkDetailPane));
    pane.onDelete();
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.networksDelete).last);
    await tester.pumpAndSettle();

    expect(find.byType(NetworkDetailPane), findsNothing,
        reason: 'deleting in narrow single-column mode must pop the pushed detail route');

    // Verify the other two narrow master-detail views do not compare
    // `_selectedId == null` after resetting `_selectedId = _kNewSelection`.
    for (final path in const [
      'lib/features/networks/pages/networks_screen.dart',
      'lib/ui/screens/desktop/widgets/port_forward_list_view.dart',
      'lib/features/automation/pages/automation_workflows_view.dart',
    ]) {
      final src = File(path).readAsStringSync();
      expect(src, isNot(contains('if (_selectedId == null && routeContext.mounted)')),
          reason: '$path must check the bool returned by _delete() instead of _selectedId == null');
    }

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
