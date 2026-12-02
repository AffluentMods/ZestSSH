// The button bar under a session's header (5.0): which bar shows, what each
// button does when pressed (a text typed as a snippet picked in the session
// is, after the same risky command check; a snippet run; an app action), that
// nothing runs while ZestSSH is locked, a button's menu, and the editor.
//
// The session is a stand-in with a real terminal: what a button types comes
// out of its terminal as it would go to its host.

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/button_bar/button_bar.dart';
import 'package:zestssh/features/button_bar/button_bar_providers.dart';
import 'package:zestssh/features/button_bar/button_bar_ui.dart';
import 'package:zestssh/features/button_bar/run_zest_action.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/shortcuts/shortcut_action.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/workflow.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/workflow_provider.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/ui/screens/terminal/widgets/terminal_soft_keyboard.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart' show debugTopSnackBarOnPhone;
import 'package:zestssh/utils/redactor.dart';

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

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The workflows, with a run noted in place of run.
class _Workflows extends WorkflowNotifier {
  _Workflows(super.dao, super.ref);

  final runs = <String>[];

  @override
  Future<WorkflowResult> runWorkflow(String workflowId, {bool unattended = false, Workflow? thisRun}) async {
    runs.add(workflowId);
    return WorkflowResult(
        workflowId: workflowId, workflowName: '', success: true, stepResults: const [], totalElapsed: Duration.zero);
  }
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
  final sent = StringBuffer();

