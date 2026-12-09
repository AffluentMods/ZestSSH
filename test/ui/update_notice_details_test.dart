import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/config/official_identity.dart';
import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/features/notifications/widgets/notification_toast_overlay.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/sync_health_provider.dart';
import 'package:zestssh/providers/update_providers.dart';
import 'package:zestssh/services/app_updater.dart';
import 'package:zestssh/services/update_check_service.dart';
import 'package:zestssh/services/update_manifest.dart' show UpdatePlatform;
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/update_banner.dart';
import 'package:zestssh/ui/widgets/update_check_now.dart';

import '../visual/shots_util.dart';

/// "ZestSSH X.Y.Z is available" on a computer offers Details beside Update:
/// the release's notes on the website's changelog, at the release's own
/// entry, in the browser. Update stays the main action. Both the notice a
/// check for updates shows and the banner a found release shows have it, it
/// fits in every language at the notice's width, and a build with no website
/// shows none.
void main() {
  late SharedPreferences prefs;
  setUpAll(() async => loadShotFonts());
  setUp(() async {
    // The automatic check off: only the check a person asks for speaks.
    SharedPreferences.setMockInitialValues({'update_check_enabled': false});
    prefs = await SharedPreferences.getInstance();
    NotificationCenter.debugToastsDrawn = true;
    debugTopSnackBarOnPhone = false;
    addTearDown(() {
      NotificationCenter.debugToastsDrawn = null;
      debugTopSnackBarOnPhone = null;
    });
  });

  // No package: nothing is downloaded in the background meanwhile.
  UpdateInfo release(String version) => UpdateInfo(version: version, downloadUrl: 'https://zestssh.com/download');

  group('the address', () {
    test('the release\'s own entry on the changelog, as the site names it', () {
      expect(releaseNotesUrl('5.0.1'), 'https://zestssh.com/changelog#v5-0-1');
      expect(releaseNotesUrl('5.0.1+327'), 'https://zestssh.com/changelog#v5-0-1', reason: 'the build number is not part of it');
      expect(releaseNotesUrl('12.10.3'), 'https://zestssh.com/changelog#v12-10-3');
    });

    test('a version that is not plain numbers: the page itself', () {
      expect(releaseNotesUrl('5.1.0-beta'), 'https://zestssh.com/changelog');
      expect(releaseNotesUrl('x"><b>'), 'https://zestssh.com/changelog');
    });

    test('a build with no website: none', () {
      debugZestOfficial = false;
      addTearDown(() => debugZestOfficial = true);
      expect(releaseNotesUrl('5.0.1'), '');
    });
  });

  /// The app as the update check shows its answer: a button that checks now,
  /// under the notices' corner, in [locale].
  Future<List<Uri>> pumpCheck(WidgetTester tester, {Locale locale = const Locale('en'), bool opens = true}) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final opened = <Uri>[];
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        appVersionProvider.overrideWith((ref) async => '5.0.0'),
        appBuildNumberProvider.overrideWith((ref) async => 326),
        inAppUpdateSupportedProvider.overrideWithValue(true),
        appUpdaterProvider.overrideWithValue(AppUpdater(platform: UpdatePlatform.windows)),
        updateCheckServiceProvider.overrideWithValue(_Latest(UpdateAvailable(release('5.0.1')))),
        syncHealthClockProvider.overrideWith((ref) => const Stream<DateTime>.empty()),
        releaseNotesOpenerProvider.overrideWithValue((page) async {
          opened.add(page);
          return opens;
        }),
      ],
      child: MaterialApp(
        theme: BuiltInThemes.getById('graphite').toThemeData(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: locale,
        home: Scaffold(
          body: NotificationToastOverlay(
            child: Consumer(
              builder: (context, ref, _) => Center(
                child: TextButton(
                  key: const ValueKey('check'),
                  onPressed: () => checkForUpdatesNow(context, ref),
                  child: const Text('check'),
                ),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('check')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    return opened;
  }

  Finder toastDetails() => find.byKey(const ValueKey('toast-secondary-action'));

  Future<void> settle(WidgetTester tester) async {
    // Every notice gone by itself before the test ends.
    await tester.pump(const Duration(seconds: 30));
    await tester.pump(const Duration(seconds: 1));
  }

  group('the notice a check shows', () {
    testWidgets('has Details beside Update; Details opens the release\'s notes and leaves the notice up',
        (tester) async {
      final en = lookupAppLocalizations(const Locale('en'));
      final opened = await pumpCheck(tester);
      expect(find.text(en.updateBannerVersionAvailable('5.0.1')), findsOneWidget);
      expect(find.text(en.updateBannerUpdateAction), findsOneWidget);
      expect(toastDetails(), findsOneWidget);
      expect(find.text(en.updateNoticeDetails), findsOneWidget);
      // Details comes after Update, on its line.
      final update = tester.getRect(find.text(en.updateBannerUpdateAction));
      final details = tester.getRect(find.text(en.updateNoticeDetails));
      expect(details.left, greaterThan(update.right));
      expect(details.center.dy, moreOrLessEquals(update.center.dy, epsilon: 1));
      // Measured in the app's font, not the test font's squares (84 wide).
      expect(details.width, lessThan(60), reason: 'the app\'s font is loaded');

      await tester.tap(toastDetails());
      await tester.pump();
      expect(opened, [Uri.parse('https://zestssh.com/changelog#v5-0-1')]);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text(en.updateBannerUpdateAction), findsOneWidget, reason: 'Update can still be pressed');
      await settle(tester);
    });

    testWidgets('a browser that does not open is said, with Copy details', (tester) async {
      final en = lookupAppLocalizations(const Locale('en'));
      await pumpCheck(tester, opens: false);
      await tester.tap(toastDetails());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text(en.signInLinkNotOpened), findsOneWidget);
      expect(find.byKey(const ValueKey('toast-copy-details')), findsOneWidget);
      // (An error stays until it is closed.)
      final container = ProviderScope.containerOf(tester.element(find.byType(NotificationToastOverlay)));
      container.read(notificationCenterProvider.notifier).clearAll();
      await settle(tester);
    });

    testWidgets('a build with no website shows Update alone', (tester) async {
      debugZestOfficial = false;
      addTearDown(() => debugZestOfficial = true);
      final en = lookupAppLocalizations(const Locale('en'));
      await pumpCheck(tester);
      expect(find.text(en.updateBannerUpdateAction), findsOneWidget);
      expect(toastDetails(), findsNothing);
      await settle(tester);
    });

    testWidgets('Update and Details fit on one line at the notice\'s width in every language', (tester) async {
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = lookupAppLocalizations(locale);
        await pumpCheck(tester, locale: locale);
        expect(tester.takeException(), isNull, reason: '$locale');
        final card = tester.getRect(find.ancestor(of: toastDetails(), matching: find.byType(Material)).first);
        expect(card.width, lessThanOrEqualTo(360), reason: '$locale: the notice\'s width');
        final update = tester.getRect(find.text(l10n.updateBannerUpdateAction));
        final details = tester.getRect(find.text(l10n.updateNoticeDetails));
        expect(details.center.dy, moreOrLessEquals(update.center.dy, epsilon: 1), reason: '$locale: one line');
        expect(details.right, lessThanOrEqualTo(card.right), reason: '$locale: inside the card');
        await settle(tester);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });
  });

  group('the banner a found release shows', () {
    Future<List<Uri>> pumpBanner(WidgetTester tester, {Locale locale = const Locale('en'), double width = 1280}) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final opened = <Uri>[];
      await tester.pumpWidget(ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          appVersionProvider.overrideWith((ref) async => '5.0.0'),
          appBuildNumberProvider.overrideWith((ref) async => 326),
          inAppUpdateSupportedProvider.overrideWithValue(true),
          appUpdaterProvider.overrideWithValue(AppUpdater(platform: UpdatePlatform.windows)),
          updateBannerProvider.overrideWith(() => _Offered(release('5.0.1'))),
          syncHealthClockProvider.overrideWith((ref) => const Stream<DateTime>.empty()),
          releaseNotesOpenerProvider.overrideWithValue((page) async {
            opened.add(page);
            return true;
          }),
        ],
        child: MaterialApp(
          theme: BuiltInThemes.getById('graphite').toThemeData(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: locale,
          home: const Scaffold(body: Column(children: [UpdateBanner()])),
        ),
      ));
      await tester.pump();
      return opened;
    }

    Finder bannerDetails() => find.byKey(const ValueKey('update-banner-details'));

    testWidgets('has Details before Update, which opens the release\'s notes', (tester) async {
      final en = lookupAppLocalizations(const Locale('en'));
      final opened = await pumpBanner(tester);
      expect(find.text(en.updateBannerVersionAvailable('5.0.1')), findsOneWidget);
      expect(bannerDetails(), findsOneWidget);
      final update = tester.getRect(find.byKey(const ValueKey('update-banner-update')));
      expect(tester.getRect(bannerDetails()).right, lessThan(update.left), reason: 'Update stays at the end, by the X');
      await tester.tap(bannerDetails());
      await tester.pump();
      expect(opened, [Uri.parse('https://zestssh.com/changelog#v5-0-1')]);
    });

    testWidgets('fits in every language in a narrow window', (tester) async {
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = lookupAppLocalizations(locale);
        await pumpBanner(tester, locale: locale, width: 480);
        expect(tester.takeException(), isNull, reason: '$locale');
        expect(find.text(l10n.updateNoticeDetails), findsOneWidget, reason: '$locale');
        expect(tester.getRect(bannerDetails()).right, lessThanOrEqualTo(480), reason: '$locale');
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });
  });
}

class _Latest extends UpdateCheckService {
  _Latest(this.outcome);

  final UpdateCheckOutcome outcome;

  @override
  bool get checksForUpdates => true;

  @override
  Future<UpdateCheckOutcome> checkNow() async => outcome;
}

class _Offered extends UpdateBannerNotifier {
  _Offered(this.info);

  final UpdateInfo info;

  @override
  UpdateInfo? build() => info;
}
