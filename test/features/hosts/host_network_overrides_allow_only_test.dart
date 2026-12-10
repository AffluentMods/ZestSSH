import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/core/theme/group_color.dart';
import 'package:zestssh/database/daos/connections_dao.dart';
import 'package:zestssh/features/hosts/models/host_network_override.dart';
import 'package:zestssh/features/hosts/widgets/host_network_overrides_section.dart';
import 'package:zestssh/features/networks/engine/network_detector.dart';
import 'package:zestssh/features/networks/models/network.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/providers/network_providers.dart';

void main() {
  late SharedPreferences prefs;
  late AppLocalizations l10n;

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  final vpnA = Network(
    id: 'vpn-a',
    name: 'VPN A',
    color: GroupColor.blue,
    icon: LucideIcons.shield,
    triggers: const [SubnetTrigger('10.30.0.0/16')],
    isFallback: false,
  );
  final vpnB = Network(
    id: 'vpn-b',
    name: 'VPN B',
    color: GroupColor.green,
    icon: LucideIcons.shield,
    triggers: const [SubnetTrigger('10.40.0.0/16')],
    isFallback: false,
  );
  final fallback = Network.systemDefault();

  Widget wrap({
    required GlobalKey<HostNetworkOverridesSectionState> sectionKey,
    required bool initialAllowOnly,
    required List<HostNetworkOverride> existingOverrides,
  }) {
    return ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        allNetworksProvider.overrideWith((ref) => Stream.value([vpnA, vpnB, fallback])),
        hostNetworkOverridesProvider('h1')
            .overrideWith((ref) async => existingOverrides),
        activeNetworkMatchesProvider
            .overrideWith((ref) => Stream.value([NetworkMatch(network: fallback, reason: const AlwaysTrigger())])),
        detectedNetworkMatchProvider.overrideWith(
          (ref) => Stream.value(NetworkMatch(network: fallback, reason: const AlwaysTrigger())),
        ),
        hostNetworkResolutionsProvider('h1')
            .overrideWith((ref) async => const []),
        connectionsWithDetailsProvider
            .overrideWith((ref) => Stream.value(const <ConnectionWithDetails>[])),
        identitiesProvider.overrideWith((ref) => Stream.value(const [])),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: HostNetworkOverridesSection(
              key: sectionKey,
              hostId: 'h1',
              initialAllowOnly: initialAllowOnly,
              baseAddress: '10.30.0.5',
              basePort: 22,
              baseUsername: 'ops',
              baseIdentityKeyId: null,
              baseJumpChain: const [],
              accentColor: Colors.blue,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets(
      'switching to Only chosen networks defaults rows to Deny and bakes skipHost: false only for allowed networks',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final key = GlobalKey<HostNetworkOverridesSectionState>();
    await tester.pumpWidget(wrap(
      sectionKey: key,
      initialAllowOnly: false,
      existingOverrides: const [],
    ));
    await tester.pumpAndSettle();

    expect(key.currentState!.isLoaded, isTrue);
    expect(key.currentState!.allowOnly, isFalse);
    expect(key.currentState!.changed, isFalse);
    expect(key.currentState!.bakeDrafts('h1'), isEmpty);

    // Switch to "Only chosen networks".
    await tester.tap(find.byKey(const ValueKey('host-networks-allow-chosen')));
    await tester.pumpAndSettle();

    expect(key.currentState!.allowOnly, isTrue);
    expect(key.currentState!.changed, isTrue);
    expect(find.text(l10n.hostNetworksAllowChosenHint), findsOneWidget);
    // All 3 networks are Denied by default -> zero bloat rows baked.
    expect(find.text(l10n.hostNetworksStatusDenied), findsNWidgets(3));
    expect(key.currentState!.bakeDrafts('h1'), isEmpty);

    // Allow only VPN A (first "Deny" dropdown button).
    await tester.tap(find.text(l10n.hostNetworksRowDeny).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.hostNetworksRowAllow).last);
    await tester.pumpAndSettle();

    final baked = key.currentState!.bakeDrafts('h1');
    expect(baked, hasLength(1));
    expect(baked.single.networkId, 'vpn-a');
    expect(baked.single.skipHost, isFalse);
    expect(baked.single.isExplicitAllow, isTrue);
  });

  testWidgets(
      'loading an existing allow-only host shows Allow for skipHost: false rows and Deny for unlisted networks',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final key = GlobalKey<HostNetworkOverridesSectionState>();
    await tester.pumpWidget(wrap(
      sectionKey: key,
      initialAllowOnly: true,
      existingOverrides: const [
        HostNetworkOverride(
          id: 'ov1',
          hostId: 'h1',
          networkId: 'vpn-a',
          skipHost: false,
        ),
      ],
    ));
    await tester.pumpAndSettle();

    expect(key.currentState!.allowOnly, isTrue);
    expect(key.currentState!.changed, isFalse);
    expect(find.text(l10n.hostNetworksRowAllow), findsOneWidget);
    expect(find.text(l10n.hostNetworksRowDeny), findsNWidgets(2));
    final baked = key.currentState!.bakeDrafts('h1');
    expect(baked, hasLength(1));
    expect(baked.single.id, 'ov1');
    expect(baked.single.networkId, 'vpn-a');
    expect(baked.single.skipHost, isFalse);
  });
}