  /// A widget's context and ref inside the app, to run an action as a button does.
  late BuildContext hereContext;
  late WidgetRef hereRef;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    debugTopSnackBarOnPhone = true;
    sent.clear();
  });

  tearDown(() async {
    debugTopSnackBarOnPhone = null;
    await db.close();
  });

  SessionState session({SessionStatus status = SessionStatus.connected}) {
    final terminal = Terminal();
    terminal.onOutput = sent.write;
    return SessionState(
      status: status,
      connectionId: 'h1',
      connectionLabel: 'web-01',
      host: '10.50.0.11',
      port: 22,
      username: 'deploy',
      session: TerminalSession(
        id: 's1',
        connectionId: 'h1',
        terminal: terminal,
        shell: _Shell(),
        startedAt: DateTime(2026, 11, 24, 9),
      ),
    );
  }

  const uptime = BarButton(id: 'up', label: 'Uptime', action: ZestAction.text('uptime', enter: true));
  const risky = BarButton(id: 'rm', label: 'Clean', action: ZestAction.text('rm -rf /var/www', enter: true));
  const typedOnly = BarButton(id: 'cd', label: 'Go to srv', action: ZestAction.text('cd /srv'));
  const snippet = BarButton(id: 'sn', label: 'Disk', action: ZestAction.snippet('snip-disk'));
  const gone = BarButton(id: 'gn', label: 'Gone', action: ZestAction.snippet('snip-gone'));
  const findButton = BarButton(id: 'fd', label: 'Find', action: ZestAction.app(ShortcutAction.findInTerminal));

  Future<(ProviderContainer, _Lock)> pump(
    WidgetTester tester, {
    Map<String, List<BarButton>> bars = const {'default': [uptime, risky, typedOnly, snippet, gone, findButton]},
    SessionStatus status = SessionStatus.connected,
    bool guard = true,
    bool phone = false,
    List<Override> extra = const [],
  }) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final lock = _Lock();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      activeSessionsProvider.overrideWith(_Sessions.new),
      isAppLockedProvider.overrideWith((ref) => lock),
      dangerousCommandProtectionProvider.overrideWith((ref) => guard),
      ...extra,
    ]);
    addTearDown(container.dispose);
    container.read(databaseSessionProvider.notifier).seed(db);
    final at = DateTime(2026, 11, 24);
    await tester.runAsync(() async {
      await db.into(db.connectionGroups).insert(ConnectionGroupsCompanion.insert(id: 'g1', name: 'Web', createdAt: at));
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'h1', label: 'web-01', host: '10.50.0.11', groupId: const Value('g1'), createdAt: at, updatedAt: at));
      await db.into(db.snippets).insert(SnippetsCompanion.insert(
          id: 'snip-disk', label: 'Disk', command: 'df -h', createdAt: at, updatedAt: at));
      for (final e in bars.entries) {
        await db.buttonBarsDao.put(e.key, encodeButtons(e.value));
      }
    });
    (container.read(activeSessionsProvider.notifier) as _Sessions).set({'s1': session(status: status)});
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: Column(children: [
            if (!phone) const ButtonBarStrip(sessionId: 's1'),
            Expanded(
              child: Consumer(builder: (context, ref, _) {
                hereContext = context;
                hereRef = ref;
                return const SizedBox.expand();
              }),
            ),
            // A phone's row of keys, with the session's bar as a page of it.
            if (phone)
              TerminalSoftKeyboard(
                onKey: (_) {},
                buttonsPage: (height) => ButtonBarKeysPage(sessionId: 's1', height: height),
              ),
          ]),
        ),
      ),
    ));
    await settle(tester);
    return (container, lock);
  }

  Finder button(String id) => find.byKey(ValueKey('button-bar-button-$id'));

  group('Which bar shows', () {
    testWidgets('none while there is no bar; the default bar while it has buttons', (tester) async {
      await pump(tester, bars: const {});
      expect(find.byKey(const ValueKey('button-bar-strip')), findsNothing, reason: 'hidden until a bar has buttons');
      await db.buttonBarsDao.put('default', encodeButtons([uptime]));
      await settle(tester);
      expect(find.byKey(const ValueKey('button-bar-strip')), findsOneWidget);
      expect(find.text('Uptime'), findsOneWidget);
    });

    testWidgets("the host's bar beats its group's, the group's beats the default bar", (tester) async {
      await pump(tester, bars: const {
        'default': [uptime],
        'group:g1': [snippet],
      });
      expect(find.text('Disk'), findsOneWidget);
      expect(find.text('Uptime'), findsNothing);
      await tester.runAsync(() => db.buttonBarsDao.put('host:h1', encodeButtons([findButton])));
      await settle(tester);
      expect(find.text('Find'), findsOneWidget);
      expect(find.text('Disk'), findsNothing);
    });

    testWidgets('hidden by its person, shown again by them, remembered on this device', (tester) async {
      final (container, _) = await pump(tester);
      container.read(buttonBarShownProvider.notifier).set(false);
      await settle(tester);
      expect(find.byKey(const ValueKey('button-bar-strip')), findsNothing);
      expect(prefs.getBool('button_bar_shown'), isFalse);
      container.read(buttonBarShownProvider.notifier).set(true);
      await settle(tester);
      expect(find.byKey(const ValueKey('button-bar-strip')), findsOneWidget);
    });

    testWidgets('nothing while ZestSSH is locked', (tester) async {
      final (_, lock) = await pump(tester);
      lock.set(true);
      await settle(tester);
      expect(find.byKey(const ValueKey('button-bar-strip')), findsNothing);
    });

    testWidgets('a label is masked in recording mode, as a snippet name is', (tester) async {
      addTearDown(() => Redactor.instance.enabled = false);
      const secret = BarButton(id: 'sec', label: 'deploy@db-prod-7.example.com', action: ZestAction.text('ls'));
      final (container, _) = await pump(tester, bars: const {'default': [secret]});
      expect(find.text('deploy@db-prod-7.example.com'), findsOneWidget);
      // Recording mode turned on, as its switch turns it on (the provider mirrors it into the Redactor).
      container.read(recordingModeProvider.notifier).state = true;
      Redactor.instance.enabled = true;
      await settle(tester);
      expect(find.text('deploy@db-prod-7.example.com'), findsNothing);
      expect(button('sec'), findsOneWidget);
    });
  });

  group('What a button does', () {
    testWidgets('a text is typed into the session, with its Enter where it says so', (tester) async {
      await pump(tester);
      await tester.tap(button('up'));
      await settle(tester);
      expect(sent.toString(), 'uptime\r');
      sent.clear();
      await tester.tap(button('cd'));
      await settle(tester);
      expect(sent.toString(), 'cd /srv', reason: 'no Enter where the button says none');
    });

    testWidgets('a risky text is asked about as a snippet is: Cancel types nothing, Run anyway types it',
        (tester) async {
      await pump(tester);
      await tester.tap(button('rm'));
      await settle(tester);
      expect(find.text(l10n.dangerRunAnyway), findsOneWidget);
      await tester.tap(find.text(l10n.cancel));
      await settle(tester);
      expect(sent.toString(), isEmpty);
      await tester.tap(button('rm'));
      await settle(tester);
      await tester.tap(find.text(l10n.dangerRunAnyway));
      await settle(tester);
      expect(sent.toString(), 'rm -rf /var/www\r');
    });

    testWidgets('with the check off, a risky text is typed with no question', (tester) async {
      await pump(tester, guard: false);
      await tester.tap(button('rm'));
      await settle(tester);
      expect(sent.toString(), 'rm -rf /var/www\r');
    });

    testWidgets('nothing runs while ZestSSH is locked', (tester) async {
      final (_, lock) = await pump(tester);
      lock.set(true);
      await settle(tester);
      expect(button('up'), findsNothing, reason: 'the bar is gone while locked');
      final ran = await runZestAction(hereContext, hereRef, uptime.action, sessionId: 's1');
      expect(ran, isFalse);
      await settle(tester);
      expect(sent.toString(), isEmpty);
    });

    testWidgets('a snippet runs as one picked in the session; one deleted says so', (tester) async {
      await pump(tester);
      await tester.tap(button('sn'));
      await settle(tester);
      expect(sent.toString(), 'df -h', reason: 'typed as a snippet is, Enter as Settings says (off by default)');
      sent.clear();
      await tester.tap(button('gn'));
      await settle(tester);
      expect(find.text(l10n.buttonBarSnippetGone), findsOneWidget);
      expect(sent.toString(), isEmpty);
    });

    testWidgets('an app action goes to the screen in front; where none takes it, that is said', (tester) async {
      final (container, _) = await pump(tester);
      final asked = <ShortcutAction>[];
      bool handler(ShortcutAction a) {
        asked.add(a);
        return true;
      }

      container.read(appActionRunnerProvider).add(handler);
      await tester.tap(button('fd'));
      await settle(tester);
      expect(asked, [ShortcutAction.findInTerminal]);
      expect(sent.toString(), isEmpty, reason: 'nothing is typed for an app action');
      container.read(appActionRunnerProvider).remove(handler);
      await tester.tap(button('fd'));
      await settle(tester);
      expect(find.text(l10n.buttonBarActionUnavailable(l10n.shortcutNameFindInTerminal)), findsOneWidget);
    });

    testWidgets("with two panes up, an app action of one session's bar goes to that session's screen", (tester) async {
      final (container, _) = await pump(tester);
      final asked = <String>[];
      bool own(ShortcutAction a) {
        asked.add('s1');
        return true;
      }

      bool other(ShortcutAction a) {
        asked.add('s2');
        return true;
      }

      final runner = container.read(appActionRunnerProvider);
      // The other pane's screen came up last (a tablet's split view).
      runner
        ..add(own, session: () => 's1')
        ..add(other, session: () => 's2');
      await tester.tap(button('fd'));
      await settle(tester);
      expect(asked, ['s1'], reason: "the other pane's screen took it and acted on its own session");
      // A handler of any session (a computer's shell) still answers where the session's own does not.
      runner.remove(own);
      asked.clear();
      bool shell(ShortcutAction a) {
        asked.add('any');
        return true;
      }

      runner.add(shell);
      await tester.tap(button('fd'));
      await settle(tester);
      expect(asked, ['any']);
      runner
        ..remove(other)
        ..remove(shell);
    });

    testWidgets('a workflow runs at the first press, before anything showed the list of workflows', (tester) async {
      late _Workflows workflows;
      const runFlow = BarButton(id: 'wf', label: 'Check', action: ZestAction.workflow('wf-check'));
      await tester.runAsync(() => db.workflowsDao.upsert(WorkflowNotifier.toCompanion(Workflow(
            id: 'wf-check',
            name: 'Health check',
            createdAt: DateTime(2026, 11, 24),
            steps: const [WorkflowStep(id: 's', type: WorkflowStepType.notify, command: 'done')],
          ))));
      await pump(tester, bars: const {'default': [runFlow]}, extra: [
        isProProvider.overrideWith((ref) => _Pro()),
        workflowsProvider.overrideWith((ref) => workflows = _Workflows(ref.watch(workflowsDaoProvider), ref)),
      ]);
      await tester.tap(button('wf'));
      await settle(tester);
      expect(find.text(l10n.buttonBarWorkflowGone), findsNothing, reason: 'the list was read only at the press, still empty');
      expect(workflows.runs, ['wf-check']);
    });

    testWidgets('a session that is not connected types nothing, and says so', (tester) async {
      await pump(tester, status: SessionStatus.disconnected);
      await tester.tap(button('up'));
      await settle(tester);
      expect(find.text(l10n.buttonBarNotConnected), findsOneWidget);
      expect(sent.toString(), isEmpty);
    });
  });

  testWidgets('on a phone the bar is a page of the key row, and its buttons run from there', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    await pump(tester, phone: true);
    tester.view.physicalSize = const Size(390, 844);
    await settle(tester);
    expect(button('up'), findsNothing, reason: 'the keys first');
    await tester.tap(find.byKey(const ValueKey('keys-row-button-bar')));
    await settle(tester);
    expect(button('up'), findsOneWidget);
    await tester.tap(button('up'));
    await settle(tester);
    expect(sent.toString(), 'uptime\r');
  });

  group("A button's menu and the editor", () {
    testWidgets('a right click offers Edit and Delete; Delete asks, then takes it off the bar', (tester) async {
      await pump(tester, bars: const {'default': [uptime, typedOnly]});
      await tester.tap(button('up'), buttons: kSecondaryMouseButton);
      await settle(tester);
      expect(find.text(l10n.buttonBarEditButton), findsOneWidget);
      await tester.tap(find.text(l10n.buttonBarDeleteButton));
      await settle(tester);
      expect(find.text(l10n.buttonBarDeleteTitle('Uptime')), findsOneWidget);
      await tester.tap(find.text(l10n.delete));
      await settle(tester);
      final kept = await tester.runAsync(() => db.buttonBarsDao.getById('default'));
      expect(decodeButtons(kept!.buttons), [typedOnly]);
      expect(sent.toString(), isEmpty, reason: 'the right click ran nothing');
    });

    testWidgets('the + adds a text button to the bar the session shows', (tester) async {
      await pump(tester, bars: const {'group:g1': [uptime]});
      await tester.tap(find.byKey(const ValueKey('button-bar-add')));
      await settle(tester);
      await tester.enterText(find.descendant(of: find.byKey(const ValueKey('button-bar-label')), matching: find.byType(TextField)), 'Logs');
      await tester.enterText(find.descendant(of: find.byKey(const ValueKey('button-bar-text')), matching: find.byType(TextField)), 'journalctl -f');
      await tester.tap(find.byKey(const ValueKey('button-bar-save')));
      await settle(tester);
      final row = await tester.runAsync(() => db.buttonBarsDao.getById('group:g1'));
      final buttons = decodeButtons(row!.buttons);
      expect(buttons, hasLength(2));
      expect(buttons.last.label, 'Logs');
      expect(buttons.last.action, const ZestAction.text('journalctl -f', enter: true));
      expect(await tester.runAsync(() => db.buttonBarsDao.getById('default')), isNull,
          reason: "the group's bar, the one shown, not the default bar");
    });

    testWidgets('a button saved with no label or no text is refused, saying why', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(const ValueKey('button-bar-add')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('button-bar-save')));
      await settle(tester);
      expect(find.text(l10n.buttonBarLabelNeeded), findsOneWidget);
      await tester.enterText(find.descendant(of: find.byKey(const ValueKey('button-bar-label')), matching: find.byType(TextField)), 'Empty');
      await tester.tap(find.byKey(const ValueKey('button-bar-save')));
      await settle(tester);
      expect(find.text(l10n.buttonBarTextNeeded), findsOneWidget);
    });

    testWidgets('the editor moves a button up and deletes another', (tester) async {
      await pump(tester, bars: const {'default': [uptime, typedOnly, snippet]});
      await tester.tap(button('up'), buttons: kSecondaryMouseButton);
      await settle(tester);
      await tester.tap(find.text(l10n.buttonBarEditBar));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('button-bar-up-sn')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('button-bar-delete-up')));
      await settle(tester);
      final row = await tester.runAsync(() => db.buttonBarsDao.getById('default'));
      expect([for (final b in decodeButtons(row!.buttons)) b.id], ['sn', 'cd']);
    });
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
