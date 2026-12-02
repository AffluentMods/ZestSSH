import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/sftp_service.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/ui/screens/sftp/sftp_dual_pane_screen.dart';
import 'package:zestssh/ui/screens/sftp/widgets/sftp_locations_rail.dart';
import 'package:zestssh/ui/widgets/split_pane.dart';

import '../../helpers/played_sftp_host.dart';

/// A phone's SFTP is the two panes (5.0), as an FTPS host's files already were on a phone: the phone's own
/// one-pane browser had no local pane, permissions, search, preview, sync, bookmarks or archives (platform
/// parity audit, November 2026). At a phone's width the panes are one above the other and the rail is
/// folded at first; the host's pane uploads by the system's picker, with Photos on an iPhone or iPad. A
/// computer is as it was.

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  void set(Map<String, SessionState> sessions) => state = sessions;

  @override
  Future<bool> hostAllows(String? connectionId, String what) async => true;
}

class _Ssh implements SshService {
  _Ssh(this.client);

  @override
  final SSHClient client;
  @override
  String get host => 'web-01.example.com';
  @override
  int get port => 22;
  @override
  String get username => 'deploy';
  @override
  bool get isEncryptedSsh => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('not played: ${invocation.memberName}');
}

/// A file picker that hands back [files] and keeps what it was asked for.
class _Picker extends FilePicker {
  _Picker(this.files);
  final List<PlatformFile> files;
  final asked = <FileType>[];

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    asked.add(type);
    return FilePickerResult(files);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('zest_phone_two_panes_'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<PlayedSftpHost> pumpFiles(WidgetTester tester, {required TargetPlatform platform, required Size size}) async {
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      activeSessionsProvider.overrideWith(_Sessions.new),
    ]);
    addTearDown(c.dispose);
    final web = PlayedSftpHost()..home = '/srv/app';
    web.files['/srv/app/notes.txt'] = PlayedFile('x'.codeUnits);
    final line = web.connect();
    final sftp = SftpService(line.client);
    await sftp.open();
    (c.read(activeSessionsProvider.notifier) as _Sessions).set({
      's1': SessionState(
        status: SessionStatus.connected,
        connectionId: 'c-s1',
        connectionLabel: 'web-01',
        host: 'web-01.example.com',
        port: 22,
        username: 'deploy',
        session: TerminalSession(
          id: 's1',
          connectionId: 'c-s1',
          terminal: Terminal(),
          shell: _Ssh(line.client),
          startedAt: DateTime(2026, 11, 24),
        ),
      ),
    });
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: SftpDualPaneScreen(sftp: sftp, connectionLabel: 'web-01', initialSessionId: 's1', embedded: true),
        ),
      ),
    ));
    await settle(tester);
    expect(find.text('notes.txt'), findsOneWidget);
    return web;
  }

  final uploadHere = find.byKey(const ValueKey('sftp-toolbar-upload-here'));

  for (final (platform, phone) in [
    (TargetPlatform.android, true),
    (TargetPlatform.iOS, true),
    (TargetPlatform.windows, false),
  ]) {
    testWidgets(
        phone
            ? 'on ${platform.name} at a phone\'s width: the panes one above the other, the rail folded, '
                "Upload by the system's picker in the host's pane"
            : 'a computer: the panes side by side with the rail, and no picker Upload', (tester) async {
      final web = await pumpFiles(tester,
          platform: platform, size: phone ? const Size(390, 844) : const Size(1400, 900));
      final split = tester.widget<SplitPane>(find.byType(SplitPane));
      expect(split.axis, phone ? Axis.vertical : Axis.horizontal);
      expect(find.byType(SftpLocationsRail), phone ? findsNothing : findsOneWidget);
      expect(uploadHere, phone ? findsOneWidget : findsNothing, reason: "the host's pane alone, not this device's");
      if (!phone) return;

      final photo = File('${dir.path}/IMG_0003.heic')..writeAsStringSync('photo');
      final picker = _Picker([PlatformFile(name: 'IMG_0003.heic', path: photo.path, size: 5)]);
      FilePicker.platform = picker;
      await tester.tap(uploadHere);
      await tester.pumpAndSettle();
      if (platform == TargetPlatform.iOS) {
        // A photo or a file, as the terminal asks: Photos are not among an iPhone's Files.
        expect(find.descendant(of: find.byKey(const ValueKey('send-file-sheet')), matching: find.text(en.sftpUploadFile)),
            findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('send-file-image')));
        await tester.pumpAndSettle();
      } else {
        expect(find.byKey(const ValueKey('send-file-sheet')), findsNothing, reason: "Android's picker has both");
      }
      expect(picker.asked, [platform == TargetPlatform.iOS ? FileType.image : FileType.any]);
      for (var i = 0; i < 40 && !web.files.containsKey('/srv/app/IMG_0003.heic'); i++) {
        await settle(tester);
      }
      expect(web.files.keys, contains('/srv/app/IMG_0003.heic'), reason: 'uploaded into the folder the pane shows');
    });
  }

  // A phone's terminal opens the two panes, whose held deletes of its connection are kept under the
  // terminal's session id: they are made before the connection closes (closed under them, they failed).
  test("a phone's terminal closes its SFTP connection through the held deletes", () {
    expect(File('lib/ui/screens/terminal/terminal_screen.dart').readAsStringSync(),
        contains('await holds.commitSessionThenClose(widget.sessionId, sftp.close);'));
  });
}
