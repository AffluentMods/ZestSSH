import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/core/theme/group_color.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/data/host_network_overrides_repository.dart';
import 'package:zestssh/features/hosts/models/host_network_override.dart';
import 'package:zestssh/features/hosts/widgets/host_network_overrides_section.dart';
import 'package:zestssh/features/networks/data/network_repository.dart';
import 'package:zestssh/features/networks/models/network.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/theme/app_theme.dart';
import 'package:zestssh/ui/screens/connection/connection_edit_screen.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A host's rule for a network shows, in the host's form, only the fields
/// its protocol follows as it connects: the address and the port for all,
/// and the account, the key, the jump hosts and the proxy where the
/// protocol reads them. (Every protocol's rule showed all of them: a Telnet
/// host's offered a key, jump hosts and a proxy, none of which Telnet has.)
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase db;

  const hosts = ['ssh', 'sftp', 'mosh', 'et', 'telnet', 'serial', 'ftps', 'ftpsImplicit'];

  setUp(() async {
    debugTopSnackBarOnPhone = true;
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final at = DateTime(2026, 11, 26);
    await NetworkRepository(db.networksDao).create(const Network(
      id: 'n-office',
      name: 'Office',
      color: GroupColor.blue,
      icon: LucideIcons.globe,
      triggers: [AlwaysTrigger()],
      isFallback: false,
    ));
    for (final protocol in hosts) {
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: 'h-$protocol',
            label: 'host-$protocol',
            host: '192.168.10.7',
            protocol: Value(protocol),
            createdAt: at,
            updatedAt: at,
          ));
      // A rule with another address: its row opens with its fields.
      await HostNetworkOverridesRepository(db.networksDao).create(HostNetworkOverride(
        id: 'o-$protocol',
        hostId: 'h-$protocol',
        networkId: 'n-office',
        address: '10.50.0.7',
      ));
    }
  });

  tearDown(() async {
    debugHostFormOnComputer = null;
    debugTopSnackBarOnPhone = null;
    await db.close();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pump(WidgetTester tester, Widget home) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
        MockStreamHandler.inline(onListen: (arguments, events) {}));
    tester.view.physicalSize = const Size(1300, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      isProProvider.overrideWith((ref) => _Pro(true)),
    ]);
    addTearDown(c.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: AppTheme.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: home),
      ),
    ));
    await settle(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 1));
  }

  /// How many widgets of the private type [name] the rule's row holds.
  int shown(WidgetTester tester, String name) => tester
      .widgetList(find.descendant(
        of: find.byType(HostNetworkOverridesSection, skipOffstage: false),
        matching: find.byWidgetPredicate((w) => '${w.runtimeType}' == name, skipOffstage: false),
        skipOffstage: false,
      ))
      .length;

  test('what each protocol follows of a rule', () {
    expect(RuleFields.of('ssh'), RuleFields.all);
    expect(RuleFields.of('sftp'), RuleFields.all);
    expect(RuleFields.of('mosh'), const RuleFields(proxy: false));
    expect(RuleFields.of('et'), const RuleFields(jumpHosts: false, proxy: false));
    expect(RuleFields.of('serial'), const RuleFields(jumpHosts: false));
    expect(RuleFields.of('telnet'), const RuleFields(account: false, key: false, jumpHosts: false, proxy: false));
    expect(RuleFields.of('ftps'), const RuleFields(jumpHosts: false, proxy: false));
    expect(RuleFields.of('ftpsImplicit'), const RuleFields(jumpHosts: false, proxy: false));
  });

  for (final protocol in hosts) {
    testWidgets('the rule of a $protocol host shows the fields $protocol follows, and no other', (tester) async {
      debugHostFormOnComputer = true;
      await pump(tester, ConnectionEditScreen(connectionId: 'h-$protocol', inDialog: true, onClose: () {}));
      final section = tester.widget<HostNetworkOverridesSection>(
          find.byType(HostNetworkOverridesSection, skipOffstage: false));
      final fields = RuleFields.of(protocol);
      expect(section.fields, fields);
      // The address and the port always; the user name where it signs in.
      expect(shown(tester, '_OverrideField'), fields.account ? 3 : 2);
      expect(shown(tester, '_IdentityPicker'), fields.key ? 1 : 0);
      expect(shown(tester, '_JumpChainPicker'), fields.jumpHosts ? 1 : 0);
      expect(shown(tester, '_ProxyOverride'), fields.proxy ? 1 : 0);
      await finish(tester);
    });
  }
}
