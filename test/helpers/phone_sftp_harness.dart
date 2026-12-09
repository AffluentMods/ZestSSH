import 'dart:io';

import 'package:drift/native.dart';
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
import 'package:zestssh/providers/sftp_sessions_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/sftp_service.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/ui/screens/sftp/sftp_dual_pane_screen.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart' show debugTopSnackBarOnPhone;
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import 'played_sftp_host.dart';

/// The file screen as a phone (or a tablet, or a computer) shows it, over
/// played hosts with made-up files: web-01 (the session's host, /srv/app) and
/// db-01 (another open host, /var/db). This device's pane lists [PhoneSftp.device],
/// a folder made for the test, never the account's home.
class PhoneSftp {
  PhoneSftp._(this.container, this.web, this.db, this.device);

  final ProviderContainer container;
  final PlayedSftpHost web;
  final PlayedSftpHost db;
  final Directory device;
}

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  void set(Map<String, SessionState> sessions) => state = sessions;

  @override
  Future<bool> hostAllows(String? connectionId, String what) async => true;
}

class _Ssh implements SshService {
  _Ssh(this.client, this.host);

  @override
  final SSHClient client;
  @override
  final String host;
  @override
  int get port => 22;
  @override
  String get username => 'deploy';
  @override
  bool get isEncryptedSsh => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('not played: ${invocation.memberName}');
}

/// Lets the played hosts answer and the screen draw.
Future<void> settlePhoneSftp(WidgetTester tester, {int rounds = 8}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump(const Duration(milliseconds: 60));
  }
}

/// Settles until [done] holds, as long as it may take (a transfer).
Future<void> settlePhoneSftpUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 40 && !done(); i++) {
    await settlePhoneSftp(tester);
  }
  await settlePhoneSftp(tester);
}

/// Draws the file screen on web-01 at [size] on [platform]. [touch]: the
/// phone's and the tablet's layout (no computer's shell), false a computer's.
/// [docked]: the dock beside a terminal. [webFiles]/[webFolders]: more of
/// web-01. [theme], [embedded] false (the screen's own page with its AppBar)
/// and [boundary] (a RepaintBoundary around the app) are for pictures.
Future<PhoneSftp> pumpPhoneSftp(
  WidgetTester tester, {
  TargetPlatform platform = TargetPlatform.android,
  Size size = const Size(390, 844),
  bool touch = true,
  bool docked = false,
  Map<String, String> webFiles = const {},
  Set<String> webFolders = const {},
  Widget Function(Widget screen)? wrap,
  ThemeData? theme,
  bool embedded = true,
  GlobalKey? boundary,
}) async {
  debugDefaultTargetPlatformOverride = platform;
  debugTouchLayout = touch;
  // Messages as a phone draws them (a card at the top), not a computer's notification center.
  debugTopSnackBarOnPhone = touch;
  addTearDown(() {
    debugDefaultTargetPlatformOverride = null;
    debugTouchLayout = null;
    debugTopSnackBarOnPhone = null;
  });
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(() => tester.runAsync(db.close));
  final device = Directory.systemTemp.createTempSync('zest_phone_sftp_device_');
  addTearDown(() => device.deleteSync(recursive: true));
  File('${device.path}/IMG_0042.jpg').writeAsStringSync('photo');
  final c = ProviderContainer(overrides: [
    sharedPreferencesProvider.overrideWithValue(prefs),
    databaseProvider.overrideWithValue(db),
    activeSessionsProvider.overrideWith(_Sessions.new),
  ]);
  addTearDown(c.dispose);
  // This device's pane opens where the test says, never the account's home.
  c.read(lastSftpPathsProvider).set('local', device.path);

  final web = PlayedSftpHost()..home = '/srv/app';
  web.folders.addAll({'/srv/app', '/srv/app/logs', '/srv/app/releases', ...webFolders});
  web.files['/srv/app/notes.txt'] = PlayedFile('notes for the demo'.codeUnits);
  web.files['/srv/app/deploy.sh'] = PlayedFile('#!/bin/sh\necho deploy\n'.codeUnits);
  web.files['/srv/app/logs/app.log'] = PlayedFile('started\n'.codeUnits);
  for (final e in webFiles.entries) {
    web.files[e.key] = PlayedFile(e.value.codeUnits);
  }
  final dbHost = PlayedSftpHost()..home = '/var/db';
  dbHost.folders.addAll({'/var/db', '/var/db/backups'});
  dbHost.files['/var/db/db.conf'] = PlayedFile('port = 5432\n'.codeUnits);

  final webLine = web.connect();
  final dbLine = dbHost.connect();
  final webSftp = SftpService(webLine.client);
  final dbSftp = SftpService(dbLine.client);
  await webSftp.open();
  await dbSftp.open();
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
          shell: _Ssh(client, '$label.example.com'),
          startedAt: DateTime(2026, 12, 4),
        ),
      );
  (c.read(activeSessionsProvider.notifier) as _Sessions).set({
    's1': session('s1', 'web-01', webLine.client),
    's2': session('s2', 'db-01', dbLine.client),
  });
  c.read(sftpSessionsProvider.notifier)
    ..register('s1', webSftp)
    ..register('s2', dbSftp);

  final screen = SftpDualPaneScreen(
    sftp: webSftp,
    connectionLabel: 'web-01',
    initialSessionId: 's1',
    embedded: embedded,
    docked: docked,
  );
  final app = MaterialApp(
    theme: theme,
    debugShowCheckedModeBanner: false,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    home: embedded ? Scaffold(body: wrap == null ? screen : wrap(screen)) : screen,
  );
  await tester.pumpWidget(UncontrolledProviderScope(
    container: c,
    child: boundary == null ? app : RepaintBoundary(key: boundary, child: app),
  ));
  await settlePhoneSftp(tester);
  return PhoneSftp._(c, web, dbHost, device);
}
