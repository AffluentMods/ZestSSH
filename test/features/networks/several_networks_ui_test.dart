// Several networks in use at once (5.5), on the screens: the two switches of
// the network editor ("Only this network while it's on", "Keeps working
// through a full-tunnel VPN"), every network in use marked in the lists with
// its place among them, the banner and the status bar naming all of them,
// and a host's own Networks section marking the one the host goes by. The
// engine these follow is in several_networks_test.dart. Made-up hosts and
// addresses.

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/core/theme/group_color.dart';
import 'package:zestssh/database/daos/connections_dao.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/models/host_network_override.dart';
import 'package:zestssh/features/hosts/widgets/host_network_overrides_section.dart';
import 'package:zestssh/features/networks/data/network_repository.dart';
import 'package:zestssh/features/networks/engine/network_detector.dart';
import 'package:zestssh/features/networks/engine/network_state.dart';
import 'package:zestssh/features/networks/models/network.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart';
import 'package:zestssh/features/networks/pages/network_editor_page.dart';
import 'package:zestssh/features/networks/state/network_controller.dart';
import 'package:zestssh/features/networks/widgets/current_network_banner.dart';
import 'package:zestssh/features/networks/widgets/network_advanced_form.dart';
import 'package:zestssh/features/networks/widgets/network_form_fields.dart';
import 'package:zestssh/features/networks/widgets/network_list_pane.dart';
import 'package:zestssh/features/networks/widgets/network_simple_form.dart';
import 'package:zestssh/features/networks/widgets/networks_list_view.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/sync_health_provider.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/desktop/widgets/desktop_status_bar.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_switch.dart';

import '../../visual/shots_util.dart';

Network _net(
  String id,
  String name,
  List<NetworkTrigger> triggers, {
  bool exclusive = false,
  bool overlay = false,
}) =>
    Network(
      id: id,
      name: name,
      color: GroupColor.blue,
      icon: LucideIcons.globe,
      triggers: triggers,
      isFallback: false,
      exclusive: exclusive,
      overlay: overlay,
    );

// The list the examples use: Home > Tailscale > Work VPN, then Default.
final _home = _net('home', 'Home', const [SubnetTrigger('192.168.10.0/24')]);
final _tailscale = _net('tailscale', 'Tailscale', const [SubnetTrigger('100.64.0.0/10')], overlay: true);
final _work = _net('work', 'Work VPN', const [SubnetTrigger('10.50.0.0/16')], exclusive: true);
final _default = Network.systemDefault();

NetworkMatch _match(Network n) => NetworkMatch(network: n, reason: n.triggers.first);

class _Repo extends Fake implements NetworkRepository {
  final saved = <Network>[];

  @override
  Future<void> create(Network network) => update(network);

  @override
  Future<void> update(Network network) async => saved.add(network);

  @override
  Future<void> delete(String id) async => throw StateError('disk I/O error');
}

