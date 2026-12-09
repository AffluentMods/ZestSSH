import 'dart:convert';
import 'dart:io' show File;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/ai/ai_provider.dart';
import 'package:zestssh/features/ai/ai_settings.dart';
import 'package:zestssh/features/ai/widgets/ai_panel.dart' show showAiSheet;
import 'package:zestssh/features/mcp/mcp_service.dart' show mcpNavigatorProvider;
import 'package:zestssh/features/script_recorder/script_recordings.dart' show TerminalRecorderScreen, scriptRecordingsProvider;
import 'package:zestssh/features/scripting/script_runs.dart' show scriptConnectorProvider;
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/theme_providers.dart';
import 'package:zestssh/providers/theme_sync_provider.dart';
import 'package:zestssh/services/connection_health_service.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/terminal/terminal_screen.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

import '../features/ai/ai_test_support.dart';
import '../features/scripting/script_test_support.dart' show TestConnector;
import 'shots_util.dart';

/// Marketing video frames for ZestSSH 5.0, drawn from the real widgets with the real fonts, dark
/// (Graphite), at a phone's size. The answers of ZestSSH AI are canned here (FakeAiClient): no model
/// and no network are used, so a caption must not present them as a live run. Personal Pro - Squeezed
/// is turned on by an override in this test only. Every host, address and output is made up, on the
/// website's demo fleet (192.168.10.x):
///
///   flutter test --dart-define=ZEST_SHOTS=true test/visual/marketing_50_shots_test.dart
///
/// Frames land in build/shots/marketing-5.0/(sequence)/, each sequence with a frames.txt for
/// ffmpeg's concat demuxer (file, then how long it is held):
///
///   ffmpeg -f concat -safe 0 -i frames.txt -vf fps=30,format=yuv420p -c:v libx264 -crf 16 out.mp4
const _dir = 'marketing-5.0';

const _phoneSize = Size(390, 844);

/// 1080 pixels wide.
const _ratio = 1080 / 390;

const _key = 'sk-ant-demo-only-not-a-real-key-0000';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  void set(Map<String, SessionState> sessions) => state = sessions;
}

class _Health extends ConnectionHealthNotifier {}

/// A shell that answers what is typed with made-up output, as web-01 would.
class _Shell extends ShellService {
  _Shell(this.prompt);

  final String prompt;
  late Terminal terminal;
  final typed = <String>[];
  final answers = <String, String>{};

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
    final text = utf8.decode(data);
    typed.add(text);
    final line = text.replaceAll('\r', '').replaceAll('\n', '');
    terminal.write('$line\r\n${answers[line] ?? ''}$prompt');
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

const _prompt = '\x1b[32mdeploy@web-01\x1b[0m:\x1b[34m~\x1b[0m\$ ';

const _du = 'du -sh /var/log/* | sort -h | tail -3';
const _rm = 'sudo rm /var/log/nginx/*.gz';

/// One sequence's frames and how long each is held, written out as frames.txt.
class _Reel {
  _Reel(this.name, this.key);

  final String name;
  final GlobalKey key;
  final _lines = <String>[];
  int _n = 0;
  String? _last;

  Future<void> frame(WidgetTester tester, double seconds) async {
    _assertDemoOnly('$name frame $_n');
    _n++;
    final file = 'f${_n.toString().padLeft(4, '0')}';
    await saveShot(tester, key, '$_dir/$name/$file', pixelRatio: _ratio);
    _lines
      ..add("file '$file.png'")
      ..add('duration ${seconds.toStringAsFixed(4)}');
    _last = file;
  }

