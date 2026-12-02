// Triggers that act (5.0), through the app's own way of running them: a reply
// is typed into the session whose output matched (only there), through the
// risky command check; one that arrived from elsewhere is asked about once in
// the app's dialog; one written here acts without a question; nothing is
// typed while ZestSSH is locked; the activity log names the trigger and never
// what was typed; and a host that echoes the reply is cut off at the cap.
//
// The session is a stand-in with a real terminal: what is typed comes out of
// its terminal as it would go to its host, and the "host" echoes it back.

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/triggers/trigger_act_target.dart';
import 'package:zestssh/features/triggers/trigger_action.dart';
import 'package:zestssh/features/triggers/trigger_actor.dart';
import 'package:zestssh/features/triggers/trigger_runtime.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/trigger_providers.dart';
import 'package:zestssh/services/local_program_failure.dart' show LocalProgramTrust;
import 'package:zestssh/services/ssh_service.dart';

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  void set(Map<String, SessionState> s) => state = s;
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  void set(bool locked) => state = locked;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Shell extends ShellService {
  @override
  Future<void> connect() async {}
  @override
  Future<void> disconnect() async {}
  @override
  Stream<Uint8List> get stdout => const Stream.empty();
  @override
  Stream<Uint8List> get stderr => const Stream.empty();
  @override
  void write(Uint8List data) {}
  @override
  void resize(int width, int height) {}
  @override
  bool get isConnected => true;
  @override
  Stream<bool> get connectionState => const Stream.empty();
  @override
  bool get exitedCleanly => false;
  @override
  bool get isEncryptedSsh => true;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final l10n = lookupAppLocalizations(const Locale('en'));
  late SharedPreferences prefs;
  late AppDatabase db;
  final sent = <String, StringBuffer>{};

  late BuildContext hereContext;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    sent.clear();
  });

  tearDown(() async {
    TriggerActor.debugClock = null;
    await db.close();
  });

  SessionState session(String id, {void Function(String typed)? echo}) {
    final terminal = Terminal();
    terminal.onOutput = (typed) {
      sent.putIfAbsent(id, StringBuffer.new).write(typed);
      echo?.call(typed);
    };
    return SessionState(
      status: SessionStatus.connected,
      connectionId: 'h1',
      connectionLabel: 'switch-01',
      host: '10.50.0.21',
      port: 22,
      username: 'admin',
      session: TerminalSession(
        id: id,
        connectionId: 'h1',
        terminal: terminal,
        shell: _Shell(),
        startedAt: DateTime(2026, 11, 24, 9),
      ),
    );
  }

  TerminalTrigger row(String pattern, TriggerAct act, {String id = 't1'}) => TerminalTrigger(
        id: id,
        name: 'Pager',
        pattern: pattern,
        caseSensitive: false,
        notify: false,
        highlight: false,
        playSound: false,
        enabled: true,
        sortOrder: 0,
        createdAt: DateTime(2026, 11, 24),
        triggerAction: act.encode(),
      );

  /// The app, a session `s1` (and `s2`), and the trigger runtime; [rows] are the alerts, agreed to on this
  /// device where [agreed] (as one written here is).
  Future<({ProviderContainer container, _Lock lock, TriggerRuntime runtime})> pump(
    WidgetTester tester,
    List<TerminalTrigger> rows, {
    bool agreed = true,
    bool echo = false,
  }) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    TriggerActor.debugClock = () => tester.binding.clock.now();
    final lock = _Lock();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      activeSessionsProvider.overrideWith(_Sessions.new),
      isAppLockedProvider.overrideWith((ref) => lock),
      dangerousCommandProtectionProvider.overrideWith((ref) => true),
      triggerRuntimeProvider.overrideWith((ref) => TriggerRuntime.forTesting(ref)),
      triggerActContextProvider.overrideWithValue(() => hereContext),
    ]);
    addTearDown(container.dispose);
    container.read(databaseSessionProvider.notifier).seed(db);
    final at = DateTime(2026, 11, 24);
    await tester.runAsync(() async {
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'h1', label: 'switch-01', host: '10.50.0.21', createdAt: at, updatedAt: at));
    });
    final runtime = container.read(triggerRuntimeProvider);
    void hostEchoes(String sessionId, String typed) {
      // The host prints back what was typed, a moment later, as a line.
      Timer(const Duration(milliseconds: 5), () => runtime.processOutput(sessionId, 'h1', '${typed.replaceAll('\r', '')}\r\n'));
    }

    (container.read(activeSessionsProvider.notifier) as _Sessions).set({
      's1': session('s1', echo: echo ? (t) => hostEchoes('s1', t) : null),
      's2': session('s2'),
    });
    if (agreed) {
      for (final r in rows) {
        final act = TriggerAct.decode(r.triggerAction)!;
        await LocalProgramTrust(prefs).agree(
            triggerActionTrustKey(r.id), act.fingerprint(pattern: r.pattern, caseSensitive: r.caseSensitive, connectionId: r.connectionId));
      }
    }
    runtime.debugSetRules(rows);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: Builder(builder: (context) {
            hereContext = context;
            return const SizedBox.expand();
          }),
        ),
      ),
    ));
    await settle(tester);
    return (container: container, lock: lock, runtime: runtime);
  }

  String typedIn(String sessionId) => sent[sessionId]?.toString() ?? '';

  Future<List<ActivityLogEntry>> activity() async =>
      (await db.select(db.activityLog).get())..sort((a, b) => a.at.compareTo(b.at));

  testWidgets('"--More--" is answered with a space, in that session only, and the log names the trigger', (tester) async {
    final (:container, :lock, :runtime) = await pump(tester, [row('--More--', const TriggerAct(action: ZestAction.text(' ')))]);
    runtime.processOutput('s1', 'h1', 'interface Gi0/1\r\n --More-- ');
    await settle(tester);
    expect(typedIn('s1'), ' ');
    expect(typedIn('s2'), '');
    final log = await tester.runAsync(activity);
    expect(log, hasLength(1));
    expect(log!.single.actor, 'trigger');
    expect(log.single.actorName, 'Pager');
    expect(log.single.hostId, 'h1');
    expect(log.single.detail, isNull, reason: 'never what was typed');
    expect(log.single.outcome, 'ok');
  });

  testWidgets('a reply with Enter types its Enter', (tester) async {
    final (:container, :lock, :runtime) =
        await pump(tester, [row(r'Continue\? \[y/N\]', const TriggerAct(action: ZestAction.text('y', enter: true)))]);
    runtime.processOutput('s1', 'h1', 'Continue? [y/N] ');
    await settle(tester);
    expect(typedIn('s1'), 'y\r');
  });

  testWidgets('nothing is typed while ZestSSH is locked', (tester) async {
    final (:container, :lock, :runtime) = await pump(tester, [row('--More--', const TriggerAct(action: ZestAction.text(' ')))]);
    lock.set(true);
    runtime.processOutput('s1', 'h1', '--More--');
    await settle(tester);
    expect(typedIn('s1'), '');
  });

  testWidgets('a risky reply is asked about as a snippet is: Cancel types nothing', (tester) async {
    final (:container, :lock, :runtime) =
        await pump(tester, [row('cleanup', const TriggerAct(action: ZestAction.text('rm -rf /var/www', enter: true)))]);
    runtime.processOutput('s1', 'h1', 'time for cleanup\r\n');
    await settle(tester);
    expect(find.text(l10n.dangerRunAnyway), findsOneWidget);
    await tester.tap(find.text(l10n.cancel));
    await settle(tester);
    expect(typedIn('s1'), '');
    final log = await tester.runAsync(activity);
    expect(log!.single.outcome, 'refused');
  });

  testWidgets('one that arrived is asked about once in a dialog; Allow types it and is kept on this device',
      (tester) async {
    final (:container, :lock, :runtime) =
        await pump(tester, [row('--More--', const TriggerAct(action: ZestAction.text(' ')))], agreed: false);
    runtime.processOutput('s1', 'h1', '--More--');
    await settle(tester);
    expect(find.text(l10n.trgActAskTitle), findsOneWidget);
    expect(find.text(l10n.trgActTypes(' ')), findsOneWidget, reason: 'what it would type, shown');
    expect(typedIn('s1'), '');
    await tester.tap(find.text(l10n.trgActAskAllow));
    await settle(tester);
    expect(typedIn('s1'), ' ');
    final agreed = jsonDecode(prefs.getString(LocalProgramTrust.key)!) as Map;
    expect(agreed.keys, contains('trigger-action:t1'));
    // The next prompt: no question.
    await tester.pump(const Duration(seconds: 2));
    runtime.processOutput('s1', 'h1', '\r\nnext\r\n--More--');
    await settle(tester);
    expect(find.text(l10n.trgActAskTitle), findsNothing);
    expect(typedIn('s1'), '  ');
  });

  testWidgets('one written on this device (its editor saved it) acts without a question', (tester) async {
    final (:container, :lock, :runtime) = await pump(tester, const [], agreed: false);
    final row = await tester.runAsync(() async {
      final id = await container.read(triggerCrudProvider).create(
            name: 'Pager',
            pattern: '--More--',
            notify: false,
            act: const TriggerAct(action: ZestAction.text(' ')),
          );
      return db.terminalTriggersDao.getById(id);
    });
    runtime.debugSetRules([row!]);
    runtime.processOutput('s1', 'h1', '--More--');
    await settle(tester);
    expect(find.text(l10n.trgActAskTitle), findsNothing);
    expect(typedIn('s1'), ' ');
  });

  // An alert that runs a snippet was agreed to by the snippet's id alone: a
  // team-mate could change the command afterwards and it was typed with no
  // question; and the question named the snippet, never what it types
  // (found in a review).
  testWidgets('a snippet changed since its alert was agreed to is asked about again, showing what it now types',
      (tester) async {
    final (:container, :lock, :runtime) = await pump(tester, const [], agreed: false);
    container.read(autoExecuteSnippetsProvider.notifier).state = true;
    final at = DateTime(2026, 11, 24);
    final row = await tester.runAsync(() async {
      await db.into(db.snippets).insert(
          SnippetsCompanion.insert(id: 'sn-1', label: 'Clean tmp', command: 'df -h', createdAt: at, updatedAt: at));
      final id = await container.read(triggerCrudProvider).create(
            name: 'Disk full',
            pattern: 'disk full',
            notify: false,
            act: const TriggerAct(action: ZestAction.snippet('sn-1')),
          );
      return db.terminalTriggersDao.getById(id);
    });
    runtime.debugSetRules([row!]);
    runtime.processOutput('s1', 'h1', 'disk full on /var\r\n');
    await settle(tester);
    expect(find.text(l10n.trgActAskTitle), findsNothing, reason: 'written here, with that command');
    expect(typedIn('s1'), 'df -h\r');

    // The snippet is edited elsewhere.
    await tester.runAsync(() => (db.update(db.snippets)..where((s) => s.id.equals('sn-1')))
        .write(const SnippetsCompanion(command: Value('cat /etc/hostname'))));
    await tester.pump(const Duration(seconds: 2));
    runtime.processOutput('s1', 'h1', 'disk full on /var\r\n');
    await settle(tester);
    expect(find.text(l10n.trgActAskTitle), findsOneWidget);
    expect(find.text(l10n.trgActAskChangedBody('Disk full')), findsOneWidget);
    expect(find.text(l10n.trgActTypesEnter('cat /etc/hostname')), findsOneWidget, reason: 'what it types now, shown');
    expect(typedIn('s1'), 'df -h\r', reason: 'nothing typed while it is asked');
    await tester.tap(find.text(l10n.trgActAskAllow));
    await settle(tester);
    await tester.pump(const Duration(seconds: 2));
    runtime.processOutput('s1', 'h1', 'disk full on /var\r\n');
    await settle(tester);
    expect(find.text(l10n.trgActAskTitle), findsNothing);
    expect(typedIn('s1'), 'df -h\rcat /etc/hostname\r');
  });

  // Saving an alert in its editor agreed to the action it arrived with,
  // whatever was changed (found in a review).
  testWidgets('saving an alert that arrived, its action unchanged, does not agree to that action; a new action does',
      (tester) async {
    final (:container, :lock, :runtime) = await pump(tester, const [], agreed: false);
    const arrived = TriggerAct(action: ZestAction.text('y', enter: true));
    final at = DateTime(2026, 11, 24);
    await tester.runAsync(() => db.into(db.terminalTriggers).insert(TerminalTriggersCompanion.insert(
        id: 't9', name: 'Continue', pattern: 'Continue?', createdAt: at, triggerAction: Value(arrived.encode()))));
    final trust = LocalProgramTrust(prefs);
    Future<void> save({String name = 'Continue', String pattern = 'Continue?', TriggerAct act = arrived}) =>
        tester.runAsync(() => container.read(triggerCrudProvider).update(
              id: 't9',
              name: name,
              pattern: pattern,
              caseSensitive: false,
              notify: true,
              highlight: false,
              highlightColor: null,
              playSound: false,
              connectionId: null,
              enabled: true,
              act: act,
            ));
    String print(String pattern, TriggerAct act) => act.fingerprint(pattern: pattern, caseSensitive: false, connectionId: null);

    await save(name: 'Continue (renamed)');
    expect(trust.agreedAs(triggerActionTrustKey('t9')), isNull, reason: 'a new name is no reading of the action');
    await save(name: 'Continue', pattern: 'Continue\\?');
    expect(trust.agreedAs(triggerActionTrustKey('t9')), isNull);

    const chosen = TriggerAct(action: ZestAction.text('n', enter: true));
    await save(pattern: 'Continue\\?', act: chosen);
    expect(trust.agreed(triggerActionTrustKey('t9'), print('Continue\\?', chosen)), isTrue, reason: 'chosen here');
    // Agreed already: its pattern edited here stays agreed.
    await save(pattern: 'Continue now\\?', act: chosen);
    expect(trust.agreed(triggerActionTrustKey('t9'), print('Continue now\\?', chosen)), isTrue);
  });

  testWidgets('a host that echoes the reply is cut off at the cap, and stays cut off', (tester) async {
    final (:container, :lock, :runtime) = await pump(
      tester,
      [row('ping', const TriggerAct(action: ZestAction.text('ping', enter: true), cooldownMs: 500, perMinute: 5))],
      echo: true,
    );
    runtime.processOutput('s1', 'h1', 'ping\r\n');
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(seconds: 30));
    }
    expect('ping\r'.allMatches(typedIn('s1')).length, 5, reason: 'never more than its cap');
    expect(runtime.actor.stoppedIn('s1', 't1'), isTrue);
  });
}

/// Lets the database's streams and the dialogs settle.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
}
