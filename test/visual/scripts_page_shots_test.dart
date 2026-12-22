import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/scripting/widgets/scripts_view.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';

import 'shots_util.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The Scripts page, first version (5.0, queue item 8), at a phone's, a tablet's and a computer's size,
/// in the dark and the light theme, with the app's own fonts: nothing runs over, the editor is beside the
/// list where there is room for both and a page of its own where there is not, and the AI app's draft
/// and the password note read as designed. Pictures with --dart-define=ZEST_SHOTS=true (build/shots/).
/// Demo data only.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final l10n = lookupAppLocalizations(const Locale('en'));

  Future<AppDatabase> seeded({bool none = false}) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    if (none) return db;
    final made = DateTime(2026, 11, 20, 9);
    await db.scriptsDao.insertDraft(ScriptDraftsCompanion.insert(
      id: 'd1',
      name: 'Rotate the web logs',
      source: "for (const h of ['web-01', 'web-02']) {\n  zest.connect(h).run('logrotate -f /etc/logrotate.conf');\n}",
      proposedBy: 'Claude Desktop',
      createdAt: made,
    ));
    for (final (id, name, about, ended) in [
      ('s1', 'Disk check', 'Free space on every web host', 'ok'),
      ('s2', 'Restart the cache', null, 'error'),
      ('s3', 'Nightly backup', null, null),
    ]) {
      await db.scriptsDao.insertScript(ScriptsCompanion.insert(
        id: id,
        name: name,
        source: "const s = zest.connect('web-01');\ns.run('df -h /');\nzest.log(s.output);",
        description: Value(about),
        lastEndedAs: Value(ended),
        createdAt: made,
        updatedAt: made,
      ));
    }
    return db;
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 40));
    }
  }

  for (final themeId in ['graphite', 'default_light']) {
    final tag = themeId == 'graphite' ? 'dark' : 'light';
    for (final (size, kind) in [
      (const Size(390, 844), 'phone'),
      (const Size(820, 1180), 'tablet'),
      (const Size(1440, 900), 'computer'),
    ]) {
      testWidgets('the Scripts page on a $kind ($tag)', (tester) async {
        await tester.runAsync(loadShotFonts);
        if (shotsEnabled) realShadows();
        debugDefaultTargetPlatformOverride = kind == 'computer' ? TargetPlatform.windows : TargetPlatform.android;
        L10nGlobal.update(l10n);
        AppColors.applyTheme(BuiltInThemes.getById(themeId).colorScheme);
        try {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          SharedPreferences.setMockInitialValues({});
          final prefs = await SharedPreferences.getInstance();
          final db = (await tester.runAsync(seeded))!;
          final key = GlobalKey();
          await tester.pumpWidget(RepaintBoundary(
            key: key,
            child: ProviderScope(
              overrides: [
                sharedPreferencesProvider.overrideWithValue(prefs),
                treeDatabaseProvider.overrideWithValue(db),
                dbReadyProvider.overrideWithValue(true),
                isProProvider.overrideWith((ref) => _Pro()),
              ],
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: BuiltInThemes.getById(themeId).toThemeData(),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                locale: const Locale('en'),
                home: Scaffold(appBar: AppBar(title: Text(l10n.scriptsTitle)), body: const ScriptsView()),
              ),
            ),
          ));
          await settle(tester);
          expect(tester.takeException(), isNull, reason: 'nothing runs over');
          expect(find.byKey(const ValueKey('script-draft-d1')), findsOneWidget);
          expect(find.text(l10n.scriptsDraftBy('Claude Desktop')), findsOneWidget);
          expect(find.text(l10n.scriptsLastRun(l10n.scriptEndedError)), findsOneWidget);
          final wide = size.width >= ScriptsView.wideFrom;
          expect(find.byKey(const ValueKey('scripts-pick-one')), wide ? findsOneWidget : findsNothing);
          if (shotsEnabled) await saveShot(tester, key, 'scripts_${kind}_${tag}_list');

          // The draft opened: who proposed it, that it never runs.
          await tester.tap(find.byKey(const ValueKey('script-draft-d1')));
          await settle(tester);
          expect(tester.takeException(), isNull);
          expect(find.byKey(const ValueKey('script-draft-note')), findsOneWidget);
          expect(find.byType(ScriptEditorPage), wide ? findsNothing : findsOneWidget,
              reason: 'beside the list where there is room, a page of its own where there is not');
          if (shotsEnabled) await saveShot(tester, key, 'scripts_${kind}_${tag}_draft');

          // The password note, on saving a line that looks like one.
          await tester.enterText(find.byKey(const ValueKey('script-source')),
              "const s = zest.connect('db-01');\ns.run('PGPASSWORD=S3cretPw pg_dump shop');");
          await tester.tap(find.byKey(const ValueKey('script-save')));
          await settle(tester);
          expect(tester.takeException(), isNull);
          expect(find.text(l10n.scriptsPasswordTitle), findsOneWidget);
          if (shotsEnabled) await saveShot(tester, key, 'scripts_${kind}_${tag}_password_note');

          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 11));
          await tester.runAsync(db.close);
        } finally {
          debugDefaultTargetPlatformOverride = null;
          if (shotsEnabled) plainShadows();
        }
      });

      testWidgets('with no script yet, on a $kind ($tag): starters, and one opened', (tester) async {
        await tester.runAsync(loadShotFonts);
        if (shotsEnabled) realShadows();
        debugDefaultTargetPlatformOverride = kind == 'computer' ? TargetPlatform.windows : TargetPlatform.android;
        L10nGlobal.update(l10n);
        AppColors.applyTheme(BuiltInThemes.getById(themeId).colorScheme);
        try {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          SharedPreferences.setMockInitialValues({});
          final prefs = await SharedPreferences.getInstance();
          final db = (await tester.runAsync(() => seeded(none: true)))!;
          final key = GlobalKey();
          await tester.pumpWidget(RepaintBoundary(
            key: key,
            child: ProviderScope(
              overrides: [
                sharedPreferencesProvider.overrideWithValue(prefs),
                treeDatabaseProvider.overrideWithValue(db),
                dbReadyProvider.overrideWithValue(true),
                isProProvider.overrideWith((ref) => _Pro()),
              ],
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: BuiltInThemes.getById(themeId).toThemeData(),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                locale: const Locale('en'),
                home: Scaffold(appBar: AppBar(title: Text(l10n.scriptsTitle)), body: const ScriptsView()),
              ),
            ),
          ));
          await settle(tester);
          expect(tester.takeException(), isNull, reason: 'nothing runs over');
          if (shotsEnabled) await saveShot(tester, key, 'scripts_${kind}_${tag}_empty');
          expect(find.byKey(const ValueKey('scripts-new')).hitTestable(), findsOneWidget);
          await tester.ensureVisible(find.byKey(const ValueKey('scripts-template-restartService')));
          await tester.tap(find.byKey(const ValueKey('scripts-template-restartService')));
          await settle(tester);
          expect(tester.takeException(), isNull);
          expect(find.byKey(const ValueKey('script-source')), findsOneWidget);
          if (shotsEnabled) await saveShot(tester, key, 'scripts_${kind}_${tag}_template');

          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 11));
          await tester.runAsync(db.close);
        } finally {
          debugDefaultTargetPlatformOverride = null;
          if (shotsEnabled) plainShadows();
        }
      });
    }
  }
}
