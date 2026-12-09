// The SFTP dock and the room it leaves the terminal (4.2).
//
// The dock opened under the terminal whatever the pane's height: on a tablet
// on its side each file list showed a row or none and the terminal a few
// lines, and with the on-screen keyboard up neither showed anything (a
// report of 4.0.0 on a tablet, seen again on a tablet emulator, 21 November
// 2026). Now the dock can have the whole pane (its button; a phone's or a
// tablet's large screen starts that way), a bottom dock that would squeeze
// the terminal shows on the right where that has room, and where neither
// has room the dock has the whole pane whatever was chosen.
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/desktop_providers.dart';
import 'package:zestssh/providers/pane_tree_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/connection_health_service.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/ui/screens/desktop/widgets/desktop_terminal_area.dart';
import 'package:zestssh/ui/screens/desktop/widgets/sftp_dock.dart';
import 'package:zestssh/utils/platform_utils.dart';

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);
  void set(Map<String, SessionState> s) => state = s;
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

class _Health extends ConnectionHealthNotifier {}

SessionState _state(String id, String label) => SessionState(
      status: SessionStatus.connected,
      connectionId: 'c-$id',
      connectionLabel: label,
      host: '10.0.0.1',
      port: 22,
      username: 'u',
      session: TerminalSession(
        id: id,
        connectionId: 'c-$id',
        terminal: Terminal(),
        shell: _Shell(),
        startedAt: DateTime(2026, 11, 21),
      ),
    );

