import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/features/tickets/pointer_seen.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/desktop/widgets/settings_inline_view.dart';
import 'package:zestssh/ui/screens/settings/settings_screen.dart';
import 'package:zestssh/ui/screens/terminal/terminals_shown.dart';
import 'package:zestssh/utils/platform_utils.dart';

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

/// A shell that only stands there: the session in front's terminal is what
/// the test writes into it.
class _Shell implements ShellService {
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

/// Copy setup details (support, 21 November 2026): in the computer layout's
/// Settings (About) and on the phone's Settings page, the same text "Include
/// diagnostics" sends, with the Setup part saying the device and the layout
/// it was copied on, the settings changed, and the session in front without
/// its host, its user or its title.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  final copyRow = find.byKey(const ValueKey('settings-copy-setup'));
  String? copied;
  late ProviderContainer container;
  late AppDatabase db;

  setUp(() {
    copied = null;
    PointerSeen.instance.reset();
    TerminalsShown.clear();
    NotificationCenter.debugToastsDrawn = true;
    PackageInfo.setMockInitialValues(
      appName: 'ZestSSH',
      packageName: 'com.affluentlabs.zestssh',
      version: '4.1.2',
      buildNumber: '321',
      buildSignature: '',
    );
  });

  tearDown(() {
    debugTouchLayout = null;
    largeScreenLayout = LargeScreenLayout.computer;
    TerminalsShown.clear();
    NotificationCenter.debugToastsDrawn = null;
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> pump(WidgetTester tester, Widget screen,
      {required Size size, bool touch = false, Map<String, Object> prefs = const {}}) async {
    debugTouchLayout = touch;
    L10nGlobal.update(en);
    final t = BuiltInThemes.getById('default_dark');
    AppColors.applyTheme(t.colorScheme);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({kSettingsLastSectionKey: 'about', ...prefs});
    final shared = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(shared),
      recordingModeProvider.overrideWith((ref) => false),
      databaseSessionProvider.overrideWith((ref) => DatabaseSessionNotifier()..seed(db)),
      orchardDatabaseStorageProvider.overrideWithValue(_NoOrchards()),
    ]);
    addTearDown(container.dispose);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (context, state) => Scaffold(body: screen)),
      GoRoute(path: '/:rest(.*)', builder: (context, state) => Scaffold(body: Text('page ${state.uri}'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: t.toThemeData(compact: touch ? false : null),
        routerConfig: router,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
      ),
    ));
    await settle(tester);
  }

  Future<void> copy(WidgetTester tester) async {
    if (copyRow.evaluate().isEmpty) {
      await tester.scrollUntilVisible(copyRow, 300, scrollable: find.byType(Scrollable).first);
    }
    await tester.ensureVisible(copyRow);
    await tester.pump();
    await tester.tap(copyRow);
    await settle(tester);
    expect(copied, isNotNull, reason: 'copied');
  }

  /// The lines of the Setup part of what was copied.
  List<String> setupOf(String text) {
    final at = text.indexOf('\nSetup:\n');
    expect(at, greaterThan(0), reason: text);
    return text.substring(at + '\nSetup:\n'.length).split('\n\n').first.split('\n').map((l) => l.trim()).toList();
  }

  List<String> said() => [for (final n in container.read(notificationCenterProvider).history) n.title];

  Future<void> takeDown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 10));
  }

  testWidgets("a computer: About's row copies the diagnostics with the Setup part, and says so", (tester) async {
    await pump(tester, const SettingsInlineView(),
        size: const Size(1274, 2400), prefs: {'desktop_right_click_paste': false, 'copy_on_select': false});
    expect(find.text(en.setupDetailsTitle), findsOneWidget);
    expect(find.text(en.setupDetailsDesc), findsOneWidget);
    await copy(tester);
    expect(copied, startsWith('ZestSSH diagnostics\nApp: ZestSSH 4.1.2 (321)'));
    final setup = setupOf(copied!);
    expect(setup.first, 'Device: computer, computer layout');
    expect(setup[1], startsWith('Window: 1274 x 2400 logical pixels'));
    expect(setup.any((l) => l.startsWith('Hardware keyboard')), isFalse, reason: "a computer's keyboard is a given");
    expect(setup, containsAllInOrder(<String>[
      'Settings changed from their defaults (2):',
      'Keyboard and mouse > Right-click paste: Off',
      'Terminal and SSH > Copy on select: Off',
      'Session in front: none',
    ]));
    expect(said(), contains(en.setupDetailsCopied));
    await takeDown(tester);
  });

  testWidgets('a tablet in the computer layout: the same row, the tablet and its layout said', (tester) async {
    await pump(tester, const SettingsInlineView(), size: const Size(1280, 800), touch: true);
    await copy(tester);
    final setup = setupOf(copied!);
    expect(setup.first, 'Device: tablet, computer layout (a large screen)');
    expect(setup[1], startsWith('Screen: 1280 x 800 logical pixels'));
    expect(setup, contains('Hardware keyboard: no key came in this run'));
    expect(setup, contains('Settings changed from their defaults: none'));
    await takeDown(tester);
  });

  testWidgets("a tablet showing the tabs: the phone's Settings page has the row, and the choice is said",
      (tester) async {
    largeScreenLayout = LargeScreenLayout.tabs;
    await pump(tester, const SettingsBody(bottomPadding: 16),
        size: const Size(1280, 800), touch: true, prefs: {'large_screen_layout': 'tabs'});
    await copy(tester);
    final setup = setupOf(copied!);
    expect(setup.first, 'Device: tablet, tabs (chosen in Layout on a large screen)');
    expect(setup, contains('General > Layout on a large screen: Tabs'));
    await takeDown(tester);
  });

  testWidgets('a phone: the row copies, and the session in front is said without its host, its user or its title',
      (tester) async {
    await pump(tester, const SettingsBody(bottomPadding: 16),
        size: const Size(390, 844), touch: true, prefs: {'scrollback_lines': 10000});
    final at = DateTime(2026, 11, 21);
    await tester.runAsync(() => db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: 'h1', label: 'web-01 production', host: '10.50.0.11', createdAt: at, updatedAt: at)
        .copyWith(compatibilityMode: const Value(true))));
    final terminal = Terminal()
      ..write('\x1b]0;deploy@web-01: ~/releases\x07')
      ..write('\x1b[?1049h\x1b[?1002h\x1b[?2004h')
      ..write('deploy@web-01:~\$ vim notes.txt');
    container.read(activeSessionsProvider.notifier).state = {
      's1': SessionState(
        status: SessionStatus.connected,
        connectionId: 'h1',
        connectionLabel: 'web-01 production',
        host: '10.50.0.11',
        port: 22,
        username: 'deploy',
        session: TerminalSession(id: 's1', connectionId: 'h1', terminal: terminal, shell: _Shell(), startedAt: at),
      ),
    };
    addTearDown(() => container.read(activeSessionsProvider.notifier).state = {});
    TerminalsShown.add('s1');

    await copy(tester);
    final setup = setupOf(copied!);
    expect(setup.first, 'Device: phone, tabs');
    expect(setup[1], startsWith('Screen: 390 x 844 logical pixels'));
    expect(setup, contains('Terminal and SSH > ${en.settingsScrollbackLines}: 10000 lines'));
    expect(
      setup.last,
      'Session in front: SSH, connected; alternate screen on; the program holds the mouse (clicks, drags and the '
      'wheel); bracketed paste on; tmux mode off; compatibility mode on',
    );
    for (final never in ['10.50.0.11', 'web-01', 'deploy', 'releases', 'notes.txt', 'production']) {
      expect(copied, isNot(contains(never)), reason: never);
    }
    await takeDown(tester);
  });

  testWidgets("the phone's search finds Copy setup details, and its result copies as the row does", (tester) async {
    await pump(tester, const SettingsBody(bottomPadding: 16), size: const Size(390, 844), touch: true);
    await tester.enterText(find.byKey(const ValueKey('settings-search')), 'setup');
    await tester.pump();
    expect(find.text(en.setupDetailsCopy), findsOneWidget);
    expect(find.text(en.setupDetailsDesc), findsOneWidget, reason: 'what it holds, under it');
    await tester.tap(find.text(en.setupDetailsCopy));
    await settle(tester);
    expect(setupOf(copied!).first, 'Device: phone, tabs');
    await takeDown(tester);
  });
}
