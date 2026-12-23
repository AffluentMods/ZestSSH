// ignore_for_file: invalid_use_of_protected_member
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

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
import 'package:zestssh/features/ai/widgets/ai_settings_parts.dart';
import 'package:zestssh/features/mcp/mcp_in_app_mode.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart' show kInAppAiName;
import 'package:zestssh/features/mcp/mcp_scopes.dart';
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/scripting/script_runs.dart' show scriptConnectorProvider;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart' show recordingModeProvider;
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/ui/screens/terminal/terminals_shown.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;
import 'package:zestssh/ui/widgets/dock_panel.dart';
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/theme/zest_surfaces.dart' show contrastOf;
import 'package:zestssh/theme/zest_tokens.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/utils/redactor.dart' show Redactor;

import '../scripting/script_test_support.dart' show TestConnector;
import 'ai_test_support.dart';

/// The in-app AI's panel and Settings page (5.0): the free plan sees made-up examples behind the
/// upgrade; a call's question is answered on its card (no dialog while the panel is on screen); the
/// host and the command on a card follow recording mode; a pasted key is shown again only by its last
/// four characters. Hosts and keys are made up.

const _key = 'sk-ant-panel-test-key-77ab';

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
    terminal.write('${utf8.decode(data).replaceAll('\r', '')}\r\n up 3 days\r\n\$ ');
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

