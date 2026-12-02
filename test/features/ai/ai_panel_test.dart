// ignore_for_file: invalid_use_of_protected_member
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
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
import 'package:zestssh/features/mcp/mcp_requests.dart';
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

  Future<void> start(WidgetTester tester, {required bool squeezed, List<Object> replies = const [], Widget? home}) async {
    FlutterSecureStorage.setMockInitialValues({if (squeezed) aiSecretName(AiProviderKind.anthropic): _key});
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

  testWidgets('the free plan: made-up examples behind the upgrade, in the panel and on the Settings page', (tester) async {
    await start(tester, squeezed: false);
    expect(find.byKey(const ValueKey('ai-locked')), findsOneWidget);
    expect(find.text('Why is web-01 slow?'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-input')), findsNothing);
    await finish(tester);
  });

  testWidgets('the free plan: the Settings page too', (tester) async {
    await start(tester, squeezed: false, home: const AiSettingsScreen());
    expect(find.byKey(const ValueKey('ai-locked')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-key-input')), findsNothing);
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

  testWidgets('recording mode: a card that asks shows the real command and host, never a stand-in beside Run it',
      (tester) async {
    await start(tester, squeezed: true, replies: [
      toolReply([call('t1', 'run_command', {'session_id': 's1', 'command': 'cat /etc/hostname', 'wait_seconds': 0})]),
      textReply('ok'),
    ]);
    record(tester);
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'name?');
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    // The question is what the person decides by: the command that would be typed and the host it
    // would be typed on, as they are, while Run it can be pressed.
    expect(find.byKey(const ValueKey('ai-allow-t1')), findsOneWidget);
    expect(onCard('t1', find.text('cat /etc/hostname')), findsOneWidget);
    expect(onCard('t1', find.text('web-01')), findsOneWidget);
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
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-allow-t1')), findsOneWidget);
    expect(onCard('t1', find.text('db-02')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-deny-t1')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-allow-t2')), findsOneWidget);
    expect(onCard('t2', find.text('web-01')), findsOneWidget);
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
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-allow-t1')), findsOneWidget);
    // The call names another script than the one talked about: the card says which.
    expect(onCard('t1', find.text('Rotate the deploy token')), findsOneWidget);
    record(tester);
    await tester.pump();
    expect(onCard('t1', find.text('Rotate the deploy token')), findsOneWidget);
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

  testWidgets('a selection that was offered is dropped when the panel closes, and by New conversation', (tester) async {
    await start(tester, squeezed: true, replies: [textReply('one')], home: const Scaffold(body: Row(children: [Spacer(), AiDock()])));
    container.read(aiPendingSelectionProvider.notifier).state = 'ssh deploy@192.168.10.7';
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'hello');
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
}
