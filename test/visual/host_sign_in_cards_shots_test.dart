import 'package:drift/drift.dart' hide Column, isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/host_sign_ins.dart';
import 'package:zestssh/features/hosts/pages/hosts_home_page.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/monitoring_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/connection/connection_edit_screen.dart';

import '../helpers/desktop_mouse.dart';
import 'shots_util.dart';

/// Pictures of a host's sign-ins (5.4): the cards of the host editor on a
/// computer (a dark and a light theme) and on a phone (and on a narrow one at
/// a large text size in Spanish, German and Russian), the card that Save
/// refuses because the host has that sign-in already, and "Connect as" in
/// the host's menu. Real widgets and fonts, a made-up host only:
///
///   flutter test --dart-define=ZEST_SHOTS=true --dart-define=ZEST_ORCHARDS=true test/visual/host_sign_in_cards_shots_test.dart
///
/// Pictures land in build/shots/sign-in-cards/.
class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);
}

class _NoStats extends ServerStatsNotifier {
  _NoStats(super.ref);

  @override
  Future<void> refreshAll() async {}

  @override
  Future<void> refreshOne(String connectionId) async {}

  @override
  void startAutoRefresh(int intervalSeconds) {}
}

final _computer = TargetPlatformVariant.only(TargetPlatform.windows);
final _phone = TargetPlatformVariant.only(TargetPlatform.android);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// db-primary as the mockup has it: deploy with Ops laptop by default,
  /// postgres with Ops laptop again, and Build key as its own user (ci).
  Future<AppDatabase> demo(WidgetTester tester) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final now = DateTime.utc(2026, 12, 7);
    await tester.runAsync(() async {
      for (final (id, label, user) in [('k-ops', 'Ops laptop', 'root'), ('k-build', 'Build key', 'ci')]) {
        await db.into(db.identities).insert(IdentitiesCompanion.insert(
              id: id,
              label: label,
              username: user,
              authMethod: 'publicKey',
              createdAt: now,
            ));
      }
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: 'db',
            label: 'db-primary',
            host: '192.168.10.31',
            port: const Value(22),
            protocol: const Value('ssh'),
            identityId: const Value('k-ops'),
            username: const Value('deploy'),
            createdAt: now,
            updatedAt: now,
          ));
      await db.hostAccountsDao.setOtherSignIns('db', const [
        HostSignIn('k-ops', 'postgres'),
        HostSignIn('k-build'),
      ]);
    });
    return db;
  }

  Future<ProviderContainer> scope(AppDatabase db, {List<Override> extra = const []}) async {
    SharedPreferences.setMockInitialValues({'os_kind_db': 'ubuntu'});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      isProProvider.overrideWith((ref) => _Pro(true)),
      ...extra,
    ]);
    addTearDown(container.dispose);
    return container;
  }

  void connectivity() {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
        MockStreamHandler.inline(onListen: (arguments, events) {}));
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 1));
    plainShadows();
  }

  for (final themeId in const ['default_dark', 'default_light']) {
    testWidgets('the host editor on a computer: three sign-ins, and one refused, $themeId', (tester) async {
      realShadows();
      await tester.runAsync(loadShotFonts);
      connectivity();
      tester.view.physicalSize = const Size(620, 1010);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final theme = BuiltInThemes.getById(themeId);
      AppColors.applyTheme(theme.colorScheme);
      final db = await demo(tester);
      final container = await scope(db);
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
            home: Scaffold(body: ConnectionEditScreen(inDialog: true, connectionId: 'db', onClose: () {})),
          ),
        ),
      ));
      await settle(tester);
      expect(find.text(en.hostSignInResultOthers('deploy@192.168.10.31', 'Ops laptop')), findsOneWidget);
      await saveShot(tester, key, 'sign-in-cards/computer-three-sign-ins-$themeId', pixelRatio: 2);

      // A fourth that is the second over again (postgres with Ops laptop):
      // Save refuses it and says so under it.
      await tester.ensureVisible(find.byKey(const ValueKey('host-sign-in-add')));
      await tester.tap(find.byKey(const ValueKey('host-sign-in-add')));
      await settle(tester);
      await tester.enterText(find.byKey(const ValueKey('host-sign-in-user-2')), 'postgres');
      await settle(tester);
      await tester.tap(find.text(en.connectionSaveChanges));
      await settle(tester);
      expect(find.text(en.hostSignInDuplicate('postgres', 'Ops laptop')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('host-sign-in-same-2')));
      await tester.pump(const Duration(seconds: 6));
      await saveShot(tester, key, 'sign-in-cards/computer-refused-duplicate-$themeId', pixelRatio: 2);
      await finish(tester);
    }, skip: !shotsEnabled, variant: _computer);
  }

  testWidgets('the host form on a phone: three sign-ins', (tester) async {
    realShadows();
    await tester.runAsync(loadShotFonts);
    connectivity();
    tester.view.physicalSize = const Size(390, 1560);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final theme = BuiltInThemes.getById('default_dark');
    AppColors.applyTheme(theme.colorScheme);
    final db = await demo(tester);
    final container = await scope(db);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, _) => const Scaffold(body: SizedBox())),
      GoRoute(path: '/edit', builder: (_, _) => const ConnectionEditScreen(connectionId: 'db')),
    ]);
    addTearDown(router.dispose);
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          debugShowCheckedModeBanner: false,
          theme: theme.toThemeData(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          routerConfig: router,
        ),
      ),
    ));
    router.push('/edit');
    await settle(tester);
    expect(find.byKey(const ValueKey('host-form-phone')), findsOneWidget);
    await saveShot(tester, key, 'sign-in-cards/phone-three-sign-ins', pixelRatio: 2);
    debugDefaultTargetPlatformOverride = null;
    await finish(tester);
  }, skip: !shotsEnabled, variant: _phone);

  testWidgets('Connect as in the host menu on a computer', (tester) async {
    realShadows();
    await tester.runAsync(loadShotFonts);
    connectivity();
    tester.view.physicalSize = const Size(1100, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final theme = BuiltInThemes.getById('default_dark');
    AppColors.applyTheme(theme.colorScheme);
    final db = await demo(tester);
    final container = await scope(db, extra: [
      healthChecksEnabledProvider.overrideWith((ref) => false),
      activeSessionsProvider.overrideWith(_Sessions.new),
      serverStatsProvider.overrideWith(_NoStats.new),
    ]);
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
          home: Scaffold(body: HostsHomePage(onConnectTo: (_) {}, onConnectAs: (_, _) {})),
        ),
      ),
    ));
    await settle(tester);
    await TestMouse(tester).rightClick(find.text('db-primary').first);
    await settle(tester);
    expect(find.text(en.hostConnectAs('postgres')), findsOneWidget);
    expect(find.text(en.hostConnectAs('ci')), findsOneWidget);
    await saveShot(tester, key, 'sign-in-cards/computer-connect-as-menu', pixelRatio: 2);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    await finish(tester);
  }, skip: !shotsEnabled, variant: _computer);

  // A narrow phone at a large text size, in three long languages: what the
  // cards hold must hold there (the Key and Password switch cut "Contraseña"
  // in two inside the card).
  for (final language in const ['es', 'de', 'ru']) {
    testWidgets('the host form on a phone 360 wide at 1.3 times the text size, $language', (tester) async {
      realShadows();
      await tester.runAsync(loadShotFonts);
      connectivity();
      tester.view.physicalSize = const Size(360, 2300);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final theme = BuiltInThemes.getById('default_dark');
      AppColors.applyTheme(theme.colorScheme);
      final db = await demo(tester);
      final container = await scope(db);
      final router = GoRouter(routes: [
        GoRoute(path: '/', builder: (_, _) => const Scaffold(body: SizedBox())),
        GoRoute(path: '/edit', builder: (_, _) => const ConnectionEditScreen(connectionId: 'db')),
      ]);
      addTearDown(router.dispose);
      final key = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            debugShowCheckedModeBanner: false,
            theme: theme.toThemeData(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: Locale(language),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
              child: child!,
            ),
            routerConfig: router,
          ),
        ),
      ));
      router.push('/edit');
      await settle(tester);
      expect(find.byKey(const ValueKey('host-form-phone')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await saveShot(tester, key, 'sign-in-cards/phone-360-large-text-$language', pixelRatio: 2);
      debugDefaultTargetPlatformOverride = null;
      await finish(tester);
    }, skip: !shotsEnabled, variant: _phone);
  }
}
