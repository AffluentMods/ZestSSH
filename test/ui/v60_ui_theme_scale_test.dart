import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/cloud_import/securecrt_import.dart';
import 'package:zestssh/features/cloud_import/securecrt_import_review.dart';
import 'package:zestssh/features/plugins/marketplace_client.dart';
import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_kv_store.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_policy.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';
import 'package:zestssh/features/plugins/ui/plugin_panel_renderer.dart';
import 'package:zestssh/features/plugins/ui/plugins_page.dart';
import 'package:zestssh/features/scripting/vbscript_converter_service.dart';
import 'package:zestssh/features/scripting/widgets/vbscript_converter_dialog.dart';
import 'package:zestssh/features/serial/local_serial_service.dart';
import 'package:zestssh/features/serial/serial_config.dart';
import 'package:zestssh/features/serial/serial_connect_sheet.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/default_dark.dart';
import 'package:zestssh/theme/themes/default_light.dart';

class _NoopApprover implements PluginActionApprover {
  @override
  Future<bool> confirmAction({
    required String pluginId,
    required String pluginName,
    required PluginTrustTier trustTier,
    required String callName,
    required String hostId,
    required String summary,
  }) async =>
      false;
}

class _NoopBackend implements PluginHostBackend {
  @override
  Future<List<Map<String, Object?>>> listHosts(Set<String> allowedHostIds, {String? query}) async => const [];
  @override
  Future<Map<String, Object?>> runCommand(String hostId, String command) async => {'output': '', 'exitCode': 0};
  @override
  Future<List<Map<String, Object?>>> listSessions(Set<String> allowedHostIds) async => const [];

  @override
  Future<String?> hostIdForSession(String sessionId) async => null;
  @override
  Future<String> readTerminal(String sessionId, {required int lines}) async => '';
  @override
  Future<void> writeSftp(String hostId, String remotePath, String content) async {}
  @override
  Future<void> managePortForward(String hostId, Map<String, Object?> spec) async {}
  @override
  Future<void> writeHost(String hostId, Map<String, Object?> patch) async {}
  @override
  Future<Map<String, Object?>> manageKey(String hostId, Map<String, Object?> action) async => {'ok': false};
  @override
  Future<Map<String, Object?>> fetchHttps(
    Uri uri, {
    String method = 'GET',
    Map<String, String>? headers,
    String? body,
    List<InternetAddress> vettedAddresses = const [],
    Future<({Uri uri, List<InternetAddress> addresses})> Function(Uri redirectTarget)? validateRedirect,
  }) async =>
      throw StateError('Offline');
}

class _StubSerialTransport implements SerialTransport {
  @override
  SerialPlatformStatus platformStatus() => const SerialPlatformStatus(supported: true);

  @override
  Future<List<SerialPortInfo>> listPorts() async => const [
        SerialPortInfo(portName: 'COM3', description: 'USB-to-Serial Console'),
      ];

  @override
  Future<SerialPortHandle> open(SerialPortConfig config) async => throw UnimplementedError();
}

