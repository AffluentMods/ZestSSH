import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/terminal/running_app_icon.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/sync_health_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/app_theme.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/desktop/widgets/pill_bar.dart';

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

SessionState _session(String id, String label) => SessionState(
      status: SessionStatus.connected,
      connectionId: 'c-$id',
      connectionLabel: label,
      host: '10.0.0.10',
      port: 22,
      username: 'deploy',
      session: TerminalSession(
        id: id,
        connectionId: 'c-$id',
        terminal: Terminal(),
        shell: _Shell(),
        startedAt: DateTime(2026, 12, 3, 12),
      ),
    );

void main() {
  group('detectRunningApp', () {
    test('recognizes clear foreground programs from terminal titles', () {
      expect(detectRunningApp('vim /etc/hosts')?.app, RunningApp.vim);
      expect(detectRunningApp('nvim init.lua')?.name, 'nvim');
      expect(detectRunningApp('main.dart (/repo) - NVIM')?.app, RunningApp.vim);
      expect(detectRunningApp('config.yaml + (~) - VIM')?.name, 'vim');
      expect(detectRunningApp('htop')?.app, RunningApp.monitor);
      expect(detectRunningApp('root@web-01: btop')?.name, 'btop');
      expect(detectRunningApp('sudo top -d 1')?.name, 'top');
      expect(detectRunningApp('less /var/log/syslog')?.app, RunningApp.pager);
      expect(detectRunningApp('man 5 ssh_config')?.name, 'man');
      expect(detectRunningApp('tmux: 0:bash')?.app, RunningApp.tmux);
      expect(detectRunningApp('sudo -u root docker logs api')?.app, RunningApp.docker);
      expect(detectRunningApp('deploy@app: /usr/bin/python3 manage.py')?.app, RunningApp.python);
      expect(detectRunningApp('env NODE_ENV=prod node server.js')?.app, RunningApp.node);
      expect(detectRunningApp('ssh jump@10.0.0.5')?.app, RunningApp.ssh);
      expect(detectRunningApp('git rebase -i HEAD~3')?.app, RunningApp.git);
    });

    test('returns null for shells, paths, hostnames, and unclear titles', () {
      for (final title in [
        null,
        '',
        '   ',
        'bash',
        'zsh',
        'user@python-prod: ~',
        'deploy@docker-01: /var/lib/docker',
        'deploy@web-01: ~/vim/notes',
        'deploy@web-01: ./node_modules',
        'user@ssh-bastion: /home/deploy/top/logs',
        'my-top-server',
        'less-than-zero',
      ]) {
        expect(detectRunningApp(title), isNull, reason: 'should ignore "$title"');
      }
    });
  });

  group('PillBar _KindTile integration', () {
    setUp(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), (call) async => false));
    tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), null));

    testWidgets('shows detected app icon in tab, falls back to terminal icon, and suppresses in recording mode',
        (tester) async {
      AppColors.applyTheme(BuiltInThemes.getById('default_dark').colorScheme);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      tester.view.physicalSize = const Size(1400, 300);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        syncHealthClockProvider.overrideWith((ref) => const Stream<DateTime>.empty()),
      ]);
      addTearDown(container.dispose);

      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.dark(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: PillBar(
              activeNav: NavSection.hosts,
              activeSessionId: 's1',
              terminalShown: true,
              sessions: [MapEntry('s1', _session('s1', 'web-01'))],
              onNavChanged: (_) {},
              onSessionSelected: (_) {},
              onSessionClosed: (_) {},
              onNewSession: () {},
              onCommandPalette: () {},
              onHelp: () {},
            ),
          ),
        ),
      ));
      await tester.pump();

      final tile = find.byKey(const ValueKey('tab-kind-s1'));
      expect(tile, findsOneWidget);
      // Default: no terminal title -> normal terminal icon.
      expect(find.descendant(of: tile, matching: find.byIcon(LucideIcons.terminal)), findsOneWidget);

      // Server sends OSC title for nvim -> switches to fileCode icon with tooltip "nvim".
      container.read(terminalTitleProvider('s1').notifier).state = 'init.lua - NVIM';
      await tester.pump();
      expect(find.descendant(of: tile, matching: find.byIcon(LucideIcons.fileCode)), findsOneWidget);
      expect(find.descendant(of: tile, matching: find.byTooltip('nvim')), findsOneWidget);

      // Recording mode enabled -> must suppress running app icon and fall back to terminal icon.
      container.read(recordingModeProvider.notifier).state = true;
      await tester.pump();
      expect(find.descendant(of: tile, matching: find.byIcon(LucideIcons.terminal)), findsOneWidget);
      expect(find.descendant(of: tile, matching: find.byIcon(LucideIcons.fileCode)), findsNothing);
      expect(find.descendant(of: tile, matching: find.byTooltip('nvim')), findsNothing);

      // Recording mode turned off -> running app icon returns.
      container.read(recordingModeProvider.notifier).state = false;
      await tester.pump();
      expect(find.descendant(of: tile, matching: find.byIcon(LucideIcons.fileCode)), findsOneWidget);

      // Title returns to shell prompt -> falls back to terminal icon.
      container.read(terminalTitleProvider('s1').notifier).state = 'deploy@web-01: ~';
      await tester.pump();
      expect(find.descendant(of: tile, matching: find.byIcon(LucideIcons.terminal)), findsOneWidget);
    });
  });
}