const _switchExclusive = ValueKey('network-exclusive-switch');
const _switchOverlay = ValueKey('network-overlay-switch');
const _severalLine = ValueKey('network-several-in-use');

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  late SharedPreferences prefs;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  void view(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  /// The providers the Networks screens ask: the list, the networks in use
  /// ([inUse], in order of priority) and why each matched.
  List<Override> overrides({required List<Network> inUse, String? forced}) => [
        sharedPreferencesProvider.overrideWithValue(prefs),
        recordingModeProvider.overrideWith((ref) => false),
        allNetworksProvider.overrideWith((ref) => Stream.value([_home, _tailscale, _work, _default])),
        effectiveNetworksProvider.overrideWithValue(AsyncData(inUse)),
        manualNetworkOverrideIdProvider.overrideWithValue(forced),
        activeNetworkMatchesProvider.overrideWith((ref) => Stream.value([for (final n in inUse) _match(n)])),
        overrideCountsByNetworkProvider.overrideWith((ref) => Stream.value(const <String, int>{})),
        currentNetworkStateProvider.overrideWith((ref) async =>
            const NetworkState(localAddresses: ['192.168.10.40'], connectivityKind: ConnectivityKind.wifi)),
        connectionsWithDetailsProvider.overrideWith((ref) => Stream.value(const <ConnectionWithDetails>[])),
        identitiesProvider.overrideWith((ref) => Stream.value(const [])),
      ];

  Widget app(
    Widget child, {
    required List<Override> with_,
    Locale locale = const Locale('en'),
    double scale = 1,
    ThemeData? theme,
  }) =>
      ProviderScope(
        key: UniqueKey(),
        overrides: with_,
        child: MaterialApp(
          theme: theme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: locale,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(body: child),
        ),
      );

  /// The app's own fonts and a phone's theme, for the tests that measure
  /// whether words fit (the test font draws every letter as a square).
  Future<ThemeData> phoneTheme(WidgetTester tester) async {
    await tester.runAsync(loadShotFonts);
    final theme = BuiltInThemes.getById('default_dark');
    AppColors.applyTheme(theme.colorScheme);
    return theme.toThemeData(compact: false);
  }

  // ── (a) The editor's two switches ────────────────────────────────

  group('the network editor', () {
    Widget form(NetworkEditController c) => SingleChildScrollView(
          child: AnimatedBuilder(
            animation: c,
            builder: (_, _) =>
                c.mode == EditorMode.simple ? NetworkSimpleForm(controller: c) : NetworkAdvancedForm(controller: c),
          ),
        );

    for (final mode in EditorMode.values) {
      testWidgets('a computer, ${mode.name}: both switches with their line; turning one on marks the form changed '
          'and the network built from it carries the flag', (tester) async {
        view(tester, const Size(900, 2600));
        final c = NetworkEditController();
        addTearDown(c.dispose);
        c.bind(_home, overrideRows: const [], mode: mode);
        await tester.pumpWidget(app(form(c), with_: overrides(inUse: [_home])));
        await tester.pump();

        expect(find.text(en.netEdExclusive), findsOneWidget);
        expect(find.text(en.netEdExclusiveHelp), findsOneWidget);
        expect(find.text(en.netEdOverlay), findsOneWidget);
        expect(find.text(en.netEdOverlayHelp), findsOneWidget);
        expect(tester.widget<ZestSwitch>(find.byKey(_switchExclusive)).value, isFalse);
        expect(tester.widget<ZestSwitch>(find.byKey(_switchOverlay)).value, isFalse);
        expect(c.isDirty, isFalse);

        await tester.tap(find.byKey(_switchExclusive));
        await tester.pump();
        expect(c.isDirty, isTrue, reason: 'a switch turned on is a change to save');
        expect(tester.widget<ZestSwitch>(find.byKey(_switchExclusive)).value, isTrue);
        var built = c.buildNetwork(_home.id);
        expect(built.exclusive, isTrue);
        expect(built.overlay, isFalse);

        // Both on is allowed: the only one, and it stays beside another such.
        await tester.tap(find.byKey(_switchOverlay));
        await tester.pump();
        built = c.buildNetwork(_home.id);
        expect(built.exclusive, isTrue);
        expect(built.overlay, isTrue);

        await tester.tap(find.byKey(_switchExclusive));
        await tester.pump();
        expect(c.buildNetwork(_home.id).exclusive, isFalse);
      });

      testWidgets('a computer, ${mode.name}: a network that has them shows them on; the Default has neither switch',
          (tester) async {
        view(tester, const Size(900, 2600));
        final c = NetworkEditController();
        addTearDown(c.dispose);
        c.bind(_work, overrideRows: const [], mode: mode);
        await tester.pumpWidget(app(form(c), with_: overrides(inUse: [_work])));
        await tester.pump();
        expect(tester.widget<ZestSwitch>(find.byKey(_switchExclusive)).value, isTrue);
        expect(tester.widget<ZestSwitch>(find.byKey(_switchOverlay)).value, isFalse);
        expect(c.isDirty, isFalse, reason: 'loading is no change');

        c.bind(_default, overrideRows: const [], mode: mode);
        await tester.pump();
        expect(find.byType(NetworkAmongOthersSwitches), findsNothing);
        expect(find.text(en.netEdExclusive), findsNothing);
        expect(find.text(en.netEdOverlay), findsNothing);
        final built = c.buildNetwork(_default.id);
        expect(built.exclusive, isFalse);
        expect(built.overlay, isFalse);
      });
    }

    test('the Default never carries the flags, whatever the draft holds', () {
      final c = NetworkEditController();
      addTearDown(c.dispose);
      c.bind(_default, overrideRows: const [], mode: EditorMode.simple);
      c.setExclusive(true);
      c.setOverlay(true);
      final built = c.buildNetwork(_default.id);
      expect(built.exclusive, isFalse);
      expect(built.overlay, isFalse);
    });

    Future<_Repo> openPhoneEditor(WidgetTester tester, Network? network) async {
      view(tester, const Size(1100, 2400));
      final repo = _Repo();
      await tester.pumpWidget(app(
        NetworkEditorPage(network: network, onClose: () {}),
        with_: [...overrides(inUse: [_home]), networkRepositoryProvider.overrideWithValue(repo)],
      ));
      await tester.pump();
      return repo;
    }

    testWidgets("the phone's editor: both switches with their line, and a save writes the flags", (tester) async {
      final repo = await openPhoneEditor(tester, _home);
      expect(find.text(en.netEdExclusive), findsOneWidget);
      expect(find.text(en.netEdExclusiveHelp), findsOneWidget);
      expect(find.text(en.netEdOverlay), findsOneWidget);
      expect(find.text(en.netEdOverlayHelp), findsOneWidget);

      await tester.tap(find.byKey(_switchOverlay));
      await tester.pump();
      expect(tester.widget<ZestSwitch>(find.byKey(_switchOverlay)).value, isTrue);
      await tester.tap(find.text(en.networkEditorSave));
      await tester.pump();
      await tester.pump();
      expect(repo.saved.single.overlay, isTrue);
      expect(repo.saved.single.exclusive, isFalse);
    });

    testWidgets("the phone's editor: a network's flags are kept through a save that changes neither", (tester) async {
      final repo = await openPhoneEditor(tester, _work);
      expect(tester.widget<ZestSwitch>(find.byKey(_switchExclusive)).value, isTrue);
      await tester.tap(find.text(en.networkEditorSave));
      await tester.pump();
      await tester.pump();
      expect(repo.saved.single.exclusive, isTrue);
      expect(repo.saved.single.overlay, isFalse);
    });

    testWidgets("the phone's editor: the Default has neither switch", (tester) async {
      await openPhoneEditor(tester, _default);
      expect(find.byType(NetworkAmongOthersSwitches), findsNothing);
      expect(find.text(en.netEdExclusive), findsNothing);
    });

    testWidgets('the two switches fit a phone column in every language, at larger text too', (tester) async {
      view(tester, const Size(360, 1400));
      final theme = await phoneTheme(tester);
      final problems = <String>[];
      for (final locale in AppLocalizations.supportedLocales) {
        for (final scale in const [1.0, 1.3, 2.0]) {
          await tester.pumpWidget(app(
            theme: theme,
            SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: NetworkAmongOthersSwitches(
                exclusive: true,
                overlay: false,
                onExclusiveChanged: (_) {},
                onOverlayChanged: (_) {},
              ),
            ),
            with_: overrides(inUse: [_home]),
            locale: locale,
            scale: scale,
          ));
          await tester.pump();
          final error = tester.takeException();
          if (error != null) problems.add('$locale at $scale: $error');
          // Each title and its line keep the switch beside them on screen.
          for (final key in const [_switchExclusive, _switchOverlay]) {
            if (tester.getRect(find.byKey(key)).right > 360) problems.add('$locale at $scale: $key runs off');
          }
        }
      }
      expect(problems, isEmpty);
    });
  });

  // ── (b) The lists ────────────────────────────────────────────────

  group("the computer's network list", () {
    Future<void> open(WidgetTester tester, List<Network> inUse, {String? forced}) async {
      view(tester, const Size(1100, 1200));
      await tester.pumpWidget(app(
        NetworkListPane(selectedId: null, onSelect: (_) {}, onNew: () {}),
        with_: overrides(inUse: inUse, forced: forced),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('two in use: each marked with its place among them, the line above the list, both named',
        (tester) async {
      await open(tester, [_home, _tailscale]);
      expect(find.text('In use, priority 1'), findsOneWidget);
      expect(find.text('In use, priority 2'), findsOneWidget);
      expect(find.text(en.netInUse), findsNothing);
      expect(find.byKey(_severalLine), findsOneWidget);
      expect(
        find.text('Several networks are in use. Each host goes by the first one in this list that has a rule for it.'),
        findsOneWidget,
      );
      // The mark is on the card of the network it speaks of.
      Finder cardOf(String name) => find.ancestor(of: find.text(name), matching: find.byType(AnimatedContainer)).first;
      expect(find.descendant(of: cardOf('Home'), matching: find.text('In use, priority 1')), findsOneWidget);
      expect(find.descendant(of: cardOf('Tailscale'), matching: find.text('In use, priority 2')), findsOneWidget);
      expect(find.descendant(of: cardOf('Work VPN'), matching: find.textContaining('In use')), findsNothing);

      // Active now names both, each with the rule that matched.
      expect(tester.widget<Text>(find.byKey(const ValueKey('network-active-names'))).data, 'Home + Tailscale');
      final why = tester.widget<Text>(find.byKey(const ValueKey('network-active-why'))).data!;
      expect(why, contains(en.netInUseWhy('Home', en.netRuleIp('192.168.10.0/24'))));
      expect(why, contains('Tailscale: '));
      // The order is said to be the priority, and no longer that the first match wins.
      expect(find.text(en.netPageEvalHint), findsOneWidget);
      expect(en.netPageEvalHint, contains('priority'));
      expect(en.netPageEvalHint.toLowerCase(), isNot(contains('first network')));
    });

    testWidgets('one in use: marked In use, no place, no line above the list', (tester) async {
      await open(tester, [_home]);
      expect(find.text('In use'), findsOneWidget);
      expect(find.textContaining('priority 1'), findsNothing);
      expect(find.byKey(_severalLine), findsNothing);
      expect(tester.widget<Text>(find.byKey(const ValueKey('network-active-names'))).data, 'Home');
      expect(find.textContaining(en.netPageWhyMatched(en.netRuleIp('192.168.10.0/24'))), findsOneWidget);
    });

    testWidgets('the only-one network on, with the one that keeps working through it: those two, in the list\'s order',
        (tester) async {
      await open(tester, [_tailscale, _work]);
      expect(tester.widget<Text>(find.byKey(const ValueKey('network-active-names'))).data, 'Tailscale + Work VPN');
      Finder cardOf(String name) => find.ancestor(of: find.text(name), matching: find.byType(AnimatedContainer)).first;
      expect(find.descendant(of: cardOf('Tailscale'), matching: find.text('In use, priority 1')), findsOneWidget);
      expect(find.descendant(of: cardOf('Work VPN'), matching: find.text('In use, priority 2')), findsOneWidget);
      expect(find.descendant(of: cardOf('Home'), matching: find.textContaining('In use')), findsNothing);
    });

    testWidgets('a network chosen by hand is the one in use, alone', (tester) async {
      await open(tester, [_work], forced: _work.id);
      expect(find.text('In use'), findsOneWidget);
      expect(find.byKey(_severalLine), findsNothing);
      expect(find.textContaining(en.networkBannerForcedReason), findsOneWidget);
    });
  });

  group("the phone's network list", () {
    Future<void> open(WidgetTester tester, List<Network> inUse,
        {Locale locale = const Locale('en'), double scale = 1, ThemeData? theme}) async {
      await tester.pumpWidget(app(
        NetworksListView(networks: [_home, _tailscale, _work, _default], onEdit: (_) {}),
        with_: overrides(inUse: inUse),
        locale: locale,
        scale: scale,
        theme: theme,
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('two in use: each row says so with its place, and the line above the list', (tester) async {
      view(tester, const Size(420, 1200));
      await open(tester, [_home, _tailscale]);
      expect(find.text('In use, priority 1'), findsOneWidget);
      expect(find.text('In use, priority 2'), findsOneWidget);
      expect(find.byKey(_severalLine), findsOneWidget);
      expect(find.text(en.netSeveralInUse), findsOneWidget);
      // Under the name of the network it speaks of.
      final first = tester.getTopLeft(find.text('In use, priority 1'));
      final second = tester.getTopLeft(find.text('In use, priority 2'));
      expect(first.dy, greaterThan(tester.getTopLeft(find.text('Home')).dy));
      expect(first.dy, lessThan(tester.getTopLeft(find.text('Tailscale')).dy));
      expect(second.dy, greaterThan(tester.getTopLeft(find.text('Tailscale')).dy));
      expect(second.dy, lessThan(tester.getTopLeft(find.text('Work VPN')).dy));
      expect(find.text(en.networksEvalOrderHint), findsOneWidget);
      expect(en.networksEvalOrderHint, contains('priority'));
    });

    testWidgets('a network that could not be deleted is said', (tester) async {
      view(tester, const Size(420, 1200));
      debugTopSnackBarOnPhone = true;
      addTearDown(() => debugTopSnackBarOnPhone = null);
      await tester.pumpWidget(app(
        NetworksListView(networks: [_home, _default], onEdit: (_) {}),
        with_: [...overrides(inUse: [_home]), networkRepositoryProvider.overrideWithValue(_Repo())],
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(en.networksDelete));
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.networksDelete).last);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      expect(find.text(en.networkNotDeleted), findsOneWidget);
      expect(find.text('Home'), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 10));
    });

    testWidgets('one in use: In use, no line above the list', (tester) async {
      view(tester, const Size(420, 1200));
      await open(tester, [_tailscale]);
      expect(find.text('In use'), findsOneWidget);
      expect(find.textContaining('priority'), findsOneWidget, reason: 'the hint alone speaks of priority');
      expect(find.byKey(_severalLine), findsNothing);
    });

    testWidgets('only the Default in use: it is the one marked', (tester) async {
      view(tester, const Size(420, 1200));
      await open(tester, [_default]);
      expect(find.text('In use'), findsOneWidget);
      expect(find.byKey(_severalLine), findsNothing);
    });

    testWidgets('360 wide, three in use, in every language and at larger text: nothing runs over', (tester) async {
      view(tester, const Size(360, 1600));
      final theme = await phoneTheme(tester);
      final problems = <String>[];
      for (final locale in AppLocalizations.supportedLocales) {
        for (final scale in const [1.0, 1.3, 2.0]) {
          await open(tester, [_home, _tailscale, _work], locale: locale, scale: scale, theme: theme);
          final error = tester.takeException();
          if (error != null) problems.add('$locale at $scale: $error');
        }
      }
      expect(problems, isEmpty);
    });
  });

  // ── (c) The banner and the status bar ────────────────────────────

  group('the banner over a phone\'s tabs', () {
    Future<void> open(WidgetTester tester, List<Network> inUse,
        {String? forced, Locale locale = const Locale('en'), double scale = 1, ThemeData? theme}) async {
      await tester.pumpWidget(app(
        const Column(children: [CurrentNetworkBanner()]),
        with_: overrides(inUse: inUse, forced: forced),
        locale: locale,
        scale: scale,
        theme: theme,
      ));
      await tester.pumpAndSettle();
    }

    String? why(WidgetTester tester) => tester.widget<Text>(find.byKey(const ValueKey('network-banner-why'))).data;

    testWidgets('one network: its name, and why it matched', (tester) async {
      await open(tester, [_home]);
      expect(find.text('Home'), findsOneWidget);
      expect(why(tester), en.hostNetworksMatchWhySubnet('192.168.10.0/24'));
      expect(find.bySemanticsLabel(en.networkBannerSemantics('Home')), findsOneWidget);
    });

    testWidgets('two networks: both named in order, each with why it matched', (tester) async {
      await open(tester, [_home, _tailscale]);
      expect(find.text('Home + Tailscale'), findsOneWidget);
      expect(
        why(tester),
        '${en.netBannerWhyNamed('Home', en.hostNetworksMatchWhySubnet('192.168.10.0/24'))} · '
        '${en.netBannerWhyNamed('Tailscale', en.hostNetworksMatchWhySubnet('100.64.0.0/10'))}',
      );
      expect(find.bySemanticsLabel(en.networkBannerSemantics('Home + Tailscale')), findsOneWidget);
    });

    testWidgets('three networks: the first and how many more; a screen reader hears all three', (tester) async {
      await open(tester, [_home, _tailscale, _work]);
      expect(find.text('Home + 2 more'), findsOneWidget);
      expect(find.bySemanticsLabel(en.networkBannerSemantics('Home + Tailscale + Work VPN')), findsOneWidget);
      expect(why(tester), contains('Work VPN: '));
    });

    testWidgets('the only-one network with the one kept beside it: both named', (tester) async {
      await open(tester, [_tailscale, _work]);
      expect(find.text('Tailscale + Work VPN'), findsOneWidget);
    });

    testWidgets('chosen by hand: that one alone, and that it was chosen', (tester) async {
      await open(tester, [_work], forced: _work.id);
      expect(find.text('Work VPN'), findsOneWidget);
      expect(why(tester), en.networkBannerForcedReason);
    });

    testWidgets('360 wide, three in use, in every language and at larger text: nothing runs over', (tester) async {
      view(tester, const Size(360, 800));
      final theme = await phoneTheme(tester);
      final problems = <String>[];
      for (final locale in AppLocalizations.supportedLocales) {
        for (final scale in const [1.0, 1.3, 2.0]) {
          for (final inUse in [
            [_home, _tailscale],
            [_home, _tailscale, _work],
          ]) {
            await open(tester, inUse, locale: locale, scale: scale, theme: theme);
            final error = tester.takeException();
            if (error != null) problems.add('$locale at $scale, ${inUse.length} in use: $error');
          }
        }
      }
      expect(problems, isEmpty);
    });
  });

  group('the status bar on the Networks page', () {
    Future<void> open(WidgetTester tester, List<Network> inUse, {double width = 1400}) async {
      view(tester, Size(width, 200));
      final c = ProviderContainer(overrides: [
        ...overrides(inUse: inUse),
        syncHealthClockProvider.overrideWith((ref) => const Stream<DateTime>.empty()),
        activeSidebarNavProvider.overrideWith((ref) => NavSection.networks),
      ]);
      addTearDown(c.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: Locale('en'),
          home: Scaffold(body: Align(alignment: Alignment.bottomCenter, child: DesktopStatusBar())),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 1));
    }

    String shown(WidgetTester tester) => tester.widget<Text>(find.byKey(const ValueKey('status-network'))).data!;
    const tip = ValueKey('status-network-tooltip');

    testWidgets('one network: its name, and no tooltip to say more', (tester) async {
      await open(tester, [_home]);
      expect(shown(tester), 'Network: Home');
      expect(find.byKey(tip), findsNothing);
      await close(tester);
    });

    testWidgets('two networks: both named, in order', (tester) async {
      await open(tester, [_home, _tailscale]);
      expect(shown(tester), 'Networks: Home + Tailscale');
      expect(tester.widget<Tooltip>(find.byKey(tip)).message, 'Networks: Home + Tailscale');
      await close(tester);
    });

    testWidgets('three networks: the first and how many more, all of them in the tooltip', (tester) async {
      await open(tester, [_home, _tailscale, _work]);
      expect(shown(tester), 'Networks: Home + 2 more');
      expect(tester.widget<Tooltip>(find.byKey(tip)).message, 'Networks: Home + Tailscale + Work VPN');
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  });

  // ── (d) A host's own Networks section ────────────────────────────

  group("a host's Networks section", () {
    // A rule's own fields (its proxy) ask the database for the space they
    // are in: an empty one in memory.
    final databases = <AppDatabase>[];
    AppDatabase database() {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      databases.add(db);
      return db;
    }

    tearDown(() async {
      for (final db in databases) {
        await db.close();
      }
      databases.clear();
    });

    // The database answers in real time, which a test's own clock does not
    // wait for.
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<GlobalKey<HostNetworkOverridesSectionState>> open(
      WidgetTester tester, {
      required List<Network> inUse,
      List<HostNetworkOverride> rules = const [],
      bool chosenOnly = false,
      String? hostId = 'h-web',
    }) async {
      view(tester, const Size(900, 1800));
      final db = database();
      final key = GlobalKey<HostNetworkOverridesSectionState>();
      await tester.pumpWidget(app(
        SingleChildScrollView(
          child: HostNetworkOverridesSection(
            key: key,
            hostId: hostId,
            initialAllowOnly: chosenOnly,
            baseAddress: 'web-01.example.com',
            basePort: 22,
            baseUsername: 'ops',
            baseIdentityKeyId: null,
            baseJumpChain: const [],
            accentColor: Colors.blue,
          ),
        ),
        with_: [
          ...overrides(inUse: inUse),
          databaseProvider.overrideWithValue(db),
          treeDatabaseProvider.overrideWithValue(db),
          hostNetworkOverridesProvider('h-web').overrideWith((ref) async => rules),
          hostNetworkResolutionsProvider('h-web').overrideWith((ref) async => const []),
        ],
      ));
      await settle(tester);
      expect(key.currentState!.isLoaded, isTrue);
      return key;
    }

    // The form is taken down and its timers run out (a rule's fields keep
    // some), as a test must leave none.
    Future<void> done(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(hours: 1));
    }

    Finder inUsePill(Network n) => find.byKey(ValueKey('host-network-in-use-${n.id}'));
    Finder goesBy(Network n) => find.byKey(ValueKey('host-network-goes-by-${n.id}'));

    HostNetworkOverride rule(Network n, {String? address, bool? skip}) => HostNetworkOverride(
          id: 'r-${n.id}',
          hostId: 'h-web',
          networkId: n.id,
          address: address,
          skipHost: skip,
        );

    testWidgets('every network in use is marked; with no rule anywhere the host goes by the first of them',
        (tester) async {
      final key = await open(tester, inUse: [_home, _tailscale]);
      expect(inUsePill(_home), findsOneWidget);
      expect(inUsePill(_tailscale), findsOneWidget);
      expect(inUsePill(_work), findsNothing);
      expect(inUsePill(_default), findsNothing);
      expect(find.text('In use'), findsNWidgets(2));
      expect(goesBy(_home), findsOneWidget);
      expect(find.text('This host uses this network now'), findsOneWidget);
      expect(goesBy(_tailscale), findsNothing);
      // Each row in use says why it matched.
      expect(find.text(en.hostNetworksMatchWhySubnet('192.168.10.0/24')), findsOneWidget);
      expect(find.text(en.hostNetworksMatchWhySubnet('100.64.0.0/10')), findsOneWidget);
      expect(key.currentState!.changed, isFalse, reason: 'marking changes nothing to save');
      await done(tester);
    });

    testWidgets('a rule on the second network in use and none on the first: the host goes by the second',
        (tester) async {
      await open(tester, inUse: [_home, _tailscale], rules: [rule(_tailscale, address: 'web-01.ts.example.com')]);
      expect(goesBy(_tailscale), findsOneWidget);
      expect(goesBy(_home), findsNothing);
      expect(find.text('This host uses this network now'), findsOneWidget);
      await done(tester);
    });

    testWidgets('denied on the first network in use: the next one that has a way is the one', (tester) async {
      await open(tester, inUse: [_home, _tailscale], rules: [
        rule(_home, skip: true),
        rule(_tailscale, address: 'web-01.ts.example.com'),
      ]);
      expect(goesBy(_tailscale), findsOneWidget);
      expect(goesBy(_home), findsNothing);
      await done(tester);
    });

    testWidgets('denied where it is in use, with no other way: no network is marked as the host\'s', (tester) async {
      await open(tester, inUse: [_home, _tailscale], rules: [rule(_home, skip: true)]);
      expect(inUsePill(_home), findsOneWidget);
      expect(inUsePill(_tailscale), findsOneWidget);
      expect(find.text('This host uses this network now'), findsNothing);
      await done(tester);
    });

    testWidgets('only chosen networks: the first network in use that is allowed', (tester) async {
      await open(tester, inUse: [_home, _tailscale], chosenOnly: true, rules: [rule(_tailscale, skip: false)]);
      expect(goesBy(_tailscale), findsOneWidget);
      expect(goesBy(_home), findsNothing);
      await done(tester);
    });

    testWidgets('it follows the rows as they stand on screen, before a save', (tester) async {
      final key = await open(tester, inUse: [_home, _tailscale], rules: [
        rule(_tailscale, address: 'web-01.ts.example.com'),
      ]);
      expect(goesBy(_tailscale), findsOneWidget);

      // Tailscale's rule is taken away on screen: neither network has one.
      await tester.tap(find.text(en.hostNetworksOverride));
      await settle(tester);
      await tester.tap(find.text(en.hostNetworksUseDefault).last);
      await settle(tester);
      expect(goesBy(_home), findsOneWidget, reason: 'no rule on either: the first in use');
      expect(goesBy(_tailscale), findsNothing);
      expect(key.currentState!.changed, isTrue);
      expect(key.currentState!.bakeDrafts('h-web'), isEmpty);
      await done(tester);
    });

    testWidgets('a new host, not saved yet, is marked too', (tester) async {
      await open(tester, inUse: [_tailscale, _work], hostId: null);
      expect(inUsePill(_tailscale), findsOneWidget);
      expect(inUsePill(_work), findsOneWidget);
      expect(goesBy(_tailscale), findsOneWidget);
      await done(tester);
    });

    testWidgets('one network in use: marked, and the host goes by it', (tester) async {
      await open(tester, inUse: [_default]);
      expect(find.text('In use'), findsOneWidget);
      expect(goesBy(_default), findsOneWidget);
      await done(tester);
    });

    testWidgets('360 wide, two in use, in every language: nothing runs over', (tester) async {
      final problems = <String>[];
      final theme = await phoneTheme(tester);
      final db = database();
      view(tester, const Size(360, 2400));
      for (final locale in AppLocalizations.supportedLocales) {
        await tester.pumpWidget(app(
          theme: theme,
          SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: HostNetworkOverridesSection(
              key: UniqueKey(),
              hostId: 'h-web',
              baseAddress: 'web-01.example.com',
              basePort: 22,
              baseUsername: 'ops',
              baseIdentityKeyId: null,
              baseJumpChain: const [],
              accentColor: Colors.blue,
            ),
          ),
          with_: [
            ...overrides(inUse: [_home, _tailscale]),
            databaseProvider.overrideWithValue(db),
            treeDatabaseProvider.overrideWithValue(db),
            hostNetworkOverridesProvider('h-web').overrideWith((ref) async => const []),
            hostNetworkResolutionsProvider('h-web').overrideWith((ref) async => const []),
          ],
          locale: locale,
        ));
        await settle(tester);
        final error = tester.takeException();
        if (error != null) problems.add('$locale: $error');
      }
      expect(problems, isEmpty);
      await done(tester);
    });
  });
}
