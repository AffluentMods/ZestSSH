import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/snippets/widgets/snippet_edit_dialog.dart';
import 'package:zestssh/ui/screens/snippets/widgets/snippet_variable_dialog.dart';
import 'package:zestssh/ui/widgets/zest_skeleton.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import 'shots_util.dart';

/// Pictures of the 5.5.4 copy and polish items (review item 15): the first
/// loads drawn as their rows, and the snippet dialogs' code wells in the
/// theme's colours. Off unless asked for:
///
///   flutter test --dart-define=ZEST_SHOTS=true test/visual/copy_items_shots_test.dart
///
/// Pictures land in ZEST_SHOTS_DIR (default build/shots/copy_items), named by
/// ZEST_SHOTS_TAG (before or after).
void main() {
  const dir = String.fromEnvironment('ZEST_SHOTS_DIR', defaultValue: 'build/shots/copy_items');
  const tag = String.fromEnvironment('ZEST_SHOTS_TAG', defaultValue: 'after');
  final themes = {'ember': 'default_dark', 'daylight': 'default_light'};
  var fonts = false;

  Future<void> setUpShot(WidgetTester tester, String theme, Size size, {bool touch = false}) async {
    if (!fonts) {
      await tester.runAsync(loadShotFonts);
      fonts = true;
    }
    debugTouchLayout = touch;
    addTearDown(() => debugTouchLayout = null);
    AppColors.applyTheme(BuiltInThemes.getById(theme).colorScheme);
    addTearDown(() => AppColors.applyTheme(BuiltInThemes.getById('default_dark').colorScheme));
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<void> save(WidgetTester tester, GlobalKey key, String name) async {
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$dir/$name-$tag.png')
        ..createSync(recursive: true)
        ..writeAsBytesSync(data!.buffer.asUint8List());
    });
  }

  Widget app(String theme, Widget home, {bool compact = true, GlobalKey? boundary}) => MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: BuiltInThemes.getById(theme).toThemeData(compact: compact),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        builder: (context, child) {
          L10nGlobal.update(AppLocalizations.of(context)!);
          return boundary == null ? child! : RepaintBoundary(key: boundary, child: child);
        },
        home: home,
      );

  // The four first loads, each at its real row height and in a frame of its
  // place's size.
  final loads = <String, (Size, Widget)>{
    'hosts-grid': (
      const Size(900, 420),
      const ZestSkeletonList(
        label: 'Loading hosts',
        rows: 4,
        columns: 2,
        columnGap: 12,
        gap: 12,
        card: true,
        rowHeight: 64,
        leadingSize: 36,
        leadingRadius: 9,
        padding: EdgeInsets.fromLTRB(24, 64, 24, 0),
        inset: EdgeInsets.fromLTRB(12, 0, 14, 0),
      ),
    ),
    'hosts-phone': (
      const Size(412, 520),
      const ZestSkeletonList(
        label: 'Loading hosts',
        rows: 7,
        rowHeight: 56,
        grouped: true,
        cardRadius: 14,
        leadingSize: 38,
        leadingRadius: 10,
        padding: EdgeInsets.fromLTRB(16, 40, 16, 0),
        inset: EdgeInsets.fromLTRB(12, 0, 16, 0),
      ),
    ),
    'hosts-panel': (
      const Size(260, 340),
      const ZestSkeletonList(
        label: 'Loading hosts',
        rows: 10,
        rowHeight: 30,
        secondLine: false,
        leadingSize: 16,
        leadingRadius: 4,
        leadingGap: 8,
        trailing: [7],
        inset: EdgeInsets.only(left: 14, right: 10),
      ),
    ),
    'sftp': (
      const Size(720, 360),
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Builder(
              builder: (context) => Text(
                'Loading /var/www/demo-site',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary, fontFamily: 'JetBrainsMono'),
              ),
            ),
          ),
          const Expanded(
            child: ZestSkeletonList(
              label: 'Loading /var/www/demo-site',
              rows: 14,
              rowHeight: 28.6,
              secondLine: false,
              leadingSize: 16,
              leadingRadius: 3,
              leadingGap: 8,
              trailing: [43, 98, 58],
            ),
          ),
        ],
      ),
    ),
  };

  for (final MapEntry(key: name, value: (size, after)) in loads.entries) {
    for (final MapEntry(key: look, value: theme) in themes.entries) {
      testWidgets('first load: $name ($look)', (tester) async {
        await setUpShot(tester, theme, size);
        final key = GlobalKey();
        // Before 5.5.4 each was a spinner in the middle (the SFTP one with its
        // path under it).
        final before = name == 'sftp'
            ? Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  CircularProgressIndicator(value: 0.3, color: AppColors.brandOrange),
                  const SizedBox(height: 14),
                  Text('Loading /var/www/demo-site',
                      style: TextStyle(fontSize: 12, color: AppColors.textSecondary, fontFamily: 'JetBrainsMono')),
                ]),
              )
            : Center(
                child: SizedBox.square(
                  dimension: name == 'hosts-panel' ? 18 : 36,
                  child: const CircularProgressIndicator(value: 0.3, strokeWidth: 3),
                ),
              );
        await tester.pumpWidget(app(
          theme,
          RepaintBoundary(
            key: key,
            child: Scaffold(body: tag == 'before' ? before : after),
          ),
        ));
        await tester.pump(const Duration(milliseconds: 50));
        await save(tester, key, 'load-$name-$look');
      }, skip: !shotsEnabled);
    }
  }

  for (final MapEntry(key: look, value: theme) in themes.entries) {
    testWidgets('snippet editor on a phone, its command well ($look)', (tester) async {
      await setUpShot(tester, theme, const Size(412, 760), touch: true);
      SharedPreferences.setMockInitialValues({});
      final prefs = await tester.runAsync(SharedPreferences.getInstance);
      final key = GlobalKey();
      await tester.pumpWidget(ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs!)],
        child: app(
          theme,
          RepaintBoundary(
            key: key,
            child: Scaffold(
              backgroundColor: AppColors.surface,
              body: const SnippetEditor(initialCommand: r'docker logs --tail 50 ${CONTAINER}'),
            ),
          ),
          compact: false,
        ),
      ));
      await tester.pump(const Duration(milliseconds: 100));
      await save(tester, key, 'snippet-editor-phone-$look');
    }, skip: !shotsEnabled);

    testWidgets('variable dialog on a phone, its value well ($look)', (tester) async {
      await setUpShot(tester, theme, const Size(412, 760), touch: true);
      final key = GlobalKey();
      await tester.pumpWidget(app(
        theme,
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showVariableInputDialog(
                context: context,
                variables: const [],
                snippetLabel: 'Logs',
                command: r'ssh ${USER}@demo.example.com',
              ),
              child: const Text('open'),
            ),
          ),
        ),
        compact: false,
        boundary: key,
      ));
      await tester.tap(find.text('open'));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.enterText(find.byType(TextFormField).first, 'deploy');
      await tester.pump(const Duration(milliseconds: 100));
      await save(tester, key, 'variable-dialog-phone-$look');
    }, skip: !shotsEnabled);
  }
}
