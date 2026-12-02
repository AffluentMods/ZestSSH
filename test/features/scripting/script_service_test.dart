import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/database/tables/scripts.dart';
import 'package:zestssh/features/orchards/spaces.dart' show OrchardSpace;
import 'package:zestssh/features/scripting/saved_scripts.dart';
import 'package:zestssh/features/scripting/script_record.dart';
import 'package:zestssh/features/scripting/script_runs.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart' show ScriptConnector;
import 'package:zestssh/features/scripting/script_service.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart' show debugTopSnackBarOnPhone;

import 'script_test_support.dart';

/// Scripts as the person keeps and runs them (5.0, step 3): keeping and changing one is
/// Squeezed's, deleting one is anyone's; a run's record is kept here, the newest 20 of each
/// script, each cut to its size; and startScript, the one way the app runs a script, end to end on
/// a played shell: the plan, Run or Cancel, the panel with what it printed and Stop, the record and
/// the last outcome; without Squeezed the upgrade page, in a team's space a word that it runs from
/// Personal.

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  late AppDatabase db;
  late SharedPreferences prefs;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    SharedPreferences.setMockInitialValues(const {});
    prefs = await SharedPreferences.getInstance();
    L10nGlobal.update(en);
  });
  tearDown(() => db.close());

  List<Override> overrides({bool pro = true, ScriptConnector? connector}) => [
        sharedPreferencesProvider.overrideWithValue(prefs),
        isProProvider.overrideWith((ref) => _Pro(pro)),
        isAppLockedProvider.overrideWith((ref) => _Lock()),
        dbReadyProvider.overrideWithValue(true),
        treeDatabaseProvider.overrideWithValue(db),
        scriptHostsProvider.overrideWithValue(TestHosts([kWeb])),
        if (connector != null) scriptConnectorProvider.overrideWithValue(connector),
      ];

  group('the store', () {
    test('keeping and changing a script is Squeezed\'s; deleting one is anyone\'s', () async {
      final free = ProviderContainer(overrides: overrides(pro: false));
      addTearDown(free.dispose);
      expect(() => ScriptStore(free.read).add(name: 'Disk', source: 'zest.log(1)'),
          throwsA(isA<ScriptsNeedSqueezed>()));
      final paid = ProviderContainer(overrides: overrides());
      addTearDown(paid.dispose);
      final id = await ScriptStore(paid.read).add(
          name: '  Disk report ', source: 'zest.log(1)', description: '  ', targets: const ScriptTargets(hosts: ['h1']));
      final kept = (await db.scriptsDao.getById(id))!;
      expect((kept.name, kept.description, kept.targets), ('Disk report', null, '{"hosts":["h1"]}'));
      expect(() => ScriptStore(free.read).change(id, name: 'x', source: 'y'), throwsA(isA<ScriptsNeedSqueezed>()));
      await ScriptStore(free.read).delete(id);
      expect(await db.scriptsDao.getAll(), isEmpty);
      expect([for (final t in await db.tombstonesDao.getAll()) (t.entityType, t.entityId)], [('scripts', id)],
          reason: 'the delete syncs');
    });

    test('what the engine would refuse is not kept: no name, no JavaScript, more than 1 MiB', () async {
      final c = ProviderContainer(overrides: overrides());
      addTearDown(c.dispose);
      final store = ScriptStore(c.read);
      expect(() => store.add(name: '   ', source: 'zest.log(1)'), throwsA(isA<ScriptCannotBeKept>()));
      expect(() => store.add(name: 'n' * 256, source: 'zest.log(1)'), throwsA(isA<ScriptCannotBeKept>()));
      expect(() => store.add(name: 'Empty', source: '  \n '), throwsA(isA<ScriptCannotBeKept>()));
      // 1 MiB of UTF-8 bytes: a character past ASCII counts as its bytes.
      expect(() => store.add(name: 'Big', source: 'é' * (kScriptSourceMax ~/ 2 + 1)), throwsA(isA<ScriptCannotBeKept>()));
      expect(await store.add(name: 'Fits', source: 'x' * kScriptSourceMax), isNotEmpty);
    });

    test('a run is kept here: the newest 20 of each script, its last outcome noted and no change of it', () async {
      final c = ProviderContainer(overrides: overrides());
      addTearDown(c.dispose);
      final store = ScriptStore(c.read);
      final id = await store.add(name: 'Disk', source: 'zest.log(1)');
      final changed = (await db.scriptsDao.getById(id))!.updatedAt;
      var clock = DateTime.utc(2026, 11, 23, 9);
      for (var i = 0; i < 25; i++) {
        clock = clock.add(const Duration(minutes: 1));
        final at = clock;
        final record = ScriptRunRecord(source: 'zest.log(1)', clock: () => at)..finish(i.isEven ? 'ok' : 'error');
        await store.keepRun(id, record, ran: true);
      }
      final kept = await db.scriptsDao.getRecords(id);
      expect(kept, hasLength(kScriptRecordsKept));
      expect(kept.first.startedAt.toUtc(), clock, reason: 'the newest');
      final script = (await db.scriptsDao.getById(id))!;
      expect((script.lastEndedAs, script.lastRunAt!.toUtc()), ('ok', clock));
      expect(script.updatedAt, changed, reason: 'a run is no change of the script, and does not sync');

      // A design decision: a plan nobody ran is kept as a record (it says cancelled, and by whom), and
      // is not the last outcome: it says nothing of whether the script works.
      final later = clock.add(const Duration(minutes: 1));
      await store.keepRun(id, ScriptRunRecord(source: 'zest.log(1)', clock: () => later)..finish('cancelled'), ran: false);
      final cancelled = (await db.scriptsDao.getRecords(id)).first;
      expect((cancelled.endedAs, cancelled.startedBy), ('cancelled', 'person'));
      final still = (await db.scriptsDao.getById(id))!;
      expect((still.lastEndedAs, still.lastRunAt!.toUtc()), ('ok', clock), reason: 'the last run that started');

      await store.deleteRecord(kept.first.id);
      expect(await db.scriptsDao.getRecords(id), hasLength(kScriptRecordsKept - 1));
      await store.deleteRecordsOf(id);
      expect(await db.scriptsDao.getRecords(id), isEmpty);
      expect(await db.scriptsDao.getById(id), isNotNull, reason: 'clearing its records keeps the script');

      // A run of a script deleted meanwhile keeps nothing.
      await store.keepRun('gone', ScriptRunRecord(source: 'x')..finish('ok'), ran: true);
      expect(await db.scriptsDao.getRecords('gone'), isEmpty);
    });

    test('a record over the size kept is cut: its first calls, the rest counted, never a password', () async {
      final record = ScriptRunRecord(source: 'x');
      for (var i = 0; i < 3000; i++) {
        record.begin('session.send').keepSent('line $i ${'y' * 300}');
      }
      record.finish('ok');
      final stored = storedRecordJson(record);
      expect(stored.length, lessThanOrEqualTo(kScriptRecordStoredMax));
      final json = jsonDecode(stored) as Map;
      final kept = (json['calls'] as List).length;
      expect(kept, greaterThan(100));
      expect(json['calls_not_kept'], 3000 - kept);
      expect(json['ended_as'], 'ok');
      // A small one is kept whole.
      final small = ScriptRunRecord(source: 'x')..finish('ok');
      expect(jsonDecode(storedRecordJson(small)), isNot(contains('calls_not_kept')));
    });
  });

  group('startScript', () {
    late GoRouter router;
    late BuildContext at;
    late ProviderContainer container;

    Future<void> pumpApp(WidgetTester tester, List<Override> overrides) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      container = ProviderContainer(overrides: overrides);
      addTearDown(container.dispose);
      router = GoRouter(routes: [
        GoRoute(path: '/', builder: (context, _) => Scaffold(body: Builder(builder: (context) {
              at = context;
              return const SizedBox.expand();
            }))),
        GoRoute(path: Routes.upgrade, builder: (context, _) => const Scaffold(body: Text('the upgrade page'))),
      ]);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
        ),
      ));
      await tester.pump();
    }

    /// Lets the engine, the database and the played shell answer (in real time) until [f] shows.
    Future<void> until(WidgetTester tester, Finder f, {Duration limit = const Duration(seconds: 30)}) async {
      final end = DateTime.now().add(limit);
      while (f.evaluate().isEmpty) {
        if (DateTime.now().isAfter(end)) {
          final shown = [for (final t in find.byType(Text).evaluate()) (t.widget as Text).data ?? (t.widget as Text).textSpan?.toPlainText()];
          fail('never shown: $f; on screen: $shown');
        }
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<T> settled<T>(WidgetTester tester, Future<T> future, {Duration limit = const Duration(seconds: 30)}) async {
      T? value;
      var done = false;
      future.then((v) {
        value = v;
        done = true;
      }).ignore();
      final end = DateTime.now().add(limit);
      while (!done) {
        if (DateTime.now().isAfter(end)) fail('never ended');
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      return value as T;
    }

    Future<void> takeDown(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 10));
    }

    Future<SavedScript> keep(String source) async {
      final now = DateTime.utc(2026, 11, 23);
      await db.scriptsDao.insertScript(ScriptsCompanion.insert(
          id: 'sc1', name: 'Uptime report', source: source, targets: const Value('{"hosts":["h1"]}'),
          createdAt: now, updatedAt: now));
      await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
          id: 'h1', label: 'web-01', host: '192.0.2.11', createdAt: now, updatedAt: now));
      return (await db.scriptsDao.getById('sc1'))!;
    }

    testWidgets('the plan (with what it is meant for), Run, the panel with its output; then its record and outcome',
        (tester) async {
      final shell = ScriptedShell()..onLine = (sh, line) => answerRun(sh, line, output: ' 10:02  up 3 days');
      shell.print(kPrompt);
      final connector = TestConnector((_) async => shell);
      await pumpApp(tester, overrides(connector: connector));
      final script = (await tester.runAsync(() => keep(
          "const s = await zest.session.open('h1');\nconst r = await s.run('uptime', { timeoutMs: 5000 });\n"
          "console.log('up:' + r.output);\nr.exitCode")))!;
      final going = startScript(at, script);
      await until(tester, find.text(en.scriptPlanTitle));
      expect(find.text(en.scriptPlanMeantFor), findsOneWidget);
      expect(find.text('web-01'), findsWidgets);
      expect(connector.asked, 0, reason: 'nothing is opened before Run');
      await tester.tap(find.text(en.snippetRunAction));
      await until(tester, find.textContaining(en.scriptEndedOk));
      expect(tester.widget<Text>(find.byKey(const ValueKey('script-run-status'))).data, startsWith(en.scriptEndedOk));
      expect(find.textContaining('up: 10:02  up 3 days'), findsOneWidget);
      await tester.tap(find.text(en.close));
      final outcome = (await settled(tester, going))!;
      expect(outcome.result!.value, 0);
      final records = (await tester.runAsync(() => db.scriptsDao.getRecords('sc1')))!;
      expect(records.single.endedAs, 'ok');
      expect(jsonDecode(records.single.record)['calls'], isNotEmpty);
      expect((await tester.runAsync(() => db.scriptsDao.getById('sc1')))!.lastEndedAs, 'ok');
      await takeDown(tester);
    });

    testWidgets('Cancel on the plan runs nothing; the record says cancelled', (tester) async {
      final connector = TestConnector((_) async => ScriptedShell());
      await pumpApp(tester, overrides(connector: connector));
      final script = (await tester.runAsync(() => keep("const s = await zest.session.open('h1');")))!;
      final going = startScript(at, script);
      await until(tester, find.text(en.scriptPlanTitle));
      await tester.tap(find.text(en.cancel));
      final outcome = (await settled(tester, going))!;
      expect(outcome.result, isNull);
      expect(connector.asked, 0);
      expect(find.byKey(const ValueKey('script-run-status')), findsNothing, reason: 'no panel for a run that never ran');
      // Kept as a record that says so and by whom; not the last outcome (a design decision).
      final records = (await tester.runAsync(() => db.scriptsDao.getRecords('sc1')))!;
      expect((records.single.endedAs, records.single.startedBy), ('cancelled', 'person'));
      expect((await tester.runAsync(() => db.scriptsDao.getById('sc1')))!.lastEndedAs, isNull);
      await takeDown(tester);
    });

    testWidgets('Stop in the panel stops the run; the panel says so, and the record', (tester) async {
      final shell = ScriptedShell();
      shell.print(kPrompt);
      await pumpApp(tester, overrides(connector: TestConnector((_) async => shell)));
      final script = (await tester.runAsync(
          () => keep("const s = await zest.session.open('h1');\nawait s.waitFor('never printed', { timeoutMs: 600000 });")))!;
      final going = startScript(at, script);
      await until(tester, find.text(en.scriptPlanTitle));
      await tester.tap(find.text(en.snippetRunAction));
      await until(tester, find.text(en.scriptRunStop));
      await tester.tap(find.text(en.scriptRunStop));
      await until(tester, find.textContaining(en.scriptEndedStopped));
      await tester.tap(find.text(en.close));
      final outcome = (await settled(tester, going))!;
      expect(outcome.record.endedAs, 'stopped');
      expect(shell.disconnected, isTrue, reason: 'what it opened is closed');
      expect((await tester.runAsync(() => db.scriptsDao.getRecords('sc1')))!.single.endedAs, 'stopped');
      await takeDown(tester);
    });

    // A design decision: the panel can be closed while its run goes, and closing asks first.
    testWidgets('closing the panel while it runs asks: Keep watching leaves it, Stop ends it and closes',
        (tester) async {
      final shell = ScriptedShell();
      shell.print(kPrompt);
      await pumpApp(tester, overrides(connector: TestConnector((_) async => shell)));
      final script = (await tester.runAsync(
          () => keep("const s = await zest.session.open('h1');\nawait s.waitFor('never printed', { timeoutMs: 600000 });")))!;
      final going = startScript(at, script);
      await until(tester, find.text(en.scriptPlanTitle));
      await tester.tap(find.text(en.snippetRunAction));
      await until(tester, find.text(en.scriptRunStop));

      // The close button asks; Keep watching: the panel stays and the run goes on.
      await tester.tap(find.byTooltip(en.close));
      await until(tester, find.text(en.scriptRunCloseTitle));
      expect(find.text(en.scriptRunCloseBody), findsOneWidget);
      await tester.tap(find.text(en.scriptRunKeepWatching));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text(en.scriptRunCloseTitle), findsNothing);
      expect(find.byKey(const ValueKey('script-run-status')), findsOneWidget);
      expect(shell.disconnected, isFalse, reason: 'still running');

      // Esc asks too; Stop: the run ends as stopped and the panel closes.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await until(tester, find.text(en.scriptRunCloseTitle));
      await tester.tap(find.text(en.scriptRunStop).last);
      final outcome = (await settled(tester, going))!;
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('script-run-status')), findsNothing, reason: 'the panel closed');
      expect(outcome.record.endedAs, 'stopped');
      expect(shell.disconnected, isTrue);
      expect((await tester.runAsync(() => db.scriptsDao.getRecords('sc1')))!.single.endedAs, 'stopped');
      await takeDown(tester);
    });

    testWidgets('without Squeezed: the upgrade page, and nothing runs', (tester) async {
      final connector = TestConnector((_) async => ScriptedShell());
      await pumpApp(tester, overrides(pro: false, connector: connector));
      final script = (await tester.runAsync(() => keep("const s = await zest.session.open('h1');")))!;
      // Over at once: no dry run, no plan to wait on.
      expect(await settled(tester, startScript(at, script), limit: const Duration(seconds: 5)), isNull);
      await tester.pumpAndSettle();
      expect(find.text('the upgrade page'), findsOneWidget);
      expect(find.text(en.scriptPlanTitle), findsNothing);
      expect(connector.asked, 0);
      await takeDown(tester);
    });

    testWidgets("in a team's space: it says scripts run from Personal, and nothing runs", (tester) async {
      // Said on screen, as a phone says it (a computer's notification center is not in this app).
      debugTopSnackBarOnPhone = true;
      addTearDown(() => debugTopSnackBarOnPhone = null);
      await pumpApp(tester, [
        ...overrides(connector: TestConnector((_) async => ScriptedShell())),
        activeSpaceProvider.overrideWith((ref) => const OrchardSpace('o1')),
      ]);
      final script = (await tester.runAsync(() => keep("const s = await zest.session.open('h1');")))!;
      expect(await settled(tester, startScript(at, script), limit: const Duration(seconds: 5)), isNull);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text(en.scriptRunTeamSpace), findsOneWidget);
      expect(find.text(en.scriptPlanTitle), findsNothing);
      await takeDown(tester);
    });
  });
}
