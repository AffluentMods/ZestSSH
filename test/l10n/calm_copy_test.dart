import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The copy items of the 5.5.4 review (item 15), in every language:
/// - a label drawn in capitals has its capitals from the style, not the
///   string (the strings were ALL CAPS, which a screen reader can spell out
///   and a translator copies; the Text upper-cases them where the look wants
///   it);
/// - a notice that is not a celebration ends calmly (Host key changed!,
///   Copied!, PIN set successfully!, restored! each shouted).
void main() {
  const languages = ['en', 'de', 'es', 'fr', 'it', 'pt', 'ru', 'ar', 'hi', 'ja', 'ko', 'zh'];
  // Languages with capital letters.
  const cased = {'en', 'de', 'es', 'fr', 'it', 'pt', 'ru'};

  const sentenceCase = [
    'identityAuthSection', 'identityColorLabel', 'identityAssignToConnections', 'upgradeBestValue',
    'zestPfBadgeLocal', 'zestPfBadgeRemote', 'zestPfBadgeDynamic', 'settingsMobRow1Top', 'settingsMobRow2Bottom',
    'settingsInlineCustomBadge', 'keyboardShortcutsCustomBadge', 'terminalTabBarBroadcast',
    'terminalSessionsHeader', 'terminalSelectionHeader', 'terminalTerminalHeader',
    'syncBackendChooseWhereYourDataSyncs', 'hostBulkActionExistingGroups', 'automationHistoryActionExecuteBadge',
    'automationHistoryActionSnippetBadge', 'automationHistoryActionBatchBadge', 'automationHistoryActionConnectBadge',
    'automationHistoryActionOpenBadge', 'automationHistoryActionWorkflowBadge', 'pricingRecommended',
    // (The rest of them, from the files of other items at first.)
    'deskUpgAccountLabel', 'desktopStatusFontSize', 'desktopStatusFontFamily', 'pillRec', 'monitorSortHeader',
  ];
  const calm = ['terminalHostKeyChanged', 'settingsInlineCopied', 'pinSetupSuccessTitle', 'upgradeRestored'];

  final arbs = {
    for (final l in languages)
      l: (jsonDecode(File('lib/l10n/app_$l.arb').readAsStringSync()) as Map).cast<String, dynamic>(),
  };

  test('labels drawn in capitals are in sentence case in the strings', () {
    final shouted = <String>[];
    for (final l in cased) {
      for (final k in sentenceCase) {
        final v = arbs[l]![k] as String;
        final letters = v.replaceAll(RegExp(r'[^\p{L}]', unicode: true), '');
        // A word of capitals alone (BROADCAST) is shouted; a short name of
        // one word that is the same in capitals (an acronym) is not here.
        if (letters.length > 1 && letters == letters.toUpperCase()) shouted.add('$l $k: $v');
      }
    }
    expect(shouted, isEmpty);
  });

  test('notices that are not celebrations end without an exclamation mark', () {
    final loud = [
      for (final l in languages)
        for (final k in calm)
          if (RegExp('[!！¡]').hasMatch(arbs[l]![k] as String)) '$l $k: ${arbs[l]![k]}',
    ];
    expect(loud, isEmpty);
  });
}
