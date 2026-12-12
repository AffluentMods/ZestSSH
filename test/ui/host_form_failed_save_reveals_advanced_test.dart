// A failed Save that names a field under Advanced (a logon step with nothing
// to wait for, a session log file name with an unknown placeholder) opens
// Advanced, scrolls to the field and gives it the cursor: in the docked
// inspector (a computer) and in the phone's fold. The error text stays.
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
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
  late AppDatabase db;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final at = Value(DateTime.utc(2026, 12, 11));
    await db.connectionsDao.insertConnection(ConnectionsCompanion(
      id: const Value('h-ssh'),
      label: const Value('h-ssh'),
      host: const Value('192.168.10.30'),
      port: const Value(22),
      protocol: const Value('ssh'),
      createdAt: at,
      updatedAt: at,
    ));
  });

  tearDown(() async {
    debugHostFormOnComputer = null;
    await db.close();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pump(WidgetTester tester, Widget home, Size size) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
        MockStreamHandler.inline(onListen: (arguments, events) {}));
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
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

  Finder keyed(String key, {bool offstage = true}) => find.byKey(ValueKey(key), skipOffstage: offstage);

  /// The field with this key has the cursor and is inside the window.
  void expectFocusedAndVisible(WidgetTester tester, String key, Size window) {
    final field = keyed(key);
    expect(field, findsOneWidget, reason: '$key is drawn');
    final editable = find.descendant(of: field, matching: find.byType(EditableText));
    expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue, reason: '$key has the cursor');
    final rect = tester.getRect(field);
    expect(rect.top, greaterThanOrEqualTo(0), reason: '$key is not above the window');
    expect(rect.bottom, lessThanOrEqualTo(window.height), reason: '$key is not below the window');
  }

  /// Scrolled to the middle of the window, clear of the bar at the foot.
  Future<void> centre(WidgetTester t, Finder f) async {
    await Scrollable.ensureVisible(t.element(f), alignment: 0.4);
    await t.pump();
  }

  // Each layout: how to open the form, get to Advanced, fold it away and Save.
  final layouts = <({
    String name,
    Size size,
    Widget Function() form,
    Future<void> Function(WidgetTester) openAdvanced,
    Future<void> Function(WidgetTester) closeAdvanced,
    Future<void> Function(WidgetTester) rename,
    Future<void> Function(WidgetTester) save,
    bool computer,
  })>[
    (
      name: 'the docked inspector',
      size: const Size(1300, 1400),
      form: () => ConnectionEditScreen(connectionId: 'h-ssh', inDialog: true, onClose: () {}),
      openAdvanced: (t) async {
        await t.tap(find.text(en.connectionEditRailAdvanced));
        await settle(t);
      },
      closeAdvanced: (t) async {
        await t.tap(find.text(en.connectionEditRailBasic));
        await settle(t);
      },
      rename: (t) async {
        await t.enterText(find.widgetWithText(TextField, 'h-ssh'), 'h-ssh-2');
        await settle(t);
      },
      save: (t) async {
        await t.tap(find.text(en.connectionSaveChanges));
        await settle(t);
      },
      computer: true,
    ),
    (
      name: "a phone's folds",
      size: const Size(390, 844),
      form: () => const ConnectionEditScreen(connectionId: 'h-ssh'),
      openAdvanced: (t) async {
        final fold = keyed('host-form-advanced');
        await t.scrollUntilVisible(fold, 200, scrollable: find.byType(Scrollable).first);
        await centre(t, fold);
        await t.tap(fold);
        await settle(t);
      },
      closeAdvanced: (t) async {
        final fold = keyed('host-form-advanced');
        await centre(t, fold);
        await t.tap(fold);
        await settle(t);
        expect(keyed('host-form-advanced-open'), findsNothing, reason: 'Advanced is folded');
      },
      rename: (t) async {
        final nick = keyed('host-form-nickname');
        await t.scrollUntilVisible(nick, -200, scrollable: find.byType(Scrollable).first);
        await t.enterText(nick, 'h-ssh-2');
        await settle(t);
      },
      save: (t) async {
        await t.tap(keyed('host-form-save'));
        await settle(t);
      },
      computer: false,
    ),
  ];

  for (final l in layouts) {
    testWidgets('${l.name}: a logon step with nothing in it, Advanced folded, Save opens Advanced and has the cursor on it',
        (tester) async {
      debugHostFormOnComputer = l.computer;
      await pump(tester, l.form(), l.size);
      await l.openAdvanced(tester);
      final add = find.text(en.logonActionsAddStep);
      await tester.ensureVisible(add);
      await tester.pump();
      await tester.tap(add);
      await settle(tester);
      expect(keyed('logon-step-text-0'), findsOneWidget);
      await l.closeAdvanced(tester);
      expect(keyed('logon-step-text-0'), findsNothing, reason: 'the step is out of sight');
      await l.rename(tester);
      await l.save(tester);
      expectFocusedAndVisible(tester, 'logon-step-text-0', l.size);
      expect(keyed('logon-step-problem-0'), findsOneWidget, reason: 'the error text stays');
      await finish(tester);
    });

    testWidgets('${l.name}: a session log file name that is no name, Advanced folded, Save opens Advanced and has the cursor on it',
        (tester) async {
      debugHostFormOnComputer = l.computer;
      await pump(tester, l.form(), l.size);
      await l.openAdvanced(tester);
      final mode = keyed('session-log-mode');
      await tester.ensureVisible(mode);
      await tester.pump();
      // Turn logging on: the file name field comes with it.
      await tester.tap(mode);
      await settle(tester);
      await tester.tap(find.text(en.sessionLogModeOn).last);
      await settle(tester);
      final name = keyed('session-log-template');
      await tester.ensureVisible(name);
      await tester.pump();
      await tester.enterText(name, '{hostname}');
      await settle(tester);
      expect(find.text(en.sessionLogFileNameProblem), findsWidgets);
      await l.closeAdvanced(tester);
      expect(keyed('session-log-template'), findsNothing);
      await l.rename(tester);
      await l.save(tester);
      expectFocusedAndVisible(tester, 'session-log-template', l.size);
      expect(find.text(en.sessionLogFileNameProblem), findsWidgets, reason: 'the error text stays');
      await finish(tester);
    });
  }
}
