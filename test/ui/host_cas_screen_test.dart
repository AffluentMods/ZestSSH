import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/host_cas/host_cas.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/ui/screens/settings/host_cas_screen.dart';

import '../helpers/orchard_db_fixture.dart';

/// Settings > Host certificate authorities (5.0): an authority is added from
/// its public key line with the hosts it covers, a key that is none or a
/// pattern that covers nothing is said as such, and removing one keeps it in
/// the list as removed. In a team, only an owner or an admin is offered to
/// add one. Made-up hosts.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  final caLine = File('packages/zest_ssh_core/test/fixtures/host-certs/ca_ed25519.pub').readAsStringSync().trim();

  Future<AppDatabase> pump(WidgetTester tester, {bool orchard = false, String role = 'owner'}) async {
    tester.view.physicalSize = const Size(1000, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: orchard);
    addTearDown(db.close);
    if (orchard) {
      await seedOrchardAsOwner(db);
      await db.customStatement('UPDATE orchard_info SET role = ? WHERE id = 1', [role]);
    }
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        databaseProvider.overrideWithValue(db),
      ],
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: Locale('en'),
        home: HostCasScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    return db;
  }

  Future<void> done(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(Duration.zero);
  }

  testWidgets('empty, then an authority added from its key line with its hosts', (tester) async {
    final db = await pump(tester);
    expect(find.text(l10n.hostCasEmptyTitle), findsOneWidget);
    expect(find.text(l10n.hostCasIntro), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('host-cas-add')));
    await tester.pumpAndSettle();
    await tester.enterText(find.descendant(of: find.byKey(const ValueKey('host-ca-name')), matching: find.byType(TextField)), 'Office');
    await tester.enterText(find.descendant(of: find.byKey(const ValueKey('host-ca-key')), matching: find.byType(TextField)), 'not a key');
    await tester.enterText(
        find.descendant(of: find.byKey(const ValueKey('host-ca-patterns')), matching: find.byType(TextField)), '!a.example');
    await tester.tap(find.text(l10n.save));
    await tester.pumpAndSettle();
    expect(find.text(l10n.hostCasKeyNotAKey), findsOneWidget);
    expect(find.text(l10n.hostCasPatternsOnlyNegated), findsOneWidget);
    expect(await HostCas(db).all(), isEmpty);

    await tester.enterText(find.descendant(of: find.byKey(const ValueKey('host-ca-key')), matching: find.byType(TextField)), caLine);
    await tester.enterText(find.descendant(of: find.byKey(const ValueKey('host-ca-patterns')), matching: find.byType(TextField)),
        '*.corp.example, !bastion.corp.example');
    await tester.tap(find.text(l10n.save));
    await tester.pumpAndSettle();

    final saved = (await HostCas(db).all()).single;
    expect(saved.name, 'Office');
    expect(saved.patterns, '*.corp.example,!bastion.corp.example');
    expect(saved.publicKey.split(' '), hasLength(2), reason: 'kept without its comment');
    expect(find.text('Office'), findsOneWidget);
    expect(find.text('*.corp.example, !bastion.corp.example'), findsOneWidget);

    // Removed: kept, and said so.
    await tester.tap(find.byKey(ValueKey('host-ca-remove-${saved.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.commonRemove).last);
    await tester.pumpAndSettle();
    expect((await HostCas(db).all()).single.removed, isTrue);
    expect(find.byKey(ValueKey('host-ca-removed-${saved.id}')), findsOneWidget);
    await done(tester);
  });

  testWidgets('a known_hosts @cert-authority line fills the hosts', (tester) async {
    final db = await pump(tester);
    await tester.tap(find.byKey(const ValueKey('host-cas-add')));
    await tester.pumpAndSettle();
    await tester.enterText(find.descendant(of: find.byKey(const ValueKey('host-ca-key')), matching: find.byType(TextField)),
        '@cert-authority *.lab.example $caLine');
    await tester.tap(find.text(l10n.save));
    await tester.pumpAndSettle();
    expect((await HostCas(db).all()).single.patterns, '*.lab.example');
    await done(tester);
  });

  testWidgets('in a team, a member who is not an owner or an admin is told, and offered nothing', (tester) async {
    await pump(tester, orchard: true, role: 'r-ops');
    expect(find.text(l10n.hostCasIntroTeam), findsOneWidget);
    expect(find.byKey(const ValueKey('host-cas-owners-only')), findsOneWidget);
    expect(find.byKey(const ValueKey('host-cas-add')), findsNothing);
    await done(tester);
  });

  testWidgets('in a team, an admin adds one into a vault', (tester) async {
    final db = await pump(tester, orchard: true, role: 'admin');
    await tester.tap(find.byKey(const ValueKey('host-cas-add')));
    await tester.pumpAndSettle();
    await tester.enterText(find.descendant(of: find.byKey(const ValueKey('host-ca-key')), matching: find.byType(TextField)), caLine);
    await tester.enterText(
        find.descendant(of: find.byKey(const ValueKey('host-ca-patterns')), matching: find.byType(TextField)), '*');
    await tester.tap(find.text(l10n.save));
    await tester.pumpAndSettle();
    final saved = (await HostCas(db).all()).single;
    expect(await HostCas(db).crateOf(saved.id), kFixtureCrateId);
    await done(tester);
  });
}
