import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/orchards/orchard_providers.dart';
import 'package:zestssh/features/orchards/team/team_providers.dart';
import 'package:zestssh/features/orchards/widgets/orchard_crates.dart';
import 'package:zestssh/providers/core_providers.dart' show sharedPreferencesProvider;
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/router/show_hosts_page.dart';
import 'package:zestssh/utils/platform_utils.dart';

import 'team/roles_vaults_fixture.dart';

/// "Show its hosts" of a vault shows them: the window over the Hosts page, the
/// session in front of it and a phone's Vaults page give way. It chose the page
/// and left what covered it in place.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  Finder key(String k) => find.byKey(ValueKey(k));

  testWidgets('a computer, from the Vaults window over a session: the window closes, the Hosts page is in front',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    debugTouchLayout = false;
    try {
      final team = await buildRolesVaultsTeam(tester);
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      final shown = await pumpRolesVaults(tester, team,
          page: TeamPage.crates,
          // The tabs the session is taken from are kept there.
          extra: [sharedPreferencesProvider.overrideWithValue(prefs)],
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => showOrchardCrates(context, ref, team.orchardId),
              child: const Text('open'),
            ),
          ));
      final c = shown.container;
      c.read(activeSidebarNavProvider.notifier).state = NavSection.keys;
      c.read(v3ActiveSessionTabProvider.notifier).state = 's0';
      await tester.tap(find.text('open'));
      await settleTeam(tester);
      await tester.tap(key('crate-more-${team.production}'));
      await tester.pumpAndSettle();
      await tester.tap(key('crate-show-hosts-${team.production}'));
      await tester.pumpAndSettle();
      expect(find.byType(OrchardCratesView), findsNothing);
      expect(c.read(activeSidebarNavProvider), NavSection.hosts);
      expect(c.read(v3ActiveSessionTabProvider), isNull);
      expect(c.read(selectedCrateFilterProvider), team.production);
      await tester.pump(const Duration(seconds: 5));
    } finally {
      debugDefaultTargetPlatformOverride = null;
      debugTouchLayout = null;
    }
  });

  testWidgets('a phone, from its Vaults page: back to Home, which is asked for its hosts', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    debugTouchLayout = true;
    try {
      hostsTabWanted.value = false;
      final team = await buildRolesVaultsTeam(tester);
      final router = GoRouter(initialLocation: Routes.home, routes: [
        GoRoute(path: Routes.home, builder: (_, _) => const Scaffold(body: Text('home'))),
        GoRoute(
          path: '/vaults',
          builder: (_, _) => Scaffold(body: SingleChildScrollView(child: OrchardCratesView(orchardId: team.orchardId))),
        ),
      ]);
      addTearDown(router.dispose);
      await pumpRolesVaults(tester, team,
          page: TeamPage.crates, size: const Size(400, 860), body: Router.withConfig(config: router));
      router.push('/vaults');
      await settleTeam(tester);
      await tester.tap(key('crate-more-${team.production}'));
      await tester.pumpAndSettle();
      await tester.tap(key('crate-show-hosts-${team.production}'));
      await tester.pumpAndSettle();
      expect(find.text('home'), findsOneWidget);
      expect(find.byType(OrchardCratesView), findsNothing);
      expect(hostsTabWanted.value, isTrue);
      await tester.pump(const Duration(seconds: 5));
    } finally {
      hostsTabWanted.value = false;
      debugDefaultTargetPlatformOverride = null;
      debugTouchLayout = null;
    }
  });
}
