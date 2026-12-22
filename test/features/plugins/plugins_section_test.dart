import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/plugins/marketplace_client.dart';
import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_blocklist_sync.dart';
import 'package:zestssh/features/plugins/plugin_kv_store.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_policy.dart';
import 'package:zestssh/features/plugins/plugin_providers.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';
import 'package:zestssh/features/plugins/ui/plugins_section.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/purchase_providers.dart';

class _NoBackend implements PluginHostBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// A Marketplace that counts how often it is asked.
class _Market extends StandInMarketplaceClient {
  _Market() : super(listings: const [
          MarketplacePluginListing(
            id: 'org.example.one',
            name: 'Example One',
            version: '1.0.0',
            publisherId: 'p',
            author: 'Example',
            description: 'A made-up plugin.',
            trustTier: PluginTrustTier.unverified,
            packageDigestSha256: 'x',
          ),
        ]);

  var asked = 0;

  @override
  Future<MarketplaceCatalogResult> fetchCatalog({String query = '', PluginTrustTier? tierFilter}) {
    asked++;
    return super.fetchCatalog(query: query, tierFilter: tierFilter);
  }
}

void main() {
  testWidgets('the shell holds the page unopened: nothing is asked of the Marketplace before it is, and what was '
      'known stays when it cannot be reached later', (tester) async {
    final root = SimplePublicKey(List<int>.filled(32, 0), type: KeyPairType.ed25519);
    final market = _Market();
    final bridge = PluginUiApprovalBridge();
    final runtime = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: root),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: root),
      kvStore: PluginKvStore(),
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: false,
        onOsAuth: (_, _) async => false,
        onPersonalLocalConfirm: (_, _) async => false,
      ),
      approver: bridge,
      backend: _NoBackend(),
    );
    final dir = Directory.systemTemp.createTempSync('plugins_section');
    addTearDown(() => dir.deleteSync(recursive: true));

    Widget app({required bool active}) => ProviderScope(
          overrides: [
            pluginStorageReadyProvider.overrideWith((ref) async => dir),
            pluginRuntimeProvider.overrideWithValue(runtime),
            pluginMarketplaceProvider.overrideWithValue(market),
            pluginBlocklistSyncProvider.overrideWithValue(PluginBlocklistSyncService(
              runtime: runtime,
              marketplace: market,
              marketplaceConfigured: false,
            )),
            isProProvider.overrideWith((ref) => _Pro()),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: PluginsSection(titled: true, active: active)),
          ),
        );

    await tester.pumpWidget(app(active: false));
    await tester.pumpAndSettle();
    expect(market.asked, 0);
    expect(find.text('Plugins'), findsNothing);

    // Opened with nothing installed: the Marketplace is in front.
    await tester.pumpWidget(app(active: true));
    await tester.pumpAndSettle();
    expect(market.asked, 1);
    expect(find.text('Example One'), findsOneWidget);

    // Another page, and back, with no network by then.
    await tester.pumpWidget(app(active: false));
    await tester.pumpAndSettle();
    market.simulateOffline = true;
    await tester.pumpWidget(app(active: true));
    await tester.pumpAndSettle();
    expect(market.asked, 2);
    expect(find.text('Example One'), findsOneWidget);

    // The empty Installed tab leads back to it.
    await tester.tap(find.byKey(const ValueKey('plugins-tab-installed')));
    await tester.pumpAndSettle();
    expect(find.text('No plugins installed yet'), findsOneWidget);
    await tester.tap(find.text('Browse the Marketplace'));
    await tester.pumpAndSettle();
    expect(find.text('Example One'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
