import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/sftp_delete_hold_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/sftp_service.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/ui/screens/sftp/sftp_dual_pane_screen.dart';

import '../../helpers/played_sftp_host.dart';

/// A delete that is held for its Undo time (Settings > SFTP, Delete hold) is
/// made when a phone's or a tablet's app goes to the background. The system
/// may end an app there at any time, and a held delete was then lost: its
/// row gone from the list, the file still on the host, and nothing said. The
/// phone's own one-pane browser made it there; the two panes a phone has
/// since 5.0 did not. A computer keeps the hold, and its Undo, while its
/// window is out of sight or without the keyboard: that is what the hold is
/// for.
///
/// The file screen itself (SftpDualPaneScreen), on a host played by the
/// test.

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

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  const held = '/srv/app/held-notes.txt';

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  /// The file screen on web-01, whose /srv/app holds held-notes.txt, with a
  /// Delete hold of 30 seconds.
  Future<(PlayedSftpHost, ProviderContainer)> pumpFiles(WidgetTester tester,
      {required TargetPlatform platform, required Size size, bool docked = false}) async {
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    SharedPreferences.setMockInitialValues({'sftp_delete_hold_seconds': 30});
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
    web.files[held] = PlayedFile('x'.codeUnits);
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
          startedAt: DateTime(2026, 11, 25),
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
          body: SftpDualPaneScreen(
              sftp: sftp, connectionLabel: 'web-01', initialSessionId: 's1', embedded: true, docked: docked),
        ),
      ),
    ));
    await settle(tester);
    expect(find.text('held-notes.txt'), findsOneWidget);
    return (web, c);
  }

  /// Deletes held-notes.txt in the host's pane: asked, answered, and held.
  Future<void> deleteHeld(WidgetTester tester, PlayedSftpHost web, ProviderContainer c) async {
    await tester.tap(find.text('held-notes.txt'));
    // (A row's tap lands once a double-tap is ruled out.)
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await settle(tester);
    expect(find.text(en.sftpDeleteConfirmRemote('web-01 $held', 30)), findsOneWidget);
    await tester.tap(find.text(en.delete).last);
    await settle(tester);
    expect(find.text('held-notes.txt'), findsNothing, reason: 'its row goes at once');
    expect(web.files.keys, contains(held), reason: 'nothing is sent while it is held');
    expect(c.read(sftpDeleteHoldProvider).holdCount, 1);
  }

  /// The app's states as the system gives them, one after the other.
  Future<void> goThrough(WidgetTester tester, List<AppLifecycleState> states) async {
    for (final state in states) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle(tester);
  }

  /// Waits for the delete to reach the host, as long as it may take.
  Future<void> untilDeleted(WidgetTester tester, PlayedSftpHost web) async {
    for (var i = 0; i < 40 && web.files.containsKey(held); i++) {
      await settle(tester);
    }
  }

  const front = [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed];

  for (final (platform, size, docked, what) in [
    (TargetPlatform.android, const Size(390, 844), false, 'a phone (Android)'),
    (TargetPlatform.iOS, const Size(390, 844), false, 'an iPhone'),
    (TargetPlatform.android, const Size(1280, 800), false, 'a tablet on its side'),
    // A tablet's large screen shows a session's files in the dock beside its terminal.
    (TargetPlatform.iOS, const Size(1366, 1024), true, 'an iPad, the files docked beside the terminal'),
  ]) {
    testWidgets(
        '$what: a held delete is made as the app goes to the background; without the keyboard or out of sight '
        'for a moment, it is still held', (tester) async {
      final (web, c) = await pumpFiles(tester, platform: platform, size: size, docked: docked);
      await deleteHeld(tester, web, c);

      // A system dialog over the app, the notification shade, the app switcher: not the background yet.
      await goThrough(tester, [AppLifecycleState.inactive]);
      expect(web.files.keys, contains(held), reason: 'inactive: still held');
      await goThrough(tester, [AppLifecycleState.hidden]);
      expect(web.files.keys, contains(held), reason: 'hidden: still held');
      expect(c.read(sftpDeleteHoldProvider).holdCount, 1);

      // The background: the system may end the app from here on.
      await goThrough(tester, [AppLifecycleState.paused]);
      await untilDeleted(tester, web);
      expect(web.files.keys, isNot(contains(held)), reason: 'made on the host, not lost with the app');
      expect(c.read(sftpDeleteHoldProvider).hasHolds, isFalse);

      await goThrough(tester, front);
      expect(find.text('held-notes.txt'), findsNothing, reason: 'back in front, the list is as it was left');
    });
  }

  testWidgets(
      'a computer: a held delete stays held, with its Undo, whatever becomes of the window; leaving the files '
      'makes it', (tester) async {
    final (web, c) = await pumpFiles(tester, platform: TargetPlatform.windows, size: const Size(1400, 900));
    await deleteHeld(tester, web, c);

    await goThrough(tester, [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
    await settle(tester);
    expect(web.files.keys, contains(held), reason: 'a window out of sight keeps the hold');
    expect(c.read(sftpDeleteHoldProvider).holdCount, 1);
    await goThrough(tester, front);
    expect(web.files.keys, contains(held));

    // The files are left: the screen makes what it still holds.
    await tester.pumpWidget(const SizedBox());
    await untilDeleted(tester, web);
    expect(web.files.keys, isNot(contains(held)));
    expect(c.read(sftpDeleteHoldProvider).hasHolds, isFalse);
    // (What the connection still had to do after its answer.)
    await settle(tester);
  });
}
