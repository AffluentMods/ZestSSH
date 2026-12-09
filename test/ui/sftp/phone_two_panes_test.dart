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
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import '../../helpers/played_sftp_host.dart';

/// A phone's SFTP is the two panes' engine (5.0), as an FTPS host's files already were on a phone: the phone's
/// own one-pane browser had no local pane, permissions, search, preview, sync, bookmarks or archives (platform
/// parity audit, November 2026). Since 5.2 a phone shows it as one pane the whole height (the phone layout), whose
/// folder sheet uploads by the system's picker into the host's folder shown, with Photos on an iPhone or iPad; a
/// tablet at its full width keeps the two panes side by side, each host's pane with its own Upload. A computer is
/// as it was.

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
    // A phone's layout where the platform is one, a computer's otherwise.
    debugTouchLayout = platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      debugTouchLayout = null;
    });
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
            ? 'on ${platform.name} at a phone\'s width: one pane, no rail, and Upload by the system\'s picker in '
                "the folder sheet of the host's pane"
            : 'a computer: the panes side by side with the rail, and no picker Upload', (tester) async {
      final web = await pumpFiles(tester,
          platform: platform, size: phone ? const Size(390, 844) : const Size(1400, 900));
      expect(find.byType(SplitPane), phone ? findsNothing : findsOneWidget);
      if (!phone) expect(tester.widget<SplitPane>(find.byType(SplitPane)).axis, Axis.horizontal);
      expect(find.byType(SftpLocationsRail), phone ? findsNothing : findsOneWidget);
      expect(uploadHere, findsNothing, reason: "a phone's Upload is in its folder sheet; a computer drags");
      if (!phone) return;

      final photo = File('${dir.path}/IMG_0003.heic')..writeAsStringSync('photo');
      final picker = _Picker([PlatformFile(name: 'IMG_0003.heic', path: photo.path, size: 5)]);
      FilePicker.platform = picker;
      await tester.tap(find.byKey(const ValueKey('sftp-phone-more')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('sftp-phone-folder-upload')));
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

  // Before 5.2 Upload always went from the top pane to the bottom one: pressed in a host's pane on top, it
  // made that pane this device and sent the files to the bottom pane's host, into the top host's folder. Since
  // the phone's one pane, two panes with an Upload each are a tablet's at its full width (side by side).
  testWidgets("a tablet with a host in each pane: Upload in either pane sends to that pane's host and changes "
      'neither pane', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    debugTouchLayout = true;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      debugTouchLayout = null;
    });
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(800, 1280);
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
    final top = PlayedSftpHost()..home = '/var/db';
    top.files['/var/db/db.conf'] = PlayedFile('y'.codeUnits);
    final bottom = PlayedSftpHost()..home = '/srv/app';
    bottom.files['/srv/app/notes.txt'] = PlayedFile('x'.codeUnits);
    final topLine = top.connect();
    final bottomLine = bottom.connect();
    final topSftp = SftpService(topLine.client);
    final bottomSftp = SftpService(bottomLine.client);
    await topSftp.open();
    await bottomSftp.open();
    SessionState session(String id, String label, SSHClient client) => SessionState(
          status: SessionStatus.connected,
          connectionId: 'c-$id',
          connectionLabel: label,
          host: '$label.example.com',
          port: 22,
          username: 'deploy',
          session: TerminalSession(
            id: id,
            connectionId: 'c-$id',
            terminal: Terminal(),
            shell: _Ssh(client),
            startedAt: DateTime(2026, 12, 4),
          ),
        );
    (c.read(activeSessionsProvider.notifier) as _Sessions).set({
      's1': session('s1', 'web-01', bottomLine.client),
      's2': session('s2', 'db-01', topLine.client),
    });
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: SftpDualPaneScreen(
            sftp: bottomSftp,
            connectionLabel: 'web-01',
            initialSessionId: 's1',
            leftSftp: topSftp,
            leftLabel: 'db-01',
            leftSessionId: 's2',
            embedded: true,
          ),
        ),
      ),
    ));
    await settle(tester);
    expect(find.byKey(const ValueKey('sftp-phone-layout')), findsNothing, reason: 'two panes at a tablet\'s width');
    expect(tester.widget<SplitPane>(find.byType(SplitPane)).axis, Axis.horizontal);
    expect(find.text('db.conf'), findsOneWidget, reason: 'the left pane on db-01');
    expect(find.text('notes.txt'), findsOneWidget, reason: 'the right pane on web-01');
    expect(uploadHere, findsNWidgets(2), reason: 'a host in each pane');
    // (Named top and bottom as when a phone stacked them; side by side now, left is "top".)
    final firstOnTop = tester.getTopLeft(uploadHere.at(0)).dx < tester.getTopLeft(uploadHere.at(1)).dx;
    final topButton = uploadHere.at(firstOnTop ? 0 : 1);
    final bottomButton = uploadHere.at(firstOnTop ? 1 : 0);

    Future<void> upload(Finder button, String name) async {
      final file = File('${dir.path}/$name')..writeAsStringSync(name);
      FilePicker.platform = _Picker([PlatformFile(name: name, path: file.path, size: name.length)]);
      await tester.tap(button);
      await tester.pumpAndSettle();
      for (var i = 0; i < 40 && !top.files.keys.any((k) => k.endsWith(name)) &&
          !bottom.files.keys.any((k) => k.endsWith(name)); i++) {
        await settle(tester);
      }
      await settle(tester);
    }

    await upload(topButton, 'from-top.txt');
    expect(top.files.keys, contains('/var/db/from-top.txt'), reason: "into the top pane's host and folder");
    expect(bottom.files.keys.where((k) => k.endsWith('from-top.txt')), isEmpty, reason: 'not the other host');
    expect(find.text('db.conf'), findsOneWidget, reason: 'the top pane still shows db-01');
    expect(find.text('notes.txt'), findsOneWidget, reason: 'the bottom pane still shows web-01');

    await upload(bottomButton, 'from-bottom.txt');
    expect(bottom.files.keys, contains('/srv/app/from-bottom.txt'));
    expect(top.files.keys.where((k) => k.endsWith('from-bottom.txt')), isEmpty);
    expect(find.text('db.conf'), findsOneWidget);
  });

  // A phone's terminal opens the two panes, whose held deletes of its connection are kept under the
  // terminal's session id: they are made before the connection closes (closed under them, they failed).
  test("a phone's terminal closes its SFTP connection through the held deletes", () {
    expect(File('lib/ui/screens/terminal/terminal_screen.dart').readAsStringSync(),
        contains('await holds.commitSessionThenClose(widget.sessionId, sftp.close);'));
  });
}
