// Record as script (5.0), on screen: the session's menu and a phone's terminal menu start it and
// say Stop recording while it records; the strip under the session's header says it records, with
// Stop (the draft is shown: its text, the saved passwords to name, Delete draft) and Discard (asked
// first, nothing kept); a session it cannot record says why; without Squeezed nothing starts.

import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/script_recorder/script_recording_ui.dart';
import 'package:zestssh/features/script_recorder/script_recordings.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/snippet_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/ui/screens/desktop/widgets/session_chrome.dart';
import 'package:zestssh/ui/screens/terminal/widgets/terminal_toolbar.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart' show debugTopSnackBarOnPhone;
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  void set(Map<String, SessionState> s) => state = s;
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.pro);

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

const _prompt = r'deploy@web-01:~$ ';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final l10n = lookupAppLocalizations(const Locale('en'));
  late SharedPreferences prefs;
  late AppDatabase tree;
  late Terminal terminal;
  late BuildContext hereContext;
  late WidgetRef hereRef;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    L10nGlobal.update(l10n);
    debugTopSnackBarOnPhone = true;
    tree = AppDatabase.forTesting(NativeDatabase.memory());
  });
  tearDown(() async {
    debugTopSnackBarOnPhone = null;
    await tree.close();
  });

  SessionState session({String host = 'h1'}) {
    terminal = Terminal()..write(_prompt);
    return SessionState(
      status: SessionStatus.connected,
      connectionId: host,
      connectionLabel: 'web-01',
      host: '10.50.0.11',
      port: 22,
      username: 'deploy',
      session: TerminalSession(id: 's1', connectionId: host, terminal: terminal, shell: _Shell(), startedAt: DateTime(2026, 11, 24, 9)),
    );
  }

  Future<ProviderContainer> pump(WidgetTester tester, Widget child, {bool pro = true, String host = 'h1'}) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      activeSessionsProvider.overrideWith(_Sessions.new),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
      isProProvider.overrideWith((ref) => _Pro(pro)),
      snippetsProvider.overrideWith((ref) => Stream.value(const <Snippet>[])),
    ]);
    addTearDown(container.dispose);
    container.read(databaseSessionProvider.notifier).seed(tree);
    container.read(workTabsProvider);
    final at = DateTime(2026, 11, 24);
    await tester.runAsync(() async {
      await tree.into(tree.connections).insertOnConflictUpdate(ConnectionsCompanion.insert(
          id: 'h1', label: 'web-01', host: '10.50.0.11', createdAt: at, updatedAt: at));
      await tree.into(tree.connections).insertOnConflictUpdate(ConnectionsCompanion.insert(
          id: 'h-telnet', label: 'switch-01', host: '10.50.0.12', protocol: const Value('telnet'), createdAt: at, updatedAt: at));
    });
    (container.read(activeSessionsProvider.notifier) as _Sessions).set({'s1': session(host: host)});
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: Column(children: [
            const ScriptRecordingStrip(sessionId: 's1'),
            Align(alignment: Alignment.topLeft, child: child),
            Expanded(
              child: Consumer(builder: (context, ref, _) {
                hereContext = context;
                hereRef = ref;
                return const SizedBox.expand();
              }),
            ),
          ]),
        ),
      ),
    ));
    await tester.pump();
    return container;
  }

  /// A line typed into the session and echoed, as its shell would.
  void typeLine(ProviderContainer c, String line, {bool echo = true}) {
    final r = c.read(scriptRecordingsProvider.notifier);
    for (final ch in line.split('')) {
      r.typed('s1', ch, () => TerminalRecorderScreen(terminal));
      if (echo) {
        terminal.write(ch);
        r.output('s1', ch);
      }
    }
    r.typed('s1', '\r', () => TerminalRecorderScreen(terminal));
    terminal.write('\r\n');
    r.output('s1', '\r\n');
  }

  void show(ProviderContainer c, String text) {
    terminal.write(text);
    c.read(scriptRecordingsProvider.notifier).output('s1', text);
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets("the session's menu starts it, the strip says so, Stop shows the draft, Delete draft deletes it",
      (tester) async {
    final c = await pump(tester, SessionStatusChip(sessionId: 's1', sessionState: session()));
    expect(find.byKey(const ValueKey('record-strip-s1')), findsNothing);
    await tester.tap(find.byType(SessionStatusChip));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.recordStart));
    await settle(tester);
    expect(find.byKey(const ValueKey('record-strip-s1')), findsOneWidget);
    expect(find.text(l10n.recordStrip(0)), findsOneWidget);
    expect(find.text(l10n.recordStarted), findsOneWidget);
    // (The notice goes first: it is over the strip.)
    await tester.pump(const Duration(seconds: 8));
    await tester.pumpAndSettle();

    typeLine(c, 'sudo -k; sudo true');
    show(c, '[sudo] password for deploy: ');
    typeLine(c, 'hunter2-secret', echo: false);
    show(c, _prompt);
    await tester.pump();
    expect(find.text(l10n.recordStrip(2)), findsOneWidget);

    // The menu says Stop recording now.
    await tester.tap(find.byType(SessionStatusChip));
    await tester.pumpAndSettle();
    expect(find.text(l10n.recordStopMenu), findsOneWidget);
    await tester.tapAt(const Offset(5, 880));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('record-stop-s1')));
    await settle(tester);
    await tester.pumpAndSettle();
    expect(find.text(l10n.recordDraftTitle), findsOneWidget);
    expect(find.text(l10n.recordDraftSecrets(1)), findsOneWidget);
    final shown = tester.widget<SelectableText>(find.byKey(const ValueKey('recorded-draft-source'))).data!;
    expect(shown, contains('await s.send(zest.secret("saved password 1"));'));
    expect(shown, isNot(contains('hunter2')));
    expect(find.byKey(const ValueKey('record-strip-s1')), findsNothing);
    final drafts = await tester.runAsync(() => tree.scriptsDao.getDrafts());
    expect(drafts, hasLength(1));

    await tester.tap(find.text(l10n.recordDraftDelete));
    await settle(tester);
    await tester.pumpAndSettle();
    expect(await tester.runAsync(() => tree.scriptsDao.getDrafts()), isEmpty);
  });

  testWidgets('Scripts full: the draft is shown to copy, and why it was not kept in amber', (tester) async {
    final c = await pump(tester, const SizedBox());
    await tester.runAsync(() async {
      for (var i = 0; i < 20; i++) {
        await tree.scriptsDao.insertDraft(ScriptDraftsCompanion.insert(
            id: 'd$i', name: 'Disk $i', source: 'zest.log("x")', proposedBy: 'Claude Code', createdAt: DateTime(2026, 11, 24)));
      }
      await c.read(scriptRecordingsProvider.notifier).start('s1');
    });
    await tester.pump();
    typeLine(c, 'uptime');
    await tester.tap(find.byKey(const ValueKey('record-stop-s1')));
    await settle(tester);
    await tester.pumpAndSettle();
    expect(find.text(l10n.recordDraftNotKeptTitle), findsOneWidget);
    expect(find.byKey(const ValueKey('zest-callout')), findsOneWidget);
    expect(find.text(l10n.recordDraftsFull(20)), findsOneWidget);
    expect(find.text(l10n.recordDraftDelete), findsNothing);
    expect(tester.widget<SelectableText>(find.byKey(const ValueKey('recorded-draft-source'))).data, contains('uptime'));
  });

  testWidgets('Discard asks first, and keeps nothing', (tester) async {
    final c = await pump(tester, const SizedBox());
    await tester.runAsync(() => c.read(scriptRecordingsProvider.notifier).start('s1'));
    await tester.pump();
    typeLine(c, 'uptime');
    await tester.tap(find.byKey(const ValueKey('record-discard-s1')));
    await tester.pumpAndSettle();
    expect(find.text(l10n.recordDiscardTitle), findsOneWidget);
    await tester.tap(find.text(l10n.recordDiscard).last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('record-strip-s1')), findsNothing);
    expect(c.read(scriptRecordingsProvider.notifier).recording('s1'), isFalse);
    expect(await tester.runAsync(() => tree.scriptsDao.getDrafts()), isEmpty);
  });

  testWidgets('a session it cannot record (Telnet) says why, and nothing starts', (tester) async {
    final c = await pump(tester, const SizedBox(), host: 'h-telnet');
    await toggleScriptRecording(hereContext, hereRef, 's1');
    await settle(tester);
    expect(find.text(l10n.recordNotHere), findsOneWidget);
    expect(c.read(scriptRecordingsProvider.notifier).recording('s1'), isFalse);
  });

  testWidgets('without Squeezed nothing starts', (tester) async {
    final c = await pump(tester, const SizedBox(), pro: false);
    // (The upgrade page is the router's; here there is none to open.)
    try {
      await toggleScriptRecording(hereContext, hereRef, 's1');
    } catch (_) {/* no router in this test */}
    await settle(tester);
    expect(c.read(scriptRecordingsProvider.notifier).recording('s1'), isFalse);
  });

  testWidgets("a phone's terminal menu: Record as script, then Stop recording", (tester) async {
    debugTouchLayout = true;
    addTearDown(() => debugTouchLayout = null);
    var asked = 0;
    Widget toolbar(bool recording) => SizedBox(
          width: 400,
          child: TerminalToolbar(
            sessionId: 's1',
            status: SessionStatus.connected,
            onDisconnect: () {},
            onBack: () {},
            onSearch: () {},
            onRecordScript: () => asked++,
            recordingScript: recording,
          ),
        );
    await pump(tester, toolbar(false));
    await tester.tap(find.byIcon(LucideIcons.moreVertical));
    await tester.pumpAndSettle();
    expect(find.text(l10n.recordStart), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('toolbar-record-script')));
    await tester.pumpAndSettle();
    expect(asked, 1);
    await pump(tester, toolbar(true));
    await tester.tap(find.byIcon(LucideIcons.moreVertical));
    await tester.pumpAndSettle();
    expect(find.text(l10n.recordStopMenu), findsOneWidget);
  });
}
