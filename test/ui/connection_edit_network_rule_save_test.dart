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
import 'package:zestssh/ui/widgets/zest_pane_footer.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A change to a host's rule for a network turns Save changes on, as a change
/// to any other field of the host does. (The rules' part of the form told
/// the form nothing: Save changes stayed off, and the change could be saved
/// only by changing another field too. A customer's report, 5.4.)
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase db;

  setUp(() async {
    debugTopSnackBarOnPhone = true;
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final at = DateTime(2026, 12, 8);
    await NetworkRepository(db.networksDao).create(const Network(
      id: 'n-office',
      name: 'Office',
      color: GroupColor.blue,
      icon: LucideIcons.globe,
      triggers: [AlwaysTrigger()],
      isFallback: false,
    ));
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'h-web',
          label: 'web-01',
          host: 'web-01.example.com',
          protocol: const Value('ssh'),
          createdAt: at,
          updatedAt: at,
        ));
    // A rule with another address: its row opens with its fields.
    await HostNetworkOverridesRepository(db.networksDao).create(const HostNetworkOverride(
      id: 'o-web',
      hostId: 'h-web',
      networkId: 'n-office',
      address: '10.50.0.7',
    ));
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

  Future<void> pump(WidgetTester tester, {required bool computer}) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
        MockStreamHandler.inline(onListen: (arguments, events) {}));
    tester.view.physicalSize = computer ? const Size(1300, 1000) : const Size(420, 2600);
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
    debugHostFormOnComputer = computer;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: AppTheme.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: computer
              ? ConnectionEditScreen(connectionId: 'h-web', inDialog: true, onClose: () {})
              : const ConnectionEditScreen(connectionId: 'h-web'),
        ),
      ),
    ));
    await settle(tester);
    if (computer) {
      // A computer's form keeps the rules on its Network tab.
      final en = lookupAppLocalizations(const Locale('en'));
      await tester.tap(find.text(en.connectionEditRailNetwork).first);
      await settle(tester);
    } else {
      // A phone's form keeps the rules under its advanced options.
      final advanced = find.byKey(const ValueKey('host-form-advanced'), skipOffstage: false);
      await tester.ensureVisible(advanced);
      await tester.pump();
      await tester.tap(advanced);
      await settle(tester);
    }
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 1));
  }

  /// Whether Save changes can be pressed: a computer's form has it in its
  /// pane footer, a phone's in its bar of buttons.
  bool saveOn(WidgetTester tester) {
    final footer = find.byType(ZestPaneFooter, skipOffstage: false);
    if (footer.evaluate().isNotEmpty) {
      return tester.widget<ZestPaneFooter>(footer).saveEnabled;
    }
    final save = find.byKey(const ValueKey('host-form-save'), skipOffstage: false);
    expect(save, findsOneWidget);
    return tester.widget<ButtonStyleButton>(save).onPressed != null;
  }

  Finder inRules(Finder what) => find.descendant(
        of: find.byType(HostNetworkOverridesSection, skipOffstage: false),
        matching: what,
        skipOffstage: false,
      );

  for (final computer in [true, false]) {
    final where = computer ? 'on a computer' : 'on a phone';

    testWidgets('typing another address into a network\'s rule turns Save changes on, $where', (tester) async {
      await pump(tester, computer: computer);
      expect(saveOn(tester), isFalse, reason: 'nothing changed yet');
      final address = inRules(find.widgetWithText(TextField, '10.50.0.7', skipOffstage: false));
      expect(address, findsOneWidget);
      await tester.ensureVisible(address);
      await tester.pump();
      await tester.enterText(address, '10.50.0.99');
      await tester.pump();
      expect(saveOn(tester), isTrue, reason: 'the rule\'s address changed');
      await finish(tester);
    });

    testWidgets('choosing Only chosen networks turns Save changes on, $where', (tester) async {
      await pump(tester, computer: computer);
      expect(saveOn(tester), isFalse, reason: 'nothing changed yet');
      final chosen = inRules(find.byKey(const ValueKey('host-networks-allow-chosen'), skipOffstage: false));
      expect(chosen, findsOneWidget);
      await tester.ensureVisible(chosen);
      await tester.pump();
      await tester.tap(chosen);
      await tester.pump();
      expect(saveOn(tester), isTrue, reason: 'the host\'s reachable-on mode changed');
      await finish(tester);
    });

    testWidgets('a port that is none is said at its field, and nothing is saved, $where', (tester) async {
      await pump(tester, computer: computer);
      final en = lookupAppLocalizations(const Locale('en'));
      final port = inRules(find.widgetWithText(TextField, en.hostNetworksPortPlaceholder(22), skipOffstage: false));
      expect(port, findsOneWidget);
      final address = inRules(find.widgetWithText(TextField, '10.50.0.7', skipOffstage: false));
      await tester.enterText(address, '10.50.0.99');
      await tester.enterText(port, '70000');
      await tester.pump();
      expect(inRules(find.text(en.connectionEditPortRange1To65535, skipOffstage: false)), findsOneWidget);
      Future<void> save() async {
        if (computer) {
          tester.widget<ZestPaneFooter>(find.byType(ZestPaneFooter, skipOffstage: false)).onSave!();
        } else {
          tester
              .widget<ButtonStyleButton>(find.byKey(const ValueKey('host-form-save'), skipOffstage: false))
              .onPressed!();
        }
        await settle(tester);
      }

      Future<HostNetworkOverride> rule() async => (await tester
              .runAsync(() => HostNetworkOverridesRepository(db.networksDao).listForHost('h-web')))!
          .single;
      await save();
      expect(find.text(en.connectionEditFixFields), findsOneWidget);
      expect((await rule()).address, '10.50.0.7');

      await tester.enterText(port, '2222');
      await tester.pump();
      expect(inRules(find.text(en.connectionEditPortRange1To65535, skipOffstage: false)), findsNothing);
      // A phone's Save leaves the page, which has none under it here.
      if (computer) {
        await save();
        expect((await rule()).address, '10.50.0.99');
        expect((await rule()).port, 2222);
      }
      await finish(tester);
    });
  }

  testWidgets('opening the form and its rules loading does not turn Save changes on', (tester) async {
    await pump(tester, computer: true);
    await settle(tester);
    expect(saveOn(tester), isFalse);
    await finish(tester);
  });
}
