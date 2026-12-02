// The host form's Logon actions (5.0), under Advanced, for SSH, Telnet and
// Serial hosts: the ordered steps, each a wait (text or a pattern, a timeout,
// any case), a text sent, a saved password by its name or Enter. A step is
// saved only as it can run: a pattern the alert rules' checks refuse, or a
// text with a hidden character, is said and nothing is saved. Steps written
// or changed here are agreed to on this device; saved with no change, steps
// that arrived from somewhere else still ask before they first run here.
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/logon_actions/logon_actions.dart';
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
  const login = LogonActions(steps: [
    LogonStep.wait('login:'),
    LogonStep.send('admin'),
    LogonStep.wait('Password:'),
    LogonStep.password('console admin'),
  ]);

  late AppDatabase db;
  late SharedPreferences prefs;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final at = Value(DateTime.utc(2026, 11, 24));
    Future<void> add(String id, String protocol, {String? actions}) =>
        db.connectionsDao.insertConnection(ConnectionsCompanion(
          id: Value(id),
          label: Value(id),
          host: const Value('192.0.2.30'),
          port: Value(protocol == 'telnet' ? 23 : 22),
          protocol: Value(protocol),
          logonActions: Value(actions),
          createdAt: at,
          updatedAt: at,
        ));
    await add('h-tel', 'telnet', actions: login.encode());
    await add('h-plain', 'ssh');
    await add('h-mosh', 'mosh');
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
  String typed(WidgetTester tester, String key) => tester.widget<TextFormField>(keyed(key)).controller!.text;

  Future<void> toAdvanced(WidgetTester tester) async {
    await tester.tap(find.text(en.connectionEditRailAdvanced));
    await settle(tester);
  }

  Future<void> type(WidgetTester tester, String key, String text) async {
    await tester.ensureVisible(keyed(key));
    await tester.pump();
    await tester.enterText(keyed(key), text);
    await tester.pump();
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.text(en.connectionSaveChanges));
    await settle(tester);
  }

  Future<LogonActions?> saved(String id) async => LogonActions.decode((await db.connectionsDao.getById(id))!.logonActions);

  testWidgets("a Telnet host's steps show in its form; a step changed here is saved and agreed to on this device",
      (tester) async {
    await pump(tester, ConnectionEditScreen(connectionId: 'h-tel', inDialog: true, onClose: () {}));
    await toAdvanced(tester);
    expect(keyed('host-edit-logon-actions'), findsOneWidget);
    expect(typed(tester, 'logon-step-text-0'), 'login:');
    expect(typed(tester, 'logon-step-text-1'), 'admin');
    expect(typed(tester, 'logon-step-timeout-2'), '30');
    expect(keyed('host-edit-logon-telnet'), findsOneWidget, reason: 'a Telnet host with a password step');

    await type(tester, 'logon-step-text-1', 'root');
    await save(tester);
    final now = await saved('h-tel');
    expect(now!.steps[1], const LogonStep.send('root'));
    expect(now.passwordsOverTelnet, isFalse, reason: 'off unless ticked');
    expect(LocalProgramTrust(prefs).agreed(logonActionsTrustKey('h-tel'), now.fingerprint), isTrue,
        reason: 'written here: no question when it first runs here');
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });

  testWidgets('a pattern that could hold up the app is refused, and nothing is saved', (tester) async {
    await pump(tester, ConnectionEditScreen(connectionId: 'h-tel', inDialog: true, onClose: () {}));
    await toAdvanced(tester);
    await tester.ensureVisible(keyed('logon-step-regex-2'));
    await tester.tap(keyed('logon-step-regex-2'));
    await tester.pump();
    await type(tester, 'logon-step-text-2', r'(a+)+$');
    expect(find.text(en.logonProblemPatternRefused, skipOffstage: false), findsOneWidget);
    await save(tester);
    expect(await saved('h-tel'), login, reason: 'nothing saved');
    expect(LocalProgramTrust(prefs).agreed(logonActionsTrustKey('h-tel'), login.fingerprint), isFalse);
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });

  testWidgets('a text with a hidden character is refused: a line end is a step of its own', (tester) async {
    await pump(tester, ConnectionEditScreen(connectionId: 'h-tel', inDialog: true, onClose: () {}));
    await toAdvanced(tester);
    await type(tester, 'logon-step-text-1', 'admin\u202Enimda');
    expect(find.text(en.logonProblemHidden, skipOffstage: false), findsOneWidget);
    await save(tester);
    expect(await saved('h-tel'), login);
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });

  testWidgets('steps that arrived, saved here with another change, are kept and still ask before they first run',
      (tester) async {
    await pump(tester, ConnectionEditScreen(connectionId: 'h-tel', inDialog: true, onClose: () {}));
    await tester.tap(find.text(en.connectionEditRailBasic));
    await settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'h-tel'), 'switch-01');
    await tester.pump();
    await save(tester);
    final row = (await db.connectionsDao.getById('h-tel'))!;
    expect(row.label, 'switch-01');
    expect(row.logonActions, login.encode());
    expect(LocalProgramTrust(prefs).agreed(logonActionsTrustKey('h-tel'), login.fingerprint), isFalse);
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });

  testWidgets('a step added here is saved; a host with none saved with another change keeps none', (tester) async {
    await pump(tester, ConnectionEditScreen(connectionId: 'h-plain', inDialog: true, onClose: () {}));
    await toAdvanced(tester);
    expect(keyed('logon-step-text-0'), findsNothing);
    await tester.ensureVisible(find.text(en.logonActionsAddStep, skipOffstage: false));
    await tester.tap(find.text(en.logonActionsAddStep, skipOffstage: false));
    await tester.pump();
    expect(find.text(en.logonProblemEmpty, skipOffstage: false), findsNothing, reason: 'a new step opens on no problem');
    await type(tester, 'logon-step-text-0', r'[$#] $');
    await save(tester);
    expect(await saved('h-plain'), const LogonActions(steps: [LogonStep.wait(r'[$#] $')]));
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);

    await pump(tester, ConnectionEditScreen(connectionId: 'h-mosh', inDialog: true, onClose: () {}));
    await toAdvanced(tester);
    expect(keyed('host-edit-logon-actions'), findsNothing, reason: 'Mosh runs none');
    await tester.tap(find.text(en.connectionEditRailBasic));
    await settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'h-mosh'), 'mosh-01');
    await tester.pump();
    await save(tester);
    expect((await db.connectionsDao.getById('h-mosh'))!.logonActions, isNull);
    await tester.pump(const Duration(seconds: 7));
    await finish(tester);
  });
}
