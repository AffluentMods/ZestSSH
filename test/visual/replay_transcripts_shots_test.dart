import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart' show RecordingEntry;
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/services/session_transcript_service.dart';
import 'package:zestssh/services/transcript_file.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/replay/session_replay_screen.dart';
import 'package:zestssh/ui/screens/transcripts/transcripts_screen.dart';

import 'shots_util.dart';

/// Pictures of a session's replay (a computer's and a phone's, with the
/// commands as chapters) and of the saved transcripts on a phone (grouped by
/// week, a row's menu open), with the real fonts, in the dark theme, and
/// only made-up hosts and output:
///
///   flutter test --dart-define=ZEST_SHOTS=true test/visual/replay_transcripts_shots_test.dart
///
/// Pictures land in build/shots/: a computer's at 1440 by 900, a phone's
/// (phone-*) at twice the size of a 390 by 844 screen.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const themeId = 'default_dark';

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<GlobalKey> pumpScreen(WidgetTester tester, Widget home,
      {bool phone = false, Map<String, String> secrets = const {}, List<Override> extra = const []}) async {
    realShadows();
    await tester.runAsync(loadShotFonts);
    // The terminal asks for the system's monospace font, which a test has
    // none of: the app's own stands in for it.
    await tester.runAsync(() async {
      final loader = FontLoader('monospace')
        ..addFont(Future.value(ByteData.view(File('assets/fonts/JetBrainsMono-Regular.ttf').readAsBytesSync().buffer)));
      await loader.load();
    });
    debugDefaultTargetPlatformOverride = phone ? TargetPlatform.android : TargetPlatform.windows;
    FlutterSecureStorage.setMockInitialValues(secrets);
    SharedPreferences.setMockInitialValues({'app_theme_id': themeId});
    final preferences = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    tester.view.physicalSize = phone ? const Size(390, 844) : const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final theme = BuiltInThemes.getById(themeId);
    AppColors.applyTheme(theme.colorScheme);
    final key = GlobalKey();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      recordingModeProvider.overrideWith((ref) => false),
      ...extra,
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme.toThemeData(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: home,
        ),
      ),
    ));
    await settle(tester);
    return key;
  }

  Future<void> finish(WidgetTester tester) async {
    plainShadows();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
    debugDefaultTargetPlatformOverride = null;
  }

  // web-01's session: four and a half minutes, five commands, one of which
  // printed an error.
  const g = '\x1b[32m', b = '\x1b[34m', r = '\x1b[31m', o = '\x1b[0m';
  const prompt = '${g}deploy@web-01$o:$b~$o\$ ';
  RecordingEntry at(int seconds, String data) => RecordingEntry(timestamp: Duration(seconds: seconds), data: data);
  final entries = [
    at(0, 'Welcome to Ubuntu 24.04.3 LTS (GNU/Linux 6.8.0-124-generic x86_64)\r\n\r\n'),
    at(2, prompt),
    at(4, 'docker compose ps\r\n'),
    at(5, 'NAME      IMAGE              STATUS\r\napi-1     shop/api:3.4.1     Up 6 days\r\nweb-1     nginx:1.27-alpine  Up 6 days\r\n'),
    at(9, prompt),
    at(72, 'docker compose logs --tail 3 api\r\n'),
    at(73, 'api-1  | listening on :8080\r\napi-1  | ${r}ERROR: upstream redis refused connection$o\r\napi-1  | retrying in 2s\r\n'),
    at(74, prompt),
    at(160, 'redis-cli ping\r\n'),
    at(161, 'PONG\r\n'),
    at(162, prompt),
    at(185, 'sudo systemctl restart redis\r\n'),
    at(188, prompt),
    at(260, 'docker compose restart api\r\n'),
    at(262, ' Container api-1  Restarting\r\n Container api-1  Started\r\n'),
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

  testWidgets('a replay on a computer and on a phone, part way, with its chapters', (tester) async {
    for (final phone in [false, true]) {
      final key = await pumpScreen(tester, SessionReplayScreen(data: data), phone: phone);
      // To 01:13, just after the logs that printed the error.
      final bar = tester.getRect(find.byKey(const ValueKey('replay-timeline')));
      await tester.tapAt(Offset(bar.left + bar.width * (73.5 / 271), bar.center.dy));
      await settle(tester);
      await saveShot(tester, key, phone ? 'meh-replay-phone' : 'meh-replay-computer', pixelRatio: phone ? 2 : 1);
      if (phone) {
        await tester.tap(find.byKey(const ValueKey('replay-chapters-open')));
        await settle(tester);
        await saveShot(tester, key, 'meh-replay-phone-chapters', pixelRatio: 2);
        await tester.tapAt(const Offset(195, 60));
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('replay-find-open')));
        await settle(tester);
        await tester.enterText(find.byType(TextField), 'redis');
        await settle(tester);
        await saveShot(tester, key, 'meh-replay-phone-find', pixelRatio: 2);
      } else {
        await tester.enterText(find.byType(TextField), 'redis');
        await settle(tester);
        await saveShot(tester, key, 'meh-replay-computer-find');
      }
      await finish(tester);
    }
  }, skip: !shotsEnabled);

  testWidgets('the saved transcripts on a phone, a row\'s menu open, and on a computer', (tester) async {
    final folder = await tester.runAsync(() => Directory.systemTemp.createTemp('zest-shots-transcripts'));
    addTearDown(() => tester.runAsync(() => folder!.delete(recursive: true)));
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 9, 12);
    final yesterday = DateTime(now.year, now.month, now.day - 1, 23, 5);
    final earlier = DateTime(now.year, now.month, now.day - 13, 17, 40);
    String header(String host, String address, DateTime started, String duration, {bool replay = false}) =>
        '${TranscriptFile.firstLine}\nConnection: $host\nAddress: $address\nSession ID: s\n'
        'Started: ${started.toIso8601String()}\nDuration: $duration\n${replay ? '${TranscriptFile.replayHeader}\n' : ''}\n'
        'SECURITY WARNING: ...\n${'=' * 72}\n\n';
    final sep = Platform.pathSeparator;
    String? key;
    await tester.runAsync(() async {
      FlutterSecureStorage.setMockInitialValues({});
      final web = StringBuffer(header('web-01', 'deploy@192.168.10.21', today, '0:04:31', replay: true));
      for (final e in entries) {
        web.write(e.data);
      }
      TranscriptFile.writeFrames(web, [for (final e in entries) (e.timestamp, e.data)]);
      final files = [
        ('web-01_${today.toIso8601String().replaceAll(':', '-').split('.').first}.zesttx', web.toString(), true, today),
        ('db-primary_x.zesttx', '${header('db-primary', 'deploy@192.168.10.31', yesterday, '0:12:08')}deploy@db-primary:~\$ pg_dump shop > backups/shop.dump\n', true, yesterday),
        ('log-store_x.txt', '${header('log-store', 'deploy@192.168.10.24', earlier, '0:01:02')}deploy@log-store:~\$ du -sh /var/log/*\n', false, earlier),
      ];
      for (final (name, text, encrypt, started) in files) {
        final path = '${folder!.path}$sep$name';
        await SessionTranscriptService.saveTextToPath(text, path, encrypt: encrypt);
        await File(path).setLastModified(started.add(const Duration(minutes: 5)));
      }
      key = await const FlutterSecureStorage().read(key: 'zestssh_transcript_encryption_key');
    });
    final overrides = [transcriptsFolderProvider.overrideWith((ref) async => folder!)];
    // The list reads each file's first lines, one step of real work at a
    // time between frames.
    Future<void> listed() async {
      for (var i = 0; i < 200 && find.byKey(const ValueKey('transcripts-list')).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
      await settle(tester);
    }

    var shotKey = await pumpScreen(tester, const TranscriptsScreen(),
        phone: true, secrets: {'zestssh_transcript_encryption_key': key!}, extra: overrides);
    await listed();
    await saveShot(tester, shotKey, 'meh-transcripts-phone', pixelRatio: 2);
    await tester.tap(find.byKey(ValueKey('transcript-menu-${'web-01_${today.toIso8601String().replaceAll(':', '-').split('.').first}.zesttx'}')));
    await settle(tester);
    await saveShot(tester, shotKey, 'meh-transcripts-phone-menu', pixelRatio: 2);
    await finish(tester);

    shotKey = await pumpScreen(tester, const TranscriptsScreen(),
        secrets: {'zestssh_transcript_encryption_key': key!}, extra: overrides);
    await listed();
    await saveShot(tester, shotKey, 'meh-transcripts-computer');
    await finish(tester);
  }, skip: !shotsEnabled);
}
