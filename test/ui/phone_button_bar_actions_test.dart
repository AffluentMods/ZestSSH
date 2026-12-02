// A phone's and a tablet's terminal and the app's own actions (5.0): a
// button of the session's button bar may call any of them, and a phone's
// terminal answered five (Find, the command window, zoom, Settings, recording
// mode): the rest said "cannot be used here", though the screen has most of
// them, in its toolbar, its menu and its keys for a keyboard plugged in.
// Now it answers each one it has, the way the screen's own control does it,
// and still says no for what only a computer's shell has and for what this
// session cannot do. And keys that send (5.0), which a phone's terminal has
// run since they came, can be made in a phone's Settings (only a computer's
// had them), held to the phone's own keys.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/ai/widgets/ai_panel.dart' show AiPanel;
import 'package:zestssh/features/button_bar/button_bar_providers.dart';
import 'package:zestssh/features/button_bar/key_mappings.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/shortcuts/shortcut_action.dart';
import 'package:zestssh/features/shortcuts/shortcut_key.dart';
import 'package:zestssh/features/shortcuts/shortcut_words.dart';
import 'package:zestssh/features/shortcuts/tablet_shortcuts.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/shortcut_overrides_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/router/routes.dart';
import 'package:zestssh/services/connection_health_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/home/widgets/quick_connect_bar.dart' show quickConnectFocusWanted;
import 'package:zestssh/ui/screens/settings/keyboard_row_screen.dart';
import 'package:zestssh/ui/screens/settings/phone_settings_search.dart';
import 'package:zestssh/ui/screens/terminal/terminal_screen.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart' show debugTopSnackBarOnPhone;
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import 'sharing_ui_fakes.dart';

class _Health extends ConnectionHealthNotifier {}

