import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/services/session_transcript_service.dart';
import 'package:zestssh/services/transcript_file.dart';
import 'package:zestssh/ui/screens/replay/session_replay_screen.dart';
import 'package:zestssh/ui/screens/settings/terminal_settings_screen.dart';
import 'package:zestssh/ui/screens/transcripts/transcript_viewer_screen.dart';
import 'package:zestssh/ui/screens/transcripts/transcripts_screen.dart';
import 'package:zestssh/ui/widgets/copy_details_button.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';

/// The transcripts saved on a device are listed by host and when, grouped
/// into this week and earlier, with how long and how big each is (3.0, and
/// the list's redesign). One that keeps its timing says Replay and a tap
/// plays it; one that is text says Text and a tap opens it to read. Delete is
/// in each row's menu (a phone's sheet, a computer's menu) with Replay, Open
/// as text and Share, and still asks. One made on another device is listed
/// by its file's name and says it does not open here, and why.
void main() {
  final de = lookupAppLocalizations(const Locale('de'));

  late Directory folder;
  late List<String> copied;

  setUp(() {
    debugTopSnackBarOnPhone = true;
    FlutterSecureStorage.setMockInitialValues({});
    folder = Directory.systemTemp.createTempSync('zest_transcripts_');
    copied = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
  });

  tearDown(() {
    debugTopSnackBarOnPhone = null;
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    if (folder.existsSync()) folder.deleteSync(recursive: true);
  });

  late GoRouter router;

  Future<ProviderContainer> pump(WidgetTester tester, {Widget? home}) async {
    tester.view.physicalSize = const Size(420, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      transcriptsFolderProvider.overrideWith((ref) async => folder),
    ]);
    addTearDown(container.dispose);
    router = GoRouter(routes: [
      GoRoute(path: '/', builder: (context, state) => home ?? const TranscriptsScreen()),
      GoRoute(path: Routes.transcripts, builder: (context, state) => const TranscriptsScreen()),
      GoRoute(
          path: Routes.transcriptView,
          builder: (context, state) => TranscriptViewerScreen(path: state.extra! as String)),
      GoRoute(path: Routes.replay, builder: (context, state) => SavedReplayScreen(path: state.extra! as String)),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        routerConfig: router,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('de'),
      ),
    ));
    return container;
  }

  /// Real work (files, the key in the system's storage) between frames.
  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 30; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
  }

  String under(String name) => '${folder.path}${Platform.pathSeparator}$name';

  String header(String host, DateTime started, String duration, {bool replay = false}) =>
      '${TranscriptFile.firstLine}\nConnection: $host\nAddress: deploy@192.168.10.21\nSession ID: s\n'
      'Started: ${started.toIso8601String()}\nDuration: $duration\n${replay ? '${TranscriptFile.replayHeader}\n' : ''}\n'
      'SECURITY WARNING\n${'=' * 72}\n\n';

  /// web-01's recording that can be played back (this week), db-primary's
  /// text (this week), log-store's text from a month ago, and one made on
  /// another device.
  Future<void> writeFour(WidgetTester tester) async {
    final now = DateTime.now();
    await tester.runAsync(() async {
      final web = StringBuffer(header('web-01', now, '0:00:05', replay: true));
      web.write('deploy@web-01:~\$ uptime\r\n 09:12:01 up 6 days\r\n');
      TranscriptFile.writeFrames(web, [
        (Duration.zero, 'deploy@web-01:~\$ '),
        (const Duration(seconds: 2), 'uptime\r\n'),
        (const Duration(seconds: 5), ' 09:12:01 up 6 days\r\n'),
      ]);
      await SessionTranscriptService.saveTextToPath(web.toString(), under('web-01_a.zesttx'), encrypt: true);
      await SessionTranscriptService.saveTextToPath(
          '${header('db-primary', now, '0:12:08')}line one\nline two', under('db-primary_b.txt'), encrypt: false);
      await SessionTranscriptService.saveTextToPath(
          '${header('log-store', now.subtract(const Duration(days: 30)), '0:01:02')}du -sh\n', under('log-store_c.zesttx'),
          encrypt: true);
      final random = Random(7);
      File(under('from-another-device.zesttx')).writeAsBytesSync([1, for (var i = 0; i < 80; i++) random.nextInt(256)]);
      File(under('from-another-device.zesttx')).setLastModifiedSync(now.subtract(const Duration(days: 40)));
      File(under('notes.md')).writeAsStringSync('not a transcript');
    });
  }

  testWidgets('grouped by week, named by host with when, how long and how big; Replay or Text; no bin on a row',
      (tester) async {
    await writeFour(tester);
    await pump(tester);
    await settle(tester);

    final thisWeek = tester.getTopLeft(find.text(de.transcriptsThisWeek.toUpperCase()));
    final earlier = tester.getTopLeft(find.text(de.transcriptsEarlier.toUpperCase()));
    double y(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(y('web-01'), greaterThan(thisWeek.dy));
    expect(y('db-primary'), greaterThan(thisWeek.dy));
    expect(y('web-01'), lessThan(earlier.dy));
    expect(y('db-primary'), lessThan(earlier.dy));
    expect(y('log-store'), greaterThan(earlier.dy));
    // One whose first lines do not open here: its file's name.
    expect(y('from-another-device.zesttx'), greaterThan(y('log-store')));
    expect(find.text('notes.md'), findsNothing);

    Finder inRow(String name, Finder f) => find.descendant(of: find.byKey(ValueKey('transcript-$name')), matching: f);
    expect(inRow('web-01_a.zesttx', find.text(de.transcriptsTagReplay)), findsOneWidget);
    expect(inRow('db-primary_b.txt', find.text(de.transcriptsTagText)), findsOneWidget);
    expect(inRow('db-primary_b.txt', find.textContaining(de.durationMinutes(12).replaceAll(' ', ' '))), findsOneWidget);
    expect(find.text(de.transcriptsFooter), findsOneWidget);
    expect(find.byIcon(LucideIcons.trash2), findsNothing, reason: 'Delete is in the menu');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });

  testWidgets('a tap replays one that can be played back, and opens a text one to read', (tester) async {
    await writeFour(tester);
    await pump(tester);
    await settle(tester);

    await tester.tap(find.text('web-01'));
    await settle(tester);
    expect(find.byType(SessionReplayScreen), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('replay-header')), matching: find.text('web-01')),
        findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('replay-time'))).data, '00:00 / 00:05');
    // Its one command, in the chapters' sheet (a narrow window).
    await tester.tap(find.byKey(const ValueKey('replay-chapters-open')));
    await settle(tester);
    expect(find.descendant(of: find.byKey(const ValueKey('replay-chapter-0')), matching: find.text('uptime')),
        findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('replay-chapter-0')));
    await settle(tester);
    router.pop();
    await settle(tester);

    await tester.tap(find.text('db-primary'));
    await settle(tester);
    expect(find.byType(TranscriptViewerScreen), findsOneWidget);
    expect(find.text('line one'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('transcript-copy-all')));
    await settle(tester);
    expect(copied.single, endsWith('line one\nline two'));
    router.pop();
    await settle(tester);

    // One made with another key: said, with the details to copy.
    await tester.tap(find.text('from-another-device.zesttx'));
    await settle(tester);
    expect(find.text(de.transcriptNotOpened), findsOneWidget);
    expect(find.text(de.transcriptNotOpenedHint), findsOneWidget);
    expect(find.byType(CopyDetailsButton), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });

  testWidgets("a phone: a row's menu is a sheet with Replay, Open as text, Share and Delete; Delete asks",
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await writeFour(tester);
    await pump(tester);
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('transcript-menu-web-01_a.zesttx')));
    await settle(tester);
    final sheet = find.byKey(const ValueKey('transcript-actions-sheet'));
    expect(sheet, findsOneWidget);
    for (final label in [de.transcriptsReplay, de.transcriptsOpenAsText, de.transcriptsShare, de.delete]) {
      expect(find.descendant(of: sheet, matching: find.text(label)), findsOneWidget, reason: label);
    }
    await tester.tap(find.byKey(const ValueKey('transcript-action-text')));
    await settle(tester);
    expect(find.byType(TranscriptViewerScreen), findsOneWidget);
    // The words alone, not the timing kept for Replay.
    expect(find.textContaining('[2000,'), findsNothing);
    router.pop();
    await settle(tester);

    // A text one has no Replay in its menu.
    await tester.tap(find.byKey(const ValueKey('transcript-menu-db-primary_b.txt')));
    await settle(tester);
    expect(find.byKey(const ValueKey('transcript-action-replay')), findsNothing);

    // Delete asks: Cancel keeps it, Delete deletes it.
    await tester.tap(find.byKey(const ValueKey('transcript-action-delete')));
    await settle(tester);
    final dialog = find.byType(ZestConfirmDialog);
    expect(find.descendant(of: dialog, matching: find.text(de.transcriptsDeleteTitle)), findsOneWidget);
    expect(find.descendant(of: dialog, matching: find.textContaining('db-primary, ')), findsOneWidget);
    await tester.tap(find.descendant(of: dialog, matching: find.text(de.cancel)));
    await settle(tester);
    expect(File(under('db-primary_b.txt')).existsSync(), isTrue);
    await tester.tap(find.byKey(const ValueKey('transcript-menu-db-primary_b.txt')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('transcript-action-delete')));
    await settle(tester);
    await tester.tap(find.descendant(of: find.byType(ZestConfirmDialog), matching: find.text(de.delete)));
    await settle(tester);
    expect(File(under('db-primary_b.txt')).existsSync(), isFalse);
    expect(find.text('db-primary'), findsNothing);
    expect(find.text('web-01'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets("a computer: a row's menu is a menu, and the search finds a host", (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await writeFour(tester);
    await pump(tester);
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('transcript-menu-web-01_a.zesttx')));
    await settle(tester);
    expect(find.byKey(const ValueKey('transcript-actions-sheet')), findsNothing);
    expect(find.byKey(const ValueKey('transcript-action-replay')), findsOneWidget);
    expect(find.byKey(const ValueKey('transcript-action-delete')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('transcript-action-replay')));
    await settle(tester);
    expect(find.byType(SessionReplayScreen), findsOneWidget);
    router.pop();
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('transcripts-search')));
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'LOG');
    await settle(tester);
    expect(find.text('log-store'), findsOneWidget);
    expect(find.text('web-01'), findsNothing);
    await tester.enterText(find.byType(TextField), 'nothing like it');
    await settle(tester);
    expect(find.text(de.transcriptsNoMatch), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('an empty folder says where transcripts come from', (tester) async {
    await pump(tester);
    await settle(tester);
    expect(find.text(de.transcriptsEmpty), findsOneWidget);
  });

  testWidgets("a phone's terminal settings open the saved transcripts", (tester) async {
    await pump(tester, home: const TerminalSettingsScreen());
    await settle(tester);
    final row = find.byKey(const ValueKey('settings-saved-transcripts'));
    await tester.scrollUntilVisible(row, 300, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await settle(tester);
    expect(find.byType(TranscriptsScreen), findsOneWidget);
    expect(find.text(de.transcriptsEmpty), findsOneWidget);
  });
}
