// A phone's upgrade page when the store answered without a plan. The App
// Store product of Squeezed was named in RevenueCat by its reference name
// (zestssh_pro_lifetime) where its product id is zestssh_pro, so StoreKit
// offered no Squeezed, and the page still showed $9.99 for it: a plan that
// read as on sale and could not be bought. A store that answered without a
// plan now says it is not available here; a price stands in only until the
// store answers.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/ui/screens/purchase/upgrade_screen.dart';

class _Plan extends StateNotifier<bool> implements ProStatusNotifier {
  _Plan() : super(false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Cloud extends StateNotifier<bool> implements CloudSyncStatusNotifier {
  _Cloud() : super(false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _en = lookupAppLocalizations(const Locale('en'));

Package _package(String id, String price) => Package(
      id,
      PackageType.lifetime,
      StoreProduct(id, '', id, 1, price, 'USD'),
      const PresentedOfferingContext('default', null, null),
    );

/// The store's answer of that night: the Bundle and Juiced, no Squeezed.
final _noSqueezed = Offerings(
  {
    'default': Offering('default', '', const {}, [
      _package('zestssh_everything', '\$31.99'),
      _package('zestssh_cloud_sync', '\$26.99'),
    ]),
  },
  current: Offering('default', '', const {}, [
    _package('zestssh_everything', '\$31.99'),
    _package('zestssh_cloud_sync', '\$26.99'),
  ]),
);

void main() {
  Future<void> pump(WidgetTester tester, Future<Offerings> Function(Ref) offerings) async {
    UpgradeScreen.debugDesktop = false;
    addTearDown(() => UpgradeScreen.debugDesktop = null);
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final store = await SharedPreferences.getInstance();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(store),
        isProProvider.overrideWith((ref) => _Plan()),
        isCloudSyncProvider.overrideWith((ref) => _Cloud()),
        offeringsProvider.overrideWith(offerings),
      ],
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: Locale('en'),
        home: UpgradeScreen(),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('a plan the store did not offer says it is not available here; the others show the store\'s price',
      (tester) async {
    await pump(tester, (ref) async => _noSqueezed);
    expect(find.text(_en.upgradePriceUnavailable), findsOneWidget, reason: 'Squeezed, which the store left out');
    expect(find.text('\$9.99'), findsNothing, reason: 'no stand-in price for a plan the store answered without');
    expect(find.text('\$31.99'), findsWidgets, reason: "the Bundle at the store's own price");
  });

  testWidgets('before the store answers, the prices stand in as before', (tester) async {
    await pump(tester, (ref) => Completer<Offerings>().future);
    expect(find.text('\$9.99'), findsWidgets);
    expect(find.text(_en.upgradePriceUnavailable), findsNothing);
  });

  test('Copy details names what the store offered, nothing of the person', () {
    final details = upgradeStoreOfferDetails('pro', _noSqueezed);
    expect(details, 'No package for the plan "pro". Current offering: default. Offerings: default. '
        'Products: zestssh_everything, zestssh_cloud_sync.');
  });
}