void main() {
  Future<void> pumpInThemesAndScale(
    WidgetTester tester,
    Widget child, {
    Locale locale = const Locale('en'),
  }) async {
    for (final themeSpec in [defaultDarkTheme, defaultLightTheme]) {
      AppColors.applyTheme(themeSpec.colorScheme);
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: themeSpec.toThemeData(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: locale,
          builder: (context, inner) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: inner!,
          ),
          home: Scaffold(body: child),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.takeException(),
        isNull,
        reason: 'Overflow or render exception in ${themeSpec.id} at 1.5x text scale',
      );
    }
    AppColors.applyTheme(defaultDarkTheme.colorScheme);
  }

  testWidgets('D5 PluginsPage renders cleanly in Ember and Daylight themes at 1.5x text scale and localized locales',
      (tester) async {
    final rootPub = SimplePublicKey(List<int>.filled(32, 0), type: KeyPairType.ed25519);
    final runtime = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
      kvStore: PluginKvStore(),
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: false,
        onOsAuth: (_, _) async => false,
        onPersonalLocalConfirm: (_, _) async => false,
      ),
      approver: _NoopApprover(),
      backend: _NoopBackend(),
    );

    await pumpInThemesAndScale(
      tester,
      PluginsPage(
        runtime: runtime,
        marketplace: StandInMarketplaceClient(simulateOffline: true),
      ),
      locale: const Locale('de'),
    );
    expect(find.text('Installiert'), findsOneWidget);
    expect(find.text('Lokale Datei installieren'), findsOneWidget);
    // Open the localized sideload security warning dialog at 1.5x text scale in German!
    await tester.tap(find.byKey(const ValueKey('plugins-sideload')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Lokale Plugin-Datei installieren?'), findsOneWidget);
    expect(find.textContaining('Warnung: Niemand hat diese lokale'), findsOneWidget);
    expect(find.text('Ich verstehe, Datei wählen'), findsOneWidget);
    await tester.tap(find.text('Abbrechen'));
    await tester.pumpAndSettle();
  });

  testWidgets('D5 PluginPanelRenderer renders cleanly in Ember and Daylight themes at 1.5x text scale', (tester) async {
    await pumpInThemesAndScale(
      tester,
      const PluginPanelRenderer(
        pluginName: 'SSH Access Auditor',
        trustTier: PluginTrustTier.official,
        tree: {
          'type': 'section',
          'title': 'Audit overview',
          'children': [
            {
              'type': 'stat_tiles',
              'tiles': [
                {'label': 'Hosts', 'value': '3'},
                {'label': 'Findings', 'value': '1'},
              ],
            },
            {
              'type': 'banner',
              'tone': 'warn',
              'message': '1 weak key found.',
            },
          ],
        },
      ),
    );
    expect(find.text('Plugin: SSH Access Auditor'), findsOneWidget);
  });

  testWidgets('D5 VbScriptConverterDialog renders cleanly in Ember and Daylight themes at 1.5x text scale',
      (tester) async {
    await pumpInThemesAndScale(
      tester,
      Center(
        child: VbScriptConverterDialog(
          converter: VbScriptConverterService(),
          onUseConverted: (_, _) {},
        ),
      ),
    );
    expect(find.text('Convert SecureCRT VBScript'), findsOneWidget);
  });

  testWidgets('D5 SerialConnectSheet renders cleanly in Ember and Daylight themes at 1.5x text scale', (tester) async {
    await pumpInThemesAndScale(
      tester,
      SingleChildScrollView(
        child: SerialConnectSheet(
          transport: _StubSerialTransport(),
          onConnect: (_) {},
        ),
      ),
    );
    expect(find.text('Local serial console'), findsOneWidget);
  });

  testWidgets('D5 SecureCrtImportReviewSheet renders cleanly in Ember and Daylight themes at 1.5x text scale',
      (tester) async {
    final plan = parseSecureCrtExport('''
S:"Protocol Name"=SSH2
S:"Hostname"=192.168.10.25
D:"[SSH2] Port"=00000016
S:"Username"=netops
''');
    await pumpInThemesAndScale(
      tester,
      Center(
        child: SecureCrtImportReviewSheet(
          plan: plan,
          onConfirm: (_) {},
        ),
      ),
    );
    expect(find.text('Review SecureCRT import'), findsOneWidget);
    expect(find.text('1 session'), findsOneWidget);
  });

  test('D7 + 12-language l10n verify all 12 supported locales provide non-empty 6.0 keys without em/en dashes', () {
    expect(AppLocalizations.supportedLocales.length, 12);
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = lookupAppLocalizations(locale);
      final values = [
        l10n.secureCrtReviewTitle,
        l10n.secureCrtUseChoices,
        l10n.secureCrtMaskPasswordsNote,
        l10n.secureCrtIdentityPathsConsent,
        l10n.scriptsConvertVbScript,
        l10n.vbScriptConverterTitle,
        l10n.vbScriptUseInEditor,
        l10n.serialConsoleTitle,
        l10n.serialOpenConsole,
        l10n.serialNoPortsFound,
        l10n.serialLinuxDialoutHint,
        l10n.pluginsTitle,
        l10n.pluginsInstalledTab,
        l10n.pluginsMarketplaceTab,
        l10n.pluginsBuildWithAi,
        l10n.pluginsInstallLocalFile,
        l10n.pluginsEmptyInstalled,
        l10n.pluginsOfflineNotice,
        l10n.pluginsSideloadWarningTitle,
        l10n.pluginsSideloadWarningBody,
        l10n.pluginsSideloadConfirm,
        l10n.pluginsInstallButton,
        l10n.pluginsRunButton,
        l10n.pluginsAllowOnceButton,
        l10n.pluginsGrantPermissionButton,
      ];
      for (final v in values) {
        expect(v.trim(), isNotEmpty, reason: 'Empty 6.0 l10n string in $locale');
        expect(v, isNot(contains('\u2014')), reason: 'Em dash in $locale: $v');
        expect(v, isNot(contains('\u2013')), reason: 'En dash in $locale: $v');
      }
    }
  });
}
