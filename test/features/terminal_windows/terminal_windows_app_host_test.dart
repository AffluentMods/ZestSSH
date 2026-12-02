// The terminal windows' way to the app's settings: what a window's look is
// read from is listened to, so that a change in Settings reaches a window
// that is open (it was told how it looks as it opened and never again).
import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/zmodem/zmodem_link.dart';
import 'package:zestssh/features/zmodem/zmodem_session.dart';
import 'package:zestssh/features/zmodem/zmodem_strip.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/button_bar/button_bar.dart';
import 'package:zestssh/features/button_bar/button_bar_providers.dart';
import 'package:zestssh/features/button_bar/key_mappings.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/command_window/command_window.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/database/database.dart' show TerminalTrigger;
import 'package:zestssh/features/highlights/pinned_highlights.dart';
import 'package:zestssh/features/logon_actions/logon_actions.dart';
import 'package:zestssh/features/triggers/trigger_runtime.dart';
import 'package:zestssh/features/logon_actions/logon_run.dart';
import 'package:zestssh/features/logon_actions/logon_session.dart';
import 'package:zestssh/features/shortcuts/shortcut_action.dart';
import 'package:zestssh/features/terminal/terminal_dictation.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/features/shortcuts/shortcut_key.dart';
import 'package:zestssh/features/terminal_windows/terminal_window_protocol.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/features/terminal_windows/terminal_windows_app_host.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/locale_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/theme_providers.dart';
import 'package:zestssh/theme/terminal_themes.dart' as app_themes;

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  void set(Map<String, SessionState> s) => state = s;

  /// What was typed into which session ([typeAsPerson]), and which are Telnet's.
  final typed = <(String, TerminalTyped)>[];
  final telnet = <String>{};

  @override
  bool typeAsPerson(String sessionId, TerminalTyped t) {
    if (state[sessionId]?.session == null) return false;
    typed.add((sessionId, t));
    return true;
  }

  @override
  bool isTelnet(String sessionId) => telnet.contains(sessionId);

  @override
  String? cursorLine(String sessionId) => null;

  /// The sessions that show tmux's workspace, and the answers given to
  /// tmux's start question.
  final inTmux = <String>{};
  final tmuxAnswers = <(String, bool)>[];

  @override
  bool tmuxActive(String sessionId) => inTmux.contains(sessionId);

  @override
  void answerTmuxStart(String sessionId, bool start) => tmuxAnswers.add((sessionId, start));

  /// The ZMODEM link of each session (a test's own).
  final links = <String, ZmodemLink>{};

  @override
  ZmodemLink? zmodemOf(String sessionId) => links[sessionId];

  /// What was asked of a session's logon actions.
  final logon = <(String, String)>[];

  @override
  void stopLogonActions(String sessionId) => logon.add(('stop', sessionId));

  @override
  Future<void> runLogonActionsAgain(String sessionId) async => logon.add(('again', sessionId));

  @override
  void dismissLogonActions(String sessionId) => logon.add(('dismiss', sessionId));
}

/// What listens, played: it hears what a test says.
class _Engine implements DictationEngine {
  void Function(String status)? status;
  void Function(String words, bool isFinal)? words;
  int stops = 0;

  @override
  Future<bool> initialize(
      {required void Function(String status) onStatus, required void Function(String error) onError}) async {
    status = onStatus;
    return true;
  }

  @override
  Future<void> listen({required void Function(String words, bool isFinal) onWords}) async {
    words = onWords;
    status!('listening');
  }

  @override
  Future<void> stop() async => stops++;

  @override
  Future<String?> language() async => null;
}

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  void set(bool pro) => state = pro;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A ZMODEM link that notes what it was told.
class _Link implements ZmodemLink {
  final told = <String>[];

