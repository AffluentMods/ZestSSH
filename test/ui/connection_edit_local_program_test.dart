// The host form of a local session (4.2): where every other host has its
// address, a Local shell has what it runs on the device it is opened on (the
// program, its arguments, the folder it starts in, the systems it is for).
// It had an address field that meant nothing, and anything but the system's
// shell had to be typed into that shell as a startup command (a suggestion
// from a user, 21 November 2026).
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/local_program.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/services/local_program_failure.dart';
import 'package:zestssh/theme/app_theme.dart';
import 'package:zestssh/theme/ui_density.dart' show ZestDensity;
import 'package:zestssh/ui/screens/connection/connection_edit_screen.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  final kept = const LocalProgram(program: 'python', arguments: 'app.py --port 8080', startIn: '/srv/app', runsOn: {'linux'});

  late AppDatabase db;
  late SharedPreferences prefs;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final at = Value(DateTime.utc(2026, 11, 21));
    Future<void> add(String id, String protocol, {String? program}) =>
        db.connectionsDao.insertConnection(ConnectionsCompanion(
          id: Value(id),
          label: Value(id),
          host: Value(protocol == 'localShell' ? 'localhost' : '192.0.2.10'),
          port: const Value(22),
          protocol: Value(protocol),
          localProgram: Value(program),
          createdAt: at,
          updatedAt: at,
        ));
    await add('h-web', 'ssh');
    await add('h-tool', 'localShell', program: kept.encode());
  });

  tearDown(() async {
    debugHostFormOnComputer = null;
    debugHostFormLocalShell = null;
    await db.close();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pump(WidgetTester tester, Widget home, {bool touch = false, Size size = const Size(1300, 1400)}) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
        MockStreamHandler.inline(onListen: (arguments, events) {}));
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues(const {});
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
        theme: AppTheme.dark().copyWith(extensions: [...AppTheme.dark().extensions.values, ZestDensity(touch: touch)]),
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
  Finder anywhere(String text) => find.text(text, skipOffstage: false);
  String typed(WidgetTester tester, String key) => tester.widget<TextFormField>(keyed(key)).controller!.text;

  testWidgets('a saved local host: its program, arguments, folder and systems in place of an address, and a change '
      'of them is saved and agreed to on this device', (tester) async {
    debugHostFormOnComputer = true;
    debugHostFormLocalShell = true;
    await pump(tester, ConnectionEditScreen(connectionId: 'h-tool', inDialog: true, onClose: () {}));
    expect(keyed('host-edit-local-program'), findsOneWidget);
    expect(keyed('host-port'), findsNothing, reason: 'a local host has no address and no port');
    expect(typed(tester, 'host-edit-local-program-name'), 'python');
    expect(typed(tester, 'host-edit-local-program-arguments'), 'app.py --port 8080');
    expect(typed(tester, 'host-edit-local-program-start-in'), '/srv/app');
    expect(tester.widget<FilterChip>(keyed('host-edit-local-runs-on-linux')).selected, isTrue);
    expect(tester.widget<FilterChip>(keyed('host-edit-local-runs-on-windows')).selected, isFalse);
    expect(anywhere(en.localProgramProgramHint), findsOneWidget);
    expect(anywhere(en.localProgramRunsOnHint), findsOneWidget);

    await tester.enterText(keyed('host-edit-local-program-arguments'), 'app.py --port 9090');
    await tester.ensureVisible(keyed('host-edit-local-runs-on-macos'));
    await tester.tap(keyed('host-edit-local-runs-on-macos'));
    await settle(tester);
    await tester.tap(find.text(en.connectionSaveChanges));
    await settle(tester);
    final saved = LocalProgram.decode((await db.connectionsDao.getById('h-tool'))!.localProgram);
    expect(saved, kept.copyWith(arguments: 'app.py --port 9090', runsOn: {'linux', 'macos'}));
    expect(LocalProgramTrust(prefs).agreed('h-tool', LocalHostRun(program: saved).fingerprint), isTrue,
        reason: 'changed in the form here: not asked about when it is opened here');
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });

  testWidgets('a new local host with nothing typed keeps no program, whatever systems were ticked; one with a '
      'program keeps it', (tester) async {
    debugHostFormOnComputer = true;
    debugHostFormLocalShell = true;
    await pump(tester, ConnectionEditScreen(inDialog: true, onClose: () {}));
    await tester.tap(find.text(en.connectionEditProtocolLocalShort).first);
    await settle(tester);
    expect(keyed('host-edit-local-program'), findsOneWidget);
    await tester.ensureVisible(keyed('host-edit-local-runs-on-windows'));
    await tester.tap(keyed('host-edit-local-runs-on-windows'));
    await settle(tester);
    await tester.tap(find.text(en.connectionSaveConnection));
    await settle(tester);
    final plain = (await db.select(db.connections).get()).singleWhere((c) => c.id.length > 8);
    expect(plain.protocol, 'localShell');
    expect(plain.localProgram, isNull, reason: "the system's shell on every device, as before");
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);

    await pump(tester, ConnectionEditScreen(inDialog: true, onClose: () {}));
    await tester.tap(find.text(en.connectionEditProtocolLocalShort).first);
    await settle(tester);
    await tester.enterText(keyed('host-edit-local-program-name'), 'pwsh');
    await tester.enterText(keyed('host-edit-local-program-start-in'), r'C:\work');
    await tester.ensureVisible(keyed('host-edit-local-runs-on-windows'));
    await tester.tap(keyed('host-edit-local-runs-on-windows'));
    await settle(tester);
    await tester.tap(find.text(en.connectionSaveConnection));
    await settle(tester);
    final tool = (await db.select(db.connections).get()).singleWhere((c) => c.id.length > 8 && c.localProgram != null);
    expect(LocalProgram.decode(tool.localProgram),
        const LocalProgram(program: 'pwsh', startIn: r'C:\work', runsOn: {'windows'}));
    expect(LocalProgramTrust(prefs).agreed(tool.id, LocalHostRun.of(localProgram: tool.localProgram).fingerprint),
        isTrue);
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });

  // Found in a security review: any save of a host that came from somewhere
  // else, a new name too, counted as agreeing to what it runs, unread; and
  // the program was written from the form, over a sync's change made while
  // the form was open.
  Finder labelField(String text) =>
      find.byWidgetPredicate((w) => w is TextFormField && w.controller?.text == text, skipOffstage: false);

  testWidgets('a save that changes only the name agrees to nothing it runs', (tester) async {
    debugHostFormOnComputer = true;
    debugHostFormLocalShell = true;
    await pump(tester, ConnectionEditScreen(connectionId: 'h-tool', inDialog: true, onClose: () {}));
    await tester.enterText(labelField('h-tool').first, 'Tool');
    await settle(tester);
    await tester.tap(find.text(en.connectionSaveChanges));
    await settle(tester);
    final row = (await db.connectionsDao.getById('h-tool'))!;
    expect(row.label, 'Tool');
    expect(LocalProgramTrust(prefs).agreed('h-tool', LocalHostRun.of(localProgram: row.localProgram).fingerprint), isFalse,
        reason: 'it came from somewhere else and nothing of what it runs was touched: it asks when opened');
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });

  testWidgets('a program a sync changed while the form was open stays as the sync left it', (tester) async {
    debugHostFormOnComputer = true;
    debugHostFormLocalShell = true;
    await pump(tester, ConnectionEditScreen(connectionId: 'h-tool', inDialog: true, onClose: () {}));
    final synced = kept.copyWith(arguments: 'app.py --port 7070').encode();
    await (db.update(db.connections)..where((t) => t.id.equals('h-tool'))).write(ConnectionsCompanion(
      localProgram: Value(synced),
      updatedAt: Value(DateTime.utc(2026, 11, 22)),
    ));
    await tester.enterText(labelField('h-tool').first, 'Tool');
    await settle(tester);
    await tester.tap(find.text(en.connectionSaveChanges));
    await settle(tester);
    final row = (await db.connectionsDao.getById('h-tool'))!;
    expect(row.label, 'Tool');
    expect(row.localProgram, synced, reason: 'the form still held the program it read: the sync\'s change stands');
    expect(LocalProgramTrust(prefs).agreed('h-tool', LocalHostRun.of(localProgram: synced).fingerprint), isFalse);
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });

  testWidgets("a phone's form has the same fields; an SSH host has none of them", (tester) async {
    debugHostFormLocalShell = true;
    await pump(tester, const ConnectionEditScreen(connectionId: 'h-tool'), touch: true, size: const Size(430, 2400));
    expect(keyed('host-edit-local-program'), findsOneWidget);
    expect(typed(tester, 'host-edit-local-program-name'), 'python');
    expect(keyed('host-port'), findsNothing);
    expect(tester.takeException(), isNull);
    await finish(tester);

    debugHostFormOnComputer = true;
    await pump(tester, ConnectionEditScreen(connectionId: 'h-web', inDialog: true, onClose: () {}));
    expect(keyed('host-edit-local-program'), findsNothing);
    expect(keyed('host-port'), findsOneWidget);
    await finish(tester);
  });
}
