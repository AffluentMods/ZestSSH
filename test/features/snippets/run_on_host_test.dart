import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/daos/connections_dao.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/spaces.dart' show Space;
import 'package:zestssh/features/snippets/run_snippet.dart';
import 'package:zestssh/features/snippets/state/snippet_usage_provider.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/snippet_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/ui/screens/snippets/snippets_screen.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;
import 'package:zestssh/utils/redactor.dart';

/// A snippet run on a host from a computer's snippet library and editor
/// (found in a docs check). The editor's Run sent the raw command,
/// `${VAR}` and all, with no dangerous-command check; with no session open to
/// the host the command was copied and nothing ran; a snippet's default host
/// was saved and never used; and "Press Enter after pasting a snippet" did
/// nothing on a computer (the palette and the Inspector never entered it).
class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  final opened = <String>[];
  final sent = <(String, String)>[];

  /// What the session was told of what is typed into a terminal, when.
  final noted = <String>[];

  @override
  void noteFilledSecrets(Terminal terminal, Iterable<String> secrets) => noted.addAll(secrets);

  SessionState _state(String id, String connectionId, SessionStatus status) => SessionState(
        status: status,
        connectionId: connectionId,
        connectionLabel: connectionId,
        host: '$connectionId.example.com',
        port: 22,
        session: TerminalSession(
          id: id,
          connectionId: connectionId,
          terminal: Terminal(),
          shell: _Shell(),
          startedAt: DateTime(2026, 10, 22),
        ),
      );

  void seedConnected(String id, String connectionId) =>
      state = {...state, id: _state(id, connectionId, SessionStatus.connected)};

  void set(String id, SessionStatus status) =>
      state = {...state, id: _state(id, state[id]!.connectionId!, status)};

  @override
  String startSession(Connection connection,
      {bool allowDuplicate = false,
      String? usernameOverride,
      String? initialCommand,
      String? asAccount,
      bool unattended = false,
      Space? space}) {
    final id = 's-${connection.id}';
    opened.add(id);
    state = {...state, id: _state(id, connection.id, SessionStatus.connecting)};
    return id;
  }

  @override
  bool sendInput(String sessionId, Uint8List bytes, {bool atStart = false}) {
    sent.add((sessionId, utf8.decode(bytes)));
    return true;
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

Connection _host(String id, {String protocol = 'ssh'}) => Connection(
      id: id,
      label: id,
      host: '$id.example.com',
      port: 22,
      colorIndex: 0,
      protocol: protocol,
      zlibCompression: false,
      keepAliveSeconds: 0,
      envVars: '',
      forwardAgent: false,
      compatibilityMode: false,
      sortOrder: 0,
      sizeTier: 1,
      pinned: false,
      monitored: false,
      createdAt: DateTime(2026, 10, 15),
      updatedAt: DateTime(2026, 10, 15),
    );

Snippet _snippet(String command, {bool confirm = false, String? metadata}) => Snippet(
      id: 'sn-1',
      label: 'Disk',
      command: command,
      confirmBeforeRun: confirm,
      isDefault: false,
      metadata: metadata,
      sortOrder: 0,
      createdAt: DateTime(2026, 10, 22),
      updatedAt: DateTime(2026, 10, 22),
    );

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  setUp(() => debugTopSnackBarOnPhone = true);
  tearDown(() => debugTopSnackBarOnPhone = null);

  late ProviderContainer container;
  late _Sessions sessions;

  /// A button that does [run] with the app's context and ref.
  Future<void> pump(WidgetTester tester, Future<void> Function(BuildContext, WidgetRef) run,
      {Map<String, Object> prefs = const {},
      bool phone = false,
      Widget? page,
      List<Override> overrides = const []}) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues(prefs);
    final p = await SharedPreferences.getInstance();
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(p),
      activeSessionsProvider.overrideWith(_Sessions.new),
      ...overrides,
    ]);
    addTearDown(container.dispose);
    sessions = container.read(activeSessionsProvider.notifier) as _Sessions;
    debugTouchLayout = phone;
    addTearDown(() => debugTouchLayout = null);
    final router = GoRouter(routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => Scaffold(
          body: page ?? Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => run(context, ref),
              child: const Text('go'),
            ),
          ),
        ),
      ),
      GoRoute(path: '/terminal/:sessionId', builder: (_, state) => Text('terminal of ${state.pathParameters['sessionId']}')),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        routerConfig: router,
      ),
    ));
  }

  Future<void> go(WidgetTester tester) async {
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
  }

  group('on a host', () {
    Future<bool?> Function(BuildContext, WidgetRef) onHost(String host, String command,
        {bool confirm = false, bool literal = false, List<bool?>? into, String protocol = 'ssh'}) {
      return (context, ref) async {
        final done = await runCommandOnHost(context, ref,
            host: ConnectionWithDetails(connection: _host(host, protocol: protocol)),
            command: command,
            label: 'Disk',
            confirmFirst: confirm,
            literal: literal,
            snippetId: 'sn-1');
        into?.add(done);
        return done;
      };
    }

    testWidgets('a host that is SFTP only: nothing is opened, nothing sent, and why is said', (tester) async {
      final done = <bool?>[];
      await pump(tester, onHost('files-01', 'df -h', into: done, protocol: 'sftp'));
      await go(tester);
      expect(sessions.opened, isEmpty);
      expect(sessions.sent, isEmpty);
      expect(done, [false]);
      expect(find.text(l10n.hostSftpOnlyNoTerminal), findsOneWidget);
      expect(container.read(snippetUsageProvider)['sn-1'], isNull, reason: 'not counted');
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('with a live session: its variables filled in, entered there, counted', (tester) async {
      final done = <bool?>[];
      await pump(tester, onHost('h1', r'df -h ${MOUNT:-/srv}', into: done));
      sessions.seedConnected('live-1', 'h1');
      await go(tester);
      expect(sessions.sent, [('live-1', "df -h '/srv'\r")], reason: 'a value goes in quoted, as everywhere');
      expect(sessions.opened, isEmpty, reason: 'nothing new is opened');
      expect(done, [true]);
      expect(container.read(snippetUsageProvider)['sn-1']?.runCount, 1);
      expect(find.text(l10n.zestSnippetsRunSent('h1')), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });

    // A command run again from History is a shell line: what looks like a
    // snippet's variable is the shell's (found while checking the History
    // page).
    testWidgets('literal: \${HOME} and \$[1+1] reach the session exactly as written, nothing asked', (tester) async {
      await pump(tester, onHost('h1', r'echo ${HOME} $[1+1]', literal: true));
      sessions.seedConnected('live-1', 'h1');
      await go(tester);
      expect(find.byType(TextField), findsNothing, reason: 'no variable is asked for');
      expect(sessions.sent, [('live-1', r'echo ${HOME} $[1+1]' '\r')]);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets("not literal: the same line is a snippet's, and its variables are asked for first", (tester) async {
      await pump(tester, onHost('h1', r'echo ${HOME} $[1+1]'));
      sessions.seedConnected('live-1', 'h1');
      await go(tester);
      expect(sessions.sent, isEmpty, reason: 'not before its variables are answered');
      expect(find.byType(TextField), findsWidgets);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(sessions.sent, isEmpty);
    });

    testWidgets('literal, and risky: still checked first', (tester) async {
      await pump(tester, onHost('h1', r'rm -rf /var/www ${HOME}', literal: true));
      container.read(dangerousCommandProtectionProvider.notifier).state = true;
      sessions.seedConnected('live-1', 'h1');
      await go(tester);
      expect(find.text(l10n.dangerCommandTitle), findsOneWidget);
      await tester.tap(find.text(l10n.cancel).last);
      await tester.pumpAndSettle();
      expect(sessions.sent, isEmpty);
    });

    testWidgets('a risky command is checked first; cancelled, nothing runs and nothing is counted', (tester) async {
      await pump(tester, onHost('h1', 'rm -rf /'), prefs: {'dangerous_command_protection': true});
      container.read(dangerousCommandProtectionProvider.notifier).state = true;
      sessions.seedConnected('live-1', 'h1');
      await go(tester);
      expect(find.text(l10n.cancel), findsWidgets, reason: 'the dangerous-command check asks');
      await tester.tap(find.text(l10n.cancel).last);
      await tester.pumpAndSettle();
      expect(sessions.sent, isEmpty);
      expect(container.read(snippetUsageProvider)['sn-1'], isNull);
    });

    testWidgets('a value goes in quotes, and the check reads past them', (tester) async {
      await pump(tester, onHost('h1', r'rm -rf ${DIR:-/}'), prefs: {'dangerous_command_protection': true});
      container.read(dangerousCommandProtectionProvider.notifier).state = true;
      sessions.seedConnected('live-1', 'h1');
      await go(tester);
      expect(find.text(l10n.dangerCommandTitle), findsOneWidget);
      await tester.tap(find.text(l10n.cancel).last);
      await tester.pumpAndSettle();
      expect(sessions.sent, isEmpty);
    });

    testWidgets('its own "confirm before running" asks; declined, nothing runs', (tester) async {
      await pump(tester, onHost('h1', 'uptime', confirm: true));
      container.read(dangerousCommandProtectionProvider.notifier).state = true;
      sessions.seedConnected('live-1', 'h1');
      await go(tester);
      expect(find.text(l10n.snippetRunConfirmTitle), findsOneWidget);
      await tester.tap(find.text(l10n.cancel).last);
      await tester.pumpAndSettle();
      expect(sessions.sent, isEmpty);
    });

    testWidgets('with no session: one is opened in front, and the command is entered once it is connected',
        (tester) async {
      await pump(tester, onHost('h2', 'uptime'));
      await go(tester);
      expect(sessions.opened, ['s-h2']);
      expect(container.read(sidebarSectionProvider), SidebarSection.sessions);
      expect(container.read(v3ActiveSessionTabProvider), 's-h2');
      expect(find.text(l10n.docCheckSnippetOpening('h2')), findsOneWidget);
      expect(sessions.sent, isEmpty, reason: 'not before it is connected');

      sessions.set('s-h2', SessionStatus.connected);
      await tester.pump(const Duration(milliseconds: 100));
      expect(sessions.sent, isEmpty, reason: "the app's own work on a new connection goes first");
      await tester.pump(const Duration(milliseconds: 500));
      expect(sessions.sent, [('s-h2', 'uptime\r')]);
      expect(container.read(snippetUsageProvider)['sn-1']?.runCount, 1);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('on a phone, the session opened for it is the page in front', (tester) async {
      await pump(tester, onHost('h2', 'uptime'), phone: true);
      await go(tester);
      expect(find.text('terminal of s-h2'), findsOneWidget);
      sessions.set('s-h2', SessionStatus.connected);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 500));
      expect(sessions.sent, [('s-h2', 'uptime\r')]);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('on a phone, a live session it was sent to is shown; on a computer the page stays', (tester) async {
      await pump(tester, onHost('h1', 'uptime'), phone: true);
      sessions.seedConnected('live-1', 'h1');
      await go(tester);
      expect(sessions.sent, [('live-1', 'uptime\r')]);
      expect(find.text('terminal of live-1'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));

      await tester.pumpWidget(const SizedBox());
      await pump(tester, onHost('h1', 'uptime'));
      sessions.seedConnected('live-1', 'h1');
      await go(tester);
      expect(find.text('go'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('a session that does not connect runs nothing, and that is said', (tester) async {
      await pump(tester, onHost('h2', 'uptime'));
      await go(tester);
      sessions.set('s-h2', SessionStatus.error);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      expect(sessions.sent, isEmpty);
      expect(find.text(l10n.docCheckSnippetNotRun('h2')), findsOneWidget);
      await tester.pump(const Duration(seconds: 8));
    });
  });

  test('a snippet\'s default host: the one its metadata names, while it still exists', () {
    final hosts = [ConnectionWithDetails(connection: _host('h1')), ConnectionWithDetails(connection: _host('h2'))];
    String meta(String? id) => encodeSnippetMetadata(SnippetMetadata(defaultConnectionId: id)) ?? '';
    expect(defaultHostOf(hosts, meta('h2'))?.connection.id, 'h2');
    expect(defaultHostOf(hosts, meta('h-gone')), isNull, reason: 'deleted since');
    expect(defaultHostOf(hosts, null), isNull);
    expect(defaultHostOf(hosts, meta(null)), isNull);
  });

  group("a phone's Snippets", () {
    Future<GlobalKey<SnippetsScreenState>> open(WidgetTester tester, {String? defaultHost}) async {
      final key = GlobalKey<SnippetsScreenState>();
      await pump(tester, (_, _) async {}, phone: true, page: SnippetsScreen(key: key), overrides: [
        snippetsProvider.overrideWith((ref) => Stream.value([
              _snippet('df -h', metadata: encodeSnippetMetadata(SnippetMetadata(defaultConnectionId: defaultHost))),
            ])),
        snippetCategoryMetaMapProvider.overrideWithValue(const {}),
        connectionGroupsProvider.overrideWith((ref) => Stream.value(const [])),
        connectionsWithDetailsProvider.overrideWith((ref) => Stream.value([
              ConnectionWithDetails(connection: _host('h1')),
              ConnectionWithDetails(connection: _host('h2')),
            ])),
      ]);
      sessions.seedConnected('live-1', 'h1');
      sessions.seedConnected('live-2', 'h2');
      await tester.pumpAndSettle();
      return key;
    }

    testWidgets('a snippet with a default host runs there, from its card and from its sheet', (tester) async {
      final key = await open(tester, defaultHost: 'h2');
      expect(find.byTooltip(l10n.docCheckSnippetRunOnHost('h2')), findsOneWidget);
      // While recording, the host's name is hidden here as everywhere.
      final c = ProviderScope.containerOf(tester.element(find.byType(SnippetsScreen)));
      Redactor.instance.enabled = true;
      addTearDown(() => Redactor.instance.enabled = false);
      c.read(recordingModeProvider.notifier).state = true;
      await tester.pumpAndSettle();
      expect(find.byTooltip(l10n.docCheckSnippetRunOnHost('h2')), findsNothing);
      Redactor.instance.enabled = false;
      c.read(recordingModeProvider.notifier).state = false;
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('phone-snippet-run-sn-1')));
      await tester.pumpAndSettle();
      expect(sessions.sent, [('live-2', 'df -h\r')]);
      expect(find.text('terminal of live-2'), findsOneWidget);

      GoRouter.of(tester.element(find.text('terminal of live-2'))).pop();
      await tester.pumpAndSettle();
      key.currentState!.showSnippetActions('sn-1');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, l10n.docCheckSnippetRunOnHost('h2')));
      await tester.pumpAndSettle();
      expect(sessions.sent, hasLength(2));
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('one without a default host asks which host first', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip(l10n.zestSnippetsRunOn));
      await tester.pumpAndSettle();
      expect(find.text(l10n.zestSnippetsRunOnTitle), findsOneWidget);
      expect(sessions.sent, isEmpty);
      await tester.tap(find.text('h1'));
      await tester.pumpAndSettle();
      expect(sessions.sent, [('live-1', 'df -h\r')]);
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('typed at a session\'s prompt (the palette, the Inspector)', () {
    testWidgets('its masked values are told to the session before a key of it is typed', (tester) async {
      final terminal = Terminal();
      final notedWhenTyped = <List<String>>[];
      terminal.onOutput = (_) => notedWhenTyped.add([...sessions.noted]);
      await pump(tester, (context, ref) async {
        await runSnippetIn(context, ref, _snippet(r'login ${PW:secret}'), terminal);
      });
      await go(tester);
      await tester.enterText(find.byType(TextFormField), 'hunter22');
      await tester.pumpAndSettle();
      await tester.tap(find.text(lookupAppLocalizations(const Locale('en')).snippetVarPaste));
      await tester.pumpAndSettle();
      expect(notedWhenTyped, isNotEmpty);
      expect(notedWhenTyped.first, ['hunter22']);
    });

    for (final (pressEnter, typed) in [(false, 'free -m'), (true, 'free -m\r')]) {
      testWidgets('"Press Enter after pasting a snippet" ${pressEnter ? 'on: entered' : 'off: typed, waiting'}',
          (tester) async {
        final terminal = Terminal();
        final out = StringBuffer();
        terminal.onOutput = out.write;
        await pump(tester, (context, ref) async {
          await runSnippetIn(context, ref, _snippet('free -m'), terminal);
        });
        container.read(autoExecuteSnippetsProvider.notifier).state = pressEnter;
        await go(tester);
        expect(out.toString(), typed);
      });
    }
  });
}