final _l10n = lookupAppLocalizations(const Locale('en'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? clipboard;

  setUp(() {
    clipboard = null;
    quickConnectFocusWanted.value = false;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    debugTopSnackBarOnPhone = null;
    debugTouchLayout = null;
  });

  /// A phone's terminal of the session s1 in a router whose other pages say
  /// their own path; [second]: with another session open beside it.
  Future<({ProviderContainer container, GoRouter router, List<String> typed})> pumpTerminal(
    WidgetTester tester, {
    bool second = false,
    Map<String, Object> prefs = const {},
    TargetPlatform platform = TargetPlatform.android,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    // (A phone's notices, though the tests run on a computer.)
    debugTopSnackBarOnPhone = true;
    debugTouchLayout = true;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      switch (call.method) {
        case 'Clipboard.setData':
          clipboard = (call.arguments as Map)['text'] as String?;
          return null;
        case 'Clipboard.getData':
          return clipboard == null ? null : <String, Object?>{'text': clipboard};
        case 'Clipboard.hasStrings':
          return <String, Object?>{'value': clipboard != null};
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    tester.view.physicalSize = const Size(1800, 1600);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'cursor_blink': false, ...prefs});
    final shared = await SharedPreferences.getInstance();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(shared),
      activeSessionsProvider.overrideWith(FakeSessions.new),
      connectionHealthProvider.overrideWith((ref) => _Health()),
    ]);
    addTearDown(container.dispose);
    final sessions = container.read(activeSessionsProvider.notifier) as FakeSessions;
    sessions.show({
      's1': connectedSession('s1', 'Web 1'),
      if (second) 's2': connectedSession('s2', 'Db 1', host: '10.50.0.22'),
    });
    final typed = <String>[];
    sessions.state['s1']!.session!.terminal.onOutput = typed.add;
    final router = GoRouter(initialLocation: '/terminal/s1', routes: [
      GoRoute(
          path: '/terminal/:sessionId',
          builder: (context, state) => TerminalScreen(
              key: ValueKey('terminal-${state.pathParameters['sessionId']}'),
              sessionId: state.pathParameters['sessionId']!)),
      GoRoute(path: '/', builder: (context, state) => const Scaffold(body: Text('page /'))),
      GoRoute(path: '/:rest(.*)', builder: (context, state) => Scaffold(body: Text('page ${state.uri.path}'))),
    ]);
    addTearDown(router.dispose);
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
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(TerminalView), findsOneWidget);
    return (container: container, router: router, typed: typed);
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
    debugDefaultTargetPlatformOverride = null;
    debugTopSnackBarOnPhone = null;
    debugTouchLayout = null;
  }

  String at(GoRouter router) => router.routerDelegate.currentConfiguration.uri.path;

  testWidgets('a new host, Help and support, and quick connect go where the screen\'s own keys go', (tester) async {
    final app = await pumpTerminal(tester);
    final actions = app.container.read(appActionRunnerProvider);

    expect(actions.run(ShortcutAction.newConnection), isTrue);
    await settle(tester);
    expect(find.text('page ${Routes.connectionEdit}'), findsOneWidget);
    app.router.pop();
    await settle(tester);

    expect(actions.run(ShortcutAction.supportHub), isTrue);
    await settle(tester);
    expect(find.text('page ${Routes.supportHub}'), findsOneWidget);
    app.router.pop();
    await settle(tester);
    expect(find.byType(TerminalView), findsOneWidget);

    expect(actions.run(ShortcutAction.quickConnect), isTrue);
    await settle(tester);
    expect(at(app.router), Routes.home);
    expect(quickConnectFocusWanted.value, isTrue, reason: 'the quick connect field is to take the keyboard');
    await finish(tester);
  });

  testWidgets('the next and the previous session: the session beside this one, and nothing with one session',
      (tester) async {
    var app = await pumpTerminal(tester);
    var actions = app.container.read(appActionRunnerProvider);
    expect(actions.run(ShortcutAction.nextTab), isFalse, reason: 'there is no other session');
    expect(actions.run(ShortcutAction.previousTab), isFalse);
    expect(at(app.router), '/terminal/s1');
    await finish(tester);

    // Three sessions, so that next and previous are told apart.
    app = await pumpTerminal(tester, second: true);
    final sessions = app.container.read(activeSessionsProvider.notifier) as FakeSessions;
    sessions.show({...sessions.state, 's3': connectedSession('s3', 'Cache 1', host: '10.50.0.23')});
    actions = app.container.read(appActionRunnerProvider);
    expect(actions.run(ShortcutAction.nextTab), isTrue);
    await settle(tester);
    expect(at(app.router), '/terminal/s2');
    expect(find.byKey(const ValueKey('terminal-s2')), findsOneWidget);
    // (The terminal in front answers now: the other session's.)
    expect(app.container.read(appActionRunnerProvider).run(ShortcutAction.previousTab), isTrue);
    await settle(tester);
    expect(at(app.router), '/terminal/s1');
    expect(app.container.read(appActionRunnerProvider).run(ShortcutAction.previousTab), isTrue);
    await settle(tester);
    expect(at(app.router), '/terminal/s3', reason: 'round to the last one');
    await finish(tester);
  });

  testWidgets('the AI opens as the terminal\'s menu opens it: a sheet on a phone', (tester) async {
    final app = await pumpTerminal(tester);
    expect(app.container.read(appActionRunnerProvider).run(ShortcutAction.toggleAiPanel), isTrue);
    await settle(tester);
    expect(find.byType(AiPanel), findsOneWidget);
    await finish(tester);
  });

  testWidgets('Close tab asks before it disconnects, as the power button does', (tester) async {
    final app = await pumpTerminal(tester);
    expect(app.container.read(appActionRunnerProvider).run(ShortcutAction.closeTab), isTrue);
    await settle(tester);
    // It names the session that ends (with two panes up, which one).
    expect(find.text(_l10n.mobileSessionTabsDisconnectConfirm('Web 1')), findsOneWidget);
    await tester.tap(find.text(_l10n.cancel));
    await settle(tester);
    expect(app.container.read(activeSessionsProvider)['s1']?.status, SessionStatus.connected,
        reason: 'nothing ends before the question is answered');
    await finish(tester);
  });

  testWidgets('paste types the clipboard; copy with nothing selected says so; broadcast and the session\'s details '
      'open as the toolbar opens them', (tester) async {
    final app = await pumpTerminal(tester, second: true);
    final actions = app.container.read(appActionRunnerProvider);

    clipboard = 'uptime';
    expect(actions.run(ShortcutAction.paste), isTrue);
    await settle(tester);
    expect(app.typed.join(), 'uptime');

    expect(actions.run(ShortcutAction.copySelection), isTrue);
    await settle(tester);
    expect(find.text(_l10n.terminalNoSelection), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));

    expect(actions.run(ShortcutAction.toggleSessionInfo), isTrue);
    await settle(tester);
    expect(find.text('10.50.0.21'), findsWidgets, reason: "the session's details: its address");
    await tester.tapAt(const Offset(4, 4));
    await settle(tester);

    expect(actions.run(ShortcutAction.toggleBroadcast), isTrue);
    await settle(tester);
    expect(find.byKey(const ValueKey('broadcast-sheet-done')), findsOneWidget, reason: 'the broadcast dialog');
    await finish(tester);
  });

  testWidgets('what this session cannot do, and what only a computer has, is not done: the button says so',
      (tester) async {
    final app = await pumpTerminal(tester);
    final actions = app.container.read(appActionRunnerProvider);
    // One session: no broadcast. Not an SSH session (a played shell): no files, no tmux. The app
    // lock off: nothing to lock with.
    for (final action in const [
      ShortcutAction.toggleBroadcast,
      ShortcutAction.toggleSftpPanel,
      ShortcutAction.openTmux,
      ShortcutAction.lockApp,
      // A computer's shell alone.
      ShortcutAction.commandPalette,
      ShortcutAction.toggleFullscreen,
      ShortcutAction.reopenLastTab,
      ShortcutAction.toggleSidebar,
      ShortcutAction.toggleHostPanel,
      ShortcutAction.splitRight,
      ShortcutAction.splitDown,
      ShortcutAction.closeSplit,
      ShortcutAction.maximizePane,
    ]) {
      expect(actions.run(action), isFalse, reason: action.name);
    }
    await settle(tester);
    expect(at(app.router), '/terminal/s1');
    expect(find.byType(TerminalView), findsOneWidget);

    // Every action a button may call is one this list or the tests above name: a new one is
    // decided for a phone too.
    const answered = {
      ShortcutAction.findInTerminal, ShortcutAction.commandWindow, ShortcutAction.zoomIn, ShortcutAction.zoomOut,
      ShortcutAction.resetZoom, ShortcutAction.settings, ShortcutAction.toggleRecordingMode, ShortcutAction.nextTab,
      ShortcutAction.previousTab, ShortcutAction.closeTab, ShortcutAction.newConnection, ShortcutAction.quickConnect,
      ShortcutAction.supportHub, ShortcutAction.lockApp, ShortcutAction.copySelection, ShortcutAction.paste,
      ShortcutAction.toggleSftpPanel, ShortcutAction.toggleBroadcast, ShortcutAction.toggleAiPanel,
      ShortcutAction.toggleSessionInfo, ShortcutAction.openTmux,
    };
    const computerOnly = {
      ShortcutAction.commandPalette, ShortcutAction.toggleFullscreen, ShortcutAction.reopenLastTab,
      ShortcutAction.toggleSidebar, ShortcutAction.toggleHostPanel, ShortcutAction.splitRight,
      ShortcutAction.splitDown, ShortcutAction.closeSplit, ShortcutAction.maximizePane,
    };
    expect({...answered, ...computerOnly}, kZestAppActions.toSet());
    expect(answered.intersection(computerOnly), isEmpty);
    await finish(tester);
  });

  testWidgets('while ZestSSH is locked no action runs', (tester) async {
    final app = await pumpTerminal(tester, second: true);
    await app.container.read(isAppLockedProvider.notifier).lock(AppLockReason.byYou);
    final actions = app.container.read(appActionRunnerProvider);
    clipboard = 'uptime';
    for (final action in kZestAppActions) {
      expect(actions.run(action), isFalse, reason: action.name);
    }
    await settle(tester);
    expect(app.typed, isEmpty);
    expect(at(app.router), '/terminal/s1');
    await finish(tester);
  });

  testWidgets('a key that sends, made on this phone, types its text in the terminal the keyboard is in',
      (tester) async {
    final f5 = ShortcutKey(keyId: LogicalKeyboardKey.f5.keyId);
    final app = await pumpTerminal(tester, prefs: {
      KeyMappingsNotifier.kKey: encodeKeyMappings([KeyMapping(f5, const ZestAction.text('uptime', enter: true))]),
    });
    await tester.tap(find.byType(TerminalView));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.sendKeyEvent(LogicalKeyboardKey.f5);
    await settle(tester);
    expect(app.typed.join(), 'uptime\r');
    await finish(tester);
  });

  group('Settings > Keyboard and mouse on a phone', () {
    Future<ProviderContainer> pumpSettings(WidgetTester tester, TargetPlatform platform,
        {Map<String, Object> prefs = const {}}) async {
      debugDefaultTargetPlatformOverride = platform;
      debugTouchLayout = true;
      tester.view.physicalSize = const Size(390, 6000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      AppColors.applyTheme(BuiltInThemes.getById('default_dark').colorScheme);
      SharedPreferences.setMockInitialValues(prefs);
      final shared = await SharedPreferences.getInstance();
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(shared),
        recordingModeProvider.overrideWith((ref) => false),
      ]);
      addTearDown(container.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(platform: platform),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: const KeyboardRowScreen(),
        ),
      ));
      await tester.pumpAndSettle();
      return container;
    }

    /// [key] pressed with Shift and [modifier] held.
    Future<void> press(WidgetTester tester, LogicalKeyboardKey modifier, LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(modifier);
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets('has Keys that send, says they need a keyboard, and a key made there is kept', (tester) async {
      final container = await pumpSettings(tester, TargetPlatform.android);
      expect(find.byKey(const ValueKey('key-mappings-panel')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-keys-that-send-note')), findsOneWidget);
      expect(find.text('${_l10n.keyMapDesc} ${_l10n.keyMapNeedsKeyboard}'), findsOneWidget);
      expect(find.text(_l10n.keyMapEmpty), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('key-mapping-add')));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.enterText(find.byKey(const ValueKey('key-mapping-text')), 'df -h');
      await tester.tap(find.byKey(const ValueKey('key-mapping-save')));
      await tester.pumpAndSettle();
      final kept = container.read(keyMappingsProvider).single;
      expect(kept.key, ShortcutKey(keyId: LogicalKeyboardKey.f6.keyId));
      expect(kept.action, const ZestAction.text('df -h', enter: true));
      expect(find.byKey(const ValueKey('key-mapping-F6')), findsOneWidget, reason: 'listed on the page');
      expect(find.text(_l10n.keyMapEmpty), findsNothing);
      await finish(tester);
    });

    testWidgets('a key the app has on a phone is refused, by this device\'s keys: Ctrl+Shift+F on Android, '
        'Cmd+Shift+F on an iPad, where Ctrl+Shift+F is free', (tester) async {
      final find_ = shortcutName(_l10n, ShortcutAction.findInTerminal);
      // Android: Find is Ctrl+Shift+F.
      await pumpSettings(tester, TargetPlatform.android);
      await tester.tap(find.byKey(const ValueKey('key-mapping-add')));
      await tester.pumpAndSettle();
      await press(tester, LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyF);
      final ctrlF = ShortcutKey(keyId: LogicalKeyboardKey.keyF.keyId, ctrl: true, shift: true);
      expect(TabletShortcut.find.keyOn(TargetPlatform.android), ctrlF);
      expect(find.text(_l10n.keyMapUsedByFixedShortcut(ctrlF.displayLabel, find_)), findsOneWidget);
      expect(find.textContaining('change that shortcut'), findsNothing,
          reason: 'a phone has nowhere to change its keys');
      await finish(tester);

      // An iPad: Find is Cmd+Shift+F, and Ctrl+Shift+F is nobody's.
      await pumpSettings(tester, TargetPlatform.iOS);
      await tester.tap(find.byKey(const ValueKey('key-mapping-add')));
      await tester.pumpAndSettle();
      await press(tester, LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyF);
      expect(find.byKey(const ValueKey('key-mapping-error')), findsNothing);
      await press(tester, LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.keyF);
      final cmdF = ShortcutKey(keyId: LogicalKeyboardKey.keyF.keyId, meta: true, shift: true);
      expect(TabletShortcut.find.keyOn(TargetPlatform.iOS), cmdF);
      expect(find.text(_l10n.keyMapUsedByFixedShortcut(cmdF.displayLabel, find_)), findsOneWidget);
      await finish(tester);
    });

    test('the keys a phone has, by platform; a computer\'s bindings are not asked where they are given', () {
      final ctrlF = ShortcutKey(keyId: LogicalKeyboardKey.keyF.keyId, ctrl: true, shift: true);
      final cmdF = ShortcutKey(keyId: LogicalKeyboardKey.keyF.keyId, meta: true, shift: true);
      final android = tabletShortcutKeys(TargetPlatform.android), apple = tabletShortcutKeys(TargetPlatform.iOS);
      expect(android[ctrlF], ShortcutAction.findInTerminal);
      expect(android[cmdF], isNull);
      expect(apple[cmdF], ShortcutAction.findInTerminal);
      expect(apple[ctrlF], isNull);
      expect(android.values.toSet(), {for (final s in TabletShortcut.values) s.action});

      final bindings = ShortcutBindings(<ShortcutAction, ShortcutKey>{});
      KeyMappingRefusal? on(Map<ShortcutKey, ShortcutAction>? fixed, ShortcutKey key) =>
          keyMappingRefusal(key, bindings: bindings, mappings: const [], fixedKeys: fixed);
      // A computer: its bindings (Ctrl+Shift+F is Find's default).
      expect(on(null, ctrlF), isA<KeyUsedByShortcut>().having((r) => r.fixed, 'fixed', isFalse));
      // An iPad: Ctrl+Shift+F is free though a computer binds it; Cmd+Shift+F is the iPad's own.
      expect(on(apple, ctrlF), isNull);
      expect(on(apple, cmdF), isA<KeyUsedByShortcut>().having((r) => r.fixed, 'fixed', isTrue));
      // What needs a modifier, and what the app keeps, is refused there as anywhere.
      expect(on(apple, ShortcutKey(keyId: LogicalKeyboardKey.keyA.keyId)), isA<KeyNeedsModifier>());
      expect(on(apple, ShortcutKey(keyId: LogicalKeyboardKey.digit1.keyId, ctrl: true)), isA<KeyReserved>());
    });

    test('a phone\'s Settings search finds Keys that send on the Keyboard and mouse page', () {
      final found = [
        for (final s in kPhoneSettingsIndex)
          if (s.name(_l10n) == _l10n.keyMapTitle) s,
      ];
      expect(found, hasLength(1));
      expect(found.single.page, PhoneSettingsPage.keyboardRow);
      expect(jsonEncode(found.single.about?.call(_l10n)), contains('types a text or runs a snippet'));
    });
  });
}
