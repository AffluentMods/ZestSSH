import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/plugins/marketplace_client.dart';
import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_kv_store.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_policy.dart';
import 'package:zestssh/features/plugins/plugin_providers.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';
import 'package:zestssh/features/plugins/ui/plugins_page.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/default_dark.dart';
import 'package:zestssh/theme/themes/default_light.dart';

import 'shots_util.dart';

/// The Plugins page, wide and narrow, with made-up plugins and our own four.
///
///   `flutter test --dart-define=ZEST_SHOTS=true test/visual/plugins_shots_test.dart`

/// The manifests of our own plugins, as they are in the repository.
List<Map<String, Object?>> _official() => [
      for (final id in ['server-health', 'certificate-expiry', 'containers', 'ssh-access-auditor'])
        jsonDecode(File('tool/plugins/official/$id/manifest.json').readAsStringSync()) as Map<String, Object?>,
    ];

late SimpleKeyPair _root, _publisher, _market;
late SimplePublicKey _rootPublic;

/// A permission turned on is asked about on the page, once it is there.
var _asks = false;

/// One of our own plugins, signed as ours with keys made for the pictures.
Future<Uint8List> _signed(Map<String, Object?> manifest) => buildSignedPluginZip(
      files: {'manifest.json': utf8.encode(jsonEncode(manifest)), 'main.js': utf8.encode('1;')},
      pluginId: '${manifest['id']}',
      publisherId: kOfficialPublisherId,
      version: '${manifest['version']}',
      reviewTier: PluginTrustTier.official,
      rootKeyPair: _root,
      publisherKeyPair: _publisher,
      publisherKeyId: 'pub-1',
      marketplaceKeyPair: _market,
      marketplaceKeyId: 'mkt-1',
    );

class _NoBackend implements PluginHostBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

(PluginRuntimeManager, PluginUiApprovalBridge) _runtime() {
  final root = _rootPublic;
  final bridge = PluginUiApprovalBridge();
  final rt = PluginRuntimeManager(
    verifier: PluginPackageVerifier(pinnedRootPublicKey: root),
    blocklist: PluginBlocklistStore(pinnedRootPublicKey: root),
    kvStore: PluginKvStore(),
    stepUp: StandardStepUpAuthenticator(
      hasOsOrAppLockAuth: false,
      onOsAuth: (_, _) async => false,
      onPersonalLocalConfirm: (id, permission) async => !_asks || await bridge.requestPersonalStepUp(id, permission),
    ),
    approver: bridge,
    backend: _NoBackend(),
  );
  return (rt, bridge);
}

const ours = 'com.affluentlabs';

void main() {
  if (!shotsEnabled) {
    test('pictures of the Plugins page', () {}, skip: 'only with --dart-define=ZEST_SHOTS=true');
    return;
  }

  setUpAll(() async {
    await loadShotFonts();
    _root = await Ed25519().newKeyPair();
    _publisher = await Ed25519().newKeyPair();
    _market = await Ed25519().newKeyPair();
    _rootPublic = await _root.extractPublicKey();
  });

  testWidgets('the Plugins page', (tester) async {
    realShadows();
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    final market = StandInMarketplaceClient(listings: [
      for (final m in _official())
        MarketplacePluginListing(
          id: '${m['id']}',
          name: '${m['name']}',
          version: '${m['version']}',
          publisherId: 'affluentlabs',
          author: '${m['author']}',
          description: '${m['description']}',
          trustTier: PluginTrustTier.official,
          packageDigestSha256: 'x',
          permissions: const [PluginPermission.hostsRead, PluginPermission.commandsRun],
        ),
    ]);

    Future<void> shoot(
      String name,
      Size size, {
      required bool installed,
      bool light = false,
      bool titled = true,
      bool asking = false,
      Locale locale = const Locale('en'),
    }) async {
      final theme = light ? defaultLightTheme : defaultDarkTheme;
      AppColors.applyTheme(theme.colorScheme);
      tester.view.physicalSize = size;
      _asks = false;
      final (rt, bridge) = _runtime();
      if (installed) {
        await tester.runAsync(() async {
          for (final m in _official()) {
            await rt.install(await _signed(m));
          }
          await rt.grantPermission('$ours.server-health', PluginPermission.hostsRead);
          await rt.grantPermission('$ours.server-health', PluginPermission.commandsRun);
        });
        rt.setHostScope('$ours.server-health', {'a', 'b', 'c'});
        rt.setEnabled('$ours.containers', false);
        rt.getPlugin('$ours.server-health')!.renderedPanels['main'] = {
          'type': 'section',
          'title': '3 servers checked, 1 needs a look',
          'children': [
            {
              'type': 'stat_tiles',
              'tiles': [
                {'label': 'Healthy', 'value': '2'},
                {'label': 'Disk nearly full', 'value': '1'},
                {'label': 'Restart needed', 'value': '0'},
              ],
            },
            {
              'type': 'table',
              'columns': ['Server', 'Disk', 'Memory', 'Updates'],
              'rows': [
                ['web-01', '91% used', '3.1 of 8 GB', '12'],
                ['db-01', '44% used', '11 of 32 GB', '0'],
                ['backup', '63% used', '0.9 of 4 GB', '3'],
              ],
            },
          ],
        };
      }
      final key = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: theme.toThemeData(),
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            appBar: titled ? null : AppBar(title: const Text('Plugins')),
            body: PluginsPage(runtime: rt, marketplace: market, approvalBridge: bridge, titled: titled),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      await saveShot(tester, key, 'plugins_$name');
      expect(tester.takeException(), isNull, reason: name);
      if (asking) {
        _asks = true;
        final on = find.byKey(const ValueKey('plugin-permission-$ours.server-health-commandsRun'));
        await tester.ensureVisible(on);
        await tester.tap(on);
        await tester.pumpAndSettle();
        await tester.ensureVisible(on);
        await tester.tap(on);
        await tester.pumpAndSettle();
        await saveShot(tester, key, 'plugins_${name}_asking');
        await tester.pumpWidget(const SizedBox());
      }
    }

    await shoot('market', const Size(1240, 760), installed: false);
    await shoot('installed', const Size(1240, 900), installed: true, asking: true);
    await shoot('market_light', const Size(1240, 760), installed: false, light: true);
    await shoot('installed_light', const Size(1240, 900), installed: true, light: true);
    await shoot('installed_de', const Size(900, 800), installed: true, asking: true, locale: const Locale('de'));
    await shoot('phone_market', const Size(390, 844), installed: false, titled: false);
    await shoot('phone_installed', const Size(390, 844), installed: true, asking: true, titled: false);
    // The website's picture.
    await shoot('site', const Size(1440, 900), installed: true);
    plainShadows();
  });
}
