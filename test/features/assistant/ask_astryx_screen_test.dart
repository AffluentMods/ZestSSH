import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/assistant/assistant_service.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_jump_provider.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/help/ask_astryx_screen.dart';
import 'package:zestssh/ui/screens/help/contact_support_screen.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart' show ZestDialogShell;
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import '../../a11y/a11y_checks.dart';

/// Ask Astryx in Help (4.0, the chat layout of 4.2.x): what the panel shows
/// for each answer of ZestSSH Cloud, that what goes is the redacted question
/// the person saw, that a screenshot is the redacted capture, that the setup
/// details go only when the person says so (the chip, or Astryx's request,
/// which is not counted), that an answer brings its doc links, the setup lines
/// it used and a way to the setting it names, that Yes or No is a count and No
/// offers a private ticket, and the accessibility pass. A stand-in server;
/// nothing leaves the test.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  final png = Uint8List.fromList(base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=='));
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    AppColors.applyTheme(BuiltInThemes.getById('default_dark').colorScheme);
    forgetContactSupportDraft();
  });

  Map<String, dynamic> statusBody({bool available = true, String? reason, int left = 8, bool setup = true}) => {
        'preview': true,
        'available': available,
        'reason': reason,
        'daily_limit': 10,
        'left_today': left,
        'resets_at': '2026-11-14T00:00:00.000Z',
        'cap_resets_at': reason == 'cap_reached' ? '2026-12-01T00:00:00.000Z' : null,
        'limits': {
          'question_max': 4000,
          'history_max': 6,
          'images_max': 3,
          'image_max_bytes': 2621440,
          if (setup) 'setup_lines_max': 80,
          if (setup) 'setup_line_max': 300,
        },
      };

  final answerBody = {
    'status': 'ok',
    'answer': '**Connection refused** means nothing listens on port 22.\n\n1. Turn SSH on in the NAS settings.\n2. Try Compatibility mode.',
    'sources': ['https://docs.zestssh.com/troubleshooting/connection-errors/'],
    'model': 'haiku',
    'escalated': false,
    'removed_secrets': <String>[],
    'left_today': 7,
    'daily_limit': 10,
    'preview': true,
    'feedback_token': 'tok-1',
  };

  /// What POST /feedback got, in the last [pump].
  late List<Map<String, dynamic>> feedbacks;
  late ProviderContainer container;

  /// The panel against a stand-in server; [asked] collects what POST /ask got.
  Future<List<Map<String, dynamic>>> pump(
    WidgetTester tester, {
    Map<String, dynamic>? status,
    http.Response Function(Map<String, dynamic> body)? onAsk,
    String? token = 'tok',
    bool screenshots = true,
    VoidCallback? onOpenTicket,
    Size size = const Size(420, 900),
    String? initialQuestion,
  }) async {
    final asked = <Map<String, dynamic>>[];
    feedbacks = [];
    final client = MockClient((r) async {
      if (r.url.path.endsWith('/assistant/status')) {
        return http.Response(jsonEncode(status ?? statusBody()), 200);
      }
      if (r.url.path.endsWith('/assistant/feedback')) {
        feedbacks.add(jsonDecode(r.body) as Map<String, dynamic>);
        return http.Response('', 204);
      }
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      asked.add(body);
      return onAsk?.call(body) ?? http.Response(jsonEncode(answerBody), 200);
    });
    final service = AssistantService(client: client, baseUrl: 'https://api.test/v1', bearer: () async => token);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        assistantServiceProvider.overrideWithValue(service),
      ],
      child: MaterialApp(
        theme: BuiltInThemes.getById('default_dark').toThemeData(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: AskAstryxScreen(
            embedded: true,
            captureScreenshot: screenshots ? ({required bool redacted}) async => redacted ? png : null : null,
            onOpenTicket: onOpenTicket ?? () {},
            onSearchGuides: () {},
            onContactSupport: () {},
            initialQuestion: initialQuestion,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    container = ProviderScope.containerOf(tester.element(find.byType(AskAstryxScreen)));
    return asked;
  }

  final box = find.byKey(const ValueKey('astryx-question'));

  Future<void> ask(WidgetTester tester, String question) async {
    await tester.enterText(box, question);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('astryx-ask')));
    await tester.pumpAndSettle();
  }

  testWidgets('a paid account sees how many are left, what Astryx does, the box, its chips and one privacy line',
      (tester) async {
    await pump(tester);
    expect(find.text(en.astryxLeftShort(8)), findsOneWidget);
    expect(find.bySemanticsLabel(en.astryxLeftToday(8, 10)), findsOneWidget);
    expect(find.text(en.astryxEmptyTitle), findsOneWidget);
    expect(find.text(en.astryxIntro), findsOneWidget);
    for (final q in [en.astryxSuggestConnect, en.astryxSuggestSync, en.astryxSuggestTmux]) {
      expect(find.text(q), findsOneWidget, reason: q);
    }
    expect(find.text(en.astryxPrivacyShort), findsOneWidget);
    expect(find.bySemanticsLabel(en.astryxPrivacy), findsOneWidget);
    expect(find.text(en.astryxChipScreenshot), findsOneWidget);
    expect(find.text(en.astryxChipSetup), findsOneWidget);
    expect(find.byKey(const ValueKey('astryx-ask')), findsOneWidget);
  });

  testWidgets("a question typed in Help's card is asked once, as the panel opens", (tester) async {
    final asked = await pump(tester, initialQuestion: '  sync stalls at 90%  ');
    expect(asked.single['question'], 'sync stalls at 90%');
    expect(find.byKey(const ValueKey('astryx-answer')), findsOneWidget);
    await tester.pumpAndSettle();
    expect(asked, hasLength(1));
  });

  testWidgets('one that cannot be asked here stays in the box, and nothing breaks', (tester) async {
    final asked = await pump(tester,
        initialQuestion: 'sync stalls', status: statusBody(available: false, reason: 'daily_limit', left: 0));
    expect(tester.takeException(), isNull);
    expect(asked, isEmpty);
    expect(find.text(en.astryxLimitTitle), findsOneWidget);
  });

  testWidgets('what is typed while an answer is on its way stays, and the bubble shows what went', (tester) async {
    final reply = Completer<http.Response>();
    final asked = <Map<String, dynamic>>[];
    feedbacks = [];
    final client = MockClient((r) async {
      if (r.url.path.endsWith('/assistant/status')) return http.Response(jsonEncode(statusBody()), 200);
      asked.add(jsonDecode(r.body) as Map<String, dynamic>);
      return reply.future;
    });
    await tester.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        assistantServiceProvider.overrideWithValue(
            AssistantService(client: client, baseUrl: 'https://api.test/v1', bearer: () async => 'tok')),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: AskAstryxScreen(embedded: true, onOpenTicket: () {})),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(box, 'first question');
    await tester.tap(find.byKey(const ValueKey('astryx-ask')));
    await tester.pump();
    await tester.enterText(box, 'the next one');
    await tester.pump();
    expect(find.text('first question'), findsOneWidget, reason: 'the bubble shows what went');
    reply.complete(http.Response(jsonEncode(answerBody), 200));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(box).controller!.text, 'the next one');
    expect(asked, hasLength(1));
  });

  testWidgets('a second Enter while the first is on its way sends nothing more', (tester) async {
    final asked = await pump(tester);
    await tester.tap(find.byKey(const ValueKey('astryx-share-setup-chip')));
    await tester.enterText(box, 'right click');
    await tester.tap(find.byKey(const ValueKey('astryx-ask')));
    await tester.tap(find.byKey(const ValueKey('astryx-ask')), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(asked, hasLength(1));
  });

  testWidgets('a suggestion is asked as it is', (tester) async {
    final asked = await pump(tester);
    await tester.tap(find.text(en.astryxSuggestTmux));
    await tester.pumpAndSettle();
    expect(asked.single['question'], en.astryxSuggestTmux);
    expect(find.byKey(const ValueKey('astryx-answer')), findsOneWidget);
  });

  testWidgets('what is sent is shown before it goes, redacted, and is exactly what goes', (tester) async {
    final asked = await pump(tester);
    await tester.enterText(box, 'sync fails, password=hunter22 on deploy@192.168.10.40');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('astryx-what-is-sent')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(ZestDialogShell), matching: find.text(en.astryxSentTitle)), findsOneWidget);
    expect(find.descendant(of: find.byType(ZestDialogShell), matching: find.textContaining('hunter22')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('astryx-sent-raw')));
    await tester.pumpAndSettle();
    final preview = tester.widget<SelectableText>(
        find.descendant(of: find.byKey(const ValueKey('astryx-payload')), matching: find.byType(SelectableText)));
    final shown = preview.data!;
    expect(shown, isNot(contains('hunter22')));
    expect(shown, isNot(contains('192.168.10.40')));
    expect(shown, contains('sync fails'));
    expect(shown, isNot(contains('"setup"')), reason: 'Share my setup is off until it is turned on');
    await tester.tap(find.byKey(const ValueKey('astryx-sent-close')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('astryx-ask')));
    await tester.pumpAndSettle();
    expect(asked.single['question'], isNot(contains('hunter22')));
    expect(shown, contains(asked.single['question'] as String));
    expect(asked.single.containsKey('setup'), isFalse);
    expect(asked.single['setup_can_share'], isTrue, reason: 'Astryx may ask for them');
  });

  testWidgets('the question field is masked in recording mode', (tester) async {
    await pump(tester);
    await tester.enterText(box, 'web-01 refuses me');
    container.read(recordingModeProvider.notifier).state = true;
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(box);
    expect((field.controller! as dynamic).masked as bool, isTrue);
    container.read(recordingModeProvider.notifier).state = false;
    await tester.pumpAndSettle();
  });

  testWidgets('a screenshot is the redacted capture, shown, and goes as base64', (tester) async {
    final asked = await pump(tester);
    await tester.tap(find.byKey(const ValueKey('astryx-attach')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('astryx-screenshot')), findsOneWidget);
    expect(find.text(en.feedbackAttachRedacted), findsOneWidget);
    await ask(tester, 'what does this error mean?');
    final images = asked.single['images'] as List;
    expect(base64Decode((images.single as Map)['data'] as String), png);
  });

  testWidgets('a phone takes no screenshot and says to type the error', (tester) async {
    await pump(tester, screenshots: false);
    expect(find.byKey(const ValueKey('astryx-attach')), findsNothing);
    expect(find.text(en.astryxPhoneNoScreenshot), findsOneWidget);
  });

  testWidgets('an answer shows who wrote it, its doc links, the new count, and the ticket handoff', (tester) async {
    await pump(tester);
    await ask(tester, 'backups to my NAS stopped, connection refused');
    expect(find.byKey(const ValueKey('astryx-answer')), findsOneWidget);
    expect(find.textContaining('Connection refused'), findsWidgets);
    expect(find.text(en.astryxAnsweredBy('Claude Haiku')), findsOneWidget);
    expect(find.text('Connection errors'), findsOneWidget);
    expect(find.text(en.astryxLeftShort(7)), findsOneWidget);
    expect(find.text(en.astryxDidItHelp), findsOneWidget);
    // No ticket card until the answer did not fix it.
    expect(find.byKey(const ValueKey('astryx-open-ticket')), findsNothing);
    // The same box takes the next question.
    expect(find.text(en.astryxFollowUpHint), findsOneWidget);
  });

  testWidgets('Yes is a count and a thank-you; No is a count and the ticket offer, once each', (tester) async {
    await pump(tester);
    await ask(tester, 'backups to my NAS stopped');
    await tester.tap(find.byKey(const ValueKey('astryx-fixed-yes')));
    await tester.pumpAndSettle();
    expect(find.text(en.astryxGladItHelped), findsOneWidget);
    expect(feedbacks, [
      {'helpful': true, 'token': 'tok-1'},
    ]);
    expect(find.byKey(const ValueKey('astryx-fixed-no')), findsNothing);
    await ask(tester, 'and the other NAS?');
    await tester.tap(find.byKey(const ValueKey('astryx-fixed-no')));
    await tester.pumpAndSettle();
    expect(feedbacks.last, {'helpful': false, 'token': 'tok-1'});
    expect(find.text(en.astryxNotFixedTitle), findsOneWidget);
    expect(find.byKey(const ValueKey('astryx-open-ticket')), findsOneWidget);
    // Answered: the buttons are gone, nothing more is sent.
    expect(tester.widget<TextButton>(find.byKey(const ValueKey('astryx-fixed-no'))).onPressed, isNull);
    expect(feedbacks, hasLength(2));
  });

  testWidgets('a follow-up sends the earlier turn with it', (tester) async {
    final asked = await pump(tester);
    await ask(tester, 'first question');
    await tester.enterText(box, 'and then?');
    await tester.tap(find.byKey(const ValueKey('astryx-ask')));
    await tester.pumpAndSettle();
    final history = asked.last['history'] as List;
    expect(history, hasLength(2));
    expect((history.first as Map)['content'], 'first question');
    expect((history.last as Map)['role'], 'assistant');
  });

  testWidgets('"Open a ticket with this" fills a private support ticket with the question and the answer', (tester) async {
    var opened = 0;
    await pump(tester, onOpenTicket: () => opened++);
    await ask(tester, 'backups to my NAS stopped');
    await tester.tap(find.byKey(const ValueKey('astryx-fixed-no')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('astryx-open-ticket')));
    await tester.pumpAndSettle();
    expect(opened, 1);
    // The support form opens filled in, and says so.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: MaterialApp(
        theme: BuiltInThemes.getById('default_dark').toThemeData(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: ContactSupportScreen(embedded: true, onDone: (_) {})),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text(en.astryxTicketFilledIn), findsOneWidget);
    final fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(fields[0].controller!.text, 'backups to my NAS stopped');
    final message = fields[1].controller!.text;
    expect(message, startsWith('backups to my NAS stopped'));
    expect(message, contains(en.astryxTicketAnswerHeading('Claude Haiku')));
    expect(message, contains('Connection refused'));
    expect(message, contains(en.astryxTicketTriedHeading));
  });

  group('the setup details', () {
    Map<String, dynamic> wants() => {
          'status': 'wants_setup',
          'answer': '',
          'setup_reason': 'Whether a right click pastes is a setting.',
          'left_today': 8,
          'daily_limit': 10,
        };

    testWidgets('Share my setup sends the Setup lines with this question, and the follow-ups', (tester) async {
      final asked = await pump(tester, onAsk: (b) => http.Response(jsonEncode(answerBody), 200));
      await tester.tap(find.byKey(const ValueKey('astryx-share-setup-chip')));
      await tester.pump();
      await ask(tester, 'right click does not paste');
      final setup = (asked.single['setup'] as List).cast<String>();
      expect(setup.first, startsWith('Device: computer'));
      expect(setup, contains(startsWith('Settings changed from their defaults')));
      expect(asked.single.containsKey('setup_can_share'), isFalse);
      expect(find.text(en.astryxSetupTag), findsOneWidget);
      // Shared once: on for the follow-up too (shown in the chip).
      await ask(tester, 'and middle click?');
      expect(asked.last['setup'], isA<List>());
      await tester.tap(find.byKey(const ValueKey('astryx-share-setup-chip')));
      await tester.pump();
      await ask(tester, 'thanks');
      expect(asked.last.containsKey('setup'), isFalse);
    });

    testWidgets('Astryx asks for them: nothing goes until Share and answer; the same question goes again with them',
        (tester) async {
      var n = 0;
      final asked = await pump(tester,
          onAsk: (_) => http.Response(
              jsonEncode(n++ == 0
                  ? wants()
                  : {
                      ...answerBody,
                      'answer': 'Right-click paste is off in your setup.',
                      'setup_used': [0, 99],
                      'settings': ['Keyboard and mouse > Right-click paste', 'Made up > Not a setting'],
                    }),
              200));
      await ask(tester, 'right click does not paste');
      expect(find.byKey(const ValueKey('astryx-wants-setup')), findsOneWidget);
      expect(find.text('Whether a right click pastes is a setting.'), findsOneWidget);
      expect(find.text(en.astryxWantsNever), findsOneWidget);
      expect(find.text(en.astryxWantsFree), findsOneWidget);
      expect(find.text(en.astryxLeftShort(8)), findsOneWidget, reason: 'asking for them is not counted');
      expect(asked, hasLength(1));
      await tester.tap(find.byKey(const ValueKey('astryx-share-setup')));
      await tester.pumpAndSettle();
      expect(asked, hasLength(2));
      expect(asked.last['question'], 'right click does not paste');
      expect((asked.last['setup'] as List).first, startsWith('Device: computer'));
      expect(asked.last['history'], isEmpty, reason: 'the request was not an answer');
      expect(find.byKey(const ValueKey('astryx-wants-setup')), findsNothing);
      // What it used, quoted; a button to the one setting Settings has.
      expect(find.byKey(const ValueKey('astryx-used-setup')), findsOneWidget);
      expect(find.text(en.astryxFromYourSetup.toUpperCase()), findsOneWidget);
      expect(find.text(en.astryxOpenSetting(en.settingsInlineRightClickPaste)), findsOneWidget);
      expect(find.textContaining('Not a setting'), findsNothing);
      await tester.tap(find.text(en.astryxOpenSetting(en.settingsInlineRightClickPaste)));
      await tester.pump();
      expect(container.read(settingsRowJumpProvider), 'Keyboard and mouse > Right-click paste');
      expect(container.read(settingsPopupOpenProvider), isTrue);
      // Yes goes back with the answer's own token (the server knows the rest).
      await tester.tap(find.byKey(const ValueKey('astryx-fixed-yes')));
      await tester.pumpAndSettle();
      expect(feedbacks.single, {'helpful': true, 'token': 'tok-1'});
    });

    testWidgets('Answer without them says so, and never asks again for that question', (tester) async {
      var n = 0;
      final asked = await pump(
          tester, onAsk: (_) => http.Response(jsonEncode(n++ == 0 ? wants() : answerBody), 200));
      await ask(tester, 'right click does not paste');
      await tester.tap(find.byKey(const ValueKey('astryx-without-setup')));
      await tester.pumpAndSettle();
      expect(asked.last['setup_declined'], isTrue);
      expect(asked.last.containsKey('setup'), isFalse);
      expect(asked.last.containsKey('setup_can_share'), isFalse);
      expect(find.byKey(const ValueKey('astryx-answer')), findsOneWidget);
    });

    testWidgets('See them first shows every line, and Share and answer there sends exactly those', (tester) async {
      var n = 0;
      final asked = await pump(
          tester, onAsk: (_) => http.Response(jsonEncode(n++ == 0 ? wants() : answerBody), 200));
      await ask(tester, 'right click does not paste');
      await tester.tap(find.byKey(const ValueKey('astryx-see-setup')));
      await tester.pumpAndSettle();
      final shown = tester
          .widget<SelectableText>(find.descendant(
              of: find.byKey(const ValueKey('astryx-sent-setup')), matching: find.byType(SelectableText)))
          .data!;
      expect(shown, startsWith('Device: computer'));
      expect(asked, hasLength(1), reason: 'looking sends nothing');
      await tester.tap(find.byKey(const ValueKey('astryx-sent-share')));
      await tester.pumpAndSettle();
      expect((asked.last['setup'] as List).join('\n'), shown);
    });

    testWidgets('the setup in the ticket after No', (tester) async {
      var n = 0;
      await pump(tester, onAsk: (_) => http.Response(jsonEncode(n++ == 0 ? wants() : answerBody), 200));
      await ask(tester, 'right click does not paste');
      await tester.tap(find.byKey(const ValueKey('astryx-share-setup')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('astryx-fixed-no')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('astryx-open-ticket')));
      await tester.pumpAndSettle();
      expect(feedbacks.single, {'helpful': false, 'token': 'tok-1'});
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(body: ContactSupportScreen(embedded: true, onDone: (_) {})),
        ),
      ));
      await tester.pumpAndSettle();
      final message = tester.widgetList<TextField>(find.byType(TextField)).toList()[1].controller!.text;
      expect(message, contains(en.astryxTicketSetupHeading));
      expect(message, contains('Device: computer'));
    });

    testWidgets('Share and answer sends the screenshot again with the question', (tester) async {
      var n = 0;
      final asked = await pump(
          tester, onAsk: (_) => http.Response(jsonEncode(n++ == 0 ? wants() : answerBody), 200));
      await tester.tap(find.byKey(const ValueKey('astryx-attach')));
      await tester.pumpAndSettle();
      await ask(tester, 'why is this red?');
      expect(asked.first['images'], hasLength(1));
      await tester.tap(find.byKey(const ValueKey('astryx-share-setup')));
      await tester.pumpAndSettle();
      expect(asked.last['images'], hasLength(1));
      expect(asked.last['setup'], isA<List>());
    });

    testWidgets('a Share that failed leaves sharing off, and the request\'s card back without Try again',
        (tester) async {
      var n = 0;
      final asked = await pump(tester,
          onAsk: (_) => n++ == 0
              ? http.Response(jsonEncode(wants()), 200)
              : http.Response(jsonEncode({'error': 'x', 'code': 'assistant-timeout'}), 504));
      await ask(tester, 'right click does not paste');
      await tester.tap(find.byKey(const ValueKey('astryx-share-setup')));
      await tester.pumpAndSettle();
      expect(find.text(en.astryxNotAnsweringTitle), findsOneWidget);
      expect(find.byKey(const ValueKey('astryx-wants-setup')), findsOneWidget);
      expect(find.text(en.astryxTryAgain), findsNothing);
      // Without them now: nothing of the setup goes, then or after.
      await tester.tap(find.byKey(const ValueKey('astryx-without-setup')));
      await tester.pumpAndSettle();
      expect(asked.last['setup_declined'], isTrue);
      expect(asked.last.containsKey('setup'), isFalse);
      await ask(tester, 'and then?');
      expect(asked.last.containsKey('setup'), isFalse);
    });

    testWidgets('a server from before them: no chip, and Astryx is not told it may ask', (tester) async {
      final asked = await pump(tester, status: statusBody(setup: false));
      expect(find.byKey(const ValueKey('astryx-share-setup-chip')), findsNothing);
      await ask(tester, 'right click does not paste');
      expect(asked.single.containsKey('setup_can_share'), isFalse);
      expect(asked.single.containsKey('setup'), isFalse);
    });
  });

  group('when it cannot answer', () {
    testWidgets('not signed in: sign in, nothing asked', (tester) async {
      final asked = await pump(tester, token: null);
      expect(find.text(en.astryxSignInTitle), findsOneWidget);
      expect(find.text(en.profileSignIn), findsOneWidget);
      expect(find.byKey(const ValueKey('astryx-ask')), findsNothing);
      expect(asked, isEmpty);
    });

    testWidgets('a free account: who it is for, no price, guides and support', (tester) async {
      await pump(tester, status: statusBody(available: false, reason: 'free'));
      expect(find.text(en.astryxPaidTitle), findsOneWidget);
      expect(find.text(en.guidesSearchHint), findsOneWidget);
      expect(find.text(en.helpContactSupport), findsOneWidget);
      expect(find.textContaining(r'$'), findsNothing);
      expect(find.byKey(const ValueKey('astryx-ask')), findsNothing);
    });

    testWidgets('today\'s questions used, the month\'s cap, switched off: each with its code', (tester) async {
      for (final (reason, title, code) in [
        ('daily_limit', en.astryxLimitTitle, 'ZS-1964'),
        ('cap_reached', en.astryxCapTitle, 'ZS-1965'),
        ('off', en.astryxOffTitle, 'ZS-1962'),
        ('plan_unknown', en.astryxPlanUnknownTitle, 'ZS-1967'),
      ]) {
        await pump(tester, status: statusBody(available: false, reason: reason, left: 0));
        expect(find.text(title), findsOneWidget, reason: reason);
        expect(find.textContaining(code), findsOneWidget, reason: reason);
        expect(find.byKey(const ValueKey('astryx-ask')), findsNothing, reason: reason);
      }
    });

    testWidgets('ZestSSH Cloud not responding: SSH unaffected, Try again, Copy details', (tester) async {
      await pump(tester, onAsk: (_) => http.Response('bad gateway', 503));
      await ask(tester, 'q');
      expect(find.text(en.astryxCloudTitle), findsOneWidget);
      expect(find.textContaining('ZS-110'), findsOneWidget);
      expect(find.text(en.astryxTryAgain), findsOneWidget);
      // The question stays in the box to ask again.
      expect(find.text('q'), findsOneWidget);
    });

    testWidgets('Astryx not answering: ZS-1966, Try again, or a ticket', (tester) async {
      await pump(tester,
          onAsk: (_) => http.Response(jsonEncode({'error': 'x', 'code': 'assistant-timeout'}), 504));
      await ask(tester, 'why does sync stall?');
      expect(find.text(en.astryxNotAnsweringTitle), findsOneWidget);
      expect(find.textContaining('ZS-1966'), findsOneWidget);
      expect(find.text(en.astryxOpenTicket), findsOneWidget);
    });

    testWidgets('the docs Astryx found when no model answered', (tester) async {
      await pump(tester,
          onAsk: (_) => http.Response(
              jsonEncode({
                'status': 'degraded',
                'answer': '',
                'docs': [
                  {'title': 'Compatibility mode', 'url': 'https://docs.zestssh.com/features/compatibility/', 'text': 'x'},
                ],
                'left_today': 8,
              }),
              200));
      await ask(tester, 'cannot connect');
      expect(find.text(en.astryxDocsInstead), findsNothing); // said with its code
      expect(find.textContaining(en.astryxDocsInstead), findsOneWidget);
      expect(find.text('Compatibility mode'), findsOneWidget);
      expect(find.text(en.astryxLeftShort(8)), findsOneWidget);
    });

    testWidgets('a removed secret and a secret in the screenshot are told plainly', (tester) async {
      await pump(tester,
          onAsk: (_) => http.Response(
              jsonEncode({
                ...answerBody,
                'removed_secrets': ['password'],
                'images': {'read': true, 'note': '', 'refused': <String>[], 'secrets': ['private key']},
              }),
              200));
      await ask(tester, 'help');
      expect(find.text(en.astryxRemovedSecrets('password')), findsOneWidget);
      expect(find.text(en.astryxImageSecrets('private key')), findsOneWidget);
    });

    testWidgets('the daily limit reached while asking stops the field', (tester) async {
      await pump(tester,
          onAsk: (_) => http.Response(jsonEncode({'error': 'x', 'code': 'assistant-daily-limit'}), 429));
      await ask(tester, 'q');
      expect(find.text(en.astryxLimitTitle), findsOneWidget);
      expect(find.text(en.astryxLeftShort(0)), findsOneWidget);
    });
  });

  group('accessibility', () {
    testWidgets('on a computer: names, 32 targets, contrast', (tester) async {
      await pump(tester);
      await expectA11y(tester, computer: true, where: 'Ask Astryx, before asking');
      await ask(tester, 'backups to my NAS stopped');
      await expectA11y(tester, computer: true, where: 'Ask Astryx, an answer');
    });

    testWidgets('on a phone: names, 48 targets, contrast', (tester) async {
      debugTouchLayout = true;
      try {
        await pump(tester, screenshots: false, size: const Size(390, 844));
        await expectA11y(tester, computer: false, where: 'Ask Astryx on a phone');
        await ask(tester, 'backups to my NAS stopped');
        await expectA11y(tester, computer: false, where: 'Ask Astryx on a phone, an answer');
      } finally {
        debugTouchLayout = null;
      }
    });

    testWidgets('the states read well too', (tester) async {
      await pump(tester, status: statusBody(available: false, reason: 'free'));
      await expectA11y(tester, computer: true, where: 'Ask Astryx, free account');
      await pump(tester, token: null);
      await expectA11y(tester, computer: true, where: 'Ask Astryx, signed out');
    });
  });
}
