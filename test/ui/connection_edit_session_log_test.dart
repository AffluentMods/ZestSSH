// A host's own session log (5.0), under Advanced in the host form, and a
// group's in a dialog of its own: whether it logs, its file name, plain or
// raw, daily, its texts, and (on a computer) this device's folder for it. A
// host that never had one keeps none when saved with another change; a file
// name with a problem is said and nothing is saved. The chip and the strip of
// a session that writes a log pause and resume it.
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/session_logs/host_log_setting.dart';
import 'package:zestssh/features/session_logs/session_log_editor.dart';
import 'package:zestssh/features/session_logs/session_log_indicator.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/services/session_log_service.dart';
import 'package:zestssh/theme/app_theme.dart';
import 'package:zestssh/theme/ui_density.dart' show ZestDensity;
import 'package:zestssh/ui/screens/connection/connection_edit_screen.dart';
import 'package:zestssh/ui/widgets/zest_select.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  final daily = const HostLogSetting(mode: HostLogMode.on, template: '{host}_{date}', daily: true).encode();

  late AppDatabase db;
  late SharedPreferences prefs;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final at = Value(DateTime.utc(2026, 11, 24));
    await db.connectionGroupsDao.insertGroup(ConnectionGroupsCompanion(
      id: const Value('g1'),
      name: const Value('Web'),
      createdAt: at,
    ));
    Future<void> add(String id, String protocol, {String? log}) =>
        db.connectionsDao.insertConnection(ConnectionsCompanion(
          id: Value(id),
          label: Value(id),
          host: const Value('10.50.0.30'),
          port: const Value(22),
          protocol: Value(protocol),
          sessionLog: Value(log),
          createdAt: at,
          updatedAt: at,
        ));
    await add('h-logged', 'ssh', log: daily);
    await add('h-plain', 'ssh');
    await add('h-vnc', 'vnc');
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pump(WidgetTester tester, Widget home) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
        MockStreamHandler.inline(onListen: (arguments, events) {}));
    tester.view.physicalSize = const Size(1300, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      'session_log_folders': SessionLogFolders.encode({'host:h-logged': r'D:\logs\web'}),
    });
    prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      isProProvider.overrideWith((ref) => _Pro(true)),
    ]);
    addTearDown(c.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: AppTheme.dark().copyWith(extensions: [...AppTheme.dark().extensions.values, const ZestDensity(touch: false)]),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: home),
      ),
    ));
    await settle(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 1));
  }

  Finder keyed(String key) => find.byKey(ValueKey(key), skipOffstage: false);

  Future<void> toAdvanced(WidgetTester tester) async {
    await tester.tap(find.text(en.connectionEditRailAdvanced));
    await settle(tester);
  }

  Future<void> type(WidgetTester tester, String key, String text) async {
    await tester.ensureVisible(keyed(key));
    await tester.pump();
    await tester.enterText(find.descendant(of: keyed(key), matching: find.byType(EditableText)), text);
    await tester.pump();
  }

  Future<void> pick(WidgetTester tester, String key, String label) async {
    await tester.ensureVisible(keyed(key));
    await tester.pump();
    await tester.tap(keyed(key));
    await settle(tester);
    await tester.tap(find.text(label).last);
    await settle(tester);
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.text(en.connectionSaveChanges));
    await settle(tester);
  }

  Future<HostLogSetting?> saved(String id) async => HostLogSetting.decode((await db.connectionsDao.getById(id))!.sessionLog);

  testWidgets("a host's session log shows in its form, with this device's folder; a change is saved", (tester) async {
    await pump(tester, ConnectionEditScreen(connectionId: 'h-logged', inDialog: true, onClose: () {}));
    await toAdvanced(tester);
    expect(keyed('host-edit-session-log'), findsOneWidget);
    expect(tester.widget<ZestSelect<HostLogMode>>(keyed('session-log-mode')).value, HostLogMode.on);
    expect(
        tester
            .widget<EditableText>(find.descendant(of: keyed('session-log-template'), matching: find.byType(EditableText)))
            .controller
            .text,
        '{host}_{date}',
        reason: 'the field shows what the host has, read after the form was first built');
    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      expect(find.text(r'D:\logs\web', skipOffstage: false), findsOneWidget);
    }
    await type(tester, 'session-log-template', '{user}@{host}');
    await pick(tester, 'session-log-format', en.sessionLogFormatRaw);
    await type(tester, 'session-log-connect', 'hello {label}');
    await save(tester);
    expect(
        await saved('h-logged'),
        const HostLogSetting(
            mode: HostLogMode.on, template: '{user}@{host}', format: HostLogFormat.asReceived, daily: true, onConnect: 'hello {label}'));
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });

  testWidgets('a file name with an unknown placeholder is said, and nothing is saved', (tester) async {
    await pump(tester, ConnectionEditScreen(connectionId: 'h-logged', inDialog: true, onClose: () {}));
    await toAdvanced(tester);
    await type(tester, 'session-log-template', '{hostname}');
    expect(find.text(en.sessionLogFileNameProblem, skipOffstage: false), findsWidgets);
    await save(tester);
    expect((await db.connectionsDao.getById('h-logged'))!.sessionLog, daily, reason: 'nothing saved');
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });

  testWidgets('a host with none keeps none when saved with another change; turned off, it saves off', (tester) async {
    await pump(tester, ConnectionEditScreen(connectionId: 'h-plain', inDialog: true, onClose: () {}));
    await toAdvanced(tester);
    expect(tester.widget<ZestSelect<HostLogMode>>(keyed('session-log-mode')).value, HostLogMode.inherit);
    expect(keyed('session-log-template'), findsNothing, reason: 'only once it logs');
    await tester.tap(find.text(en.connectionEditRailBasic));
    await settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'h-plain'), 'web-02');
    await tester.pump();
    await save(tester);
    expect((await db.connectionsDao.getById('h-plain'))!.sessionLog, isNull);
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);

    await pump(tester, ConnectionEditScreen(connectionId: 'h-plain', inDialog: true, onClose: () {}));
    await toAdvanced(tester);
    await pick(tester, 'session-log-mode', en.sessionLogModeOff);
    await save(tester);
    expect(await saved('h-plain'), const HostLogSetting(mode: HostLogMode.off));
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });

  testWidgets('a remote screen has no session log to set', (tester) async {
    await pump(tester, ConnectionEditScreen(connectionId: 'h-vnc', inDialog: true, onClose: () {}));
    await toAdvanced(tester);
    expect(keyed('host-edit-session-log'), findsNothing);
    await finish(tester);
  });

  testWidgets("a group's session log is set in its dialog and saved with the group", (tester) async {
    final group = (await db.connectionGroupsDao.getById('g1'))!;
    await pump(tester, Builder(builder: (context) {
      return Center(
        child: TextButton(onPressed: () => showGroupSessionLog(context, group), child: const Text('open')),
      );
    }));
    await tester.tap(find.text('open'));
    await settle(tester);
    expect(find.text(en.sessionLogGroupTitle('Web')), findsOneWidget);
    expect(find.text(en.sessionLogModeInheritGroup), findsWidgets);
    await pick(tester, 'session-log-mode', en.sessionLogModeOn);
    await type(tester, 'session-log-template', '{label}_{date}');
    await tester.tap(find.text(en.save));
    await settle(tester);
    expect(HostLogSetting.decode((await db.connectionGroupsDao.getById('g1'))!.sessionLog),
        const HostLogSetting(mode: HostLogMode.on, template: '{label}_{date}'));
    await finish(tester);
  });

  testWidgets('the chip shows while a log is written, and a tap pauses and resumes it', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('zestssh_chip_');
    addTearDown(() async {
      await SessionLogService.endAll();
      SessionLogService.forget('chip');
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await pump(tester, const Row(children: [SessionLogChip(sessionId: 'chip')]));
    expect(keyed('session-log-chip-chip'), findsNothing, reason: 'no log, no chip');
    await tester.runAsync(() => SessionLogService.start('chip',
        label: 'web-01', target: 'ops@10.50.0.30:22', directory: tmp.path, timestamps: false));
    await tester.pump();
    expect(find.text(en.sessionLogChip), findsOneWidget);
    await tester.tap(keyed('session-log-chip-chip'));
    await tester.pump();
    expect(SessionLogService.isPaused('chip'), isTrue);
    expect(find.text(en.sessionLogChipPaused), findsOneWidget);
    await tester.tap(keyed('session-log-chip-chip'));
    await tester.pump();
    expect(SessionLogService.isPaused('chip'), isFalse);
    await tester.runAsync(() => SessionLogService.end('chip'));
    await tester.pump();
    expect(keyed('session-log-chip-chip'), findsNothing);
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });

  testWidgets("a phone's strip shows only while the log is paused, with Resume", (tester) async {
    final tmp = Directory.systemTemp.createTempSync('zestssh_strip_');
    addTearDown(() async {
      await SessionLogService.endAll();
      SessionLogService.forget('strip');
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.runAsync(() => SessionLogService.start('strip',
        label: 'web-01', target: 'ops@10.50.0.30:22', directory: tmp.path, timestamps: false));
    await pump(tester, const Column(children: [SessionLogStrip(sessionId: 'strip')]));
    // A log being written takes no room of a phone's terminal.
    expect(find.byType(Container), findsNothing);
    SessionLogService.pause('strip');
    await tester.pump();
    expect(find.text(en.sessionLogPausedTooltip), findsOneWidget);
    expect(sessionLogMenuLabel(en, 'strip'), en.sessionLogResume);
    await tester.tap(find.text(en.sessionLogResumeShort));
    await tester.pump();
    expect(sessionLogMenuLabel(en, 'strip'), en.sessionLogPause);
    expect(sessionLogMenuLabel(en, 'nobody'), isNull);
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });
}
