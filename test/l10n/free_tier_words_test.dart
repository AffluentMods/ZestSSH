import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';

/// Sessions open at once are unlimited on every plan. The help's plan list and
/// the pricing cards say so for Free, no string names a number of sessions,
/// and nothing sold with Squeezed offers unlimited sessions as its own.
void main() {
  final locales = AppLocalizations.supportedLocales;

  /// What sells Squeezed (or Squeezed and Juiced) to a free account.
  List<String> selling(AppLocalizations t) => [
        t.terminalProGateMsg('X'),
        t.homeUnlockFullExperienceDesc,
        t.homeUnlimitedConnectionsThemes,
        t.settingsUpgradeSqueezedOrJuicedDesc,
        t.settingsUnlockConnectionsThemes,
        t.paletteDescUpgrade,
        t.planSqueezedLine,
      ];

  test("every language: Free's part of the plan list names no number, and no placeholder is left", () {
    expect(locales, hasLength(12));
    for (final locale in locales) {
      final t = lookupAppLocalizations(locale);
      final tiers = t.helpFaqTiersBody;
      expect(tiers, isNot(contains('{')), reason: '$locale: $tiers');
      final squeezed = tiers.indexOf('Squeezed');
      expect(squeezed, greaterThan(0), reason: '$locale: $tiers');
      expect(tiers.substring(0, squeezed), isNot(contains(RegExp(r'[0-9]'))), reason: '$locale: $tiers');
    }
  });

  test('English: Free has unlimited sessions, in the help and on its pricing card; Squeezed sells jump hosts', () {
    final en = lookupAppLocalizations(const Locale('en'));
    expect(en.helpFaqTiersBody, startsWith('Free: unlimited sessions and hosts'));
    expect(en.pricingFeatureUnlimitedSessions, 'Unlimited sessions');
    for (final s in selling(en)) {
      expect(s.toLowerCase(), isNot(contains('session')), reason: s);
    }
    expect(en.homeUnlimitedConnectionsThemes, 'Jump hosts & custom themes');
    expect(en.settingsUnlockConnectionsThemes, 'Unlock jump hosts & custom themes');
    expect(en.terminalProGateMsg('X'), contains('jump hosts'));
  });

  test('the pricing dialog lists unlimited sessions once, on the Free card', () {
    final modal = File('lib/ui/screens/purchase/pricing_modal.dart').readAsStringSync();
    expect('l10n.pricingFeatureUnlimitedSessions,'.allMatches(modal), hasLength(1));
    expect(modal.indexOf('l10n.pricingFeatureUnlimitedSessions,'), lessThan(modal.indexOf('l10n.pricingTierSqueezed')),
        reason: 'on the Free card, before the Squeezed one');
  });

  test('every ARB: no session limit left, and unlimited sessions is not sold as a paid plan\'s', () {
    const removed = [
      'desktopShellFreeTierLimit',
      'homeFreeSessionLimit',
      'homeFreeSessionLimitSnack',
      'hostsSelNotOpenedPlan',
      'runOnHostsLimit',
      'broadcastToHostsLimit',
      'pfSessionLimitBody',
      'desktopTerminalAreaFreeTierLimit',
      'hostsHomeFreeTierLimit',
      'sftpFreeTierLimit',
      'sftpSessionLimit',
      'shareTmuxNoSession',
      'deskLayoutMoreWithSqueezed',
      'pricingFeatureSessionLimit',
      'deskUpgSqueezedFeatureSessions',
      'upgradeFeatureUnlimitedConnections',
      'desktopShellSomeSessionsNotRestored',
    ];
    final arbs = Directory('lib/l10n').listSync().whereType<File>().where((f) => f.path.endsWith('.arb')).toList();
    expect(arbs, hasLength(12));
    for (final arb in arbs) {
      final entries = (jsonDecode(arb.readAsStringSync()) as Map<String, dynamic>);
      for (final key in removed) {
        expect(entries.containsKey(key), isFalse, reason: '${arb.path}: $key');
        expect(entries.containsKey('@$key'), isFalse, reason: '${arb.path}: @$key');
      }
      final unlimited = (entries['pricingFeatureUnlimitedSessions'] as String).toLowerCase();
      for (final e in entries.entries) {
        if (e.key.startsWith('@') || e.value is! String) continue;
        if (e.key == 'pricingFeatureUnlimitedSessions' || e.key == 'helpFaqTiersBody') continue;
        expect((e.value as String).toLowerCase(), isNot(contains(unlimited)), reason: '${arb.path}: ${e.key}');
      }
    }
    for (final locale in locales) {
      final t = lookupAppLocalizations(locale);
      final unlimited = t.pricingFeatureUnlimitedSessions.toLowerCase();
      for (final s in selling(t)) {
        expect(s.toLowerCase(), isNot(contains(unlimited)), reason: '$locale: $s');
      }
    }
  });
}
