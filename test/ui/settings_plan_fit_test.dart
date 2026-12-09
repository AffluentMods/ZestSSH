import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/profile_avatar_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/sync_health_provider.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/desktop/widgets/account_attention.dart' show accountSetupNeedsAttentionProvider;
import 'package:zestssh/ui/screens/desktop/widgets/settings_inline_view.dart';
import 'package:zestssh/ui/screens/purchase/plan_popover.dart';
import 'package:zestssh/ui/screens/settings/settings_screen.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import '../helpers/words_cut.dart';
import '../visual/shots_util.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Cloud extends StateNotifier<bool> implements CloudSyncStatusNotifier {
  _Cloud(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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

const _plans = [AccountPlan.free, AccountPlan.squeezed, AccountPlan.juiced, AccountPlan.bundle];

bool _pro(AccountPlan plan) => plan == AccountPlan.squeezed || plan == AccountPlan.bundle;
bool _cloud(AccountPlan plan) => plan == AccountPlan.juiced || plan == AccountPlan.bundle;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<void Function()> pump(
    WidgetTester tester,
    Widget page, {
    required Locale locale,
    required AccountPlan plan,
    required Size size,
    required AppDatabase db,
    double textScale = 1.0,
    bool touch = false,
  }) async {
    AppColors.applyTheme(BuiltInThemes.getById('default_dark').colorScheme);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({kSettingsLastSectionKey: 'plan'});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    debugTouchLayout = touch;
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseSessionProvider.overrideWith((ref) => DatabaseSessionNotifier()..seed(db)),
      orchardDatabaseStorageProvider.overrideWithValue(_NoOrchards()),
      syncHealthClockProvider.overrideWith((ref) => Stream.value(DateTime(2026, 12, 3, 12))),
      isProProvider.overrideWith((_) => _Pro(_pro(plan))),
      isCloudSyncProvider.overrideWith((_) => _Cloud(_cloud(plan))),
      teamSeatProvider.overrideWith((_) => false),
      planPageOpenerProvider.overrideWithValue((_) async {}),
      planPurchaseOpenerProvider.overrideWithValue((_) {}),
    ]);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: ThemeData(fontFamily: 'GeistSans', brightness: Brightness.dark),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: locale,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: page,
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    return container.dispose;
  }

  Future<void> takeDown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  }

  /// Asserts that [finder]'s underlying RenderParagraph lays out all text on a single line without clipping.
  void expectSingleLine(WidgetTester tester, Finder finder, String reason) {
    final rich = find.descendant(of: finder, matching: find.byType(RichText));
    expect(rich, findsOneWidget, reason: reason);
    final paragraph = tester.renderObject<RenderParagraph>(rich);
    final plain = paragraph.text.toPlainText();
    expect(plain, isNotEmpty, reason: reason);
    expect(paragraph.didExceedMaxLines, isFalse, reason: '$reason: "$plain" was clipped');
    final firstY = paragraph.getOffsetForCaret(const TextPosition(offset: 0), Rect.zero).dy;
    final lastY = paragraph.getOffsetForCaret(TextPosition(offset: plain.length - 1), Rect.zero).dy;
    expect(lastY, firstY, reason: '$reason: "$plain" wrapped onto multiple lines');
  }

  testWidgets('desktop Settings > Plan fits Personal Complete - Bundle on one line across all 12 locales',
      (tester) async {
    await tester.runAsync(loadShotFonts);
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    addTearDown(tester.view.reset);
    addTearDown(() => debugTouchLayout = null);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = lookupAppLocalizations(locale);
        for (final plan in _plans) {
          final dispose = await pump(
            tester,
            const Scaffold(body: SettingsInlineView()),
            locale: locale,
            plan: plan,
            size: const Size(1274, 910),
            db: db,
          );
          expect(tester.takeException(), isNull, reason: '$locale $plan desktop');
          final tag = find.byKey(const ValueKey('settings-nav-plan-tag'));
          expect(tag, findsOneWidget, reason: '$locale $plan tag present');
          expect(tester.widget<Text>(tag).data, plan.nameIn(l10n));
          expectSingleLine(tester, tag, '$locale $plan nav tag');
          final chip = find.descendant(
            of: find.byKey(const ValueKey('settings-plan-yours')),
            matching: find.byKey(const ValueKey('plan-chip')),
          );
          expect(chip, findsOneWidget, reason: '$locale $plan chip present');
          await takeDown(tester);
          dispose();
        }
      }
      // Also verify at 150% text scale for the Bundle plan.
      final dispose = await pump(
        tester,
        const Scaffold(body: SettingsInlineView()),
        locale: const Locale('en'),
        plan: AccountPlan.bundle,
        size: const Size(1274, 910),
        db: db,
        textScale: 1.5,
      );
      expect(tester.takeException(), isNull, reason: 'en bundle at 150%');
      expectSingleLine(tester, find.byKey(const ValueKey('settings-nav-plan-tag')), 'en bundle at 150%');
      await takeDown(tester);
      dispose();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('phone Settings > Plan at 360 wide does not overflow in all 12 locales', (tester) async {
    await tester.runAsync(loadShotFonts);
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    addTearDown(tester.view.reset);
    addTearDown(() => debugTouchLayout = null);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = lookupAppLocalizations(locale);
        for (final plan in _plans) {
          final dispose = await pump(
            tester,
            const Scaffold(body: SettingsBody(bottomPadding: 16)),
            locale: locale,
            plan: plan,
            size: const Size(360, 1200),
            db: db,
            touch: true,
          );
          expect(tester.takeException(), isNull, reason: '$locale $plan phone 360');
          final row = find.byKey(const ValueKey('settings-plan'));
          expect(row, findsOneWidget, reason: '$locale $plan row present');
          expect(find.descendant(of: row, matching: find.text(plan.nameIn(l10n))), findsOneWidget,
              reason: '$locale $plan name shown');
          await takeDown(tester);
          dispose();
        }
      }
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets(
      'desktop Settings at 800 wide and 1.25x text scale fits account, plan, and about without overflow or split words',
      (tester) async {
    await tester.runAsync(loadShotFonts);
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    addTearDown(tester.view.reset);
    addTearDown(() => debugTouchLayout = null);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    const demoAccount = UserProfile(uid: 'uid-alex', email: 'alex@example.com', displayName: 'Alex');
    try {
      for (final locale in const [Locale('es'), Locale('fr'), Locale('it'), Locale('pt'), Locale('ru')]) {
        AppColors.applyTheme(BuiltInThemes.getById('default_dark').colorScheme);
        FlutterSecureStorage.setMockInitialValues({});
        SharedPreferences.setMockInitialValues({kSettingsLastSectionKey: 'account'});
        final prefs = await SharedPreferences.getInstance();
        tester.view.physicalSize = const Size(800, 2000);
        tester.view.devicePixelRatio = 1;
        debugTouchLayout = false;
        final errors = <String>[];
        final prevOnError = FlutterError.onError;
        FlutterError.onError = (details) => errors.add(details.exceptionAsString().split('\n').first);
        try {
          await tester.pumpWidget(ProviderScope(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              databaseProvider.overrideWithValue(db),
              treeDatabaseProvider.overrideWithValue(db),
              orchardDatabaseStorageProvider.overrideWithValue(_NoOrchards()),
              currentUserProvider.overrideWith((_) => demoAccount),
              authStateProvider.overrideWith((_) => const Stream.empty()),
              accountSetupNeedsAttentionProvider.overrideWith((_) async => false),
              syncedAvatarUrlProvider.overrideWith((ref) => SyncedAvatarNotifier()),
              syncHealthClockProvider.overrideWith((ref) => Stream.value(DateTime(2026, 12, 3, 12))),
              appVersionProvider.overrideWith((_) async => '5.1.0'),
              isProProvider.overrideWith((_) => _Pro(false)),
              isCloudSyncProvider.overrideWith((_) => _Cloud(true)),
              teamSeatProvider.overrideWith((_) => false),
              planPageOpenerProvider.overrideWithValue((_) async {}),
              planPurchaseOpenerProvider.overrideWithValue((_) {}),
            ],
            child: MaterialApp(
              theme: BuiltInThemes.getById('default_dark').toThemeData(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              locale: locale,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.25)),
                child: child!,
              ),
              home: const Scaffold(
                body: Padding(
                  padding: EdgeInsets.all(24),
                  child: SettingsInlineView(),
                ),
              ),
            ),
          ));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          expectSingleLine(tester, find.byKey(const ValueKey('settings-nav-plan-tag')), '$locale 800w 1.25x nav tag');
          for (final page in const ['account', 'plan', 'about']) {
            await tester.tap(find.byKey(ValueKey('settings-nav-$page')), warnIfMissed: false);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 200));
            for (final e in find.byType(RichText).evaluate()) {
              final p = e.renderObject;
              if (p is! RenderParagraph || !p.hasSize) continue;
              final cut = cutTopAndBottom(p);
              if (cut != null) errors.add('$locale $page cutTopAndBottom: $cut');
              final cuts = wordsCut(p);
              if (cuts.isNotEmpty) errors.add('$locale $page wordsCut: $cuts');
              final clipped = clippedAtEdge(p);
              if (clipped != null) errors.add('$locale $page clippedAtEdge: $clipped');
            }
          }
          await takeDown(tester);
        } finally {
          FlutterError.onError = prevOnError;
        }
        expect(errors, isEmpty, reason: '$locale errors:\n${errors.join('\n')}');
      }
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