void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  /// A session's tab with its SFTP dock open, in a window of [size].
  Future<ProviderContainer> pumpArea(WidgetTester tester, Size size, {Map<String, Object> kept = const {}}) async {
    SharedPreferences.setMockInitialValues({'cursor_blink': false, ...kept});
    final prefs = await SharedPreferences.getInstance();
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      activeSessionsProvider.overrideWith(_Sessions.new),
      connectionHealthProvider.overrideWith((ref) => _Health()),
    ]);
    addTearDown(c.dispose);
    final tabs = c.read(workTabsProvider.notifier);
    (c.read(activeSessionsProvider.notifier) as _Sessions).set({'s1': _state('s1', 'db-primary')});
    tabs.setActiveTab(tabs.tabContaining('s1')!.id);
    c.read(v3ActiveSessionTabProvider.notifier).state = 's1';
    final tree = c.read(paneTreeProvider.notifier)..initSinglePane('s1');
    tree.splitPaneWithSftp(c.read(paneTreeProvider)!.allLeaves.first.id, Axis.horizontal, 's1');
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: DesktopTerminalArea(onConnectTo: (_) {}, onToggleSftp: (_) {}, onApplyLayout: (_) {}),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
    return c;
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  Finder terminal({bool onScreen = true}) =>
      find.byWidgetPredicate((w) => w.runtimeType.toString() == '_TerminalPane', skipOffstage: onScreen);
  Finder browser() => find.descendant(
        of: find.byType(SftpDockFrame),
        matching: find.byWidgetPredicate((w) => w.runtimeType.toString() == '_SftpLeafPane'),
      );
  const whole = ValueKey('sftp-dock-whole');

  test('the whole pane is a choice of this device: off on a computer until chosen, and kept', () async {
    SharedPreferences.setMockInitialValues({});
    final p = await SharedPreferences.getInstance();
    final n = SftpDockPrefsNotifier(p);
    expect(n.state.whole, isFalse);
    n.setWhole(true);
    expect(p.getBool('sftp_dock_whole'), isTrue);
    expect(SftpDockPrefsNotifier(p).state.whole, isTrue);
  });

  test("on a phone's or a tablet's large screen the dock starts with the whole pane, until changed there", () async {
    debugTouchLayout = true;
    addTearDown(() => debugTouchLayout = null);
    SharedPreferences.setMockInitialValues({});
    final p = await SharedPreferences.getInstance();
    expect(SftpDockPrefsNotifier(p).state.whole, isTrue);
    expect(SftpDockPrefsNotifier(p).state.side, SftpDockSide.right, reason: 'and beside the terminal it is on the right');
    SftpDockPrefsNotifier(p)
      ..setWhole(false)
      ..setSide(SftpDockSide.bottom);
    expect(SftpDockPrefsNotifier(p).state.whole, isFalse);
    expect(SftpDockPrefsNotifier(p).state.side, SftpDockSide.bottom);
  });

  testWidgets('the button gives the files the whole pane and the terminal back: the same terminal, the same browser',
      (tester) async {
    final c = await pumpArea(tester, const Size(1600, 900));
    expect(terminal(), findsOneWidget, reason: 'beside the dock to begin with');
    expect(find.byKey(const ValueKey('sftp-dock-grip')), findsOneWidget);
    expect(c.read(sftpDockCoversTerminalsProvider), isFalse);
    final pane = tester.state(terminal());
    final files = tester.state(browser());

    expect(find.byTooltip(en.sftpDockWhole), findsOneWidget);
    final wholeAt = tester.getTopLeft(find.byKey(whole));
    final moveAt = tester.getTopLeft(find.byKey(const ValueKey('sftp-dock-move')));
    final side = c.read(sftpDockPrefsProvider).side;
    await tester.tap(find.byKey(whole));
    await tester.pump();
    await tester.pump();
    expect(c.read(sftpDockPrefsProvider).whole, isTrue);
    expect(terminal(), findsNothing, reason: 'out of sight');
    expect(terminal(onScreen: false), findsOneWidget, reason: 'and still there');
    expect(identical(tester.state(terminal(onScreen: false)), pane), isTrue, reason: 'the same terminal, not a new one');
    expect(identical(tester.state(browser()), files), isTrue, reason: 'the same browser');
    expect(find.byKey(const ValueKey('sftp-dock-grip')), findsNothing, reason: 'no edge to drag');
    // 5.2.1: nothing jumps. The toggle stays one icon where it was,
    // and Move stays in its place, greyed, as there is no side to move to.
    // (The header goes up with the dock as it fills the pane: across, nothing moves.)
    expect(tester.getTopLeft(find.byKey(whole)).dx, wholeAt.dx, reason: 'the toggle stays where it was');
    expect(tester.getTopLeft(find.byKey(const ValueKey('sftp-dock-move'))).dx, moveAt.dx, reason: 'Move stays in its place');
    expect(find.byTooltip(en.sftpDockShowTerminal), findsOneWidget, reason: 'an icon with a tooltip, no label taking room');
    expect(find.text(en.sftpDockShowTerminal), findsNothing);
    await tester.tap(find.byKey(const ValueKey('sftp-dock-move')));
    await tester.pump();
    expect(c.read(sftpDockPrefsProvider).side, side, reason: 'greyed: it moves nothing while the files fill the pane');
    expect(c.read(sftpDockPrefsProvider).whole, isTrue);
    expect(c.read(sftpDockCoversTerminalsProvider), isTrue, reason: 'the shell is told: no paste by keys behind the dock');
    final dock = tester.getSize(find.byType(SftpDockFrame));
    final area = tester.getSize(find.byType(DesktopTerminalArea));
    expect(dock.width, area.width);
    expect(dock.height, greaterThan(area.height - 120), reason: 'all of the pane under the session bar');

    await tester.tap(find.byKey(whole));
    await tester.pump();
    await tester.pump();
    expect(c.read(sftpDockPrefsProvider).whole, isFalse);
    expect(terminal(), findsOneWidget);
    expect(identical(tester.state(terminal()), pane), isTrue);
    // Back on the screen, the terminal has the keyboard with no click (it
    // could not hold it while out of sight).
    await tester.pump(const Duration(milliseconds: 50));
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'TerminalPane');
    expect(identical(tester.state(browser()), files), isTrue);
    expect(c.read(sftpDockCoversTerminalsProvider), isFalse);
    await finish(tester);
  });

  // The whole-pane button and Move are the dock's main controls on a tablet:
  // an icon alone was 24 by 26, and Show the terminal was no button to a
  // screen reader.
  testWidgets("the header's buttons take a mouse's 32 and a finger's 48, drawn as they were; Show the terminal is a "
      'button by its name', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpArea(tester, const Size(1600, 900));
    final drawn = tester.getSize(find.descendant(of: find.byKey(whole), matching: find.byType(Container)).first);
    for (final key in const ['sftp-dock-whole', 'sftp-dock-move', 'sftp-dock-close']) {
      final target = tester.getSize(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(GestureDetector)));
      expect(target.width, greaterThanOrEqualTo(32), reason: key);
      expect(target.height, greaterThanOrEqualTo(32), reason: key);
    }
    expect(drawn.height, 26, reason: 'drawn as it was');

    await tester.tap(find.byKey(whole));
    await tester.pump();
    await tester.pump();
    expect(
      tester.getSemantics(find.bySemanticsLabel(en.sftpDockShowTerminal)),
      matchesSemantics(
        label: en.sftpDockShowTerminal,
        isButton: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );
    await finish(tester);

    debugTouchLayout = true;
    addTearDown(() => debugTouchLayout = null);
    await pumpArea(tester, const Size(1600, 900), kept: {'sftp_dock_whole': false, 'sftp_dock_side': 'bottom'});
    for (final key in const ['sftp-dock-whole', 'sftp-dock-move', 'sftp-dock-close']) {
      final target = tester.getSize(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(GestureDetector)));
      expect(target.width, greaterThanOrEqualTo(48), reason: key);
      expect(target.height, greaterThanOrEqualTo(48), reason: key);
    }
    expect(tester.getSize(find.descendant(of: find.byKey(whole), matching: find.byType(Container)).first).height, 26);
    await finish(tester);
    semantics.dispose();
  });

  // A pane closed last cleared the tree, and the tab kept the split it had:
  // the SFTP dock was back the next time the tab was put in front (after
  // another tab, after a tablet was turned; 5 of 5 on a tablet emulator).
  testWidgets('a dock closed stays closed when its tab is put in front again', (tester) async {
    final c = await pumpArea(tester, const Size(1600, 900));
    final tabs = c.read(workTabsProvider.notifier);
    final tab = tabs.tabContaining('s1')!;
    expect(sftpLeafOf(c.read(paneTreeProvider)), isNotNull);

    await tester.tap(find.byKey(const ValueKey('sftp-dock-close')));
    await tester.pump();
    await tester.pump();
    expect(find.byType(SftpDockFrame), findsNothing);
    expect(sftpLeafOf(c.read(workTabsProvider).tabs.single.paneTree), isNull, reason: 'the tab holds what is left');

    // In front again, as after another tab or a turn of the tablet.
    tabs.setActiveTab(tab.id);
    await tester.pump();
    await tester.pump();
    expect(sftpLeafOf(c.read(paneTreeProvider)), isNull);
    expect(find.byType(SftpDockFrame), findsNothing, reason: 'it does not come back');
    expect(terminal(), findsOneWidget);
    await finish(tester);
  });

  testWidgets('a pane too low for a bottom dock and the terminal: the dock shows on the right, the choice kept',
      (tester) async {
    final c = await pumpArea(tester, const Size(1600, 380));
    expect(c.read(sftpDockPrefsProvider).side, SftpDockSide.bottom, reason: 'the choice is the bottom still');
    // Drawn on the right (its grip stands upright), with no side to move
    // to: the button that read Move to the bottom did nothing.
    expect(find.byKey(const ValueKey('sftp-dock-move')), findsNothing);
    expect(tester.getSize(find.byKey(const ValueKey('sftp-dock-grip'))).height,
        greaterThan(tester.getSize(find.byKey(const ValueKey('sftp-dock-grip'))).width));
    expect(terminal(), findsOneWidget);
    final t = tester.getSize(terminal());
    final area = tester.getSize(find.byType(DesktopTerminalArea));
    expect(t.height, greaterThan(area.height - 120), reason: 'the terminal keeps the height');
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('no room for both either way: the dock has the whole pane, and its button says why', (tester) async {
    final c = await pumpArea(tester, const Size(820, 380));
    expect(c.read(sftpDockPrefsProvider).whole, isFalse, reason: 'not chosen');
    expect(terminal(), findsNothing);
    expect(terminal(onScreen: false), findsOneWidget);
    expect(find.byTooltip(en.sftpDockNoRoomBoth), findsOneWidget);
    await tester.tap(find.byKey(whole));
    await tester.pump();
    expect(terminal(), findsNothing, reason: 'there is no room to show it in');
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('a bottom dock leaves the terminal 200 of height at least, at any size that shows both', (tester) async {
    await pumpArea(tester, const Size(820, 560), kept: const {'sftp_dock_height': 1200.0});
    expect(terminal(), findsOneWidget);
    expect(find.text(en.sftpDockMoveRight), findsOneWidget, reason: 'at the bottom');
    final dock = tester.getSize(find.byType(SftpDockFrame));
    final t = tester.getSize(terminal());
    expect(dock.height, greaterThanOrEqualTo(200));
    expect(t.height, greaterThanOrEqualTo(100), reason: 'under the session bar, the terminal still has room');
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('a tablet on its side: the files have the whole pane as SFTP opens, the terminal one tap away',
      (tester) async {
    debugTouchLayout = true;
    addTearDown(() => debugTouchLayout = null);
    final c = await pumpArea(tester, const Size(1280, 800));
    expect(terminal(), findsNothing);
    expect(terminal(onScreen: false), findsOneWidget);
    final dock = tester.getSize(find.byType(SftpDockFrame));
    expect(dock.height, greaterThan(600));
    await tester.tap(find.byKey(whole));
    await tester.pump();
    await tester.pump();
    expect(terminal(), findsOneWidget);
    expect(c.read(sftpDockPrefsProvider).whole, isFalse);
    // Beside the terminal the dock is on the right there: the terminal keeps
    // the pane's height.
    expect(find.text(en.sftpDockMoveBottom), findsOneWidget);
    final area = tester.getSize(find.byType(DesktopTerminalArea));
    expect(tester.getSize(terminal()).height, greaterThan(area.height - 200));
    expect(tester.takeException(), isNull);
    await finish(tester);
  });
}
