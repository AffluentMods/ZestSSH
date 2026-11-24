import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/assistant/assistant_service.dart';
import 'package:zestssh/config/official_identity.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/help_dock_provider.dart';
import 'package:zestssh/providers/help_status_provider.dart';
import 'package:zestssh/ui/screens/desktop/widgets/help_dock.dart';
import 'package:zestssh/ui/screens/help/ask_astryx_screen.dart';
import 'package:zestssh/ui/screens/help/contact_support_screen.dart';
import 'package:zestssh/ui/widgets/tab_focus_traversal.dart';

/// Where Ask Astryx is in the desktop Help panel: a card at the top with the
/// question field itself and the Preview label (4.2.x), a level of the panel
/// that asks what was typed there, and "Open a ticket with this" (after No to
/// "Did that fix it?") landing on the filled-in support form inside the same
/// panel, whose Back returns to the conversation.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  late SharedPreferences prefs;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    forgetContactSupportDraft();
  });

  Widget harness(HelpPage page, {List<Map<String, dynamic>>? asked}) {
    final client = MockClient((r) async {
      if (r.url.path.endsWith('/assistant/status')) {
        return http.Response(
            jsonEncode({'preview': true, 'available': true, 'reason': null, 'daily_limit': 10, 'left_today': 10}), 200);
      }
      if (r.url.path.endsWith('/assistant/feedback')) return http.Response('', 204);
      asked?.add(jsonDecode(r.body) as Map<String, dynamic>);
      return http.Response(
          jsonEncode({
            'status': 'ok',
            'answer': 'Use Compatibility mode on the host.',
            'sources': ['https://docs.zestssh.com/features/compatibility/'],
            'model': 'sonnet',
            'escalated': true,
            'left_today': 9,
            'daily_limit': 10,
          }),
          200);
    });
    return ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        helpDockProvider.overrideWith((_) => page),
        cloudStatusProvider.overrideWith((_) async => CloudStatus.ok),
        appVersionLabelProvider.overrideWith((_) async => '4.0.0'),
        assistantServiceProvider.overrideWithValue(
            AssistantService(client: client, baseUrl: 'https://api.test/v1', bearer: () async => 'tok')),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        builder: (context, child) => TabMovesFocus(child: child!),
        home: Scaffold(
          body: Row(
            children: [
              const Expanded(child: SizedBox()),
              HelpDock(
                captureScreenshot: ({required bool redacted}) async => Uint8List.fromList(const [0x89, 0x50, 0x4e, 0x47]),
                onCopyRedactedScreenshot: () {},
                onOpenShortcuts: () {},
                onAbout: () {},
              ),
            ],
          ),
        ),
      ),
    );
  }

  testWidgets('Help has an Ask Astryx card with the field, the Preview label and suggestions, above the '
      'common questions', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(harness(HelpPage.home));
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('help-ask-astryx'));
    expect(card, findsOneWidget);
    expect(find.descendant(of: card, matching: find.byType(AstryxPreviewBadge)), findsOneWidget);
    expect(find.text(en.astryxHomeBody), findsOneWidget);
    expect(find.text(en.astryxLeftShort(10)), findsOneWidget);
    for (final s in [en.astryxSuggestConnect, en.astryxSuggestSync, en.astryxSuggestTmux]) {
      expect(find.descendant(of: card, matching: find.text(s)), findsOneWidget, reason: s);
    }
    expect(tester.getTopLeft(card).dy, lessThan(tester.getTopLeft(find.text(en.helpFaqImport)).dy));
    // Send with nothing typed: the level, empty.
    await tester.tap(find.byKey(const ValueKey('help-astryx-send')));
    await tester.pumpAndSettle();
    expect(find.byType(AskAstryxScreen), findsOneWidget);
    expect(find.text(en.astryxEmptyTitle), findsOneWidget);
  });

  testWidgets('a question typed in the card is asked as the level opens; a suggestion too', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final asked = <Map<String, dynamic>>[];
    await tester.pumpWidget(harness(HelpPage.home, asked: asked));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('help-astryx-field')), 'my NAS refuses SSH');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pumpAndSettle();
    expect(find.byType(AskAstryxScreen), findsOneWidget);
    expect(asked.single['question'], 'my NAS refuses SSH');
    expect(find.text(en.astryxAnsweredBy('Claude Sonnet')), findsOneWidget);
    expect(find.text('my NAS refuses SSH'), findsOneWidget);
    // Back to Help and a suggestion: asked as it is.
    await tester.tap(find.bySemanticsLabel(en.back).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.astryxSuggestTmux));
    await tester.pumpAndSettle();
    expect(asked.last['question'], en.astryxSuggestTmux);
  });

  testWidgets('"Open a ticket with this" opens the filled-in form in the panel; Back returns', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(harness(HelpPage.askAstryx));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'my NAS refuses SSH');
    await tester.tap(find.byKey(const ValueKey('astryx-ask')));
    await tester.pumpAndSettle();
    expect(find.text(en.astryxAnsweredBy('Claude Sonnet')), findsOneWidget);
    expect(find.byKey(const ValueKey('astryx-open-ticket')), findsNothing, reason: 'only after No');
    await tester.tap(find.byKey(const ValueKey('astryx-fixed-no')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('astryx-open-ticket')));
    await tester.pumpAndSettle();
    expect(find.byType(ContactSupportScreen), findsOneWidget);
    expect(find.text(en.astryxTicketFilledIn), findsOneWidget);
    expect(find.text('my NAS refuses SSH'), findsWidgets);
    await tester.tap(find.bySemanticsLabel(en.back).first);
    await tester.pumpAndSettle();
    expect(find.byType(AskAstryxScreen), findsOneWidget);
  });

  // A build made without ZEST_OFFICIAL=true: no account service,
  // docs site or Discord, so the panel offers none of what needs them.
  testWidgets('a community build: the Help panel has no Ask Astryx, no questions into the docs, no tickets, '
      'Support Hub or Discord, and no search of the guides; recording mode and the shortcuts stay', (tester) async {
    debugZestOfficial = false;
    addTearDown(() => debugZestOfficial = true);
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(harness(HelpPage.home));
    await tester.pumpAndSettle();
    for (final key in const ['help-ask-astryx', 'help-open-hub', 'help-my-tickets', 'help-ideas']) {
      expect(find.byKey(ValueKey(key)), findsNothing, reason: key);
    }
    for (final words in [en.helpFaqImport, en.helpFaqKeyRejected, en.helpDiscord, en.helpAllDocs, en.guidesSearchHint]) {
      expect(find.text(words), findsNothing, reason: words);
    }
    expect(find.text(en.recModeName), findsOneWidget);
    expect(find.text(en.helpShortcuts), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