  /// [frames] frames, one every 30th of a second, pumping the clock between them.
  Future<void> motion(WidgetTester tester, int frames) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 33));
      await frame(tester, 1 / 30);
    }
  }

  void done() {
    // The concat demuxer holds the last frame only if it is named again.
    if (_last != null) _lines.add("file '$_last.png'");
    File('build/shots/$_dir/$name/frames.txt').writeAsStringSync('${_lines.join('\n')}\n');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  final graphite = BuiltInThemes.getById('graphite');

  setUpAll(() async {
    if (!shotsEnabled) return;
    await loadShotFonts();
  });

  setUp(() {
    L10nGlobal.update(en);
    AppColors.applyTheme(graphite.colorScheme);
  });

  Future<void> settle(WidgetTester tester, [int rounds = 12]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  Future<({GlobalKey key, ProviderContainer container, Terminal terminal, _Shell shell})> pumpPhone(
      WidgetTester tester, FakeAiClient fake, String banner) async {
    realShadows();
    debugPhoneKeysRow = true;
    addTearDown(() => debugPhoneKeysRow = null);
    debugTouchLayout = true;
    addTearDown(() => debugTouchLayout = null);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity_status'), (call) async => null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    FlutterSecureStorage.setMockInitialValues({aiSecretName(AiProviderKind.anthropic): _key});
    SharedPreferences.setMockInitialValues({
      'app_theme_id': 'graphite',
      if (kAppToTerminalThemeId['graphite'] != null) 'terminal_theme': kAppToTerminalThemeId['graphite']!,
      'cursor_blink': false,
      'mcp_host_scopes': '{"ZestSSH AI":{"kind":"all"}}',
      'os_kind_c-web': 'ubuntu',
    });
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final at = DateTime(2026, 11, 30);
    await tester.runAsync(() => db.into(db.connections).insert(ConnectionsCompanion.insert(
        id: 'c-web', label: 'web-01', host: '192.168.10.21', colorValue: const Value(0xFFFF7A1A),
        lastConnected: Value(at), createdAt: at, updatedAt: at)));

    tester.view.physicalSize = _phoneSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);


    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      healthChecksEnabledProvider.overrideWith((ref) => false),
      appThemeIdProvider.overrideWith((ref) => 'graphite'),
      recordingModeProvider.overrideWith((ref) => false),
      activeSessionsProvider.overrideWith(_Sessions.new),
      connectionHealthProvider.overrideWith((ref) => _Health()),
      // Personal Pro - Squeezed, for this test only.
      isProProvider.overrideWith((ref) => _Pro()),
      scriptConnectorProvider.overrideWithValue(TestConnector((_) => throw StateError('nothing is opened here'))),
      mcpNavigatorProvider.overrideWithValue(() => null),
      aiClientFactoryProvider.overrideWithValue((kind, {required key, baseUrl}) => fake),
    ]);
    addTearDown(container.dispose);
    container.read(databaseSessionProvider.notifier).seed(db);
    container.read(isAppLockedProvider.notifier).state = false;

    final shell = _Shell(_prompt)
      ..answers[_du] = '412M\t/var/log/journal\r\n'
          '1.2G\t/var/log/syslog.d\r\n'
          '3.1G\t/var/log/nginx\r\n';
    final terminal = Terminal(maxLines: 1000);
    shell.terminal = terminal;
    (container.read(activeSessionsProvider.notifier) as _Sessions).set({
      's-web': SessionState(
        status: SessionStatus.connected,
        connectionId: 'c-web',
        connectionLabel: 'web-01',
        host: '192.168.10.21',
        port: 22,
        username: 'deploy',
        session: TerminalSession(
            id: 's-web', connectionId: 'c-web', terminal: terminal, shell: shell,
            startedAt: DateTime.now().subtract(const Duration(minutes: 12, seconds: 40))),
      ),
    });

    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: graphite.toThemeData(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: const TerminalScreen(sessionId: 's-web'),
        ),
      ),
    ));
    await settle(tester);
    terminal.write(banner);
    await settle(tester);
    return (key: key, container: container, terminal: terminal, shell: shell);
  }

  testWidgets('phone: ZestSSH AI asks before every command (canned answers)', (tester) async {
    if (!shotsEnabled) return;
    final fake = FakeAiClient([
      toolReply([call('t1', 'run_command', {'session_id': 's-web', 'command': _du, 'wait_seconds': 0})],
          text: "Let's see what's using the space in /var/log."),
      toolReply([call('t2', 'run_command', {'session_id': 's-web', 'command': _rm, 'wait_seconds': 0})],
          text: 'Old nginx logs take 3.1G. Rotated .gz files can usually go. Shall I delete them?'),
      textReply("Okay, I won't delete anything. To keep fewer of them, lower `rotate` in /etc/logrotate.d/nginx."),
    ]);
    final (:key, :container, :terminal, :shell) = await pumpPhone(tester, fake,
        'web-01  nginx for the blog\r\n'
        '  logs   /var/log/nginx\r\n'
        '\r\n'
        '\x1b[33mDisk: / is 91% full\x1b[0m\r\n'
        '\r\n'
        '$_prompt');
    final reel = _Reel('ai-asks-first', key);
    await reel.frame(tester, 1.0);

    // The sheet, as the AI shortcut opens it on a phone.
    final screen = tester.element(find.byType(TerminalScreen));
    // ignore: discarded_futures
    showAiSheet(screen, screen as WidgetRef);
    await reel.motion(tester, 12);
    await settle(tester);
    await reel.frame(tester, 0.6);

    const question = "why is web-01's disk almost full?";
    final input = find.byKey(const ValueKey('ai-input'));
    for (var i = 2; i <= question.length; i += 2) {
      await tester.enterText(input, question.substring(0, i));
      await tester.pump(const Duration(milliseconds: 33));
      await reel.frame(tester, 1 / 15);
    }
    await tester.enterText(input, question);
    await tester.pump();
    await reel.frame(tester, 0.5);

    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await settle(tester);
    expect(find.byKey(const ValueKey('ai-allow-t1')), findsOneWidget);
    await reel.motion(tester, 6);
    await reel.frame(tester, 2.5);

    await tester.tap(find.byKey(const ValueKey('ai-allow-t1')));
    await settle(tester);
    expect(shell.typed, ['$_du\r']);
    await reel.motion(tester, 6);
    expect(find.byKey(const ValueKey('ai-allow-t2')), findsOneWidget);
    await reel.frame(tester, 3.0);

    await tester.tap(find.byKey(const ValueKey('ai-deny-t2')));
    await settle(tester);
    expect(shell.typed, ['$_du\r'], reason: 'the rm was denied, so nothing more was typed');
    await reel.motion(tester, 6);
    await reel.frame(tester, 2.5);

    // The terminal under the sheet: the du ran, the rm never did.
    await tester.tapAt(const Offset(195, 30));
    await settle(tester);
    await reel.motion(tester, 10);
    await reel.frame(tester, 2.0);
    reel.done();

    plainShadows();
    await tester.pumpWidget(const SizedBox());
    container.read(activeSessionsProvider.notifier).state = {};
    await tester.pump(const Duration(hours: 1));
  });
  testWidgets('phone: Record as script, then the draft it became', (tester) async {
    if (!shotsEnabled) return;
    final (:key, :container, :terminal, :shell) = await pumpPhone(tester, FakeAiClient(const []),
        'web-01  nginx for the blog\r\n'
        '  site   /srv/blog\r\n'
        '\r\n'
        '$_prompt');
    final reel = _Reel('record-as-script', key);
    final rec = container.read(scriptRecordingsProvider.notifier);
    await reel.frame(tester, 0.8);

    // The phone's terminal menu: Record as script.
    await tester.tap(find.byIcon(LucideIcons.moreVertical));
    await reel.motion(tester, 9);
    await reel.frame(tester, 0.7);
    await tester.tap(find.byKey(const ValueKey('toolbar-record-script')));
    await settle(tester);
    await reel.motion(tester, 9);
    await reel.frame(tester, 0.8);
    // (The started notice goes, as it does after a few seconds.)
    await tester.pump(const Duration(seconds: 8));
    await settle(tester);
    await reel.motion(tester, 6);
    expect(rec.recording('s-web'), isTrue);

    /// A line typed and echoed, as the shell would, two characters a frame.
    Future<void> typeLine(String line, {bool echo = true}) async {
      for (var i = 0; i < line.length; i++) {
        final ch = line[i];
        rec.typed('s-web', ch, () => TerminalRecorderScreen(terminal));
        if (echo) {
          terminal.write(ch);
          rec.output('s-web', ch);
        }
        if (i.isOdd) {
          await tester.pump(const Duration(milliseconds: 33));
          await reel.frame(tester, 1 / 20);
        }
      }
      rec.typed('s-web', '\r', () => TerminalRecorderScreen(terminal));
      terminal.write('\r\n');
      rec.output('s-web', '\r\n');
    }

    Future<void> show(String text, double hold) async {
      terminal.write(text);
      rec.output('s-web', text);
      await tester.pump(const Duration(milliseconds: 33));
      await reel.frame(tester, hold);
    }

    await typeLine('cd /srv/blog && git pull');
    await show('Updating 3f2a1c4..9b8e7d0\r\nFast-forward\r\n content/posts/hello.md | 12 ++++++++++++\r\n'
        ' 1 file changed, 12 insertions(+)\r\n$_prompt', 0.9);
    await typeLine('sudo systemctl reload nginx');
    await show('[sudo] password for deploy: ', 0.6);
    // Not echoed: a password, which the recorder never keeps.
    await typeLine('demo-only-password', echo: false);
    await show(_prompt, 0.6);
    await typeLine('curl -sI localhost | head -1');
    await show('HTTP/1.1 200 OK\r\n$_prompt', 1.4);

    await tester.tap(find.byKey(const ValueKey('record-stop-s-web')));
    await settle(tester);
    await reel.motion(tester, 12);
    await settle(tester);
    final source = tester.widget<SelectableText>(find.byKey(const ValueKey('recorded-draft-source'))).data!;
    expect(source, contains('zest.secret('));
    expect(source, isNot(contains('demo-only-password')));
    await reel.frame(tester, 2.5);
    // Down the draft, slowly, to where the password became a saved password to name.
    final draft = find.byKey(const ValueKey('recorded-draft-source'));
    final position = tester.state<ScrollableState>(find.ancestor(of: draft, matching: find.byType(Scrollable)).first).position;
    final end = position.maxScrollExtent;
    for (var i = 1; i <= 30; i++) {
      final t = i / 30;
      position.jumpTo(end * (t * t * (3 - 2 * t)));
      await tester.pump(const Duration(milliseconds: 33));
      await reel.frame(tester, 1 / 30);
    }
    await reel.frame(tester, 3.0);
    reel.done();

    plainShadows();
    await tester.pumpWidget(const SizedBox());
    container.read(activeSessionsProvider.notifier).state = {};
    await tester.pump(const Duration(hours: 1));
  });
}

/// Fails where a text in the picture holds an address outside the demo fleet's 192.168.10.x and
/// 192.168.20.x, or a 10.x or a 172.16/12 one: these pictures are public.
void _assertDemoOnly(String name) {
  final private = RegExp(r'(?<![0-9.])(10\.[0-9]{1,3}|172\.(1[6-9]|2[0-9]|3[01]))\.[0-9]{1,3}\.[0-9]{1,3}(?![0-9])');
  for (final e in find.byWidgetPredicate((w) => w is RichText || w is EditableText, skipOffstage: false).evaluate()) {
    final w = e.widget;
    final text = w is RichText ? w.text.toPlainText() : (w as EditableText).controller.text;
    if (private.hasMatch(text)) throw StateError('An address outside the demo fleet is in $name: "$text"');
  }
}
