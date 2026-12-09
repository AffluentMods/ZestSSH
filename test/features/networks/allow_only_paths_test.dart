import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_ssh_core/dartssh2.dart' show SSHKeyPair;
import 'package:zestssh/database/daos/connections_dao.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/widgets/host_test_views.dart';
import 'package:zestssh/features/networks/engine/route_depends_on_network.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_connection_factory.dart';

/// Verifies that a host in allow-list mode (`networksAllowOnly: true`) never
/// falls through to a direct connection on a denied network across:
/// - `routeDependsOnNetwork` (when network detection fails/times out)
/// - `HostPanelTests` (Host panel's Test reachability / Test full connection)
/// - Jump hops through a denied host (`_buildJumpChain` via `openExecClient`)
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (call) async => ['wifi'],
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      null,
    );
  });

  test(
      'routeDependsOnNetwork returns true for a networksAllowOnly host even with zero override rows',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final now = DateTime.utc(2026);
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'h-allow-only',
          label: 'corp-db',
          host: '192.0.2.10',
          networksAllowOnly: const Value(true),
          createdAt: now,
          updatedAt: now,
        ));
    final conn = (await db.connectionsDao.getById('h-allow-only'))!;
    expect(await routeDependsOnNetwork(db, conn), isTrue);
  });

  test(
      'routeDependsOnNetwork ignores stray explicit-allow (skipHost: false) row on a non-allow-only host',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final now = DateTime.utc(2026);
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'h-normal',
          label: 'web-01',
          host: '192.0.2.20',
          createdAt: now,
          updatedAt: now,
        ));
    await db.into(db.networks).insert(NetworksCompanion.insert(
          id: 'net1',
          name: 'Office',
          iconCodePoint: 0xe318,
          createdAt: now,
          updatedAt: Value(now),
        ));
    await db.networksDao.upsertOverride(HostNetworkOverridesCompanion.insert(
      id: 'ov-explicit-allow',
      connectionId: 'h-normal',
      networkId: 'net1',
      skipHost: const Value(false),
      createdAt: now,
      updatedAt: now,
    ));
    final conn = (await db.connectionsDao.getById('h-normal'))!;
    expect(await routeDependsOnNetwork(db, conn), isFalse);
  });

  testWidgets(
      'HostPanelTests refuses a denied allow-list host without opening any socket',
      (tester) async {
    tester.view.physicalSize = const Size(1500, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    // Bind a local listener: if HostPanelTests dialed directly, accepted would increment.
    var accepted = 0;
    final server = await tester.runAsync(
      () => ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    );
    addTearDown(() => server!.close());
    server!.listen((socket) {
      accepted++;
      socket.destroy();
    });

    final now = DateTime.utc(2026);
    late Connection conn;
    await tester.runAsync(() async {
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: 'h-denied',
            label: 'prod-box',
            host: '127.0.0.1',
            port: Value(server.port),
            networksAllowOnly: const Value(true),
            createdAt: now,
            updatedAt: now,
          ));
      conn = (await db.connectionsDao.getById('h-denied'))!;
    });

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        databaseProvider.overrideWithValue(db),
        treeDatabaseProvider.overrideWithValue(db),
        databaseSessionProvider.overrideWith(
          (ref) => DatabaseSessionNotifier()..seed(db),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: HostPanelTests(
              item: ConnectionWithDetails(connection: conn),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('host-panel-test-reachability')));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(accepted, 0, reason: 'denied allow-list host must never be dialed');
    expect(find.byKey(const ValueKey('host-panel-test-result')), findsOneWidget);
    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(
      find.textContaining(
        l10n.connectHostNotOnChosenNetwork('prod-box', 'Default'),
      ),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 1));
  });

  test(
      'jump hop denied by networksAllowOnly stops openExecClient before dialing the hop',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    var hopAccepted = 0;
    final hopServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(hopServer.close);
    hopServer.listen((socket) {
      hopAccepted++;
      socket.destroy();
    });

    final now = DateTime.utc(2026);
    await db.into(db.identities).insert(IdentitiesCompanion.insert(
          id: 'k1',
          label: 'ops',
          username: 'ops',
          authMethod: 'password',
          createdAt: now,
        ));
    // Bastion is in allow-list mode with no allowed network -> denied on Default.
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'bastion',
          label: 'corp-bastion',
          host: '127.0.0.1',
          port: Value(hopServer.port),
          identityId: const Value('k1'),
          networksAllowOnly: const Value(true),
          createdAt: now,
          updatedAt: now,
        ));
    // Target itself is allowed on Default, but connects through denied bastion.
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'target',
          label: 'app-01',
          host: '192.0.2.50',
          port: const Value(22),
          identityId: const Value('k1'),
          connectViaId: const Value('bastion'),
          createdAt: now,
          updatedAt: now,
        ));

    final target = (await db.connectionsDao.getById('target'))!;

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        databaseProvider.overrideWithValue(db),
        treeDatabaseProvider.overrideWithValue(db),
        isProProvider.overrideWith((ref) => _AlwaysProNotifier(ref)),
        sshConnectionFactoryProvider.overrideWith(
          (ref) => _StubSilentCredsFactory(ref),
        ),
      ],
    );
    addTearDown(container.dispose);

    final result = await container
        .read(activeSessionsProvider.notifier)
        .openExecClient(target);

    expect(result.outcome, MonitorExecOutcome.notEligible);
    expect(hopAccepted, 0, reason: 'denied jump hop must never be dialed');
  });
}

class _AlwaysProNotifier extends ProStatusNotifier {
  _AlwaysProNotifier(super.ref) {
    state = true;
  }
}

class _StubSilentCredsFactory extends SshConnectionFactory {
  _StubSilentCredsFactory(super.ref);

  @override
  Future<SilentCreds?> resolveCredentialsSilently(Connection connection) async =>
      const (username: 'ops', password: 'secret', keyPairs: <SSHKeyPair>[]);
}
