import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/ai/ai_conversation.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/features/ai/widgets/ai_panel.dart';
import 'package:zestssh/features/ai/widgets/ai_window.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart' show McpCaller;
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/mcp/widgets/mcp_dialogs.dart';
import 'package:zestssh/features/screens/window/view_windows.dart';
import 'package:zestssh/features/notifications/notification_center.dart' show notificationCenterProvider;
import 'package:zestssh/features/scripting/script_runs.dart' show scriptConnectorProvider;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart' show terminalKeyboardAskProvider;
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/ui/screens/desktop/focus_mode.dart' show focusModeProvider;
import 'package:zestssh/features/mcp/widgets/mcp_question_dialog.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import '../scripting/script_test_support.dart' show TestConnector;
import 'ai_test_support.dart';

/// The AI panel in a window of its own (5.3, the test agreed in the 5.2 huddle): an answer being
/// written goes on in the window with nothing shown twice, each question is answered once wherever
/// it is answered (in the window, and in the dock after Dock it back, one still open as it moves),
/// and docked back the keyboard is the terminal's again. The window is a view of the main window's
/// engine under the same providers; here the runner's channel is a stand-in and the window's app is
/// drawn below the main window's, as ViewWindowsHost draws it beside it. Hosts are made up.

class _Shell extends ShellService {
  _Shell(this.terminal);

  final Terminal terminal;
  final typed = <String>[];

  @override
  Future<void> connect() async {}
  @override
  Future<void> disconnect() async {}
  @override
  Stream<Uint8List> get stdout => const Stream.empty();
  @override
  Stream<Uint8List> get stderr => const Stream.empty();
  @override
  void write(Uint8List data) {
    typed.add(utf8.decode(data));
    terminal.write('${utf8.decode(data).replaceAll('\r', '')}\r\n ok\r\n\$ ');
  }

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

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The terminal in front: it takes the keyboard when asked (as a tab's terminal does) and keeps the
/// keys it is given.
class _Terminal extends ConsumerWidget {
  const _Terminal({required this.node, required this.keys});

  final FocusNode node;
  final List<String> keys;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(terminalKeyboardAskProvider, (_, _) => node.requestFocus());
    return Focus(
      focusNode: node,
      onKeyEvent: (_, e) {
        if (e is KeyDownEvent) keys.add(e.logicalKey.keyLabel);
        return KeyEventResult.handled;
      },
      child: const SizedBox.expand(),
    );
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const channel = MethodChannel('test/ai_view_windows');
  late ProviderContainer container;
  late AppDatabase tree;
  late _Shell shell;
  late FakeAiClient fake;
  late ViewWindows windows;
  late List<MethodCall> calls;
  late int forward;
  late FocusNode terminalFocus;
  late List<String> terminalKeys;
  List<Object?>? monitorsAnswer;
  Map<String, Object?>? frameAnswer;
  var openFails = false;
  final navigatorKey = GlobalKey<NavigatorState>();

  /// Every count of panels shown, and whether a question of the in-app AI was open at the time.
  late List<(int, bool)> shownCounts;

  Future<void> settle(WidgetTester tester, [int rounds = 15]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  setUp(() {
    calls = [];
    forward = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'open' => openFails ? throw PlatformException(code: 'no-window') : {'id': 1000, 'viewId': 7},
        'monitors' => monitorsAnswer,
        'frame' => frameAnswer,
        _ => null,
      };
    });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    debugTouchLayout = null;
    monitorsAnswer = null;
    frameAnswer = null;
    openFails = false;
  });

