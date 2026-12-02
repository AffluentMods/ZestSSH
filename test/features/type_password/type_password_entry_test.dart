// "Type a saved password" (5.0): its picker (the note, the host's own first,
// by name and user, "And press Enter" on by default and kept) and the ways in:
// the session's menu on a computer, the terminal's menu on a phone. Where it
// may not be typed, choosing it says why and opens nothing: Telnet, a local
// shell, recording mode.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/type_password/type_password.dart';
import 'package:zestssh/features/type_password/type_password_picker.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/local_shell_service.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/services/telnet_service.dart';
import 'package:zestssh/ui/screens/desktop/widgets/session_chrome.dart';
import 'package:zestssh/ui/screens/terminal/widgets/terminal_toolbar.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  void set(Map<String, SessionState> s) => state = s;
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// An SSH connection as far as the sessions can tell.
class _SshShell extends ShellService {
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

SessionState _session(String id, ShellService shell) => SessionState(
      status: SessionStatus.connected,
      connectionId: 'c-$id',
      connectionLabel: 'web-01',
      host: '10.50.0.11',
      port: 22,
      username: 'deploy',
      session: TerminalSession(
        id: id,
        connectionId: 'c-$id',
        terminal: Terminal(),
        shell: shell,
        startedAt: DateTime(2026, 11, 23, 9),
      ),
    );

const _choices = [
  SavedPasswordChoice(identityId: 'i-deploy', label: 'prod deploy', username: 'deploy', ofThisHost: true, team: false),
  SavedPasswordChoice(identityId: 't-use', label: 'team deploy', username: 'ops', ofThisHost: true, team: true),
  SavedPasswordChoice(identityId: 'i-other', label: 'Backup box', username: 'backup', ofThisHost: false, team: false),
];

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    debugTopSnackBarOnPhone = true;
  });

  tearDown(() => debugTopSnackBarOnPhone = null);

  Future<ProviderContainer> pump(WidgetTester tester, Widget child, {Map<String, SessionState> sessions = const {}}) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      activeSessionsProvider.overrideWith(_Sessions.new),
      isAppLockedProvider.overrideWith((ref) => _Lock()),
    ]);
    addTearDown(container.dispose);
    container.read(workTabsProvider);
    (container.read(activeSessionsProvider.notifier) as _Sessions).set(sessions);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: Align(alignment: Alignment.topLeft, child: child)),
      ),
    ));
    await tester.pump();
    return container;
  }

  /// Lets a notice on screen go by itself.
  Future<void> letNoticeGo(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 20));
    await tester.pumpAndSettle();
  }

  group('The picker', () {
    testWidgets('the note, the host\'s own first, by name and user; a tap picks one', (tester) async {
      await pump(tester, const SizedBox());
      final context = tester.element(find.byType(Scaffold));
      SavedPasswordChoice? picked;
      unawaited(showZestModal<SavedPasswordChoice>(
        context: context,
        size: ZestModalSize.compact,
        child: const TypePasswordPicker(choices: _choices, teamLeftOut: true),
      ).then((c) => picked = c));
      await tester.pumpAndSettle();

      expect(find.text(l10n.typePasswordTitle), findsOneWidget);
      expect(find.text(l10n.typePasswordNote), findsOneWidget);
      expect(find.byKey(const ValueKey('type-password-team-left-out')), findsOneWidget);
      final hostHeading = tester.getTopLeft(find.text(l10n.typePasswordHostSection)).dy;
      final otherHeading = tester.getTopLeft(find.text(l10n.typePasswordOtherSection)).dy;
      final deploy = tester.getTopLeft(find.text('prod deploy')).dy;
      final team = tester.getTopLeft(find.text('team deploy')).dy;
      final backup = tester.getTopLeft(find.text('Backup box')).dy;
      expect(hostHeading < deploy && deploy < team && team < otherHeading && otherHeading < backup, isTrue);
      for (final user in ['deploy', 'ops', 'backup']) {
        expect(find.text(user), findsOneWidget);
      }

      await tester.tap(find.byKey(const ValueKey('type-password-team-t-use')));
      await tester.pumpAndSettle();
      expect(picked, _choices[1]);
    });

    testWidgets('"And press Enter" is on by default, and kept on this device', (tester) async {
      final c = await pump(tester, const SizedBox(width: 440, child: TypePasswordPicker(choices: _choices)));
      expect(c.read(typePasswordPressEnterProvider), isTrue);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
      await tester.tap(find.byKey(const ValueKey('type-password-enter')));
      await tester.pump();
      expect(c.read(typePasswordPressEnterProvider), isFalse);
      expect(prefs.getBool(TypePasswordPressEnterNotifier.kKey), isFalse);
      expect(SettingsService.resetKeys, contains(TypePasswordPressEnterNotifier.kKey));
    });

    testWidgets('nothing saved: it says so', (tester) async {
      await pump(tester, const SizedBox(width: 440, child: TypePasswordPicker(choices: [])));
      expect(find.text(l10n.typePasswordNone), findsOneWidget);
    });
  });

  group("The session's menu has it; where it may not be typed it says why and opens nothing", () {
    Future<void> chooseIt(WidgetTester tester, ShellService shell, {bool recording = false}) async {
      final s = _session('s1', shell);
      final c = await pump(tester, SessionStatusChip(sessionId: 's1', sessionState: s), sessions: {'s1': s});
      if (recording) c.read(recordingModeProvider.notifier).state = true;
      await tester.tap(find.byType(SessionStatusChip));
      await tester.pumpAndSettle();
      expect(find.text(l10n.typePasswordTitle), findsOneWidget);
      await tester.tap(find.text(l10n.typePasswordTitle));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('Telnet', (tester) async {
      await chooseIt(tester, TelnetService(host: '10.50.0.11'));
      expect(find.text(l10n.typePasswordRefusedTelnet), findsOneWidget);
      expect(find.byKey(const ValueKey('type-password-picker')), findsNothing);
      await letNoticeGo(tester);
    });

    testWidgets('a local shell', (tester) async {
      await chooseIt(tester, LocalShellService());
      expect(find.text(l10n.typePasswordRefusedNotSsh), findsOneWidget);
      expect(find.byKey(const ValueKey('type-password-picker')), findsNothing);
      await letNoticeGo(tester);
    });

    testWidgets('recording mode', (tester) async {
      await chooseIt(tester, _SshShell(), recording: true);
      expect(find.text(l10n.typePasswordRefusedRecording), findsOneWidget);
      expect(find.byKey(const ValueKey('type-password-picker')), findsNothing);
      await letNoticeGo(tester);
    });
  });

  testWidgets("a phone: the terminal's menu has it", (tester) async {
    debugTouchLayout = true;
    addTearDown(() => debugTouchLayout = null);
    var opened = 0;
    await pump(
      tester,
      SizedBox(
        width: 400,
        child: TerminalToolbar(
          sessionId: 's1',
          status: SessionStatus.connected,
          onDisconnect: () {},
          onBack: () {},
          onSearch: () {},
          onTypePassword: () => opened++,
        ),
      ),
    );
    await tester.tap(find.byIcon(LucideIcons.moreVertical));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('toolbar-type-password')));
    await tester.pumpAndSettle();
    expect(opened, 1);
  });

  test('every refusal has its words', () {
    final said = {for (final r in TypeSecretRefusal.values) typeSecretRefusalText(l10n, r)};
    expect(said, containsAll([
      l10n.typePasswordRefusedLocked,
      l10n.typePasswordRefusedRecording,
      l10n.typePasswordRefusedNotConnected,
      l10n.typePasswordRefusedNotSsh,
      l10n.typePasswordRefusedTelnet,
      l10n.typePasswordRefusedUnusable,
    ]));
  });
}
