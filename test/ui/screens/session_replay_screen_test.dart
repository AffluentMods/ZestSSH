import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart' show RecordingEntry;
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/ui/screens/replay/session_replay_screen.dart';
import 'package:zestssh/utils/redactor.dart';

/// A replay says what it is at once (host, address, when, how long, how
/// big), lists the commands typed in it as chapters (a click jumps there, a
/// failed one is marked), steps a command back and forward, plays at the
/// speed picked, skips long pauses when asked, finds text and jumps to it,
/// and copies the whole recording as text. A phone has the header in two
/// lines, the chapters in a sheet and the speeds beside Play.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  const g = '\x1b[32m', r = '\x1b[31m', o = '\x1b[0m';
  const prompt = '${g}deploy@web-01$o:~\$ ';
  RecordingEntry at(int seconds, String data) => RecordingEntry(timestamp: Duration(seconds: seconds), data: data);
  final entries = [
    at(0, 'Welcome to Ubuntu 24.04.3 LTS\r\n\r\n'),
    at(2, prompt),
    at(4, 'docker compose ps\r\n'),
    at(5, 'NAME      IMAGE              STATUS\r\napi-1     shop/api:3.4.1     Up 6 days\r\n'),
    at(9, prompt),
    at(72, 'docker compose logs --tail 3 api\r\n'),
    at(73, 'api-1  | listening on :8080\r\napi-1  | ${r}ERROR: upstream redis refused connection$o\r\n'),
    at(74, prompt),
    at(160, 'redis-cli ping\r\n'),
    at(161, 'PONG\r\n'),
    at(162, prompt),
    at(185, 'sudo systemctl restart redis\r\n'),
    at(188, prompt),
    at(260, 'docker compose restart api\r\n'),
    at(262, ' Container api-1  Started\r\n'),
    at(271, prompt),
  ];
  final data = SessionReplayData(
    sessionId: 's0',
    connectionLabel: 'web-01',
    address: 'deploy@192.168.10.21',
    startedAt: DateTime(2026, 11, 20, 14, 2),
    sizeBytes: 38 * 1024,
    entries: entries,
  );

  late List<String> copied;

  setUp(() {
    copied = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<void> pump(WidgetTester tester, {Size size = const Size(1440, 900), bool recordingMode = false}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        recordingModeProvider.overrideWith((ref) => recordingMode),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: SessionReplayScreen(data: data),
      ),
    ));
    await tester.pump();
  }

  String time(WidgetTester tester) => tester.widget<Text>(find.byKey(const ValueKey('replay-time'))).data!;
  Future<void> takeDown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    // A notice's own timer.
    await tester.pump(const Duration(seconds: 10));
  }

  testWidgets('the header says host, address, when, how long and how big; the commands are chapters, a failed one marked',
      (tester) async {
    await pump(tester);
    expect(find.text('web-01'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('replay-address')), matching: find.text('deploy@192.168.10.21')),
        findsOneWidget);
    final facts = tester.widget<Text>(find.byKey(const ValueKey('replay-facts'))).data!;
    expect(facts, startsWith(en.replayRecordedAt('')));
    expect(facts, contains('14:02'));
    expect(facts, contains(en.durationMinutesSeconds(4, 31)));
    expect(facts, contains('38.0 KB'));
    expect(find.text(en.replayCopyText), findsOneWidget);
    expect(find.text(en.replaySaveFile), findsOneWidget);
    expect(find.text(en.replayFindHint), findsOneWidget);

    for (final (i, command) in [
      'docker compose ps',
      'docker compose logs --tail 3 api',
      'redis-cli ping',
      'sudo systemctl restart redis',
      'docker compose restart api',
    ].indexed) {
      final row = find.byKey(ValueKey('replay-chapter-$i'));
      expect(find.descendant(of: row, matching: find.text(command)), findsOneWidget);
      expect(find.descendant(of: row, matching: find.byKey(const ValueKey('replay-chapter-failed'))),
          i == 1 ? findsOneWidget : findsNothing,
          reason: 'only the logs printed an error');
    }
    expect(find.text('api-1  | ERROR: upstream redis refused connection'), findsOneWidget);
    // Speeds as chips, and Skip pauses.
    for (final s in ['0.5x', '1x', '2x', '4x', en.replaySkipPauses]) {
      expect(find.text(s), findsOneWidget);
    }
    await takeDown(tester);
  });

  testWidgets('a click on a chapter jumps there; back and forward go a command at a time', (tester) async {
    await pump(tester);
    expect(time(tester), '00:00 / 04:31');
    await tester.tap(find.byKey(const ValueKey('replay-chapter-2')));
    await tester.pump();
    expect(time(tester), '02:40 / 04:31');
    await tester.tap(find.byKey(const ValueKey('replay-next-command')));
    await tester.pump();
    expect(time(tester), '03:05 / 04:31');
    // At a command's start, back goes to the one before.
    await tester.tap(find.byKey(const ValueKey('replay-previous-command')));
    await tester.pump();
    expect(time(tester), '02:40 / 04:31');
    // The last command: nothing after it to go to.
    await tester.tap(find.byKey(const ValueKey('replay-chapter-4')));
    await tester.pump();
    expect(tester.widget<IconButton>(
            find.descendant(of: find.byKey(const ValueKey('replay-next-command')), matching: find.byType(IconButton)))
        .onPressed, isNull);
    // A tap on the timeline goes to that place.
    final bar = tester.getRect(find.byKey(const ValueKey('replay-timeline')));
    await tester.tapAt(Offset(bar.left + bar.width * 0.5, bar.center.dy));
    await tester.pump();
    expect(time(tester), anyOf('02:15 / 04:31', '02:16 / 04:31'));
    await takeDown(tester);
  });

  testWidgets('play goes at the speed picked; Skip pauses plays a long idle stretch in a moment', (tester) async {
    await pump(tester);
    Future<void> run(int tenths) async {
      for (var i = 0; i < tenths; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await tester.tap(find.byTooltip(en.replayPlay));
    // The first frame starts the clock; each after it moves it a tenth.
    await run(32);
    expect(time(tester), '00:03 / 04:31');
    await tester.tap(find.text('4x'));
    await run(10);
    expect(time(tester), '00:07 / 04:31');
    await tester.tap(find.byTooltip(en.replayPause));
    await run(10);
    expect(time(tester), '00:07 / 04:31', reason: 'paused');

    // From 00:09 the next output is at 01:12: with Skip pauses that wait
    // takes a second, at 1x.
    await tester.tap(find.byKey(const ValueKey('replay-previous-command')));
    await tester.tap(find.text('1x'));
    await tester.tap(find.text(en.replaySkipPauses));
    await tester.tap(find.byTooltip(en.replayPlay));
    await run(40);
    final minutes = int.parse(time(tester).substring(0, 2));
    expect(minutes, greaterThanOrEqualTo(1), reason: time(tester));

    // To the end, which stops it.
    await tester.tap(find.text('4x'));
    await run(200);
    expect(time(tester), '04:31 / 04:31');
    expect(find.byTooltip(en.replayPlay), findsOneWidget);
    await takeDown(tester);
  });

  testWidgets('find: how many, and the arrows go from match to match', (tester) async {
    await pump(tester);
    await tester.enterText(find.byType(TextField), 'redis');
    await tester.pump();
    final count = find.byKey(const ValueKey('replay-find-count'));
    expect(tester.widget<Text>(count).data, en.replayFindCount(1, 3));
    expect(time(tester), '01:13 / 04:31', reason: 'the error line of the logs');
    await tester.tap(find.byKey(const ValueKey('replay-find-next')));
    await tester.pump();
    expect(tester.widget<Text>(count).data, en.replayFindCount(2, 3));
    expect(time(tester), '02:40 / 04:31');
    await tester.tap(find.byKey(const ValueKey('replay-find-previous')));
    await tester.tap(find.byKey(const ValueKey('replay-find-previous')));
    await tester.pump();
    expect(tester.widget<Text>(count).data, en.replayFindCount(3, 3), reason: 'it goes round');
    await tester.enterText(find.byType(TextField), 'nowhere');
    await tester.pump();
    expect(tester.widget<Text>(count).data, en.terminalSearchNoResults);
    await takeDown(tester);
  });

  testWidgets('Copy text copies the whole recording as the terminal showed it', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('replay-copy-text')));
    await tester.pump();
    expect(copied, hasLength(1));
    expect(copied.single, startsWith('Welcome to Ubuntu 24.04.3 LTS'));
    expect(copied.single, contains('deploy@web-01:~\$ docker compose restart api'));
    expect(copied.single, contains('Container api-1  Started'));
    expect(copied.single, isNot(contains('\x1b')), reason: 'no escape codes, only what was shown');
    await takeDown(tester);
  });

  testWidgets('a phone: the header in two lines, the chapters in a sheet, the speeds beside Play', (tester) async {
    await pump(tester, size: const Size(390, 844));
    expect(find.byKey(const ValueKey('replay-chapters')), findsNothing, reason: 'no column for them');
    final host = tester.getRect(find.byKey(const ValueKey('replay-host')));
    final facts = tester.getRect(find.byKey(const ValueKey('replay-facts')));
    expect(facts.top, greaterThan(host.bottom - 1), reason: 'the facts under the host');
    final play = tester.getCenter(find.byKey(const ValueKey('replay-play')));
    expect((tester.getCenter(find.text('2x')).dy - play.dy).abs(), lessThan(4), reason: 'one row');

    await tester.tap(find.byKey(const ValueKey('replay-chapters-open')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('replay-chapters')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('replay-chapter-3')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('replay-chapters')), findsNothing);
    expect(time(tester), '03:05 / 04:31');

    // Find opens under the header.
    await tester.tap(find.byKey(const ValueKey('replay-find-open')));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'PONG');
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(const ValueKey('replay-find-count'))).data, en.replayFindCount(1, 1));
    await takeDown(tester);
  });

  testWidgets('recording mode masks the host and the address', (tester) async {
    Redactor.instance.enabled = true;
    addTearDown(() => Redactor.instance.enabled = false);
    await pump(tester, recordingMode: true);
    expect(find.text('web-01'), findsNothing);
    expect(find.textContaining('192.168.10.21'), findsNothing);
    await takeDown(tester);
  });
}
