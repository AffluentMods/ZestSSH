import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/sync_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:zestssh/ui/screens/desktop/widgets/keys_view.dart';
import 'package:zestssh/ui/screens/desktop/widgets/monitor_table_view.dart';
import 'package:zestssh/utils/redactor.dart';

import '../helpers/wide_pages_fixture.dart';
import 'shots_util.dart';

/// Pictures of the Keys page and the Server monitor at the window sizes of
/// a wide monitor down to a narrow window, with the real fonts and made-up
/// keys and hosts only. Off unless a folder is given:
///
///   flutter test --dart-define=ZEST_WIDE_SHOTS=(folder) --dart-define=ZEST_WIDE_PREFIX=after
///     --dart-define=ZEST_ORCHARDS=true test/visual/wide_pages_render_test.dart
///
/// Each page is drawn beside a strip as wide as the window's rail and hosts
/// list (316), so the page has the room it has in the window.
const _outDir = String.fromEnvironment('ZEST_WIDE_SHOTS');
const _prefix = String.fromEnvironment('ZEST_WIDE_PREFIX', defaultValue: 'after');

/// The window's rail (56) and its hosts list (260), beside every page.
const double _kShellLeft = 316;

const _sizes = [Size(2560, 1400), Size(1920, 1080), Size(1440, 900), Size(1280, 720), Size(1000, 700)];

String _name(String page, Size size, {String theme = '', String locale = '', String extra = ''}) =>
    '$_prefix-$page-${size.width.toInt()}x${size.height.toInt()}'
    '${theme.isEmpty ? '' : '-$theme'}${locale.isEmpty ? '' : '-$locale'}${extra.isEmpty ? '' : '-$extra'}';

Future<void> _save(WidgetTester tester, GlobalKey key, String name) async {
  final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final out = File('$_outDir/$name.png')..createSync(recursive: true);
    out.writeAsBytesSync(data!.buffer.asUint8List());
  });
}

/// The page beside a plain strip where the window's rail and hosts list are.
Widget _inWindow(Widget page) => Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          width: _kShellLeft,
          decoration: BoxDecoration(
            color: ZestTokens.surfacePanel,
            border: BorderDirectional(end: BorderSide(color: ZestTokens.border)),
          ),
        ),
        Expanded(child: page),
      ],
    );

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> shootKeys(WidgetTester tester, Size size,
      {String themeId = 'default_dark', String locale = 'en', bool pick = false, String then = ''}) async {
    realShadows();
    await tester.runAsync(loadShotFonts);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final (db, crud) = wideKeysDatabase();
      await tester.runAsync(() => seedWideKeys(db, crud));
      SharedPreferences.setMockInitialValues({'app_theme_id': themeId});
      final prefs = await SharedPreferences.getInstance();
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final theme = BuiltInThemes.getById(themeId);
      AppColors.applyTheme(theme.colorScheme);
      final key = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: ProviderScope(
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
            debugShowCheckedModeBanner: false,
            theme: theme.toThemeData(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: Locale(locale),
            home: Scaffold(body: _inWindow(const KeysView())),
          ),
        ),
      ));
      await settle(tester);
      if (pick) {
        await tester.tap(find.text('Ops laptop').first);
        await settle(tester);
      }
      if (then == 'select') {
        // Selecting, with two keys checked: the boxes and the bar at the foot.
        await tester.tap(find.byKey(const ValueKey('keys-select')));
        await settle(tester);
        await tester.tap(find.text('Ops laptop').first);
        await tester.tap(find.text('Router admin').first);
        await settle(tester);
      } else if (then == 'edit') {
        await tester.tap(find.byKey(const ValueKey('keys-inspector-edit')));
        await settle(tester);
      }
      final tag = themeId == 'default_dark' ? '' : (themeId == 'default_light' ? 'daylight' : themeId);
      // The narrow window opens a key's details as a page of its own: the
      // list is what is drawn there.
      await _save(tester, key,
          _name('keys', size, theme: tag, locale: locale == 'en' ? '' : locale, extra: [if (pick) 'picked', if (then.isNotEmpty) then].join('-')));
      plainShadows();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 5));
      await tester.runAsync(db.close);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      plainShadows();
    }
  }

  Future<void> shootMonitor(WidgetTester tester, Size size,
      {String themeId = 'default_dark', String locale = 'en', String? tapHost}) async {
    realShadows();
    await tester.runAsync(loadShotFonts);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      L10nGlobal.update(lookupAppLocalizations(Locale(locale)));
      final theme = BuiltInThemes.getById(themeId);
      AppColors.applyTheme(theme.colorScheme);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final fleet = WideFleet();
      final db = await tester.runAsync(fleet.database);
      final prefs = await fleet.preferences();
      final key = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: fleet.app(fleet.overrides(db!, prefs), _inWindow(const MonitorTableView()),
            theme: theme.toThemeData(), locale: Locale(locale)),
      ));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      if (tapHost != null) {
        await tester.tap(find.text(tapHost).first);
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }
      final tag = themeId == 'default_dark' ? '' : (themeId == 'default_light' ? 'daylight' : themeId);
      await _save(tester, key,
          _name('monitor', size, theme: tag, locale: locale == 'en' ? '' : locale, extra: tapHost == null ? '' : 'picked'));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
      await tester.runAsync(db.close);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      plainShadows();
    }
  }

  for (final size in _sizes) {
    testWidgets('Keys at ${size.width.toInt()}x${size.height.toInt()}', (tester) async {
      await shootKeys(tester, size);
    }, skip: _outDir.isEmpty);
    testWidgets('Keys with a key picked at ${size.width.toInt()}x${size.height.toInt()}', (tester) async {
      await shootKeys(tester, size, pick: true);
    }, skip: _outDir.isEmpty || size.width < 1300);
    testWidgets('Server monitor at ${size.width.toInt()}x${size.height.toInt()}', (tester) async {
      await shootMonitor(tester, size);
    }, skip: _outDir.isEmpty);
  }
  testWidgets('Keys selecting at 1920', (tester) async {
    await shootKeys(tester, const Size(1920, 1080), then: 'select');
  }, skip: _outDir.isEmpty);
  testWidgets('Keys editor at 2560', (tester) async {
    await shootKeys(tester, const Size(2560, 1400), pick: true, then: 'edit');
  }, skip: _outDir.isEmpty);
  testWidgets('Server monitor with a host picked at 1920', (tester) async {
    await shootMonitor(tester, const Size(1920, 1080), tapHost: 'db-primary');
  }, skip: _outDir.isEmpty);
  for (final size in const [Size(2560, 1400), Size(1440, 900)]) {
    testWidgets('Daylight at ${size.width.toInt()}', (tester) async {
      await shootKeys(tester, size, themeId: 'default_light');
      await shootMonitor(tester, size, themeId: 'default_light');
    }, skip: _outDir.isEmpty);
  }
  testWidgets('German at 2560 and 1440 (long words)', (tester) async {
    await shootKeys(tester, const Size(2560, 1400), locale: 'de');
    await shootKeys(tester, const Size(1440, 900), locale: 'de');
    await shootMonitor(tester, const Size(2560, 1400), locale: 'de');
  }, skip: _outDir.isEmpty);
  testWidgets('Arabic at 1920', (tester) async {
    await shootKeys(tester, const Size(1920, 1080), locale: 'ar');
    await shootMonitor(tester, const Size(1920, 1080), locale: 'ar');
  }, skip: _outDir.isEmpty);
}