final _en = lookupAppLocalizations(const Locale('en'));

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late ProviderContainer container;
  late AppDatabase tree;
  late _Shell shell;
  late FakeAiClient fake;

  /// Lets real work (the database, the keychain) and the frames take turns until things are still.
  Future<void> settle(WidgetTester tester, [int rounds = 15]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  Future<void> start(WidgetTester tester,
      {required bool squeezed, bool? keyed, List<Object> replies = const [], Widget? home, List<Override> overrides = const []}) async {
    FlutterSecureStorage.setMockInitialValues({if (keyed ?? squeezed) aiSecretName(AiProviderKind.anthropic): _key});
    SharedPreferences.setMockInitialValues({'mcp_host_scopes': '{"ZestSSH AI":{"kind":"all"}}'});
    final prefs = await SharedPreferences.getInstance();
    tree = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(tree.close);
    fake = FakeAiClient(replies);
    container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-me', email: 'me@example.com')),
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro(squeezed)),
      scriptConnectorProvider.overrideWithValue(TestConnector((_) => throw StateError('nothing is opened here'))),
      mcpNavigatorProvider.overrideWithValue(() => null),
      aiClientFactoryProvider.overrideWithValue((kind, {required key, baseUrl}) => fake),
      ...overrides,
    ]);
    addTearDown(container.dispose);
    container.read(databaseSessionProvider.notifier).seed(tree);
    final at = DateTime(2026, 11, 1);
    await tester.runAsync(() => tree.into(tree.connections).insert(
        ConnectionsCompanion.insert(id: 'h1', label: 'web-01', host: '10.50.0.11', createdAt: at, updatedAt: at)));
    await tester.runAsync(() async {
      await tree.into(tree.connections).insert(
          ConnectionsCompanion.insert(id: 'h2', label: 'db-02', host: '10.50.0.12', createdAt: at, updatedAt: at));
      await tree.scriptsDao.insertScript(ScriptsCompanion.insert(
          id: 'sc1', name: 'Restart nginx', source: "ssh.run('sudo systemctl restart nginx')", createdAt: at, updatedAt: at));
      await tree.scriptsDao.insertScript(ScriptsCompanion.insert(
          id: 'sc2', name: 'Rotate the deploy token', source: "ssh.run('rotate --token demo')", createdAt: at, updatedAt: at));
    });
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
    await tester.binding.setSurfaceSize(const Size(900, 1000));
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: home ?? const Scaffold(body: SizedBox(width: 420, child: AiPanel())),
      ),
    ));
    await settle(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    container.read(activeSessionsProvider.notifier).state = {};
    await tester.pump(const Duration(minutes: 10));
    await tester.binding.setSurfaceSize(null);
  }

  testWidgets('the free plan (5.2): the AI panel is there, with its box, and no upgrade in front of it', (tester) async {
    await start(tester, squeezed: false, keyed: true);
    expect(find.byKey(const ValueKey('ai-locked')), findsNothing);
    expect(find.byKey(const ValueKey('ai-input')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-room-model')), findsOneWidget);
    await finish(tester);
  });

  testWidgets('before anything is set up: the two ways to begin, and no box that cannot be typed in', (tester) async {
    var opened = 0;
    await start(tester, squeezed: false, overrides: [aiSettingsOpenerProvider.overrideWithValue((_) => opened++)]);
    expect(find.byKey(const ValueKey('ai-input')), findsNothing);
    expect(find.byKey(const ValueKey('ai-context')), findsNothing);
    expect(find.text(_en.aiSetUpChatTitle), findsOneWidget);
    expect(find.text(_en.aiSetUpMcpTitle), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-open-settings')));
    await tester.pump();
    expect(opened, 1);
    await tester.tap(find.byKey(const ValueKey('ai-open-mcp')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-room-apps')), findsOneWidget, reason: 'the MCP server tab');
    expect(find.byKey(const ValueKey('ai-room-mcp-switch')), findsOneWidget);
    expect(container.read(mcpEnabledProvider), isFalse, reason: 'shown, not turned on');
    await finish(tester);
  });

  testWidgets('no host chosen yet: the empty conversation says so and offers the choice', (tester) async {
    await start(tester, squeezed: true);
    expect(find.byKey(const ValueKey('ai-no-hosts')), findsNothing, reason: 'it may use all of them');
    await tester.runAsync(() => container.read(mcpScopesProvider.notifier).set(kInAppAiName, const HostScope.none()));
    await settle(tester);
    expect(find.text(_en.aiNoHostsYet), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-choose-hosts')));
    await settle(tester);
    expect(find.text(_en.mcpScopeTitle(kInAppAiName)), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await settle(tester);
    await finish(tester);
  });

  testWidgets('the free plan (5.2): Settings > AI sets one AI up; a saved AI profile more is Squeezed\'s', (tester) async {
    await start(tester, squeezed: false, home: const AiSettingsScreen());
    expect(find.byKey(const ValueKey('ai-locked')), findsNothing);
    expect(find.byKey(const ValueKey('ai-key-input')), findsOneWidget);
    final newProfile = tester.widget<ZestButton>(find.byKey(const ValueKey('ai-profile-new')));
    expect(newProfile.icon, LucideIcons.lock, reason: 'it leads to the plans');
    expect(newProfile.onPressed, isNotNull);
    for (final k in ['ai-profile', 'ai-profile-rename', 'ai-profile-remove']) {
      expect(find.byKey(ValueKey(k)), findsNothing, reason: 'one AI set up: nothing to choose, rename or remove');
    }
    final notifier = container.read(aiSettingsProvider.notifier);
    expect(await tester.runAsync(() => notifier.create('Second', AiProviderKind.openai)), isNull);
    expect(notifier.profiles, hasLength(1));
    await finish(tester);
  });

  testWidgets('a call\'s question is answered on its card: Allow runs it, with no dialog while the panel is shown',
      (tester) async {
    await start(tester, squeezed: true, replies: [
      toolReply([call('t1', 'run_command', {'session_id': 's1', 'command': 'uptime', 'wait_seconds': 0})]),
      textReply('Up for 3 days.'),
    ]);
    expect(container.read(inAppQuestionsShownProvider), 1);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'How long has web-01 been up?');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-allow-t1')), findsOneWidget);
    expect(find.text('Output you let the AI read is sent to Anthropic.'), findsOneWidget);
    expect(shell.typed, isEmpty);
    await tester.tap(find.byKey(const ValueKey('ai-allow-t1')));
    await settle(tester);
    expect(shell.typed, ['uptime\r']);
    expect(find.byKey(const ValueKey('ai-allow-t1')), findsNothing);
    expect(find.text('Up for 3 days.'), findsOneWidget);
    expect(container.read(aiConversationProvider).running, isFalse);
    await finish(tester);
  });

  /// Turns recording mode on as the app's toggle does: the mode, and the Redactor every masked value reads.
  void record(WidgetTester tester) {
    Redactor.instance.enabled = true;
    addTearDown(() => Redactor.instance.enabled = false);
    container.read(recordingModeProvider.notifier).state = true;
  }

  Finder onCard(String id, Finder what) => find.descendant(of: find.byKey(ValueKey('ai-card-$id')), matching: what);

  testWidgets('5.4: "Paste, don\'t run" puts the command into its terminal without Enter, runs nothing, and tells the AI',
      (tester) async {
    await start(tester, squeezed: true, replies: [
      toolReply([call('t1', 'run_command', {'session_id': 's1', 'command': 'df -h', 'wait_seconds': 0})]),
      textReply('Tell me what it says.'),
    ]);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'disk?');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-paste-t1')), findsOneWidget);
    expect(onCard('t1', find.text(_en.aiAskNotNow)), findsOneWidget);
    final sent = <String>[];
    shell.terminal.onOutput = sent.add;
    await tester.tap(find.byKey(const ValueKey('ai-paste-t1')));
    await settle(tester);
    expect(sent, ['df -h'], reason: 'typed, and not run');
    expect(shell.typed, isEmpty, reason: 'the AI ran nothing');
    final card = container.read(aiConversationProvider).items.whereType<AiToolItem>().single.card;
    expect(card.state, AiToolCardState.pasted);
    expect(onCard('t1', find.text(_en.aiToolPasted)), findsOneWidget);
    final told = fake.sent.last.messages.last.blocks.whereType<AiToolResultBlock>().single;
    expect(told.content, contains('pasted this command into their terminal'));
    await finish(tester);
  });

  testWidgets('5.4: "Read on its own" reads a terminal without asking; a command still asks', (tester) async {
    await start(tester, squeezed: true, replies: [
      toolReply([call('t1', 'read_output', {'session_id': 's1'})]),
      toolReply([call('t2', 'run_command', {'session_id': 's1', 'command': 'uptime', 'wait_seconds': 0})]),
      textReply('ok'),
    ]);
    await tester.runAsync(() => container.read(aiPermissionModeProvider.notifier).set(AiPermissionMode.readsOnItsOwn));
    expect(container.read(sharedPreferencesProvider).getString(kAiPermissionModeKey), 'readsOnItsOwn');
    await tester.pump();
    expect(find.text(_en.aiModeReadsOnItsOwn), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'look');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-allow-t1')), findsNothing, reason: 'read without a question');
    final cards = container.read(aiConversationProvider).items.whereType<AiToolItem>().map((i) => i.card).toList();
    expect(cards.first.state, AiToolCardState.done);
    expect(find.byKey(const ValueKey('ai-allow-t2')), findsOneWidget, reason: 'a command asks in every mode');
    await tester.tap(find.byKey(const ValueKey('ai-deny-t2')));
    await settle(tester);
    expect(shell.typed, isEmpty);
    await finish(tester);
  });

  testWidgets('5.4: "Only read, never change" refuses a command before anything is asked or typed', (tester) async {
    await start(tester, squeezed: true, replies: [
      toolReply([call('t1', 'run_command', {'session_id': 's1', 'command': 'reboot', 'wait_seconds': 0})]),
      textReply('ok'),
    ]);
    await tester.runAsync(() => container.read(aiPermissionModeProvider.notifier).set(AiPermissionMode.readOnly));
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'reboot it');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-allow-t1')), findsNothing);
    expect(shell.typed, isEmpty);
    final card = container.read(aiConversationProvider).items.whereType<AiToolItem>().single.card;
    expect(card.state, AiToolCardState.failed);
    expect(card.result, startsWith('read_only:'));
    await finish(tester);
  });

  testWidgets('5.4: the mode menu: each choice with its meaning, kept; the default asks before everything',
      (tester) async {
    await start(tester, squeezed: true);
    expect(container.read(aiPermissionModeProvider), AiPermissionMode.askAll);
    expect(find.text(_en.aiModeAskAll), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-empty-mode')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-room-mode')));
    await settle(tester);
    // (The menu opens downwards over 300ms: its last item can be pressed once it is all there.)
    await tester.pump(const Duration(milliseconds: 400));
    for (final m in AiPermissionMode.values) {
      expect(find.byKey(ValueKey('ai-mode-${m.name}')), findsOneWidget);
    }
    expect(find.text(_en.aiModeReadOnlyDesc), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-mode-readOnly')));
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
    expect(container.read(aiPermissionModeProvider), AiPermissionMode.readOnly);
    expect(container.read(sharedPreferencesProvider).getString(kAiPermissionModeKey), 'readOnly');
    expect(find.text(_en.aiModeReadOnlyDesc), findsOneWidget, reason: 'the empty conversation says what it means');
    await finish(tester);
  });

  testWidgets('5.4: the empty conversation names the host in front; an error on its screen puts that starter first',
      (tester) async {
    debugTouchLayout = true;
    addTearDown(() => debugTouchLayout = null);
    TerminalsShown.add('s1');
    addTearDown(() => TerminalsShown.remove('s1'));
    await start(tester, squeezed: true);
    expect(find.text(_en.aiEmptyHeading('web-01')), findsOneWidget);
    double top(int i) => tester.getTopLeft(find.byKey(ValueKey('ai-starter-$i'))).dy;
    expect(top(0) < top(1), isTrue, reason: 'nothing wrong on screen: the usual order');
    shell.terminal.write('psql: error: connection to server failed\r\n\$ ');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(body: SizedBox(width: 420, child: AiPanel())),
      ),
    ));
    await settle(tester);
    expect(top(1) < top(0), isTrue, reason: 'the error starter first');
    await finish(tester);
  });

  testWidgets('recording mode: a card that asks shows the real command and host, never a stand-in beside Run it',
      (tester) async {
    await start(tester, squeezed: true, replies: [
      toolReply([call('t1', 'run_command', {'session_id': 's1', 'command': 'cat /etc/hostname', 'wait_seconds': 0})]),
      textReply('ok'),
    ]);
    record(tester);
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'name?');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    // The question is what the person decides by: the command that would be typed and the host it
    // would be typed on, as they are, while Run it can be pressed.
    expect(find.byKey(const ValueKey('ai-allow-t1')), findsOneWidget);
    expect(onCard('t1', find.text('cat /etc/hostname')), findsOneWidget);
    // (5.4: the host in the card's heading and on its Run button.)
    expect(onCard('t1', find.text(_en.aiAskRunTitle('web-01'))), findsOneWidget);
    expect(onCard('t1', find.text(_en.aiAskRunOn('web-01'))), findsOneWidget);
    expect(onCard('t1', find.textContaining('On web-01, typed into its terminal')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-deny-t1')));
    await settle(tester);
    expect(shell.typed, isEmpty);
    // Answered: the card is the conversation's past, masked as the rest of it is.
    expect(find.byKey(const ValueKey('ai-allow-t1')), findsNothing);
    expect(find.textContaining('/etc/hostname'), findsNothing);
    expect(find.textContaining('web-01'), findsNothing);
    await finish(tester);
  });

  testWidgets('recording mode: the cards that ask to open a session and to read one name the real host', (tester) async {
    await start(tester, squeezed: true, replies: [
      toolReply([call('t1', 'open_session', {'host_id': 'h2'})]),
      toolReply([call('t2', 'read_output', {'session_id': 's1'})]),
      textReply('ok'),
    ]);
    record(tester);
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'look at both');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-allow-t1')), findsOneWidget);
    expect(onCard('t1', find.text(_en.aiAskOpenTitle('db-02'))), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-deny-t1')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-allow-t2')), findsOneWidget);
    expect(onCard('t2', find.text(_en.aiAskReadTitle('web-01'))), findsOneWidget);
    expect(onCard('t2', find.textContaining('the session on web-01 shows')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-deny-t2')));
    await settle(tester);
    await finish(tester);
  });

  testWidgets('the card that asks to read a script names the script, in recording mode too', (tester) async {
    await start(tester, squeezed: true, replies: [
      toolReply([call('t1', 'read_script', {'script_id': 'sc2'})]),
      textReply('ok'),
    ]);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'what does my restart script do?');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-allow-t1')), findsOneWidget);
    // The call names another script than the one talked about: the card says which.
    expect(onCard('t1', find.text(_en.aiAskScriptTitle('Rotate the deploy token'))), findsOneWidget);
    record(tester);
    await tester.pump();
    expect(onCard('t1', find.text(_en.aiAskScriptTitle('Rotate the deploy token'))), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-deny-t1')));
    await settle(tester);
    await finish(tester);
  });

  bool sentHolds(int request, String text) => fake.sent[request].messages
      .expand((m) => m.blocks)
      .whereType<AiTextBlock>()
      .any((b) => b.text.contains(text));

  // The preview of a terminal selection follows recording mode as the panel's other text does: an
  // address and a token in it are not shown on screen. (The preview drew the selection as it was.)
  testWidgets('recording mode: the selection preview is masked', (tester) async {
    await start(tester, squeezed: true, replies: [textReply('one')]);
    record(tester);
    const selection = 'ssh deploy@192.168.10.21\nexport API_TOKEN=ghp_demoOnly0123456789abcdefABCDEF0123';
    container.read(aiPendingSelectionProvider.notifier).state = selection;
    await tester.pump();
    final preview = find.byKey(const ValueKey('ai-selection-preview'));
    expect(preview, findsOneWidget);
    expect(find.descendant(of: preview, matching: find.textContaining('192.168.10.21')), findsNothing);
    expect(find.descendant(of: preview, matching: find.textContaining('ghp_demoOnly0123456789')), findsNothing);
    await finish(tester);
  });

  testWidgets('a terminal selection is offered, never attached by itself: it goes only with the message its chip was '
      'chosen for, and what would go is shown first', (tester) async {
    await start(tester, squeezed: true, replies: [textReply('one'), textReply('two')]);
    const selection = 'export DEPLOY_TOKEN=demo-123\nsecond line';
    container.read(aiPendingSelectionProvider.notifier).state = selection;
    await tester.pump();
    final chip = find.byKey(const ValueKey('ai-attach-selection'));
    expect(tester.widget<FilterChip>(chip).selected, isFalse, reason: 'off until the person chooses it');
    // What attaching would send, and how much of it.
    final preview = find.byKey(const ValueKey('ai-selection-preview'));
    expect(find.descendant(of: preview, matching: find.textContaining('export DEPLOY_TOKEN=demo-123')), findsOneWidget);
    expect(find.descendant(of: preview, matching: find.text('Length: ${selection.length} characters')), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'how do I restart nginx');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    expect(fake.sent, hasLength(1));
    expect(sentHolds(0, 'demo-123'), isFalse, reason: 'a selection nobody chose is not sent');
    expect(find.text('Output you let the AI read is sent to Anthropic.'), findsNothing);
    expect(container.read(aiPendingSelectionProvider), selection, reason: 'still offered');

    await tester.tap(chip);
    await tester.pump();
    expect(tester.widget<FilterChip>(chip).selected, isTrue);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'and what is this?');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    expect(sentHolds(1, 'demo-123'), isTrue);
    expect(find.text('Output you let the AI read is sent to Anthropic.'), findsOneWidget);
    expect(container.read(aiPendingSelectionProvider), isNull, reason: 'sent once');
    expect(chip, findsNothing);

    // Another selection comes while the panel is open: its chip is off again.
    container.read(aiPendingSelectionProvider.notifier).state = 'first';
    await tester.pump();
    await tester.tap(chip);
    await tester.pump();
    container.read(aiPendingSelectionProvider.notifier).state = 'another';
    await tester.pump();
    expect(tester.widget<FilterChip>(chip).selected, isFalse, reason: 'chosen for other text');
    await finish(tester);
  });

  testWidgets('the dock (5.2): its edge drags it wider and narrower, within its bounds, and the width is kept',
      (tester) async {
    // The dock is at most 60% of the window, at least 340.
    await start(tester, squeezed: true, home: const Scaffold(body: Row(children: [Spacer(), AiDock()])));
    double width() => tester.getSize(find.byType(DockPanel)).width;
    expect(width(), kAiDockWidth, reason: 'its width until the person drags it');

    final grip = find.byKey(const ValueKey('ai-dock-grip'));
    await tester.drag(grip, const Offset(-60, 0));
    await tester.pump();
    expect(width(), closeTo(kAiDockWidth + 60, 1), reason: 'dragged left: wider');
    final prefs = container.read(sharedPreferencesProvider);
    expect(prefs.getDouble(kAiDockWidthKey), closeTo(kAiDockWidth + 60, 1), reason: 'kept once the drag ends');

    await tester.drag(grip, const Offset(-400, 0));
    await tester.pump();
    final window = MediaQuery.sizeOf(tester.element(find.byType(AiDock))).width;
    expect(width(), closeTo(window * kAiDockMaxShare, 1), reason: 'never more than 60% of the window');

    await tester.drag(grip, const Offset(600, 0));
    await tester.pump();
    expect(width(), closeTo(kAiDockMinWidth, 1), reason: 'never narrower than its least');
    expect(prefs.getDouble(kAiDockWidthKey), closeTo(kAiDockMinWidth, 1));
    await finish(tester);
  });

  testWidgets('under the message box: the model (its provider on hover) opens Settings > AI, the hosts pill opens the hosts choice',
      (tester) async {
    var opened = 0;
    await start(tester, squeezed: true, overrides: [aiSettingsOpenerProvider.overrideWithValue((_) => opened++)]);
    final settings = container.read(aiSettingsProvider);
    final model = find.byKey(const ValueKey('ai-room-model'));
    expect(find.descendant(of: model, matching: find.text(settings.model)), findsOneWidget);
    expect(tester.widget<Tooltip>(find.ancestor(of: find.text(settings.model), matching: find.byType(Tooltip)).first).message,
        contains(settings.providerName));
    final hosts = find.byKey(const ValueKey('ai-room-hosts'));
    expect(find.descendant(of: hosts, matching: find.text('All your hosts')), findsOneWidget);

    await tester.tap(model);
    await tester.pump();
    expect(opened, 1);

    await tester.tap(hosts);
    await settle(tester);
    expect(find.text('Hosts $kInAppAiName may use'), findsOneWidget, reason: 'the same choice as on Settings > AI');
    await tester.tapAt(const Offset(5, 5));
    await settle(tester);

    // A change made elsewhere shows at once.
    await tester.runAsync(() => container.read(mcpScopesProvider.notifier).set(kInAppAiName, HostScope.hosts(['h1'])));
    await settle(tester);
    expect(find.descendant(of: hosts, matching: find.text('All your hosts')), findsNothing);
    await finish(tester);
  });

  testWidgets('AI profiles on Settings > AI (5.2): New names one and puts it in use, Rename renames it, Remove asks '
      'and is not offered for the last one', (tester) async {
    await start(tester, squeezed: true, home: const AiSettingsScreen());
    final notifier = container.read(aiSettingsProvider.notifier);
    final first = container.read(aiSettingsProvider).profileId;
    ZestButton button(String key) => tester.widget<ZestButton>(find.byKey(ValueKey(key)));
    expect(find.byKey(const ValueKey('ai-profile-remove')), findsNothing, reason: 'one profile: it stays');

    await tester.tap(find.byKey(const ValueKey('ai-profile-new')));
    await settle(tester);
    expect(find.text('New AI profile'), findsOneWidget);
    await tester.tap(find.text('Create'));
    await settle(tester);
    expect(find.text('Type a name for the profile.'), findsOneWidget, reason: 'no name: asked for one');
    await tester.enterText(find.descendant(of: find.byType(Dialog), matching: find.byType(TextField)), 'Work laptop');
    await tester.tap(find.text('Create'));
    await settle(tester);
    expect(notifier.profiles, hasLength(2));
    expect(container.read(aiSettingsProvider).profileName, 'Work laptop', reason: 'the new one is in use');
    expect(find.descendant(of: find.byKey(const ValueKey('ai-profile')), matching: find.text('Work laptop')), findsOneWidget);
    expect(button('ai-profile-remove').onPressed, isNotNull);

    await tester.tap(find.byKey(const ValueKey('ai-profile-rename')));
    await settle(tester);
    await tester.enterText(find.descendant(of: find.byType(Dialog), matching: find.byType(TextField)), 'Home lab');
    await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('Rename')));
    await settle(tester);
    expect(container.read(aiSettingsProvider).profileName, 'Home lab');

    await tester.tap(find.byKey(const ValueKey('ai-profile-remove')));
    await settle(tester);
    expect(find.text('Remove Home lab?'), findsOneWidget);
    await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('Remove')));
    await settle(tester);
    expect(notifier.profiles, hasLength(1));
    expect(container.read(aiSettingsProvider).profileId, first);
    expect(find.byKey(const ValueKey('ai-profile-remove')), findsNothing, reason: 'the last one stays');
    await finish(tester);
  });

  testWidgets('the room header with more than one AI profile (5.2): its pill is the profile menu; another provider\'s '
      'profile asks before a new conversation; none is switched to while an answer is written', (tester) async {
    var opened = 0;
    await start(tester, squeezed: true, overrides: [aiSettingsOpenerProvider.overrideWithValue((_) => opened++)]);
    final notifier = container.read(aiSettingsProvider.notifier);
    final first = container.read(aiSettingsProvider).profileId;
    final other = (await tester.runAsync(() => notifier.create('OpenAI work', AiProviderKind.openai)))!;
    await tester.runAsync(() => notifier.use(first));
    await settle(tester);
    final pill = find.byKey(const ValueKey('ai-room-model'));
    final menuItem = find.byKey(ValueKey('ai-room-profile-${other.id}'));

    // An answer being written: the profiles are shown, not chosen.
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Is web-01 busy?');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    expect(container.read(aiConversationProvider).running, isTrue);
    await tester.tap(pill);
    await settle(tester);
    expect(menuItem, findsOneWidget);
    await tester.tap(menuItem, warnIfMissed: false);
    await settle(tester);
    expect(container.read(aiSettingsProvider).profileId, first, reason: 'not while running');
    expect(find.text('Start a new conversation?'), findsNothing, reason: 'nor asked about');
    if (menuItem.evaluate().isNotEmpty) {
      await tester.tapAt(const Offset(5, 5));
      await settle(tester);
    }
    fake.held.single
      ..add(AiReplyDone(textReply('Not busy.')))
      ..close();
    await settle(tester);
    expect(container.read(aiConversationProvider).running, isFalse);

    // Another provider's profile with a conversation open: asked; Cancel keeps both.
    await tester.tap(pill);
    await settle(tester);
    await tester.tap(menuItem);
    await settle(tester);
    expect(find.text('Start a new conversation?'), findsOneWidget);
    await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('Cancel')));
    await settle(tester);
    expect(container.read(aiSettingsProvider).profileId, first);
    expect(container.read(aiConversationProvider).items, isNotEmpty);

    await tester.tap(pill);
    await settle(tester);
    await tester.tap(menuItem);
    await settle(tester);
    await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('Switch')));
    await settle(tester);
    expect(container.read(aiSettingsProvider).profileId, other.id);
    expect(container.read(aiConversationProvider).items, isEmpty, reason: 'a new conversation');
    expect(find.descendant(of: pill, matching: find.textContaining('OpenAI work')), findsOneWidget);

    // Manage profiles opens Settings > AI.
    await tester.pump(const Duration(seconds: 1)); // (the question's way out, done)
    await tester.tap(pill);
    await settle(tester);
    await tester.pump(const Duration(seconds: 1)); // (the menu's way in, done)
    await tester.tap(find.byKey(const ValueKey('ai-room-profiles-manage')));
    await settle(tester);
    expect(opened, 1);
    await finish(tester);
  });

  testWidgets('the room\'s tabs (5.2): MCP server puts the conversation and its box away, Chat brings them back with '
      'what was typed, and the tab is kept when the panel opens again', (tester) async {
    await start(tester, squeezed: true);
    expect(find.byKey(const ValueKey('ai-room-tab-chat')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'why is web-01 slow');
    await tester.tap(find.byKey(const ValueKey('ai-room-tab-apps')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-room-apps')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-input')), findsNothing);
    expect(find.byKey(const ValueKey('ai-room-model')), findsNothing, reason: 'it is about the chat, not the server');
    await tester.tap(find.byKey(const ValueKey('ai-room-tab-chat')));
    await settle(tester);
    expect(find.text('why is web-01 slow'), findsOneWidget, reason: 'what was typed is still there');
    await tester.tap(find.byKey(const ValueKey('ai-room-tab-apps')));
    await settle(tester);

    // Closed and opened again: still on MCP server.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(body: SizedBox(width: 420, child: AiPanel())),
      ),
    ));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-room-apps')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('ai-room-tab-chat')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-room-apps')), findsNothing);
    expect(find.byKey(const ValueKey('ai-input')), findsOneWidget);
    await finish(tester);
  });

  testWidgets('an answer (5.2): says its model, says which tool it is writing, keeps its thinking behind a toggle, '
      'and offers Copy once whole', (tester) async {
    await start(tester, squeezed: true);
    final en = AppLocalizations.of(tester.element(find.byType(AiPanel)))!;
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Is web-01 busy?');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    final stream = fake.held.single;
    stream.add(const AiThinkingDelta('Checking the load average first.'));
    await settle(tester);
    expect(find.textContaining('Checking the load average first.'), findsOneWidget);
    stream.add(const AiTextDelta('Load is fine.'));
    stream.add(const AiToolCallStarted('t1', 'run_command'));
    await settle(tester);
    expect(tester.widget<Text>(find.byKey(const ValueKey('ai-working-tool'))).data, en.aiToolRunCommand);
    expect(find.byKey(const ValueKey('ai-answer-copy')), findsNothing, reason: 'not while it is still coming');
    expect(find.byKey(const ValueKey('ai-answer-thinking')), findsNothing, reason: 'put away once the answer comes');
    expect(find.byKey(const ValueKey('ai-answer-thinking-toggle')), findsOneWidget, reason: 'but kept');

    stream.add(AiReplyDone(textReply('Load is fine.')));
    await stream.close();
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-working-tool')), findsNothing);
    expect(tester.widget<Text>(find.byKey(const ValueKey('ai-answer-model'))).data,
        container.read(aiSettingsProvider).model);
    expect(find.byKey(const ValueKey('ai-answer-copy')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-answer-thinking-toggle')));
    await tester.pump();
    expect(find.byKey(const ValueKey('ai-answer-thinking')), findsOneWidget);
    await finish(tester);
  });

  testWidgets('a code block\'s Paste (5.2) puts its code into the terminal in front without the line break that would '
      'run it; a block of lines is asked about first', (tester) async {
    debugTouchLayout = true;
    addTearDown(() => debugTouchLayout = null);
    TerminalsShown.add('s1');
    addTearDown(() => TerminalsShown.remove('s1'));
    await start(tester, squeezed: true, replies: [
      textReply('Try this:\n\n```\nuptime\n\n```\n\nor both:\n\n```\nuptime\ndf -h\n```\n'),
    ]);
    final en = AppLocalizations.of(tester.element(find.byType(AiPanel)))!;
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'How busy is it?');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    final pastes = find.byKey(const ValueKey('guide-code-paste'));
    expect(pastes, findsNWidgets(2));
    expect(tester.widget<IconButton>(pastes.first).tooltip, en.aiPanelPasteInto('web-01'));
    // What the terminal sends its host (a live session wires this to its shell).
    final sent = <String>[];
    shell.terminal.onOutput = sent.add;
    await tester.tap(pastes.first);
    await settle(tester);
    expect(sent, ['uptime'], reason: 'typed, and not run');

    await tester.tap(pastes.last);
    await settle(tester);
    expect(sent, hasLength(1), reason: 'nothing typed before the question is answered');
    await tester.tap(find.text(en.cancel).last);
    await settle(tester);
    expect(sent, hasLength(1), reason: 'Cancel types nothing');

    // A shell that asked for bracketed paste runs nothing as it arrives: the block is still asked about.
    shell.terminal.write('\x1b[?2004h');
    await tester.tap(pastes.last);
    await settle(tester);
    expect(find.text(en.cancel), findsWidgets, reason: 'asked about with bracketed paste too');
    expect(sent, hasLength(1));
    await tester.tap(find.text(en.cancel).last);
    await settle(tester);
    expect(sent, hasLength(1));
    await finish(tester);
  });

  testWidgets('starters (5.2): with a host in front, one fills the box and ticks the host, and sends nothing',
      (tester) async {
    debugTouchLayout = true;
    addTearDown(() => debugTouchLayout = null);
    TerminalsShown.add('s1');
    addTearDown(() => TerminalsShown.remove('s1'));
    await start(tester, squeezed: true);
    final en = AppLocalizations.of(tester.element(find.byType(AiPanel)))!;
    expect(find.byKey(const ValueKey('ai-starter-2')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-starter-0')));
    await tester.pump();
    expect(tester.widget<TextField>(find.byKey(const ValueKey('ai-input'))).controller!.text, en.aiStarterSlow);
    expect(tester.widget<FilterChip>(find.byKey(const ValueKey('ai-attach-session'))).selected, isTrue);
    expect(fake.sent, isEmpty, reason: 'nothing goes until the person sends it');
    await finish(tester);
  });

  testWidgets('no starters without a host in front (each is about "this server")', (tester) async {
    await start(tester, squeezed: true);
    expect(find.byKey(const ValueKey('ai-starter-0')), findsNothing);
    await finish(tester);
  });

  testWidgets('Enter (5.2): sends on a computer; on a phone it is a new line, as its keyboard says', (tester) async {
    await start(tester, squeezed: true, replies: [textReply('One.')]);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Hello');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(fake.sent, hasLength(1));
    await finish(tester);
  });

  testWidgets('5.5.4: Send is off while the box is empty (Enter sends nothing either), and on it is the dark '
      'onBrand arrow on the orange', (tester) async {
    await start(tester, squeezed: true, replies: [textReply('One.')]);
    Material sendFill() => tester.widget<Material>(
        find.descendant(of: find.byKey(const ValueKey('ai-send')), matching: find.byType(Material)).first);
    Icon sendIcon() =>
        tester.widget<Icon>(find.descendant(of: find.byKey(const ValueKey('ai-send')), matching: find.byType(Icon)));
    InkWell sendInk() =>
        tester.widget<InkWell>(find.descendant(of: find.byKey(const ValueKey('ai-send')), matching: find.byType(InkWell)));
    expect(sendInk().onTap, isNull, reason: 'nothing to send');
    expect(sendFill().color, ZestTokens.disabledFill);
    expect(sendIcon().color, ZestTokens.disabledInk);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), '   ');
    await tester.pump();
    expect(sendInk().onTap, isNull, reason: 'spaces are not a question');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(fake.sent, isEmpty);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Hello');
    await tester.pump();
    expect(sendInk().onTap, isNotNull);
    expect(sendFill().color, ZestTokens.brand);
    expect(sendIcon().color, ZestTokens.onBrand);
    expect(contrastOf(sendIcon().color!, sendFill().color!), greaterThanOrEqualTo(4.5),
        reason: 'white on the orange was 2.61:1');
    await finish(tester);
  });

  testWidgets('the limits are said in plain words, once some of the conversation is used', (tester) async {
    await start(tester, squeezed: true, replies: [textReply('One.')]);
    expect(find.byKey(const ValueKey('ai-usage')), findsNothing, reason: 'nothing used yet: nothing to say');
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Hello');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    final pill = find.descendant(of: find.byKey(const ValueKey('ai-usage')), matching: find.byType(Text));
    expect(tester.widget<Text>(pill).data, '0% context · 0 of 25 steps');
    await finish(tester);
  });

  testWidgets('Enter on a phone sends nothing', (tester) async {
    debugTouchLayout = true;
    addTearDown(() => debugTouchLayout = null);
    await start(tester, squeezed: true, replies: [textReply('One.')]);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Hello');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(fake.sent, isEmpty);
    await finish(tester);
  });

  testWidgets('a host out of the AI\'s hosts (5.2): its card lets it use that host with one press, and then says to '
      'ask again; nothing else is widened', (tester) async {
    await start(tester, squeezed: true, replies: [
      toolReply([call('t1', 'open_session', {'host_id': 'h2'})]),
      textReply('db-02 is not among the hosts I may use.'),
    ]);
    final en = AppLocalizations.of(tester.element(find.byType(AiPanel)))!;
    await tester.runAsync(() => container.read(mcpScopesProvider.notifier).set(kInAppAiName, HostScope.hosts(['h1'])));
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Open db-02');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    final allow = find.byKey(const ValueKey('ai-allow-host'));
    expect(allow, findsOneWidget);
    expect(find.descendant(of: allow, matching: find.text(en.aiAllowHost(kInAppAiName, 'db-02'))), findsOneWidget);
    await tester.tap(allow);
    await settle(tester);
    expect(container.read(mcpScopesProvider)[kInAppAiName], HostScope.hosts(['h1', 'h2']), reason: 'db-02 added, web-01 kept');
    expect(find.byKey(const ValueKey('ai-host-allowed')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-allow-host')), findsNothing);
    expect(container.read(activeSessionsProvider).length, 1, reason: 'nothing opened by the press itself');
    await finish(tester);
  });

  testWidgets('a selection that was offered is dropped when the panel closes, and by New conversation', (tester) async {
    await start(tester, squeezed: true, replies: [textReply('one')], home: const Scaffold(body: Row(children: [Spacer(), AiDock()])));
    container.read(aiPendingSelectionProvider.notifier).state = 'ssh deploy@192.168.10.7';
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'hello');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-attach-selection')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-new')));
    await tester.pump();
    expect(container.read(aiPendingSelectionProvider), isNull, reason: 'a new conversation starts with nothing offered');
    expect(find.byKey(const ValueKey('ai-attach-selection')), findsNothing);

    container.read(aiPendingSelectionProvider.notifier).state = 'ssh deploy@192.168.10.7';
    await tester.pump();
    // The panel closes without a send.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(container.read(aiPendingSelectionProvider), isNull, reason: 'nothing waits for the next time it opens');
    container.read(activeSessionsProvider.notifier).state = {};
    await tester.pump(const Duration(minutes: 10));
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('Settings > AI: a pasted key is kept in the keychain and shown again only by its last four characters',
      (tester) async {
    await start(tester, squeezed: true, home: const AiSettingsScreen());
    // (The keychain starts with a key: forget it, then paste a new one.)
    unawaited(container.read(aiKeyHintsProvider.notifier).forget(AiProviderKind.anthropic));
    await settle(tester);
    expect(find.text('No key yet'), findsOneWidget);
    const pasted = 'sk-ant-new-key-0000-9f9e';
    await tester.enterText(find.byKey(const ValueKey('ai-key-input')), pasted);
    await tester.tap(find.byKey(const ValueKey('ai-key-save')));
    await settle(tester);
    expect(find.text('Key ending in 9f9e'), findsOneWidget);
    expect(find.textContaining(pasted), findsNothing, reason: 'the field is cleared, the key never shown again');
    expect(await tester.runAsync(() => const FlutterSecureStorage().read(key: 'ai_key_anthropic')), pasted);
    expect(container.read(aiSettingsProvider).model, 'claude-opus-5-5');
    await finish(tester);
  });

  // An answer is the Markdown the AI is asked to write, drawn with the app's own widgets; what a
  // model writes is never trusted to load anything.
  testWidgets('an answer is drawn as Markdown: no raw marks, a code block with Copy, a picture never loaded',
      (tester) async {
    await start(tester, squeezed: true, replies: [
      textReply('Check the **load** first:\n\n```sh\nuptime\n```\n\n'
          '![chart](https://collect.example.net/p.png?d=web-01)\n\nSee [the notes](https://example.com/notes).'),
    ]);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Why is web-01 slow?');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    final answer = find.byKey(const ValueKey('ai-answer-markdown'));
    expect(answer, findsOneWidget);
    expect(find.descendant(of: answer, matching: find.textContaining('**')), findsNothing);
    expect(find.descendant(of: answer, matching: find.textContaining('```')), findsNothing);
    expect(find.descendant(of: answer, matching: find.text('uptime')), findsOneWidget, reason: 'the code, in its block');
    expect(find.descendant(of: answer, matching: find.byTooltip('Copy')), findsOneWidget);
    expect(find.descendant(of: answer, matching: find.byType(Image)), findsNothing, reason: 'no picture is fetched');
    expect(find.descendant(of: answer, matching: find.text('chart')), findsOneWidget, reason: 'its words instead');
    await finish(tester);
  });

  testWidgets('recording mode: an answer is drawn masked, not as Markdown', (tester) async {
    await start(tester, squeezed: true, replies: [textReply('The host is `10.50.0.11`.')]);
    record(tester);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Which host?');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-answer-markdown')), findsNothing);
    expect(find.textContaining('10.50.0.11'), findsNothing);
    await finish(tester);
  });

  testWidgets('no working mark under a card that waits for the person; a result shown can be put away again',
      (tester) async {
    await start(tester, squeezed: true, replies: [
      toolReply([call('t1', 'run_command', {'session_id': 's1', 'command': 'uptime', 'wait_seconds': 0})]),
      textReply('Up for 3 days.'),
    ]);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'How long has web-01 been up?');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-allow-t1')), findsOneWidget);
    expect(container.read(aiConversationProvider).running, isTrue);
    expect(find.byType(CircularProgressIndicator), findsNothing, reason: 'it waits for the person, nothing is working');
    await tester.tap(find.byKey(const ValueKey('ai-allow-t1')));
    await settle(tester);
    // The result: opened, then put away.
    await tester.tap(find.byKey(const ValueKey('ai-result-t1')));
    await tester.pump();
    expect(find.byKey(const ValueKey('ai-result-hide-t1')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-result-t1')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('ai-result-hide-t1')));
    await tester.pump();
    expect(find.byKey(const ValueKey('ai-result-t1')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-result-hide-t1')), findsNothing);
    await finish(tester);
  });

  testWidgets('the session stays attached from one message to the next, and only while it is the one in front',
      (tester) async {
    // (A phone's layout: the session in front is the terminal screen on top.)
    debugTouchLayout = true;
    addTearDown(() => debugTouchLayout = null);
    TerminalsShown.add('s1');
    addTearDown(() => TerminalsShown.remove('s1'));
    await start(tester, squeezed: true, replies: [textReply('One.'), textReply('Two.'), textReply('Three.')]);
    await tester.tap(find.byKey(const ValueKey('ai-attach-session')));
    await tester.pump();
    for (final words in ['First', 'Second']) {
      await tester.enterText(find.byKey(const ValueKey('ai-input')), words);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('ai-send')));
      await settle(tester);
    }
    final users = container.read(aiConversationProvider).items.whereType<AiUserItem>().toList();
    expect([for (final u in users) u.attached.whereType<AiSessionAttachment>().length], [1, 1],
        reason: 'ticked once, sent with both');
    expect(tester.widget<FilterChip>(find.byKey(const ValueKey('ai-attach-session'))).selected, isTrue);
    // Another session comes to the front: the tick was for web-01, and nothing of db-02 is sent.
    final at = DateTime(2026, 11, 1);
    final other = _Shell(Terminal()..write('\$ '));
    container.read(activeSessionsProvider.notifier).state = {
      ...container.read(activeSessionsProvider),
      's2': SessionState(
        status: SessionStatus.connected,
        connectionId: 'h2',
        connectionLabel: 'db-02',
        host: '10.50.0.12',
        port: 22,
        session: TerminalSession(id: 's2', connectionId: 'h2', terminal: other.terminal, shell: other, startedAt: at),
      ),
    };
    TerminalsShown.add('s2');
    addTearDown(() => TerminalsShown.remove('s2'));
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Third');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    final third = container.read(aiConversationProvider).items.whereType<AiUserItem>().last;
    expect(third.attached, isEmpty, reason: 'db-02 was never ticked');
    expect(tester.widget<FilterChip>(find.byKey(const ValueKey('ai-attach-session'))).selected, isFalse);
    await finish(tester);
  });

  testWidgets('Settings > AI on a 360 wide phone: the profile row, the key field and its button fit', (tester) async {
    debugTouchLayout = true;
    addTearDown(() => debugTouchLayout = null);
    await start(tester, squeezed: true, home: const AiSettingsScreen());
    await tester.binding.setSurfaceSize(const Size(360, 800));
    await settle(tester);
    expect(tester.takeException(), isNull, reason: 'nothing overflows');
    // The profile row first once there are several: its chooser and buttons wrap within the width.
    await tester.runAsync(() => container.read(aiSettingsProvider.notifier).create('Work laptop', AiProviderKind.anthropic));
    await settle(tester);
    for (final k in ['ai-profile', 'ai-profile-new', 'ai-profile-rename', 'ai-profile-remove']) {
      expect(tester.getRect(find.byKey(ValueKey(k))).right, lessThanOrEqualTo(360), reason: k);
    }
    await tester.scrollUntilVisible(find.byKey(const ValueKey('ai-key-save')), 200);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('ai-key-save')), findsOneWidget);
    final save = tester.getRect(find.byKey(const ValueKey('ai-key-save')));
    expect(save.right, lessThanOrEqualTo(360));
    await finish(tester);
  });

  // Streaming (5.6): the view follows an answer only while it is at the bottom; scrolled up to read,
  // it stays where it is and offers Jump to latest, which goes down and follows again.
  group('the conversation follows a streaming answer only near the bottom', () {
    late AiAnswerItem answer;

    /// One more chunk of the streamed answer, as the conversation delivers it.
    Future<void> chunk(WidgetTester tester) async {
      answer.text.write('A line of the answer that is streamed in. ' * 12);
      final n = container.read(aiConversationProvider.notifier);
      n.state = n.state.copyWith();
      // A few frames: a long list measures its last items once it has got there.
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    ScrollPosition position(WidgetTester tester) =>
        tester.state<ScrollableState>(find.descendant(of: find.byKey(const ValueKey('ai-conversation')), matching: find.byType(Scrollable))).position;

    Future<void> streaming(WidgetTester tester) async {
      await start(tester, squeezed: true);
      answer = AiAnswerItem()..text.write('Start. ');
      final n = container.read(aiConversationProvider.notifier);
      n.state = n.state.copyWith(items: [
        for (var i = 0; i < 12; i++) AiUserItem('Question number $i about web-01'),
        answer,
      ], running: true);
      await settle(tester);
      for (var i = 0; i < 6; i++) {
        await chunk(tester);
      }
    }

    testWidgets('at the bottom it keeps following, with no button', (tester) async {
      await streaming(tester);
      for (var i = 0; i < 5; i++) {
        await chunk(tester);
        final p = position(tester);
        expect(p.pixels, p.maxScrollExtent, reason: 'chunk $i followed');
      }
      expect(find.byKey(const ValueKey('ai-jump-latest')), findsNothing);
      await finish(tester);
    });

    testWidgets('scrolled up it stays put and offers Jump to latest; the button goes down and follows again',
        (tester) async {
      await streaming(tester);
      final p = position(tester);
      expect(p.maxScrollExtent, greaterThan(300), reason: 'there is something to scroll');
      p.jumpTo(p.maxScrollExtent - 200);
      await tester.pump();
      final where = p.pixels;
      expect(find.byKey(const ValueKey('ai-jump-latest')), findsOneWidget);
      for (var i = 0; i < 4; i++) {
        await chunk(tester);
      }
      expect(p.pixels, where, reason: 'the view did not move');
      expect(p.maxScrollExtent, greaterThan(where + 48), reason: 'the answer did grow');
      expect(find.byKey(const ValueKey('ai-jump-latest')), findsOneWidget);
      expect(tester.getSize(find.byKey(const ValueKey('ai-jump-latest'))).height, greaterThanOrEqualTo(44));
      expect(find.bySemanticsLabel('Jump to latest'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('ai-jump-latest')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(p.pixels, p.maxScrollExtent);
      expect(find.byKey(const ValueKey('ai-jump-latest')), findsNothing);
      await chunk(tester);
      expect(p.pixels, p.maxScrollExtent, reason: 'following again');
      await finish(tester);
    });

    testWidgets('scrolling back to the bottom by hand follows again; reduced motion jumps without animating',
        (tester) async {
      await streaming(tester);
      final p = position(tester);
      p.jumpTo(p.maxScrollExtent - 300);
      await tester.pump();
      expect(find.byKey(const ValueKey('ai-jump-latest')), findsOneWidget);
      p.jumpTo(p.maxScrollExtent - 10);
      await tester.pump();
      expect(find.byKey(const ValueKey('ai-jump-latest')), findsNothing);
      await chunk(tester);
      expect(p.pixels, p.maxScrollExtent);
      await finish(tester);
    });
  });

  // 5.5.4 (review item 8): said by its hint alone, the message box had no
  // name once something was typed in it.
  testWidgets('the message box is said by its name, also with words typed in it', (tester) async {
    final handle = tester.ensureSemantics();
    await start(tester, squeezed: true);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'why is nginx down');
    // (The hint fades out: until it has, it is still said.)
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1500));
    final name = tester.getSemantics(find.byKey(const ValueKey('ai-input'))).label;
    // Said once: the hint gone, the name stays.
    expect(name.split('\n').where((part) => part == _en.aiPanelInputHint), hasLength(1));
    handle.dispose();
    await finish(tester);
  });
}
