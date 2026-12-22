import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/pages/hosts_home_page.dart';
import 'package:zestssh/features/hosts/state/host_sort_mode.dart';
import 'package:zestssh/features/hosts/widgets/host_grid_area.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';

void main() {
  testWidgets('dragging a host right by one slot or onto the last slot reorders it into that slot', (tester) async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    final now = DateTime(2026, 10, 1);
    for (var i = 0; i < 3; i++) {
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: 'h$i',
            label: 'Host $i',
            host: '192.168.10.${10 + i}',
            sortOrder: Value(i),
            createdAt: now,
            updatedAt: now,
          ));
    }

    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      healthChecksEnabledProvider.overrideWith((ref) => false),
      hostSortModeProvider.overrideWith((ref) => HostSortMode.manual),
    ]);
    addTearDown(container.dispose);

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: HostsHomePage(onConnectTo: (_) {})),
      ),
    ));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 50));
    }

    final grid = tester.widget<HostGridArea>(find.byType(HostGridArea));
    expect(grid.onReorder, isNotNull);

    // Drag h0 (index 0) onto h1 (index 1): h0 must move into slot 1 -> [h1, h0, h2].
    grid.onReorder!('h0', 'h1');
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    Future<List<String>> dbOrder() async {
      final rows = await db.connectionsDao.getAll();
      rows.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
      return [for (final r in rows) r.id];
    }

    expect(await tester.runAsync(dbOrder), ['h1', 'h0', 'h2'],
        reason: 'dragging right by one slot must not be a no-op');

    // Drag h1 (now index 0) onto h2 (index 2, last slot): h1 must reach the last slot -> [h0, h2, h1].
    tester.widget<HostGridArea>(find.byType(HostGridArea)).onReorder!('h1', 'h2');
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(await tester.runAsync(dbOrder), ['h0', 'h2', 'h1'],
        reason: 'dragging onto the last card must place the host in the last slot');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 1));
  });
}
