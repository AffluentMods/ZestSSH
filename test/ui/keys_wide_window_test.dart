import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/selection/item_selection.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/sync_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/desktop/widgets/keys_inspector_pane.dart';
import 'package:zestssh/ui/screens/desktop/widgets/keys_view.dart';
import 'package:zestssh/utils/redactor.dart';

import '../helpers/wide_pages_fixture.dart';
import '../visual/shots_util.dart' show loadShotFonts;

/// The Keys page on a wide window (the owner, December 2026: "the keys are
/// too widely stretched"): the list keeps a readable width and a key's
/// details stand beside it, a key's name, fingerprint and hosts close
/// enough to read as one; a narrow window is as it was.
///
/// The page is drawn beside a strip as wide as the window's rail and hosts
/// list (316), so it has the room it has in the window.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  /// The widest a readable list is (the owner's brief: 520 to 640).
  const listMost = 640.0;
  const shellLeft = 316.0;

  late AppDatabase db;
  late Map<String, String> ids;

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// The page in a window [size] wide, in [locale]; [shown] toggles it off
  /// and on again in the same session.
  Future<ProviderContainer> pump(WidgetTester tester, Size size,
      {String locale = 'en', double textScale = 1, ValueNotifier<bool>? shown}) async {
    await tester.runAsync(loadShotFonts);
    final (database, crud) = wideKeysDatabase();
    db = database;
    ids = (await tester.runAsync(() => seedWideKeys(db, crud)))!;
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final show = shown ?? ValueNotifier(true);
    // The app's own theme and fonts: words measured as the app draws them.
    final theme = BuiltInThemes.getById('default_dark');
    AppColors.applyTheme(theme.colorScheme);
    late ProviderContainer container;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        databaseProvider.overrideWithValue(db),
        identitiesDaoProvider.overrideWithValue(db.identitiesDao),
        identityCrudProvider.overrideWithValue(crud),
        syncIsActiveProvider.overrideWith((ref) async => true),
        recordingModeProvider.overrideWith((ref) => false),
        recordingRedactLevelProvider.overrideWith((ref) => RedactLevel.layout),
      ],
      child: MaterialApp(
        theme: theme.toThemeData(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: Locale(locale),
        home: Scaffold(
          body: Consumer(builder: (context, ref, _) {
            container = ProviderScope.containerOf(context);
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(width: shellLeft),
                Expanded(
                  child: ValueListenableBuilder<bool>(
                    valueListenable: show,
                    builder: (context, on, _) => on ? const KeysView() : const SizedBox(),
                  ),
                ),
              ],
            );
          }),
        ),
      ),
    ));
    await settle(tester);
    return container;
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 5));
    await tester.runAsync(db.close);
  }

  Finder row(String name) => find.byKey(ValueKey(ids[name]!));
  Finder inPane(Finder f) => find.descendant(of: find.byType(KeysInspectorPane), matching: f);

  testWidgets('2560 wide: the list keeps a readable width and the first key\'s details stand beside it', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await pump(tester, const Size(2560, 1400));
      final list = tester.getSize(row('Ops laptop'));
      expect(list.width, lessThanOrEqualTo(listMost), reason: 'a row as wide as the list, no wider than reads as one');
      expect(find.byType(KeysInspectorPane), findsOneWidget, reason: 'the details beside the list, none picked');
      // The table's first key (SSH keys, by name): Build key.
      expect(inPane(find.text('Build key')), findsOneWidget);
      // Its name, its fingerprint and its hosts in one row of a short list.
      final name = tester.getRect(find.descendant(of: row('Ops laptop'), matching: find.text('Ops laptop')));
      final hosts = tester.getRect(find.byKey(ValueKey('keys-row-used-by-${ids['Ops laptop']}')));
      expect(hosts.right - name.left, lessThan(listMost));
      // When it was last used and added are in the details, not in the row.
      expect(find.text('LAST USED'), findsNothing);
      expect(inPane(find.byKey(const ValueKey('keys-inspector-subtitle'))), findsOneWidget);
      // Beside the list for good: no close that would only bring another key.
      expect(find.byKey(const ValueKey('keys-inspector-close')), findsNothing);
      expect(tester.takeException(), isNull);
      await finish(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('a narrow window is as it was: the table with its columns, no details until a key is picked',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await pump(tester, const Size(1000, 700));
      expect(find.byType(KeysInspectorPane), findsNothing);
      expect(find.text('USED BY'), findsOneWidget);
      expect(find.text('LAST USED'), findsOneWidget);
      expect(tester.getSize(row('Ops laptop')).width, greaterThan(600), reason: 'the list has the whole page');
      await finish(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('another key picked changes the details; the page opens on it again this session', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final shown = ValueNotifier(true);
      await pump(tester, const Size(2560, 1400), shown: shown);
      await tester.tap(find.descendant(of: row('Ops laptop'), matching: find.text('Ops laptop')));
      await settle(tester);
      expect(inPane(find.text('Ops laptop')), findsOneWidget);
      expect(inPane(find.text(wideOpsFingerprint)), findsOneWidget, reason: 'the whole fingerprint');
      expect(inPane(find.text('cache-01')), findsOneWidget, reason: 'the hosts that use it');
      expect(inPane(find.text('Build key')), findsNothing);
      // Away and back (another page in its place): the last key open.
      shown.value = false;
      await settle(tester);
      shown.value = true;
      await settle(tester);
      expect(inPane(find.text('Ops laptop')), findsOneWidget);
      await finish(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('Select still selects several keys in the list beside the details', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final container = await pump(tester, const Size(2560, 1400));
      await tester.tap(find.byKey(const ValueKey('keys-select')));
      await settle(tester);
      expect(find.byKey(ValueKey('key-row-box-${ids['Ops laptop']}')), findsOneWidget);
      await tester.tap(find.descendant(of: row('Ops laptop'), matching: find.text('Ops laptop')));
      await tester.tap(find.descendant(of: row('Router admin'), matching: find.text('Router admin')));
      await settle(tester);
      expect(container.read(keySelectionProvider).selected, {ids['Ops laptop'], ids['Router admin']});
      expect(find.byKey(const ValueKey('key-selection-bar')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await finish(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  for (final locale in const ['en', 'de', 'ja']) {
    for (final scale in const [1.0, 1.3]) {
      testWidgets('a long name and a long fingerprint run over nothing ($locale, text at $scale)', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          for (final size in const [Size(2560, 1400), Size(1920, 1080), Size(1440, 900), Size(1280, 720), Size(1000, 700)]) {
            await pump(tester, size, locale: locale, textScale: scale);
            expect(tester.takeException(), isNull, reason: '$size');
            final long = find.descendant(of: row(wideLongKeyName), matching: find.byType(RichText));
            expect(long, findsWidgets);
            await finish(tester);
          }
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  }
}
