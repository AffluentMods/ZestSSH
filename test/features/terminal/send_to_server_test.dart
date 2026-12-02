// Send a file or photo to the server (4.3): a photo or a file goes up over
// the session's SFTP into a private folder, and its path there is typed, for
// a program such as Claude Code that reads a file by its path (a report from
// an iPad: "allow copy and paste in Claude from photo albums or attached
// files"). The upload against a real OpenSSH server (the second one
// tool/test_sshd.sh starts, 127.0.0.1:2297, with SFTP; skipped where it is
// not running), with a home folder of the test's own under /tmp.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/features/terminal/send_to_server.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/services/sftp_service.dart';
import 'package:zestssh/ui/widgets/terminal_touch_menu.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart' show debugTopSnackBarOnPhone;

void main() {
  group('names of sent files', () {
    test('a name keeps its letters, digits, dots, dashes and underscores; the rest is a dash', () {
      expect(sentFileName('IMG_0042.HEIC'), 'IMG_0042.HEIC');
      expect(sentFileName('Screen Shot 2026-11-23 at 3.55.01 PM.png'), 'Screen-Shot-2026-11-23-at-3.55.01-PM.png');
      expect(sentFileName("it's; rm -rf ~.txt"), 'it-s-rm--rf-.txt');
      expect(sentFileName(r'C:\Users\someone\photo.jpg'), 'photo.jpg', reason: 'the name only, never a folder');
      expect(sentFileName('/etc/passwd'), 'passwd');
    });

    test('never hidden, never empty, never too long, its extension kept', () {
      expect(sentFileName('.bashrc'), 'bashrc');
      expect(sentFileName('...'), 'file');
      expect(sentFileName('日本語'), 'file');
      final long = sentFileName('${'a' * 200}.png');
      expect(long.length, 80);
      expect(long, endsWith('.png'));
    });

    test('the time a file was sent leads its name', () {
      expect(sentStamp(DateTime(2026, 11, 23, 15, 5, 1)), '20261123-150501');
    });
  });

  group('the touch menu', () {
    Future<void> menu(WidgetTester tester, {String? sendTo}) async {
      final terminal = Terminal();
      final controller = TerminalController();
      late BuildContext at;
      late WidgetRef widgetRef;
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Consumer(builder: (context, ref, _) {
            at = context;
            widgetRef = ref;
            return const SizedBox.expand();
          }),
        ),
      ));
      showTerminalTouchMenu(at, widgetRef, const Offset(100, 100), terminal, controller, sendTo: sendTo);
      await tester.pumpAndSettle();
    }

    testWidgets('offers Send a file or photo where its session is known, and not where it is not', (tester) async {
      await menu(tester, sendTo: 'session-1');
      expect(find.byKey(const ValueKey('pane-touch-send-file')), findsOneWidget);
      expect(find.text('Send a file or photo…'), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      await menu(tester);
      expect(find.byKey(const ValueKey('pane-touch-send-file')), findsNothing);
    });

    testWidgets("a phone or a tablet asks for a photo or a file, and opens that picker; a computer's goes straight "
        'to its files; choosing nothing types nothing', (tester) async {
      final asked = <FileType>[];
      debugPickFiles = (type) async {
        asked.add(type);
        return null;
      };
      addTearDown(() => debugPickFiles = null);
      await menu(tester, sendTo: 'session-1');
      await tester.tap(find.byKey(const ValueKey('pane-touch-send-file')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('send-file-sheet')), findsOneWidget);
      expect(find.text('Send to the server'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('send-file-image')));
      await tester.pumpAndSettle();
      expect(asked, [FileType.image], reason: "the photo library");

      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await menu(tester, sendTo: 'session-1');
      await tester.tap(find.byKey(const ValueKey('pane-touch-send-file')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('send-file-sheet')), findsNothing);
      expect(asked, [FileType.image, FileType.any]);
      debugDefaultTargetPlatformOverride = null;
    });
  });

  // Files sent from a terminal window of its own are sent by the main
  // window, and what there is to say of them is the window's to show.
  group('said to who asked', () {
    Future<(BuildContext, WidgetRef)> scope(WidgetTester tester) async {
      late BuildContext at;
      late WidgetRef widgetRef;
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: Consumer(builder: (context, ref, _) {
              at = context;
              widgetRef = ref;
              return const SizedBox.expand();
            }),
          ),
        ),
      ));
      return (at, widgetRef);
    }

    testWidgets('a session that takes no files says so to the one given, and shows no notice here; with nobody '
        'given, the notice is here', (tester) async {
      debugTopSnackBarOnPhone = true;
      addTearDown(() => debugTopSnackBarOnPhone = null);
      final l10n = lookupAppLocalizations(const Locale('en'));
      final (at, ref) = await scope(tester);
      final terminal = Terminal();
      final typed = <String>[];
      terminal.onOutput = typed.add;
      final file = [FileToSend.bytes('notes.txt', Uint8List.fromList([104, 105]))];
      final said = <String>[];
      await tester.runAsync(
          () => sendFilesToTerminal(at, ref, sessionId: 'no-such', terminal: terminal, files: file, say: said.add));
      await tester.pump();
      expect(said, [l10n.sendFileNoSftp]);
      expect(find.text(l10n.sendFileNoSftp), findsNothing, reason: 'not in this window too');
      expect(typed, isEmpty);

      await tester.runAsync(() => sendFilesToTerminal(at, ref, sessionId: 'no-such', terminal: terminal, files: file));
      await tester.pump();
      expect(find.text(l10n.sendFileNoSftp), findsOneWidget);
      expect(said, hasLength(1));
      await tester.pump(const Duration(seconds: 20));
    });
  });

  group('into the sent folder of a real server', () {
    final env = Platform.environment;
    final host = env['ZESTSSH_TEST_SSHD_HOST'] ?? '127.0.0.1';
    final port = int.tryParse(env['ZESTSSH_TEST_REKEY_SSHD_PORT'] ?? '') ?? 2297;
    final user = env['ZESTSSH_TEST_SSHD_USER'] ?? env['USERNAME'] ?? env['USER'] ?? '';
    final dir = env['ZESTSSH_TEST_SSHD_DIR'] ?? '//wsl.localhost/Ubuntu/home/$user/zestssh-sshd-test';
    String? unavailable;

    Future<SSHClient> connect() async {
      final key = SSHKeyPair.fromPem(File('$dir/client_ed25519').readAsStringSync()).single;
      final client = SSHClient(await SSHSocket.connect(host, port), username: user, identities: [key]);
      await client.authenticated;
      return client;
    }

    Future<String> run(SSHClient client, String command) async =>
        utf8.decode(await client.run(command).timeout(const Duration(seconds: 15))).trim();

    setUpAll(() async {
      try {
        if (!File('$dir/client_ed25519').existsSync()) {
          unavailable = 'the test key is not there';
          return;
        }
        final client = await connect();
        try {
          (await client.sftp()).close();
        } finally {
          client.close();
        }
      } catch (_) {
        unavailable = 'no test sshd with SFTP at $host:$port';
      }
    });

    test('a photo and a file go into ~/.cache/zestssh/sent, only the account may open or read them, and what '
        'was sent a week before goes', () async {
      if (unavailable != null) return markTestSkipped(unavailable!);
      final client = await connect();
      final home = '/tmp/zest-sent-test-$pid';
      addTearDown(() async {
        await run(client, "rm -rf '$home'");
        client.close();
      });
      await run(client, "mkdir -p '$home'");
      final sftp = SftpService(client);
      await sftp.open();
      addTearDown(sftp.close);

      final photo = Uint8List.fromList(List.generate(4096, (i) => i * 7 % 256));
      final local = File('${(await Directory.systemTemp.createTemp('zest-sent')).path}/notes for claude.txt')
        ..writeAsStringSync('the log is in /var/log/app\n');
      addTearDown(() => local.parent.delete(recursive: true));
      final at = DateTime(2026, 11, 23, 15, 55, 1);
      final paths = await putInSentFolder(
        sftp,
        [FileToSend.bytes('IMG 0042.png', photo), FileToSend.path('notes for claude.txt', local.path)],
        now: at,
        home: home,
      );
      expect(paths, [
        '$home/.cache/zestssh/sent/20261123-155501-IMG-0042.png',
        '$home/.cache/zestssh/sent/20261123-155501-notes-for-claude.txt',
      ]);
      expect(await run(client, "stat -c '%a' '$home/.cache/zestssh' '$home/.cache/zestssh/sent' ${paths.map((p) => "'$p'").join(' ')}"),
          '700\n700\n600\n600');
      expect(await run(client, "sha256sum < '${paths[0]}' | cut -c1-64"),
          await run(client, "printf '' | true; echo ${_sha256(photo)}"));
      expect(await run(client, "cat '${paths[1]}'"), 'the log is in /var/log/app');

      // The same name twice in one send: one of them numbered.
      final twice = await putInSentFolder(sftp, [FileToSend.bytes('a.png', photo), FileToSend.bytes('a.png', photo)],
          now: at, home: home);
      expect(twice.last, '$home/.cache/zestssh/sent/20261123-155501-2-a.png');

      // A week and a day on: sending removes what is older than a week, never what it just sent.
      final later = await putInSentFolder(sftp, [FileToSend.bytes('new.png', photo)],
          now: DateTime.now().add(const Duration(days: 8)), home: home);
      for (var i = 0; i < 50; i++) {
        if ((await run(client, "ls '$home/.cache/zestssh/sent'")).split('\n').length == 1) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(await run(client, "ls '$home/.cache/zestssh/sent'"), later.single.split('/').last);
    });
  });
}

String _sha256(Uint8List bytes) {
  // Through the host's own sha256sum, so no hash package is needed here.
  final f = File('${Directory.systemTemp.path}/zest-sent-sha-$pid')..writeAsBytesSync(bytes);
  try {
    final r = Process.runSync('certutil', ['-hashfile', f.path, 'SHA256']);
    return (r.stdout as String).split('\n')[1].replaceAll(' ', '').trim().toLowerCase();
  } finally {
    f.deleteSync();
  }
}