  Future<void> start(WidgetTester tester,
      {bool popOutWindows = true,
      List<Object> replies = const [],
      Map<String, Object> prefsAt = const {},
      List<Override> overrides = const []}) async {
    mcpBringWindowForward = () async {};
    FlutterSecureStorage.setMockInitialValues({aiSecretName(AiProviderKind.anthropic): 'sk-ant-window-test-key-41cd'});
    SharedPreferences.setMockInitialValues({'mcp_host_scopes': '{"ZestSSH AI":{"kind":"all"}}', ...prefsAt});
    final prefs = await SharedPreferences.getInstance();
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(tree.close);
    fake = FakeAiClient(replies);
    windows = ViewWindows(channel: channel, viewOf: (id) => tester.view);
    container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-me', email: 'me@example.com')),
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro(true)),
      scriptConnectorProvider.overrideWithValue(TestConnector((_) => throw StateError('nothing is opened here'))),
      mcpNavigatorProvider.overrideWithValue(() => null),
      aiClientFactoryProvider.overrideWithValue((kind, {required key, baseUrl}) => fake),
      aiViewWindowsProvider.overrideWithValue(popOutWindows ? windows : null),
      aiMainWindowForwardProvider.overrideWithValue(() async => forward++),
      ...overrides,
    ]);
    addTearDown(container.dispose);
    shownCounts = [];
    container.listen<int>(inAppQuestionsShownProvider, (_, n) {
      final r = container.read(mcpRequestProvider);
      shownCounts.add((n, r != null && r.isOpen && inlineQuestion(r)));
    });
    container.read(databaseSessionProvider.notifier).seed(tree);
    final at = DateTime(2026, 11, 1);
    await tester.runAsync(() => tree.into(tree.connections).insert(
        ConnectionsCompanion.insert(id: 'h1', label: 'web-01', host: '10.50.0.11', createdAt: at, updatedAt: at)));
    final terminal = Terminal()..write('\$ ');
    shell = _Shell(terminal);
    container.read(activeSessionsProvider.notifier).state = {
      's1': SessionState(
        status: SessionStatus.connected,
        connectionId: 'h1',
        connectionLabel: 'web-01',
        host: '10.50.0.11',
        port: 22,
        session: TerminalSession(id: 's1', connectionId: 'h1', terminal: terminal, shell: shell, startedAt: at),
      ),
    };
    container.read(isAppLockedProvider.notifier).state = false;
    container.read(aiPanelOpenProvider.notifier).state = true;
    terminalFocus = FocusNode(debugLabel: 'terminal');
    addTearDown(terminalFocus.dispose);
    terminalKeys = [];
    await tester.binding.setSurfaceSize(const Size(1000, 1500));
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: Column(children: [
        // The main window: a terminal, and the AI dock beside it while it is open.
        Expanded(
          child: MaterialApp(
            navigatorKey: navigatorKey,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Consumer(builder: (context, ref, _) {
              // Questions the panels do not answer come up in a dialog here, as the app's root does.
              answerMcpRequests(ref, () => navigatorKey.currentContext);
              return Scaffold(
                body: Row(children: [
                  Expanded(child: _Terminal(node: terminalFocus, keys: terminalKeys)),
                  // As the desktop shell: no dock in focus mode (unmounted, not hidden).
                  if (!ref.watch(focusModeProvider) && ref.watch(aiPanelOpenProvider)) const AiDock(),
                ]),
              );
            }),
          ),
        ),
        // The windows this engine draws (ViewWindowsHost draws each in its own view).
        SizedBox(
          height: 700,
          child: ValueListenableBuilder<Map<int, ViewWindow>>(
            valueListenable: windows.windows,
            builder: (_, open, _) => open.isEmpty ? const SizedBox.shrink() : open.values.single.child,
          ),
        ),
      ]),
    ));
    await settle(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    container.read(activeSessionsProvider.notifier).state = {};
    await tester.pump(const Duration(minutes: 10));
    await tester.binding.setSurfaceSize(null);
  }

  Finder inWindow(Finder what) => find.descendant(of: find.byType(AiWindowHome), matching: what);
  Finder inDock(Finder what) => find.descendant(of: find.byType(AiDock), matching: what);
  Finder answer(String text) => find.textContaining(text, findRichText: true);

  /// No question went to a dialog, and while one was open the panels shown never fell to none.
  void answeredOnCardsOnly() {
    expect(navigatorKey.currentState!.canPop(), isFalse, reason: 'no dialog came up in the main window');
    expect(shownCounts.where((c) => c.$1 == 0 && c.$2), isEmpty,
        reason: 'a question open while the panel moved was never left with no panel to show it');
  }

  testWidgets('an answer streams, the panel pops out mid-answer and the answer goes on in the window, shown once; a '
      'question is answered in the window, another is still open as it docks back and is answered in the dock, each '
      'once; docked back the main window comes forward and the terminal has the keyboard', (tester) async {
    await start(tester);
    expect(inDock(find.byKey(const ValueKey('ai-pop-out'))), findsOneWidget);

    // An answer starts streaming in the dock.
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'How long has web-01 been up?');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    expect(fake.held, hasLength(1));
    fake.held[0].add(const AiTextDelta('Let me look at '));
    await settle(tester);
    expect(inDock(answer('Let me look at')), findsOneWidget);

    // Something written and not sent goes along.
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'and the disk');
    await tester.pump();

    // Pop out, mid-answer.
    await tester.tap(find.byKey(const ValueKey('ai-pop-out')));
    await settle(tester);
    expect(calls.map((c) => c.method), containsAllInOrder(['open', 'place']));
    expect(windows.windows.value.keys, [1000]);
    expect(container.read(aiWindowProvider), isTrue);
    expect(inDock(find.byKey(const ValueKey('ai-in-own-window'))), findsOneWidget, reason: 'the dock says where it is');
    expect(inDock(find.byKey(const ValueKey('ai-input'))), findsNothing, reason: 'nothing stale in the dock');
    expect(inDock(find.byKey(const ValueKey('ai-pop-out'))), findsNothing);
    expect(answer('Let me look at'), findsOneWidget, reason: 'the answer so far, in the window only');
    expect(inWindow(answer('Let me look at')), findsOneWidget);
    expect(tester.widget<TextField>(inWindow(find.byKey(const ValueKey('ai-input')))).controller!.text, 'and the disk');

    // The answer goes on in the window: one answer, written on.
    fake.held[0]
      ..add(const AiTextDelta('its uptime.'))
      ..add(AiReplyDone(toolReply([call('t1', 'run_command', {'session_id': 's1', 'command': 'uptime', 'wait_seconds': 0})],
          text: 'Let me look at its uptime.')));
    await settle(tester);
    expect(inWindow(answer('Let me look at its uptime.')), findsOneWidget);
    expect(answer('Let me look at'), findsOneWidget);
    expect(container.read(aiConversationProvider).items.whereType<AiAnswerItem>(), hasLength(1), reason: 'no duplicate');
    expect(container.read(aiConversationProvider).items.whereType<AiUserItem>(), hasLength(1));

    // Its question is answered in the window.
    expect(inWindow(find.byKey(const ValueKey('ai-allow-t1'))), findsOneWidget);
    final first = container.read(mcpRequestProvider)!;
    await tester.tap(inWindow(find.byKey(const ValueKey('ai-allow-t1'))));
    await settle(tester);
    expect(first.isOpen, isFalse, reason: 'answered');
    expect(await first.answer, isTrue);
    expect(shell.typed, ['uptime\r']);

    // The next question comes while the panel is in the window, and is still open as it docks back.
    expect(fake.held, hasLength(2));
    fake.held[1].add(AiReplyDone(
        toolReply([call('t2', 'run_command', {'session_id': 's1', 'command': 'df -h', 'wait_seconds': 0})])));
    await settle(tester);
    expect(inWindow(find.byKey(const ValueKey('ai-allow-t2'))), findsOneWidget);
    final second = container.read(mcpRequestProvider)!;
    expect(second.isOpen, isTrue);

    // Dock it back (the window's header).
    expect(terminalFocus.hasPrimaryFocus, isFalse);
    await tester.tap(find.byKey(const ValueKey('ai-dock-back')));
    await settle(tester);
    expect(windows.windows.value, isEmpty);
    expect(calls.last.method, 'close');
    expect(calls.last.arguments, {'id': 1000});
    expect(container.read(aiWindowProvider), isFalse);
    expect(forward, 1, reason: 'the main window comes forward');
    expect(terminalFocus.hasPrimaryFocus, isTrue, reason: 'typing goes back to the terminal');
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    expect(terminalKeys, ['A']);

    // The open question is in the dock now, once, and answered there.
    expect(second.isOpen, isTrue);
    expect(find.byKey(const ValueKey('ai-allow-t2')), findsOneWidget);
    expect(answer('Let me look at its uptime.'), findsOneWidget);
    expect(tester.widget<TextField>(inDock(find.byKey(const ValueKey('ai-input')))).controller!.text, 'and the disk');
    await tester.tap(find.byKey(const ValueKey('ai-allow-t2')));
    await settle(tester);
    expect(second.isOpen, isFalse, reason: 'answered');
    expect(await second.answer, isTrue);
    expect(shell.typed, ['uptime\r', 'df -h\r'], reason: 'each command run once');
    fake.held[2]
      ..add(const AiTextDelta('Up 3 days; the disk is fine.'))
      ..add(AiReplyDone(textReply('Up 3 days; the disk is fine.')));
    await settle(tester);
    expect(answer('Up 3 days; the disk is fine.'), findsOneWidget);
    expect(container.read(aiConversationProvider).running, isFalse);
    answeredOnCardsOnly();
    await finish(tester);
  });

  testWidgets('the window\'s own close button docks the panel back, with a question still open on it, and the '
      'terminal takes the keyboard', (tester) async {
    await start(tester, replies: [
      toolReply([call('t1', 'run_command', {'session_id': 's1', 'command': 'uptime', 'wait_seconds': 0})]),
      textReply('Up 3 days.'),
    ]);
    await tester.tap(find.byKey(const ValueKey('ai-pop-out')));
    await settle(tester);
    await tester.enterText(inWindow(find.byKey(const ValueKey('ai-input'))), 'Is web-01 up?');
    await tester.pump();
    await tester.tap(inWindow(find.byKey(const ValueKey('ai-send'))));
    await settle(tester);
    expect(inWindow(find.byKey(const ValueKey('ai-allow-t1'))), findsOneWidget);
    final question = container.read(mcpRequestProvider)!;

    // Closed by its person with the window's X: the runner asks.
    container.read(aiPanelOpenProvider.notifier).state = false;
    await tester.pump();
    final asked = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('closeRequested', {'id': 1000})),
      (_) {},
    );
    await settle(tester);
    await asked;
    expect(windows.windows.value, isEmpty);
    expect(calls.last.method, 'close');
    expect(container.read(aiWindowProvider), isFalse);
    expect(container.read(aiPanelOpenProvider), isTrue, reason: 'back in its dock, which opens again');
    expect(forward, 1);
    expect(terminalFocus.hasPrimaryFocus, isTrue);
    expect(question.isOpen, isTrue);
    await tester.tap(inDock(find.byKey(const ValueKey('ai-allow-t1'))));
    await settle(tester);
    expect(question.isOpen, isFalse, reason: 'answered');
    expect(await question.answer, isTrue);
    expect(shell.typed, ['uptime\r']);
    expect(answer('Up 3 days.'), findsOneWidget);
    answeredOnCardsOnly();
    await finish(tester);
  });

  testWidgets('a window that could not be opened is said, and the panel stays in the dock', (tester) async {
    openFails = true;
    await start(tester);
    await tester.tap(find.byKey(const ValueKey('ai-pop-out')));
    await settle(tester);
    expect(inDock(find.byKey(const ValueKey('ai-input'))), findsOneWidget);
    expect(windows.windows.value, isEmpty);
    expect(container.read(notificationCenterProvider).history.map((n) => n.title).join(' ') +
        [for (final t in tester.widgetList<Text>(find.byType(Text))) t.data ?? ''].join(' '),
        contains('Could not open a new window'));
    await finish(tester);
  });

  testWidgets('Dock it back in the dock while the panel is in its window brings it back too', (tester) async {
    await start(tester);
    await tester.tap(find.byKey(const ValueKey('ai-pop-out')));
    await settle(tester);
    // Pop out again (its shortcut pressed twice): the window it has comes forward, no second one.
    expect(await tester.runAsync(() => container.read(aiWindowProvider.notifier).popOut()), isTrue);
    expect(calls.where((c) => c.method == 'open'), hasLength(1));
    expect(calls.last.method, 'focus');
    await tester.tap(find.byKey(const ValueKey('ai-dock-back-here')));
    await settle(tester);
    expect(windows.windows.value, isEmpty);
    expect(inDock(find.byKey(const ValueKey('ai-input'))), findsOneWidget);
    expect(terminalFocus.hasPrimaryFocus, isTrue);
    await finish(tester);
  });

  testWidgets('no Pop out on a phone or a tablet, nor where windows of their own have engines of their own (macOS, '
      'Linux)', (tester) async {
    debugTouchLayout = true;
    await start(tester);
    expect(find.byType(AiDock), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-pop-out')), findsNothing);
    expect(container.read(aiPopOutOfferedProvider), isFalse);
    await finish(tester);

    debugTouchLayout = null;
    await start(tester, popOutWindows: false);
    expect(find.byKey(const ValueKey('ai-pop-out')), findsNothing);
    expect(await container.read(aiWindowProvider.notifier).popOut(), isFalse);
    expect(calls, isEmpty);
    await finish(tester);
  });

  // ── 5.3 follow-ups ──────────────────────────────────────────────────

  Finder inWindowApp(Finder what) => find.descendant(of: find.byType(AiWindowApp), matching: what);

  McpRunRequest otherAppRun() => McpRunRequest(
        caller: McpCaller(
            name: 'Claude Code', label: 'Claude Code', tokenId: '0123456789abcdef', arrivedAt: DateTime.now()),
        hostName: 'web-01',
        command: 'sudo systemctl restart nginx',
        dangers: const [],
      );

  testWidgets('another AI app\'s question while the panel is in its window and that window is behind: its dialog comes '
      'up in the AI window, brought forward, never in the main window; answered once', (tester) async {
    await start(tester, overrides: [mcpWindowFocusedProvider.overrideWithValue(() async => false)]);
    await tester.tap(find.byKey(const ValueKey('ai-pop-out')));
    await settle(tester);
    calls.clear();
    final request = otherAppRun();
    final answered = askMcp(container.read, request);
    await settle(tester);
    expect(navigatorKey.currentState!.canPop(), isFalse, reason: 'no dialog in the main window');
    expect(inWindowApp(find.byType(McpQuestionDialog)), findsOneWidget, reason: 'the dialog is in the AI window');
    expect(calls.map((c) => c.method), contains('focus'), reason: 'the AI window is brought forward');
    final en = lookupAppLocalizations(const Locale('en'));
    await tester.tap(inWindowApp(find.text(en.mcpDeny)));
    await settle(tester);
    expect(request.isOpen, isFalse);
    expect(await answered, isFalse);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(McpQuestionDialog), findsNothing);
    await finish(tester);
  });

  testWidgets('docked back in focus mode: focus mode ends, as for any dock opened in it, and a question still open is '
      'on its card in the dock, not in a dialog', (tester) async {
    await start(tester, replies: [
      toolReply([call('t1', 'run_command', {'session_id': 's1', 'command': 'uptime', 'wait_seconds': 0})]),
      textReply('Up 3 days.'),
    ]);
    await tester.tap(find.byKey(const ValueKey('ai-pop-out')));
    await settle(tester);
    await tester.enterText(inWindow(find.byKey(const ValueKey('ai-input'))), 'Is web-01 up?');
    await tester.pump();
    await tester.tap(inWindow(find.byKey(const ValueKey('ai-send'))));
    await settle(tester);
    expect(inWindow(find.byKey(const ValueKey('ai-allow-t1'))), findsOneWidget);
    final question = container.read(mcpRequestProvider)!;
    container.read(focusModeProvider.notifier).state = true;
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('ai-dock-back')));
    await settle(tester);
    expect(windows.windows.value, isEmpty);
    expect(container.read(focusModeProvider), isFalse);
    expect(question.isOpen, isTrue);
    expect(inDock(find.byKey(const ValueKey('ai-allow-t1'))), findsOneWidget);
    answeredOnCardsOnly();
    await tester.tap(inDock(find.byKey(const ValueKey('ai-allow-t1'))));
    await settle(tester);
    expect(question.isOpen, isFalse, reason: 'answered');
    expect(shell.typed, ['uptime\r']);
    await finish(tester);
  });

  testWidgets('the window opens where it was last, kept across pop outs and restarts, moved onto its monitor whole; '
      'one kept on a monitor gone opens at the default', (tester) async {
    // Two monitors side by side; the window was last on the second one.
    monitorsAnswer = [
      {'x': 0, 'y': 0, 'width': 1920, 'height': 1040},
      {'x': 1920, 'y': 0, 'width': 1920, 'height': 1040},
    ];
    await start(tester, prefsAt: {'terminal_window_frames': '{"ai":[2000,100,500,800]}'});
    await tester.tap(find.byKey(const ValueKey('ai-pop-out')));
    await settle(tester);
    expect(calls.firstWhere((c) => c.method == 'open').arguments, {'x': 2000, 'y': 100, 'width': 500, 'height': 800});

    // Moved and sized by its person, then docked back: kept.
    frameAnswer = {'x': 300, 'y': 120, 'width': 520, 'height': 700};
    await tester.tap(find.byKey(const ValueKey('ai-dock-back')));
    await settle(tester);
    final kept = jsonDecode(container.read(sharedPreferencesProvider).getString('terminal_window_frames')!) as Map;
    expect(kept['ai'], [300, 120, 520, 700]);
    calls.clear();
    await tester.tap(find.byKey(const ValueKey('ai-pop-out')));
    await settle(tester);
    expect(calls.firstWhere((c) => c.method == 'open').arguments, {'x': 300, 'y': 120, 'width': 520, 'height': 700});
    await finish(tester);

    // Partly off its monitor: moved on whole.
    calls.clear();
    await start(tester, prefsAt: {'terminal_window_frames': '{"ai":[1500,900,500,800]}'});
    await tester.tap(find.byKey(const ValueKey('ai-pop-out')));
    await settle(tester);
    expect(calls.firstWhere((c) => c.method == 'open').arguments, {'x': 1420, 'y': 240, 'width': 500, 'height': 800});
    await finish(tester);

    // On a monitor unplugged since: the default.
    calls.clear();
    await start(tester, prefsAt: {'terminal_window_frames': '{"ai":[5000,100,500,800]}'});
    await tester.tap(find.byKey(const ValueKey('ai-pop-out')));
    await settle(tester);
    expect(calls.firstWhere((c) => c.method == 'open').arguments, {'x': 160, 'y': 110, 'width': 480, 'height': 760});
    await finish(tester);
  });

  testWidgets('the 2 s watch writes the frame only when the window moved', (tester) async {
    // Spaces jsonEncode never writes: any rewrite would change the string.
    const kept = '{"ai": [300, 120, 520, 700]}';
    await start(tester, prefsAt: {'terminal_window_frames': kept});
    frameAnswer = {'x': 300, 'y': 120, 'width': 520, 'height': 700};
    await tester.tap(find.byKey(const ValueKey('ai-pop-out')));
    await settle(tester);
    final prefs = container.read(sharedPreferencesProvider);
    await tester.pump(AiWindowController.watchEvery * 3);
    await settle(tester);
    expect(prefs.getString('terminal_window_frames'), kept, reason: 'not moved: not written');
    frameAnswer = {'x': 340, 'y': 120, 'width': 520, 'height': 700};
    await tester.pump(AiWindowController.watchEvery);
    await settle(tester);
    expect((jsonDecode(prefs.getString('terminal_window_frames')!) as Map)['ai'], [340, 120, 520, 700]);
    await finish(tester);
  });

  testWidgets('another AI app\'s question while the panel is in its window and that window is in front: it waits in '
      'that window\'s room, Review opens its dialog there; no dialog in the main window, answered once', (tester) async {
    await start(tester, overrides: [
      mcpWindowFocusedProvider.overrideWithValue(() async => false),
      aiWindowFocusedProvider.overrideWithValue((id) async => id == 1000),
    ]);
    await tester.tap(find.byKey(const ValueKey('ai-pop-out')));
    await settle(tester);
    calls.clear();
    final request = otherAppRun();
    final answered = askMcp(container.read, request);
    await settle(tester);
    expect(find.byType(McpQuestionDialog), findsNothing, reason: 'it waits');
    expect(inWindow(find.byKey(const ValueKey('ai-room-review'))), findsOneWidget);
    expect(calls.where((c) => c.method == 'focus'), isEmpty);
    await tester.tap(inWindow(find.byKey(const ValueKey('ai-room-review'))));
    await settle(tester);
    expect(navigatorKey.currentState!.canPop(), isFalse, reason: 'no dialog in the main window');
    expect(inWindowApp(find.byType(McpQuestionDialog)), findsOneWidget);
    final en = lookupAppLocalizations(const Locale('en'));
    await tester.tap(inWindowApp(find.text(en.mcpDeny)));
    await settle(tester);
    expect(request.isOpen, isFalse);
    expect(await answered, isFalse);
    await finish(tester);
  });

  test('where the window opens: kept, moved onto its monitor whole, made to fit a smaller one, or the default', () {
    const left = Rect.fromLTWH(0, 0, 1920, 1040);
    const right = Rect.fromLTWH(1920, 0, 1280, 680);
    expect(aiWindowFrameOnScreen(null, [left]), kAiWindowFrame);
    expect(aiWindowFrameOnScreen(const Rect.fromLTWH(100, 100, 500, 800), [left, right]),
        const Rect.fromLTWH(100, 100, 500, 800));
    // Mostly on the right one, taller than it: on it whole, as tall as it.
    expect(aiWindowFrameOnScreen(const Rect.fromLTWH(2800, -50, 600, 800), [left, right]),
        const Rect.fromLTWH(2600, 0, 600, 680));
    // Off every monitor (one unplugged since): the default.
    expect(aiWindowFrameOnScreen(const Rect.fromLTWH(-3000, 100, 500, 800), [left, right]), kAiWindowFrame);
    // The monitors cannot be told: as kept.
    expect(aiWindowFrameOnScreen(const Rect.fromLTWH(-3000, 100, 500, 800), null),
        const Rect.fromLTWH(-3000, 100, 500, 800));
    // Nothing usable kept.
    expect(aiWindowFrameOnScreen(const Rect.fromLTWH(10, 10, 20, 20), [left]), kAiWindowFrame);
  });
}
