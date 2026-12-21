import 'package:drift/drift.dart' hide Column, isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/connection/connection_edit_screen.dart';

import 'shots_util.dart';

/// Pictures of the host editor's Wake-on-LAN section (5.5, Wake through) on a
/// computer, in Ember (dark) and Daylight (light): a made-up PC woken through
/// a made-up always-on SSH host. Real widgets and fonts:
///
///   flutter test --dart-define=ZEST_SHOTS=true --dart-define=ZEST_ORCHARDS=true test/visual/wake_through_shots_test.dart
///
/// Pictures land in build/shots/wake-through/.
class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _computer = TargetPlatformVariant.only(TargetPlatform.windows);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  for (final themeId in const ['default_dark', 'default_light']) {
    testWidgets('the Wake-on-LAN section of the host editor, $themeId', (tester) async {
      realShadows();
      await tester.runAsync(loadShotFonts);
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
      messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
          MockStreamHandler.inline(onListen: (arguments, events) {}));
      tester.view.physicalSize = const Size(760, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final theme = BuiltInThemes.getById(themeId);
      AppColors.applyTheme(theme.colorScheme);

      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final now = DateTime.utc(2026, 12, 16);
      await tester.runAsync(() async {
        await db.into(db.connections).insert(ConnectionsCompanion.insert(
              id: 'pi',
              label: 'pi-gateway',
              host: '192.168.10.2',
              protocol: const Value('ssh'),
              createdAt: now,
              updatedAt: now,
            ));
        await db.into(db.connections).insert(ConnectionsCompanion.insert(
              id: 'pc',
              label: 'gaming-pc',
              host: '192.168.10.40',
              port: const Value(3389),
              protocol: const Value('rdp'),
              wolMacAddress: const Value('AA:BB:CC:0D:0E:0F'),
              wolBroadcastAddress: const Value('192.168.10.255'),
              wolViaHostId: const Value('pi'),
              createdAt: now,
              updatedAt: now,
            ));
      });
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        databaseProvider.overrideWithValue(db),
        treeDatabaseProvider.overrideWithValue(db),
        isProProvider.overrideWith((ref) => _Pro(true)),
      ]);
      addTearDown(container.dispose);
      final key = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: theme.toThemeData(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: Scaffold(
              body: ConnectionEditScreen(
                inDialog: true,
                connectionId: 'pc',
                initialSection: HostEditorSection.advanced,
                onClose: () {},
              ),
            ),
          ),
        ),
      ));
      await settle(tester);
      // The MAC address field near the top of the pane, its section's header
      // above it.
      final mac = find.byWidgetPredicate((w) => w is EditableText && w.controller.text == 'AA:BB:CC:0D:0E:0F');
      await tester.ensureVisible(mac.first);
      await settle(tester);
      await tester.drag(mac.first, const Offset(0, 300));
      await settle(tester);
      FocusManager.instance.primaryFocus?.unfocus();
      await settle(tester);
      await saveShot(tester, key, 'wake-through/$shotName-$themeId', pixelRatio: 2);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(hours: 1));
      plainShadows();
    }, skip: !shotsEnabled, variant: _computer);
  }
}

/// "after" with Wake through, "before" where the shots are made from the
/// code before it (--dart-define=ZEST_SHOT_NAME=before).
const shotName = String.fromEnvironment('ZEST_SHOT_NAME', defaultValue: 'after');
