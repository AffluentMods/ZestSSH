import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/core/theme/group_color.dart';
import 'package:zestssh/database/daos/connections_dao.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/data/host_network_overrides_repository.dart';
import 'package:zestssh/features/hosts/models/host_network_override.dart';
import 'package:zestssh/features/hosts/widgets/host_network_overrides_section.dart';
import 'package:zestssh/features/networks/data/network_repository.dart';
import 'package:zestssh/features/networks/engine/network_detector.dart';
import 'package:zestssh/features/networks/models/network.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/providers/network_providers.dart';

/// A host's "Networks for this host" shows the rules as they are saved now,
/// each time it opens. (It read them through a provider that fetched a host's
/// rules once and kept that answer for as long as the app ran: after the
/// Networks page allowed a host on a network, the host's own form still
/// showed Deny on every network, while connecting, which reads the database,
/// followed the saved rule. A customer's report, 5.4.)
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase db;
  late AppLocalizations l10n;
  final fallback = Network.systemDefault();

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final at = DateTime(2026, 12, 8);
    await NetworkRepository(db.networksDao).create(const Network(
      id: 'n-office',
      name: 'Office',
      color: GroupColor.blue,
      icon: LucideIcons.globe,
      triggers: [SubnetTrigger('10.50.0.0/16')],
      isFallback: false,
    ));
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'h-web',
          label: 'web-01',
          host: 'web-01.example.com',
          networksAllowOnly: const Value(true),
          createdAt: at,
          updatedAt: at,
        ));
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Widget form(ProviderContainer c, {required bool open}) => UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: !open
                ? const SizedBox()
                : SingleChildScrollView(
                    child: HostNetworkOverridesSection(
                      key: UniqueKey(),
                      hostId: 'h-web',
                      initialAllowOnly: true,
                      baseAddress: 'web-01.example.com',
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

  testWidgets('a rule saved elsewhere after the host\'s form was open shows when the form opens again', (tester) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      activeNetworkMatchesProvider
          .overrideWith((ref) => Stream.value([NetworkMatch(network: fallback, reason: const AlwaysTrigger())])),
      detectedNetworkMatchProvider.overrideWith(
        (ref) => Stream.value(NetworkMatch(network: fallback, reason: const AlwaysTrigger())),
      ),
      hostNetworkResolutionsProvider('h-web').overrideWith((ref) async => const []),
      connectionsWithDetailsProvider.overrideWith((ref) => Stream.value(const <ConnectionWithDetails>[])),
      identitiesProvider.overrideWith((ref) => Stream.value(const [])),
    ]);
    addTearDown(c.dispose);

    // The host's form, opened once: only chosen networks, none chosen yet.
    await tester.pumpWidget(form(c, open: true));
    await settle(tester);
    expect(find.text(l10n.hostNetworksRowAllow), findsNothing);
    final denied = find.text(l10n.hostNetworksRowDeny).evaluate().length;
    expect(denied, greaterThanOrEqualTo(1), reason: 'Office is denied: no network is chosen');

    // The form closes; the Networks page allows the host on Office (the row
    // it saves: an allow with the host's own settings).
    await tester.pumpWidget(form(c, open: false));
    await settle(tester);
    await tester.runAsync(() => HostNetworkOverridesRepository(db.networksDao).upsert(const HostNetworkOverride(
          id: 'o-office',
          hostId: 'h-web',
          networkId: 'n-office',
          skipHost: false,
        )));

    // The host's form again: Office is allowed, as saved.
    await tester.pumpWidget(form(c, open: true));
    await settle(tester);
    expect(find.text(l10n.hostNetworksRowAllow), findsOneWidget, reason: 'the rule the Networks page saved');
    expect(find.text(l10n.hostNetworksRowDeny).evaluate().length, denied - 1);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 1));
  });
}