  @override
  void acceptDownload(String folder) => told.add('download to $folder');
  @override
  void acceptUpload(List<ZmodemSource> files) => told.add('upload ${files.map((f) => f.name).join(',')}');
  @override
  void decline() => told.add('decline');
  @override
  void cancel() => told.add('cancel');
  @override
  void dismiss() => told.add('dismiss');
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

SessionState _live(String id, String label) => SessionState(
      status: SessionStatus.connected,
      connectionId: 'c-$id',
      connectionLabel: label,
      session: TerminalSession(
          id: id, connectionId: 'c-$id', terminal: Terminal(maxLines: 100), shell: _Shell(), startedAt: DateTime(2026)),
    );

void main() {
  late ProviderContainer c;
  late SharedPreferences prefs;
  // What the person answers the command window's questions.
  bool? riskyAnswer;
  bool? telnetAnswer;
  final asked = <String>[];
  late _Engine engine;
  late _Pro pro;
  var voice = true;
  late StreamController<Map<String, List<BarButton>>> bars;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    bars = StreamController<Map<String, List<BarButton>>>.broadcast();
    c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      activeSessionsProvider.overrideWith(_Sessions.new),
      // No database here: the bars are played, and no host is in a group.
      dbReadyProvider.overrideWith((ref) => false),
      buttonBarsProvider.overrideWith((ref) => bars.stream),
      allConnectionsProvider.overrideWith((ref) => const Stream.empty()),
      broadcastConfirmProvider.overrideWithValue((command, matches, names, ids) async {
        asked.add('risky: ${names.join(', ')}');
        return riskyAnswer;
      }),
      commandWindowPlaintextConfirmProvider.overrideWithValue((names) async {
        asked.add('telnet: ${names.join(', ')}');
        return telnetAnswer;
      }),
      dictationEngineProvider.overrideWithValue(engine = _Engine()),
      voiceInputSupportedProvider.overrideWith((ref) => voice),
      isProProvider.overrideWith((ref) => pro = _Pro(true)),
      // The alert rules, with no database to follow.
      triggerRuntimeProvider.overrideWith((ref) {
        final runtime = TriggerRuntime.forTesting(ref);
        ref.onDispose(runtime.dispose);
        return runtime;
      }),
    ]);
  });

  /// A session of the host c1, and the default bar as [buttons].
  Future<void> withBar(List<BarButton> buttons) async {
    (c.read(activeSessionsProvider.notifier) as _Sessions)
        .set({'s1': const SessionState(status: SessionStatus.connected, connectionId: 'c1', connectionLabel: 'web-01')});
    c.listen(buttonBarsProvider, (_, _) {});
    bars.add({ButtonBarScope.defaultBar.id: buttons});
    await pumpEventQueue();
  }

  group('a button bar and the keys that send, for a session a window shows', () {
    const deploy = BarButton(id: 'b1', label: 'Deploy', icon: 0xe800, color: 3, action: ZestAction.text('deploy.sh', enter: true));

    test('the bar a window draws: each button\'s id, label, icon and colour, never what it does; none while the bar '
        'is turned off or has no button; a change of it is heard', () async {
      final host = TerminalWindowsAppHost(c);
      var heard = 0;
      final stop = host.listenShown(() => heard++);
      expect(host.barOf('s1'), isNull);
      await withBar(const [deploy]);
      expect(heard, greaterThan(0));
      final bar = host.barOf('s1')!;
      expect(jsonEncode([for (final b in bar) b.toJson()]), jsonEncode([
        {'id': 'b1', 'label': 'Deploy', 'icon': 0xe800, 'color': 3},
      ]));
      heard = 0;
      c.read(buttonBarShownProvider.notifier).set(false);
      expect(heard, 1);
      expect(host.barOf('s1'), isNull, reason: 'turned off in the main window');
      c.read(buttonBarShownProvider.notifier).set(true);
      expect(host.barOf('s1'), hasLength(1));
      bars.add({ButtonBarScope.defaultBar.id: const []});
      await pumpEventQueue();
      expect(host.barOf('s1'), isNull, reason: 'an empty bar offers its + in the main window only');
      stop();
      heard = 0;
      c.read(buttonBarShownProvider.notifier).set(false);
      expect(heard, 0);
    });

    test('a text, a snippet or a workflow runs as a button of the main window runs it; why nothing ran is the '
        'window\'s to say; what waits for an answer brings the main window to the front', () async {
      final host = TerminalWindowsAppHost(c);
      var front = 0;
      host.focusMain = () async => front++;
      await withBar(const [deploy, BarButton(id: 'b2', label: 'Plan', action: ZestAction.script('sc1'))]);
      final ran = <(ZestAction, String)>[];
      Future<bool> Function(bool Function(String) refuse) how = (_) async => true;
      c.read(sessionActionRunnerProvider).handler = (action, sessionId, refuse) {
        ran.add((action, sessionId));
        return how(refuse);
      };

      // Ran at once: nothing left for the window to do or say.
      var done = await host.pressButton('s1', 'b1');
      expect(ran, [(deploy.action, 's1')]);
      expect((done.act, done.say), (null, null));
      expect(front, 0);

      // Refused at once (not connected, a snippet gone): the window says why.
      how = (refuse) async {
        expect(refuse('This session is not connected: nothing was typed.'), isTrue);
        return false;
      };
      done = await host.pressButton('s1', 'b1');
      expect(done.say, 'This session is not connected: nothing was typed.');
      expect(front, 0);

      // A question open in the main window (it has not ended in a moment):
      // the main window comes to the front, the window says where to look,
      // and a refusal after that is the main window's to say.
      final answer = Completer<bool>();
      late bool Function(String) later;
      how = (refuse) {
        later = refuse;
        return answer.future;
      };
      done = await host.pressButton('s1', 'b1');
      expect(done.say, lookupAppLocalizations(const Locale('en')).termWindowAskedInMain);
      expect(front, 1);
      expect(later('The workflow no longer exists.'), isFalse);
      answer.complete(false);

      // A script's plan and questions open as it starts.
      how = (_) async => true;
      done = await host.pressButton('s1', 'b2');
      expect(done.say, lookupAppLocalizations(const Locale('en')).termWindowAskedInMain);
      expect(front, 2);
      how = (refuse) async {
        refuse('The script no longer exists.');
        return false;
      };
      done = await host.pressButton('s1', 'b2');
      expect(done.say, 'The script no longer exists.');
      expect(front, 2);

      // No such button: nothing runs.
      final before = ran.length;
      done = await host.pressButton('s1', 'nope');
      expect((done.act, done.say, ran.length), (null, null, before));
      // No shell up to run it: nothing.
      c.read(sessionActionRunnerProvider).handler = null;
      done = await host.pressButton('s1', 'b1');
      expect((done.act, done.say), (null, null));
    });

    test('one of the app\'s own actions: the window\'s own is handed back, the main window\'s is done there in '
        'front, zoom is the app\'s font size, a pane\'s is said to be unavailable', () async {
      final host = TerminalWindowsAppHost(c);
      var front = 0;
      host.focusMain = () async => front++;
      BarButton app(ShortcutAction a) => BarButton(id: a.name, label: a.name, action: ZestAction.app(a));
      await withBar([
        for (final a in [
          ShortcutAction.findInTerminal,
          ShortcutAction.closeTab,
          ShortcutAction.settings,
          ShortcutAction.lockApp,
          ShortcutAction.zoomIn,
          ShortcutAction.resetZoom,
          ShortcutAction.splitRight,
          ShortcutAction.toggleBroadcast,
        ])
          app(a),
      ]);
      final called = <ShortcutAction>[];
      var takes = true;
      c.read(appActionRunnerProvider).add((a) {
        called.add(a);
        return takes;
      });
      c.read(sessionActionRunnerProvider).handler = (_, _, _) async => fail('no action of a session');

      expect((await host.pressButton('s1', 'findInTerminal')).act, 'findInTerminal');
      expect((await host.pressButton('s1', 'closeTab')).act, 'closeTab');
      expect(called, isEmpty, reason: 'never the main window\'s tab or terminal');

      var done = await host.pressButton('s1', 'settings');
      expect((done.act, done.say, front), (null, null, 1));
      expect(called, [ShortcutAction.settings]);
      done = await host.pressButton('s1', 'lockApp');
      expect((done.act, done.say, called.last, front), (null, null, ShortcutAction.lockApp, 1));

      await c.read(settingsUpdaterProvider).setTerminalFontSize(16);
      await host.pressButton('s1', 'zoomIn');
      expect(c.read(terminalFontSizeProvider), 17);
      await host.pressButton('s1', 'resetZoom');
      expect(c.read(terminalFontSizeProvider), TerminalWindowsAppHost.defaultFontSize);

      final calls = called.length;
      for (final a in ['splitRight', 'toggleBroadcast']) {
        done = await host.pressButton('s1', a);
        expect(done.act, isNull);
        expect(done.say, contains('cannot be used here'), reason: a);
      }
      expect(called, hasLength(calls), reason: 'never the main window\'s panes');
      // The main window cannot do it now (it is locked, or no shell is up): said.
      takes = false;
      done = await host.pressButton('s1', 'settings');
      expect(done.say, contains('cannot be used here'));
      expect(front, 1);
    });

    test('a key that sends: its key alone is handed to a window, and a press runs what the main window keeps for it',
        () async {
      final host = TerminalWindowsAppHost(c);
      await withBar(const []);
      final key = ShortcutKey(keyId: LogicalKeyboardKey.keyK.keyId, ctrl: true, alt: true);
      var heard = 0;
      final stop = host.listenLook(() => heard++);
      await c.read(keyMappingsProvider.notifier).put(KeyMapping(key, const ZestAction.text('sudo systemctl restart nginx', enter: true)));
      expect(heard, greaterThan(0), reason: 'a window is told its keys anew');
      final look = jsonEncode(host.look().toJson());
      expect(host.look().sendKeys, [key.toJson()]);
      expect(look, isNot(contains('nginx')), reason: 'what it types is never handed over');

      final ran = <ZestAction>[];
      c.read(sessionActionRunnerProvider).handler = (action, _, _) async {
        ran.add(action);
        return true;
      };
      await host.pressSendKey('s1', key.toJson());
      expect(ran.single.text, 'sudo systemctl restart nginx');
      await host.pressSendKey('s1', ShortcutKey(keyId: LogicalKeyboardKey.f9.keyId).toJson());
      await host.pressSendKey('s1', const {'keyId': 'K'});
      expect(ran, hasLength(1), reason: 'a key that is none of the person\'s sends nothing');
      stop();
    });
  });

  tearDown(() => c.dispose());

  test('a change of what a window shows of Settings is heard: the terminal\'s settings, the theme, the language',
      () async {
    final host = TerminalWindowsAppHost(c);
    var heard = 0;
    final stop = host.listenLook(() => heard++);

    final blink = host.look().cursorBlink;
    c.read(cursorBlinkProvider.notifier).state = !blink;
    expect(heard, 1);
    expect(host.look().cursorBlink, !blink);

    c.read(scrollbackLinesProvider.notifier).state = 4321;
    expect(heard, 2);
    expect(host.look().scrollback, 4321);

    // The app's theme and its accent, as a new window's payload names them.
    expect((host.appLook()['theme'] as Map)['id'], c.read(appThemeProvider).id);
    expect(host.appLook().containsKey('accent'), isFalse);
    c.read(customAccentColorProvider.notifier).state = const Color(0xFF123456);
    expect(heard, 3);
    expect(host.appLook()['accent'], 0xFF123456);

    // Its language: none named while the app follows the system's.
    expect(host.appLook().containsKey('locale'), isFalse);
    await c.read(appLocaleProvider.notifier).set(const Locale('de'));
    expect(heard, 4);
    expect(host.appLook()['locale'], 'de');

    stop();
    c.read(cursorBlinkProvider.notifier).state = blink;
    expect(heard, 4, reason: 'nobody listens any more');
  });

  test('font zoom: a step either way within the sizes Settings allows, or the default; kept, and heard as a look',
      () async {
    final host = TerminalWindowsAppHost(c);
    var heard = 0;
    final stop = host.listenLook(() => heard++);
    await c.read(settingsUpdaterProvider).setTerminalFontSize(16);
    heard = 0;
    host.zoom(1);
    await pumpEventQueue();
    expect(c.read(terminalFontSizeProvider), 17);
    expect(host.look().fontSize, 17);
    expect(heard, greaterThan(0));
    expect(prefs.getDouble('terminal_font_size') ?? c.read(settingsServiceProvider).terminalFontSize, 17, reason: 'kept');
    host.zoom(-1);
    host.zoom(-1);
    await pumpEventQueue();
    expect(c.read(terminalFontSizeProvider), 15);
    host.zoom(0);
    await pumpEventQueue();
    expect(c.read(terminalFontSizeProvider), TerminalWindowsAppHost.defaultFontSize);
    await c.read(settingsUpdaterProvider).setTerminalFontSize(kTerminalFontSizeMax);
    host.zoom(1);
    // (At once too: a window is never told a size past the largest.)
    expect(c.read(terminalFontSizeProvider), kTerminalFontSizeMax, reason: 'never past the largest');
    await pumpEventQueue();
    expect(c.read(terminalFontSizeProvider), kTerminalFontSizeMax);
    stop();
  });

  test('the logon actions\' line of a session, as a window draws it: its words and the buttons it offers now; a '
      'press does what the main window\'s strip does, and only a button it offers', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,
        (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    final l10n = lookupAppLocalizations(const Locale('en'));
    final host = TerminalWindowsAppHost(c);
    final sessions = c.read(activeSessionsProvider.notifier) as _Sessions;
    sessions.set({'s1': const SessionState(status: SessionStatus.connected, connectionId: 'c1', connectionLabel: 'web-01')});
    var heard = 0;
    final stop = host.listenShown(() => heard++);
    expect(host.stripsOf('s1'), isEmpty);

    const wait = LogonStep.wait('Password:', timeoutSeconds: 30);
    c.read(logonRunViewProvider('s1').notifier).state =
        const LogonRunView(phase: LogonRunPhase.waiting, index: 0, count: 2, step: wait, secondsLeft: 12);
    expect(heard, 1, reason: 'a window is told as the line changes');
    var strip = host.stripsOf('s1').single;
    expect((strip.kind, strip.text, strip.icon, strip.warning), ('logon', l10n.logonWaiting('Password:', 12), 'hourglass', false));
    expect(strip.actions.map((a) => a.id), ['stop']);
    // Only a button the strip offers now.
    await host.stripAction('s1', 'logon', 'again');
    await host.stripAction('s1', 'logon', 'details');
    await host.stripAction('s1', 'zmodem', 'stop');
    await host.stripAction('s9', 'logon', 'stop');
    expect(sessions.logon, isEmpty);
    expect(copied, isNull);
    await host.stripAction('s1', 'logon', 'stop');
    expect(sessions.logon, [('stop', 's1')]);

    // Stopped on a wait that did not come: its code, Copy details, Run again, Dismiss.
    c.read(logonRunViewProvider('s1').notifier).state = const LogonRunView(
        phase: LogonRunPhase.stopped, index: 0, count: 2, step: wait, reason: LogonStopReason.timeout);
    strip = host.stripsOf('s1').single;
    expect(strip.text, contains(l10n.logonStoppedTimeout('Password:', 30)));
    expect((strip.icon, strip.warning), ('warning', true));
    expect(strip.actions.map((a) => (a.id, a.label, a.quiet)), [
      ('details', l10n.desktopShellCopyDetails, true),
      ('again', l10n.logonRunAgain, false),
      ('dismiss', l10n.logonDismiss, true),
    ]);
    await host.stripAction('s1', 'logon', 'stop');
    expect(sessions.logon, hasLength(1), reason: 'Stop is not offered any more');
    final done = await host.stripAction('s1', 'logon', 'details');
    expect(done.say, l10n.migrationErrorCopied);
    expect(copied, contains('Logon actions, as a session connected'), reason: 'copied here: the report is not handed over');
    expect(jsonEncode(strip.toJson()), isNot(contains('Logon actions, as a session connected')));
    await host.stripAction('s1', 'logon', 'again');
    await host.stripAction('s1', 'logon', 'dismiss');
    expect(sessions.logon.skip(1), [('again', 's1'), ('dismiss', 's1')]);

    // Stopped by the person: no code, nothing to copy.
    c.read(logonRunViewProvider('s1').notifier).state = const LogonRunView(
        phase: LogonRunPhase.stopped, index: 0, count: 2, step: wait, reason: LogonStopReason.byPerson);
    strip = host.stripsOf('s1').single;
    expect((strip.icon, strip.warning, strip.actions.map((a) => a.id).toList().join(',')), ('stop', false, 'again,dismiss'));

    // The session ended: its line is listened to no more.
    heard = 0;
    sessions.set({});
    c.read(logonRunViewProvider('s1').notifier).state = null;
    expect(heard, 0);
    stop();
  });

  test('a session\'s highlights as a window is told them: its pins, the alerts\' highlight rules and its host\'s '
      'highlight set; pinning from a window says why not; each change is heard', () async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    final host = TerminalWindowsAppHost(c);
    (c.read(activeSessionsProvider.notifier) as _Sessions)
        .set({'s1': const SessionState(status: SessionStatus.connected, connectionId: 'c1', connectionLabel: 'web-01')});
    var heard = 0;
    final stop = host.listenShown(() => heard++);
    expect(host.pinsOf('s1'), isEmpty);
    expect(host.marksOf('s1'), isEmpty);

    // Pinned from a window (Find's Pin as highlight there).
    var done = host.pin('s1', 'error', caseSensitive: true, wholeWord: false);
    expect((done.act, done.say), (null, null));
    expect(heard, greaterThan(0), reason: 'the window is told its pins anew');
    final pin = host.pinsOf('s1').single;
    expect((pin.text, pin.label, pin.regex, pin.caseSensitive, pin.wholeWord, pin.color), ('error', 'error', false, true, false, 0));
    expect(c.read(sessionPinnedHighlightsProvider('s1')).single.id, pin.id, reason: 'the main window\'s own pins');
    done = host.pin('s1', 'error', caseSensitive: true, wholeWord: false);
    expect(done.say, l10n.pinnedHighlightRefusedDuplicate);
    expect(host.pin('s1', '', caseSensitive: false, wholeWord: false).say, isNotNull);
    heard = 0;
    host.unpin('s1', pin.id);
    expect(heard, greaterThan(0));
    expect(host.pinsOf('s1'), isEmpty);

    // An alert rule that highlights, for every host: drawn as the main window draws it.
    final now = DateTime(2026, 11, 25);
    heard = 0;
    c.read(triggerRuntimeProvider).debugSetRules([
      TerminalTrigger(
        id: 't1', name: 'Warnings', pattern: '(?i)warn', caseSensitive: true, enabled: true,
        notify: false, highlight: true, highlightColor: 0xFFFFCC00, playSound: false, sortOrder: 0,
        createdAt: now, updatedAt: now,
      ),
      TerminalTrigger(
        id: 't2', name: 'Other host', pattern: 'never', caseSensitive: true, enabled: true,
        notify: false, highlight: true, playSound: false, connectionId: 'c9', sortOrder: 1,
        createdAt: now, updatedAt: now,
      ),
      TerminalTrigger(
        id: 't3', name: 'This host', pattern: 'deploy', caseSensitive: true, enabled: true,
        notify: false, highlight: true, playSound: false, connectionId: 'c1', sortOrder: 2,
        createdAt: now, updatedAt: now,
      ),
    ]);
    expect(heard, greaterThan(0));
    // Every host's rule and this host's own; never another host's.
    expect(host.marksOf('s1').map((m) => m.pattern).toSet().intersection({'deploy', 'never'}), {'deploy'});
    expect(host.marksOf('s1'), hasLength(2));
    final mark = host.marksOf('s1').firstWhere((m) => m.pattern != 'deploy');
    expect(RegExp(mark.pattern, caseSensitive: mark.caseSensitive).hasMatch('a WARNing'), isTrue);
    expect((mark.background, mark.foreground, mark.maxLine > 0), (0xFFFFCC00, null, true));
    stop();
    heard = 0;
    c.read(triggerRuntimeProvider).debugSetRules(const []);
    host.pin('s1', 'later', caseSensitive: false, wholeWord: false);
    expect(heard, 0, reason: 'nobody listens any more');
  });

  test('the command window of a window: sent as the main window\'s own sends, each line with its Enter; its '
      'questions bring the main window to the front; what did not go is said; what went is kept with its history',
      () async {
    asked.clear();
    final host = TerminalWindowsAppHost(c);
    var front = 0;
    host.focusMain = () async => front++;
    final sessions = c.read(activeSessionsProvider.notifier) as _Sessions;
    sessions.set({'s1': _live('s1', 'web-01'), 's2': _live('s2', 'db-01')});
    List<String> typedInto(String id) => [
          for (final (s, t) in sessions.typed)
            if (s == id) t is TypedText ? t.text : (t is TypedKey ? '<${t.key.name}>' : '?'),
        ];

    var done = await host.sendCommand(['s1', 's2'], 'uptime\nwhoami');
    expect((done.sent, done.say), (true, null));
    expect(typedInto('s1'), ['uptime', '<enter>', 'whoami', '<enter>']);
    expect(typedInto('s2'), ['uptime', '<enter>', 'whoami', '<enter>']);
    expect((front, asked.length), (0, 0), reason: 'nothing to ask');
    expect(c.read(commandWindowHistoryProvider).first, 'uptime\nwhoami');

    // A command that looks risky: asked in the main window, in front; a no sends nothing.
    sessions.typed.clear();
    riskyAnswer = false;
    done = await host.sendCommand(['s1'], 'rm -rf /');
    expect((done.sent, done.say, front), (false, null, 1));
    expect(asked.single, startsWith('risky:'));
    expect(sessions.typed, isEmpty);
    expect(c.read(commandWindowHistoryProvider), isNot(contains('rm -rf /')));
    riskyAnswer = true;
    done = await host.sendCommand(['s1'], 'rm -rf /');
    expect((done.sent, front), (true, 2));
    expect(typedInto('s1'), ['rm -rf /', '<enter>']);

    // A Telnet target: asked, in front; a no leaves it out.
    sessions.typed.clear();
    sessions.telnet.add('s2');
    telnetAnswer = false;
    done = await host.sendCommand(['s1', 's2'], 'date');
    expect((done.sent, front), (true, 3));
    expect(asked.last, 'telnet: db-01');
    expect(typedInto('s1'), ['date', '<enter>']);
    expect(typedInto('s2'), isEmpty);
    sessions.telnet.clear();

    // One that is not connected is named; with none connected nothing goes at all.
    sessions.typed.clear();
    done = await host.sendCommand(['s1', 'gone'], 'date');
    expect(done.sent, isTrue);
    expect(done.say, lookupAppLocalizations(const Locale('en')).commandWindowNotConnected('gone'));
    done = await host.sendCommand(['gone'], 'date');
    expect((done.sent, done.say), (false, lookupAppLocalizations(const Locale('en')).commandWindowNoTargets));
    expect(front, 3);
  });

  test('files for a session\'s server from a window: sent as the main window sends them, the last thing said of '
      'it said in the window; the main window comes to the front only to pick', () async {
    final host = TerminalWindowsAppHost(c);
    var front = 0;
    host.focusMain = () async => front++;
    expect((await host.sendFiles('s1', paths: ['/a'])).say, isNull, reason: 'no shell up to send them');
    final asked = <(String, List<String>?, bool)>[];
    var says = <String>[];
    c.read(sessionActionRunnerProvider).sendFiles = (sessionId, {paths, image = false, required say}) async {
      asked.add((sessionId, paths, image));
      for (final text in says) {
        say(text);
      }
    };
    var done = await host.sendFiles('s1', paths: ['/tmp/notes.txt']);
    expect(asked.single.$1, 's1');
    expect(asked.single.$2, ['/tmp/notes.txt']);
    expect((done.say, front), (null, 0));
    says = ['Sending notes.txt to the server…', 'notes.txt was not sent to the server.'];
    done = await host.sendFiles('s1', image: true);
    expect((asked.last.$2, asked.last.$3), (null, true));
    expect((done.say, front), ('notes.txt was not sent to the server.', 0));
    says = [];
    done = await host.sendFiles('s1');
    expect((asked.last.$2, asked.last.$3, front), (null, false, 1), reason: 'the picker is the main window\'s');
  });

  test('ZMODEM\'s line of a session, as a window draws it, and a press on it done as the main window\'s strip does',
      () async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    final host = TerminalWindowsAppHost(c);
    var front = 0;
    host.focusMain = () async => front++;
    final shown = <String>[];
    host.revealFile = (path) async {
      shown.add(path);
      return false;
    };
    final sessions = c.read(activeSessionsProvider.notifier) as _Sessions;
    sessions.set({'s1': const SessionState(status: SessionStatus.connected, connectionId: 'c1', connectionLabel: 'web-01')});
    final link = _Link();
    sessions.links['s1'] = link;
    var heard = 0;
    final stop = host.listenShown(() => heard++);
    void view(ZmodemView? v) => c.read(zmodemViewProvider('s1').notifier).state = v;
    TermWindowStrip strip() => host.stripsOf('s1').single;
    String ids() => [for (final a in strip().actions) a.id].join(',');

    // sz on the host: the question.
    view(const ZmodemView(direction: ZmodemDirection.download, stage: ZmodemStage.asking));
    expect(heard, 1);
    expect((strip().kind, strip().text, strip().icon, strip().warning, strip().progress),
        ('zmodem', l10n.zmodemAskDownload, 'download', true, null));
    expect(strip().actions.map((a) => (a.id, a.primary, a.quiet)), [
      ('save', true, false),
      ('folder', false, false),
      ('decline', false, true),
    ]);
    // Only a button offered now.
    await host.stripAction('s1', 'zmodem', 'cancel');
    await host.stripAction('s1', 'zmodem', 'files');
    expect(link.told, isEmpty);
    // The folder's picker is the main window's; one that cannot open is said.
    debugZmodemPickFolder = (_) => throw StateError('no dialog here');
    addTearDown(() => debugZmodemPickFolder = null);
    var done = await host.stripAction('s1', 'zmodem', 'folder');
    expect((done.say, front), (l10n.zmodemLocalError, 1));
    expect(link.told, isEmpty);
    await host.stripAction('s1', 'zmodem', 'decline');
    expect(link.told, ['decline']);

    // rz on the host: Choose files.
    view(const ZmodemView(direction: ZmodemDirection.upload, stage: ZmodemStage.asking));
    expect((strip().icon, ids()), ('upload', 'files,decline'));
    debugZmodemPickFiles = (_) async => FilePickerResult([
          PlatformFile(name: 'notes.txt', size: 2, bytes: Uint8List.fromList([104, 105])),
        ]);
    addTearDown(() => debugZmodemPickFiles = null);
    await host.stripAction('s1', 'zmodem', 'files');
    expect((link.told.last, front), ('upload notes.txt', 2));

    // A file under way: how far, and Cancel.
    view(const ZmodemView(
        direction: ZmodemDirection.download, stage: ZmodemStage.running, fileName: 'a.bin', done: 40, length: 100));
    expect((strip().progress, strip().warning, ids()), (0.4, false, 'cancel'));
    expect(strip().actions.single.danger, isTrue);
    view(const ZmodemView(direction: ZmodemDirection.download, stage: ZmodemStage.running, fileName: 'a.bin', done: 40));
    expect(strip().progress, -1, reason: 'a length that is not known');
    await host.stripAction('s1', 'zmodem', 'cancel');
    expect(link.told.last, 'cancel');

    // Ended well: Show in folder (said where the folder cannot be shown) and Dismiss.
    view(const ZmodemView(
        direction: ZmodemDirection.download,
        stage: ZmodemStage.ended,
        end: ZmodemEnd.done,
        finished: 1,
        folder: '/home/me/Downloads',
        lastSaved: '/home/me/Downloads/a.bin'));
    expect((strip().icon, strip().warning, strip().progress, ids()), ('check', false, null, 'show,dismiss'));
    done = await host.stripAction('s1', 'zmodem', 'show');
    expect((shown.join(), done.say), ('/home/me/Downloads/a.bin', l10n.logViewCouldNotOpenFolder));
    await host.stripAction('s1', 'zmodem', 'dismiss');
    expect(link.told.last, 'dismiss');

    // Ended badly: its code, Copy details (copied here), Dismiss.
    TestWidgetsFlutterBinding.ensureInitialized();
    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,
        (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    view(const ZmodemView(direction: ZmodemDirection.download, stage: ZmodemStage.ended, end: ZmodemEnd.hostSilent));
    expect((strip().icon, strip().warning, ids()), ('warning', true, 'details,dismiss'));
    done = await host.stripAction('s1', 'zmodem', 'details');
    expect(done.say, l10n.migrationErrorCopied);
    expect(copied, contains('ZMODEM in a terminal (sz on the host)'));

    // None since: no line. A session that ended is listened to no more.
    view(null);
    expect(host.stripsOf('s1'), isEmpty);
    heard = 0;
    sessions.set({});
    view(const ZmodemView(direction: ZmodemDirection.download, stage: ZmodemStage.asking));
    expect(heard, 0);
    stop();
  });

  test('speech to text for a session of a window: the main window listens and types; its line says what it hears '
      'and what it typed, with Stop listening; Squeezed\'s question is the main window\'s', () async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    final host = TerminalWindowsAppHost(c);
    var front = 0;
    host.focusMain = () async => front++;
    final sessions = c.read(activeSessionsProvider.notifier) as _Sessions;
    sessions.set({'s1': _live('s1', 'web-01'), 's2': _live('s2', 'db-01')});
    final terminal = sessions.state['s1']!.session!.terminal;
    final typed = <String>[];
    terminal.onOutput = typed.add;
    expect((await host.dictate('s1')).say, isNull, reason: 'no shell up to listen for it');
    // (As the shell does it: its key's toggle, why not said to who asked.)
    c.read(sessionActionRunnerProvider).dictate = (sessionId, {required say}) async {
      if (!c.read(isProProvider)) return;
      final outcome = await c.read(dictationProvider.notifier).toggle(sessionId);
      if (outcome == DictationOutcome.noTerminal) say(l10n.dictationOpenTerminal);
    };
    var heard = 0;
    final stop = host.listenShown(() => heard++);
    expect(host.look().voice, isTrue);
    expect(host.stripsOf('s1'), isEmpty);

    var done = await host.dictate('s1');
    expect((done.say, front), (null, 0));
    expect(c.read(dictationProvider).listening, isTrue);
    expect(heard, greaterThan(0), reason: 'the window is told');
    var strip = host.stripsOf('s1').single;
    expect((strip.kind, strip.icon, strip.text), ('dictation', 'mic', l10n.inspectorSpeechWaiting));
    expect(strip.actions.map((a) => (a.id, a.label)), [('stop', l10n.inspectorSpeechStop)]);
    expect(host.stripsOf('s2'), isEmpty, reason: 'one terminal at a time');

    engine.words!('list the', false);
    expect(host.stripsOf('s1').single.text, l10n.inspectorSpeechHearing('list the'));
    engine.words!('list the files', true);
    expect(typed.join(), 'list the files', reason: 'typed into the session, no Enter');
    expect(host.stripsOf('s1').single.text, l10n.inspectorSpeechTyped('list the files'));

    // Stop listening: only from the session it listens for.
    await host.stripAction('s2', 'dictation', 'stop');
    expect(c.read(dictationProvider).listening, isTrue);
    await host.stripAction('s1', 'dictation', 'other');
    expect(c.read(dictationProvider).listening, isTrue);
    await host.stripAction('s1', 'dictation', 'stop');
    expect(c.read(dictationProvider).listening, isFalse);
    expect(host.stripsOf('s1'), isEmpty);

    // Why not is said to the window; the key again where it listens stops it.
    done = await host.dictate('gone');
    expect(done.say, l10n.dictationOpenTerminal);
    await host.dictate('s2');
    expect(host.stripsOf('s2'), hasLength(1));
    await host.dictate('s2');
    expect(c.read(dictationProvider).listening, isFalse);

    // Not Squeezed: the question is asked in the main window, in front.
    pro.set(false);
    await host.dictate('s1');
    expect((front, c.read(dictationProvider).listening), (1, false));
    pro.set(true);
    // Nothing to listen with on this computer: not asked for at all.
    voice = false;
    c.invalidate(voiceInputSupportedProvider);
    await host.dictate('s1');
    expect(c.read(dictationProvider).listening, isFalse);
    expect(host.look().voice, isFalse);
    voice = true;
    stop();
  });

  test('tmux\'s start question for a session of a window is asked there (its output waits for the answer): no is '
      'the plain answer; a yes takes the tab back to the main window, in front, before tmux mode starts; a tab that '
      'shows tmux\'s workspace is not one that can go to a window', () async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    final host = TerminalWindowsAppHost(c);
    var front = 0;
    host.focusMain = () async => front++;
    final sessions = c.read(activeSessionsProvider.notifier) as _Sessions;
    c.read(workTabsProvider);
    sessions.set({'s1': _live('s1', 'web-01')});
    var heard = 0;
    final stop = host.listenShown(() => heard++);
    expect(host.stripsOf('s1'), isEmpty);

    c.read(tmuxStartQuestionProvider('s1').notifier).state = true;
    expect(heard, 1, reason: 'the window is told at once');
    final strip = host.stripsOf('s1').single;
    expect((strip.kind, strip.text, strip.icon, strip.warning), ('tmux', l10n.tmuxStartQuestion, 'grid', true));
    expect(strip.actions.map((a) => (a.id, a.label, a.primary)), [
      ('no', l10n.tmuxStartQuestionNo, true),
      ('yes', l10n.tmuxStartQuestionYes, false),
    ]);

    final order = <String>[];
    Future<void> toMain() async => order.add('the tab is back');
    await host.stripAction('s1', 'tmux', 'maybe', toMain: toMain);
    await host.stripAction('s9', 'tmux', 'yes', toMain: toMain);
    expect((sessions.tmuxAnswers.length, order.length), (0, 0));
    await host.stripAction('s1', 'tmux', 'no', toMain: toMain);
    expect(sessions.tmuxAnswers.single, ('s1', false));
    expect((order.length, front), (0, 0), reason: 'a no moves nothing');
    await host.stripAction('s1', 'tmux', 'yes', toMain: () async {
      order.add('the tab is back, ${sessions.tmuxAnswers.length} answers given');
    });
    expect(order, ['the tab is back, 1 answers given'], reason: 'back first, then the answer');
    expect((sessions.tmuxAnswers.last, front), (('s1', true), 1));

    // Not asked any more: no line.
    c.read(tmuxStartQuestionProvider('s1').notifier).state = false;
    expect(host.stripsOf('s1'), isEmpty);

    // A tab whose session shows tmux's workspace stays in the main window.
    final tabId = c.read(workTabsProvider).tabs.single.id;
    expect(host.movable(tabId), isTrue);
    sessions.inTmux.add('s1');
    expect(host.movable(tabId), isFalse);
    stop();
  });

  test('a host\'s own terminal colours, changed in its form, are heard for a host with a session open', () async {
    final host = TerminalWindowsAppHost(c);
    var heard = 0;
    final stop = host.listenLook(() => heard++);
    final own = app_themes.TerminalThemes.all.entries.firstWhere((e) => e.value != c.read(terminalThemeProvider));

    // No session of that host yet: its colours are nobody's here.
    await prefs.setString('terminal_theme_c1', own.key);
    c.invalidate(connectionTerminalThemeProvider('c1'));
    await c.pump();
    expect(heard, 0);
    await prefs.remove('terminal_theme_c1');
    c.invalidate(connectionTerminalThemeProvider('c1'));
    await c.pump();

    (c.read(activeSessionsProvider.notifier) as _Sessions)
        .set({'s1': const SessionState(status: SessionStatus.connected, connectionId: 'c1', connectionLabel: 'web-01')});
    final before = host.themeOf('c1');
    await prefs.setString('terminal_theme_c1', own.key);
    c.invalidate(connectionTerminalThemeProvider('c1'));
    await c.pump();
    expect(heard, 1);
    expect(host.themeOf('c1'), encodeTerminalTheme(own.value));
    expect(host.themeOf('c1'), isNot(before));

    // The session ended: its host is listened to no more.
    (c.read(activeSessionsProvider.notifier) as _Sessions).set({});
    await prefs.remove('terminal_theme_c1');
    c.invalidate(connectionTerminalThemeProvider('c1'));
    await c.pump();
    expect(heard, 1);
    stop();
  });
}
