// A terminal window, the window's side: it shows each session from the
// screen the main window hands it and what follows, in order (a piece that
// comes early waits, one it has is not written twice), sends what its person
// types back as what they did and never the terminal's own answers, and its
// tab menu moves a tab back. An empty window lists hosts to open.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/terminal_windows/terminal_window_app.dart';
import 'package:zestssh/features/terminal_windows/terminal_window_protocol.dart';
import 'package:zestssh/features/highlights/highlight_set_providers.dart' show highlightBackgroundOf;
import 'package:zestssh/features/highlights/highlight_style.dart' show HighlightLook;
import 'package:zestssh/features/highlights/pinned_highlight_binder.dart';
import 'package:zestssh/features/highlights/pinned_highlights.dart'
    show PinnedHighlight, kPinnedHighlightPalette, pinnedHighlightFill;
import 'package:zestssh/features/shortcuts/shortcut_action.dart';
import 'package:zestssh/features/triggers/trigger_pattern_check.dart' show kTriggerMaxLineChars;
import 'package:zestssh/features/shortcuts/shortcut_key.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/theme_providers.dart' show kDefaultAppThemeId;
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/themes/all_themes.dart';
import 'package:zestssh/ui/screens/sharing/share_widgets.dart' show ShareStateStrip, ShareStripTone;
import 'package:zestssh/ui/screens/terminal/widgets/terminal_search_bar.dart';
import 'package:zestssh/ui/widgets/desktop_drop_target.dart';

import '../screens/window/fake_window_backend.dart';

const _windowId = 7;

TermWindowState _state({List<String> sessions = const ['s1'], TermWindowStatus status = TermWindowStatus.connected}) =>
    TermWindowState(
      tabs: [
        TermWindowTab(
          id: 't1',
          label: 'web-01',
          tree: {'type': 'leaf', 'id': 'l1', 'sessionIds': sessions, 'activeIndex': 0, 'paneType': 'terminal'},
        ),
      ],
      sessions: {for (final s in sessions) s: TermWindowSession(id: s, label: 'web-01', status: status)},
    );

String _screen(String text) {
  final t = Terminal(maxLines: 100)..resize(40, 6);
  t.write(text);
  return terminalWindowSnapshot(t);
}

class _Rig {
  _Rig({this.init}) {
    backend.main = (method, args) async {
      asked.add((method, args is String && args.isNotEmpty ? jsonDecode(args) : null));
      if (method == kTermWindowInit) return init == null ? '' : jsonEncode(init);
      if (method == kTermWindowHosts) {
        return jsonEncode([
          const TermWindowHost(id: 'h1', label: 'web-01', detail: '10.0.0.5').toJson(),
          const TermWindowHost(id: 'h2', label: 'db-01').toJson(),
        ]);
      }
      final own = answers[method];
      if (own != null) return jsonEncode(own(asked.last.$2));
      if (method == kTermWindowTargets) return jsonEncode([]);
      if (method == kTermWindowConnect) return jsonEncode({'tab': 't9'});
      return '';
    };
  }

  final Map<String, Object?>? init;
  final backend = FakeWindowBackend();
  final locked = ValueNotifier(false);
  final asked = <(String, Object?)>[];

  /// What the main window answers a call, by its name (given what it was asked).
  final answers = <String, Object? Function(Object? args)>{};

  List<Object?> of(String method) => [for (final (m, a) in asked) if (m == method) a];

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(terminalWindowApp(
      windowId: _windowId,
      payload: {'type': kTerminalWindowType, 'number': 2, 'look': const TermWindowLook(rightClickPaste: false).toJson()},
      backend: backend,
      locked: locked,
      onActivity: () {},
    ));
    await tester.pump();
    await tester.pump();
  }

  /// The main window sends [method] to the window.
  Future<void> send(WidgetTester tester, String method, Object json) async {
    await answerTerminalWindowCall(_windowId, method, jsonEncode(json));
    await tester.pump();
  }

  TerminalWindowHomeState home(WidgetTester tester) => tester.state<TerminalWindowHomeState>(find.byType(TerminalWindowHome));
}

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  testWidgets('shows the session from the screen it was handed, then what follows, each piece once and in order',
      (tester) async {
    final r = _Rig(init: {
      'state': _state().toJson(),
      'attach': [
        TermWindowAttach(sessionId: 's1', screen: _screen('hello from the host\r\n'), columns: 40, rows: 6, seq: 3).toJson(),
      ],
    });
    await r.pump(tester);
    expect(find.text('web-01'), findsOneWidget, reason: 'the tab');
    final t = r.home(tester).terminalOf('s1')!;
    expect(t.buffer.getText(), contains('hello from the host'));
    // A piece the screen already holds is not written again.
    await r.send(tester, kTermWindowOutput, const TermWindowOutput('s1', 'OLD', 3).toJson());
    await r.send(tester, kTermWindowOutput, const TermWindowOutput('s1', 'next ', 4).toJson());
    await r.send(tester, kTermWindowOutput, const TermWindowOutput('s1', 'more', 5).toJson());
    expect(t.buffer.getText(), isNot(contains('OLD')));
    expect(t.buffer.getText(), contains('next more'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a piece that comes before its screen waits for it; a session that connects later is shown then',
      (tester) async {
    final r = _Rig(init: {'state': _state(status: TermWindowStatus.connecting).toJson(), 'attach': []});
    await r.pump(tester);
    expect(find.text(l10n.terminalConnecting), findsOneWidget);
    expect(find.text(l10n.termWindowQuestionsInMain), findsOneWidget);
    await r.send(tester, kTermWindowOutput, const TermWindowOutput('s1', 'early piece', 1).toJson());
    await r.send(tester, kTermWindowOutput, const TermWindowOutput('s1', ' and after', 2).toJson());
    await r.send(tester, kTermWindowState, _state().toJson());
    await r.send(tester, kTermWindowAttach,
        TermWindowAttach(sessionId: 's1', screen: _screen(r'$ '), columns: 40, rows: 6, seq: 1).toJson());
    final text = r.home(tester).terminalOf('s1')!.buffer.getText();
    expect(text, contains(r'$  and after'));
    expect(text, isNot(contains('early piece')), reason: 'the screen holds it already');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('what is typed goes back as what the person did; the terminal\'s own answers do not', (tester) async {
    final r = _Rig(init: {
      'state': _state().toJson(),
      'attach': [TermWindowAttach(sessionId: 's1', screen: _screen(r'$ '), columns: 40, rows: 6, seq: 0).toJson()],
    });
    await r.pump(tester);
    await tester.tap(find.byType(TerminalView));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    final typed = r.of(kTermWindowTyped).cast<Map<String, dynamic>>();
    expect(typed, isNotEmpty);
    expect(typed.last['s'], 's1');
    expect((decodeTyped(typed.last['t']) as TypedKey).key, TerminalKey.arrowUp);
    // The host asks what kind of terminal this is: the session's own
    // terminal answers it in the main window, not this one too.
    final before = r.asked.length;
    await r.send(tester, kTermWindowOutput, const TermWindowOutput('s1', '\x1b[c', 1).toJson());
    expect(r.asked.skip(before).where((a) => a.$1 == kTermWindowTyped || a.$1 == kTermWindowMouse), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  // The window was told how it looks as it opened and never again.
  testWidgets('a change in the main window\'s Settings shows in the open window: font, keys, theme and language',
      (tester) async {
    final r = _Rig(init: {
      'state': _state().toJson(),
      'attach': [TermWindowAttach(sessionId: 's1', screen: _screen('needle\r\n'), columns: 40, rows: 6, seq: 0).toJson()],
    });
    await r.pump(tester);
    TerminalView view() => tester.widget<TerminalView>(find.byType(TerminalView));
    BuildContext context() => tester.element(find.byType(TerminalView));
    expect(view().textStyle.fontSize, 14);
    final light = BuiltInThemes.all.firstWhere((t) => !t.colorScheme.isDark);
    expect(Theme.of(context()).brightness, Brightness.dark);
    final dark = AppColors.v3Background;

    // Find on F7 and nothing else, in a light theme, in German, in a larger font.
    final keys = jsonEncode({
      ShortcutAction.findInTerminal.name: ShortcutKey(keyId: LogicalKeyboardKey.f7.keyId).toJson(),
    });
    await r.send(tester, kTermWindowLook, {
      'look': TermWindowLook(fontSize: 21, cursor: 'underline', rightClickPaste: false, shortcuts: keys).toJson(),
      'locale': 'de',
      'theme': light.colorScheme.toJson(),
    });
    await tester.pumpAndSettle();
    expect(view().textStyle.fontSize, 21);
    expect(view().cursorType, TerminalCursorType.underline);
    expect(Theme.of(context()).brightness, Brightness.light);
    expect(AppColors.v3Background, isNot(dark), reason: 'the colours its widgets read directly');
    expect(Localizations.localeOf(context()).languageCode, 'de');

    await tester.tap(find.byType(TerminalView));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(TerminalSearchBar), findsNothing, reason: 'the key it was');
    await tester.sendKeyEvent(LogicalKeyboardKey.f7);
    await tester.pumpAndSettle();
    expect(find.byType(TerminalSearchBar), findsOneWidget, reason: 'the key it is now');

    // What is not a look (an older main window's answer) changes nothing.
    await r.send(tester, kTermWindowLook, {'locale': 'fr'});
    await tester.pumpAndSettle();
    expect(view().textStyle.fontSize, 21);
    expect(Localizations.localeOf(context()).languageCode, 'de');
    await tester.pumpWidget(const SizedBox());
    AppColors.applyTheme(BuiltInThemes.getById(kDefaultAppThemeId).colorScheme);
  });

  testWidgets('what the main window answers as the window opens is how it looks, over what its payload held',
      (tester) async {
    final r = _Rig(init: {
      'state': _state().toJson(),
      'look': {'look': const TermWindowLook(fontSize: 19).toJson()},
      'attach': [TermWindowAttach(sessionId: 's1', screen: _screen('x'), columns: 40, rows: 6, seq: 0).toJson()],
    });
    await r.pump(tester);
    expect(tester.widget<TerminalView>(find.byType(TerminalView)).textStyle.fontSize, 19);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('font zoom by its keys, the number pad\'s too, is asked of the main window and reaches no host',
      (tester) async {
    final r = _Rig(init: {
      'state': _state().toJson(),
      'attach': [TermWindowAttach(sessionId: 's1', screen: _screen(r'$ '), columns: 40, rows: 6, seq: 0).toJson()],
    });
    await r.pump(tester);
    await tester.tap(find.byType(TerminalView));
    await tester.pump();
    Future<void> ctrl(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    await ctrl(LogicalKeyboardKey.equal);
    await ctrl(LogicalKeyboardKey.minus);
    await ctrl(LogicalKeyboardKey.digit0);
    await ctrl(LogicalKeyboardKey.numpadAdd);
    await ctrl(LogicalKeyboardKey.numpadSubtract);
    await ctrl(LogicalKeyboardKey.numpad0);
    expect(r.of(kTermWindowZoom), [
      {'d': 1},
      {'d': -1},
      {'d': 0},
      {'d': 1},
      {'d': -1},
      {'d': 0},
    ]);
    expect(r.of(kTermWindowTyped), isEmpty, reason: 'zoom\'s keys reach no host');

    // Zoom bound to another key: that key, and the pad's twin of the old one no more.
    await r.send(tester, kTermWindowLook, {
      'look': TermWindowLook(
        rightClickPaste: false,
        shortcuts: jsonEncode({ShortcutAction.zoomIn.name: ShortcutKey(keyId: LogicalKeyboardKey.f8.keyId).toJson()}),
      ).toJson(),
    });
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.f8);
    await tester.pump();
    expect(r.of(kTermWindowZoom).last, {'d': 1});
    final before = r.of(kTermWindowZoom).length;
    await ctrl(LogicalKeyboardKey.numpadAdd);
    expect(r.of(kTermWindowZoom), hasLength(before), reason: 'the pad\'s + is no twin of F8');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the button bar of the session its person is in: a press is the main window\'s to run, and what it '
      'answers is done or said here', (tester) async {
    TermWindowState state({List<TermWindowButton>? bar}) => TermWindowState(
          tabs: [
            for (final (t, s) in [('t1', 's1'), ('t2', 's2')])
              TermWindowTab(
                id: t,
                label: 'tab $s',
                tree: {'type': 'leaf', 'id': 'l-$s', 'sessionIds': [s], 'activeIndex': 0, 'paneType': 'terminal'},
              ),
          ],
          sessions: {
            's1': TermWindowSession(id: 's1', label: 'web-01', status: TermWindowStatus.connected, bar: bar),
            's2': const TermWindowSession(id: 's2', label: 'db-01', status: TermWindowStatus.connected),
          },
        );
    final r = _Rig(init: {
      'state': state(bar: const [
        TermWindowButton(id: 'find', label: 'Find it', color: 1),
        TermWindowButton(id: 'ask', label: 'Deploy', icon: 0xe800),
        TermWindowButton(id: 'plain', label: 'Uptime'),
        TermWindowButton(id: 'next', label: 'Next tab'),
      ]).toJson(),
      'attach': [
        for (final s in ['s1', 's2'])
          TermWindowAttach(sessionId: s, screen: _screen('on $s\r\n'), columns: 40, rows: 6, seq: 0).toJson(),
      ],
    });
    r.answers[kTermWindowButton] = (args) => switch ((args as Map)['id']) {
          'find' => const TermWindowDone(act: 'findInTerminal').toJson(),
          'ask' => const TermWindowDone(say: 'A question about this is open in the main window.').toJson(),
          'next' => const TermWindowDone(act: 'nextTab').toJson(),
          _ => TermWindowDone.none.toJson(),
        };
    await r.pump(tester);
    expect(find.byKey(const ValueKey('term-window-button-bar')), findsOneWidget);
    expect(find.text('Deploy'), findsOneWidget);

    await tester.tap(find.text('Uptime'));
    await tester.pumpAndSettle();
    expect(r.of(kTermWindowButton), [
      {'s': 's1', 'id': 'plain'},
    ], reason: 'the button by its id, for its session: nothing of what it does is here');
    expect(find.byType(TerminalSearchBar), findsNothing);
    expect(find.byType(SnackBar), findsNothing);

    await tester.tap(find.text('Deploy'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('A question about this is open in the main window.'), findsOneWidget);

    await tester.tap(find.text('Find it'));
    await tester.pumpAndSettle();
    expect(find.byType(TerminalSearchBar), findsOneWidget, reason: 'one of the window\'s own actions, done here');

    // The next tab: its session has no bar, and none shows.
    await tester.tap(find.text('Next tab'));
    await tester.pumpAndSettle();
    expect(r.home(tester).terminalOf('s2')!.buffer.getText(), contains('on s2'));
    expect(find.byKey(const ValueKey('term-window-button-bar')), findsNothing);
    expect(find.text('Deploy'), findsNothing);

    // The bar turned off in the main window: gone here too.
    await tester.tap(find.byKey(const ValueKey('term-window-tab-t1')));
    await tester.pumpAndSettle();
    expect(find.text('Deploy'), findsOneWidget);
    await r.send(tester, kTermWindowState, state().toJson());
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('term-window-button-bar')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the logon actions\' line of each session of the tab in front: the main window\'s words, its buttons '
      'the main window\'s to do, and what it answers said here', (tester) async {
    TermWindowState state(List<TermWindowStrip> strips) => TermWindowState(
          tabs: [
            TermWindowTab(id: 't1', label: 'web-01', tree: {
              'type': 'leaf', 'id': 'l1', 'sessionIds': ['s1'], 'activeIndex': 0, 'paneType': 'terminal',
            }),
          ],
          sessions: {
            's1': TermWindowSession(id: 's1', label: 'web-01', status: TermWindowStatus.connected, strips: strips),
          },
        );
    final r = _Rig(init: {
      'state': state(const [
        TermWindowStrip(
          kind: 'logon',
          text: "Waiting for 'Password:' (12 s)",
          icon: 'hourglass',
          actions: [TermWindowStripAction('stop', 'Stop')],
        ),
      ]).toJson(),
      'attach': [TermWindowAttach(sessionId: 's1', screen: _screen(r'$ '), columns: 40, rows: 6, seq: 0).toJson()],
    });
    r.answers[kTermWindowStrip] = (args) =>
        (args as Map)['id'] == 'details' ? const TermWindowDone(say: 'Copied').toJson() : TermWindowDone.none.toJson();
    await r.pump(tester);
    expect(find.text("Waiting for 'Password:' (12 s)"), findsOneWidget);
    expect(find.byIcon(LucideIcons.hourglass), findsOneWidget);
    await tester.tap(find.text('Stop'));
    await tester.pump();
    expect(r.of(kTermWindowStrip), [
      {'s': 's1', 'kind': 'logon', 'id': 'stop'},
    ]);

    // It stopped: why, in the warning's colour, with Copy details, Run again and Dismiss.
    await r.send(tester, kTermWindowState, state(const [
      TermWindowStrip(
        kind: 'logon',
        text: "Stopped: 'Password:' did not come in 30 s (ZS-LOGON-1)",
        icon: 'warning',
        warning: true,
        actions: [
          TermWindowStripAction('details', 'Copy details', quiet: true),
          TermWindowStripAction('again', 'Run again'),
          TermWindowStripAction('dismiss', 'Dismiss', quiet: true),
        ],
      ),
    ]).toJson());
    await tester.pump();
    expect(find.text('Stop'), findsNothing);
    expect(find.byIcon(LucideIcons.alertTriangle), findsOneWidget);
    expect(tester.widget<ShareStateStrip>(find.byKey(const ValueKey('term-window-strip-logon-s1'))).tone,
        ShareStripTone.warning);
    await tester.tap(find.text('Copy details'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Copied'), findsOneWidget, reason: 'what the main window answers is said here');
    await tester.tap(find.text('Run again'));
    await tester.pump();
    expect(r.of(kTermWindowStrip).last, {'s': 's1', 'kind': 'logon', 'id': 'again'});

    // Dismissed in the main window's state: gone here.
    await r.send(tester, kTermWindowState, state(const []).toJson());
    await tester.pump();
    expect(find.byKey(const ValueKey('term-window-strip-logon-s1')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a session\'s highlights are drawn by the terminal here: what Find pinned, each pin in its colour with '
      'a chip to unpin it, and the rules of its host; Find pins through the main window', (tester) async {
    TermWindowState state({List<TermWindowPin> pins = const [], List<TermWindowMark> marks = const []}) => TermWindowState(
          tabs: [
            TermWindowTab(id: 't1', label: 'web-01', tree: {
              'type': 'leaf', 'id': 'l1', 'sessionIds': ['s1'], 'activeIndex': 0, 'paneType': 'terminal',
            }),
          ],
          sessions: {
            's1': TermWindowSession(
                id: 's1', label: 'web-01', status: TermWindowStatus.connected, pins: pins, marks: marks),
          },
        );
    const error = TermWindowPin(id: 4, text: 'error', label: 'error', color: 2);
    final r = _Rig(init: {
      'state': state(pins: const [error], marks: const [
        TermWindowMark(pattern: 'WARN', background: 0xFFFFCC00),
        // (A pattern whose shape could hold up the app: not used here either.)
        TermWindowMark(pattern: r'(a+)+$', background: 0xFF00FF00),
      ]).toJson(),
      'attach': [
        TermWindowAttach(
                sessionId: 's1',
                screen: _screen('ok\r\nan error here\r\nWARN disk\r\naaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa!\r\n'),
                columns: 40,
                rows: 6,
                seq: 0)
            .toJson(),
      ],
    });
    r.answers[kTermWindowPin] = (_) => const TermWindowDone(say: 'That is pinned already.').toJson();
    await r.pump(tester);
    await tester.pump(const Duration(milliseconds: 400));
    final controller = tester.widget<TerminalView>(find.byType(TerminalView)).controller!;
    List<(int, int, int, Color)> drawn() => [
          for (final h in controller.highlights)
            if (h.range != null)
              (h.range!.normalized.begin.y, h.range!.normalized.begin.x, h.range!.normalized.end.x, h.color),
        ]..sort((a, b) => a.$1 - b.$1);
    final pinFill = pinnedHighlightFill(kPinnedHighlightPalette[2]);
    expect(drawn(), [
      (1, 3, 8, pinFill),
      (2, 0, 4, highlightBackgroundOf(const HighlightLook(background: 0xFFFFCC00))),
    ]);

    // Output that comes is marked as it shows.
    await r.send(tester, kTermWindowOutput, const TermWindowOutput('s1', 'one more error\r\n', 1).toJson());
    await tester.pump(const Duration(milliseconds: 400));
    expect(drawn().where((d) => d.$4 == pinFill).map((d) => (d.$1, d.$2, d.$3)), [(1, 3, 8), (4, 9, 14)]);

    // Another pin and another rule in their place, with nothing new on the
    // screen: marked at once. What did not change is not compiled anew (a
    // terminal's marks are matched again only when its rules are others).
    final pinsBefore = tester.widget<PinnedHighlightBinder>(find.byType(PinnedHighlightBinder)).pins;
    await r.send(tester, kTermWindowState, state(pins: const [error], marks: const [
      TermWindowMark(pattern: 'WARN', background: 0xFFFFCC00),
      TermWindowMark(pattern: r'(a+)+$', background: 0xFF00FF00),
    ]).toJson());
    expect(identical(tester.widget<PinnedHighlightBinder>(find.byType(PinnedHighlightBinder)).pins, pinsBefore), isTrue);
    await r.send(tester, kTermWindowState, state(pins: const [
      TermWindowPin(id: 6, text: 'ok', label: 'ok', color: 1),
    ], marks: const [
      TermWindowMark(pattern: 'disk', background: 0xFF00AAFF),
    ]).toJson());
    await tester.pump(const Duration(milliseconds: 400));
    expect(drawn(), [
      (0, 0, 2, pinnedHighlightFill(kPinnedHighlightPalette[1])),
      (2, 5, 9, highlightBackgroundOf(const HighlightLook(background: 0xFF00AAFF))),
    ]);
    await r.send(tester, kTermWindowState, state(pins: const [error], marks: const [
      TermWindowMark(pattern: 'WARN', background: 0xFFFFCC00),
    ]).toJson());
    await tester.pump(const Duration(milliseconds: 400));

    // The chip: its text as the main window shows it, and an x that unpins.
    expect(find.byKey(const ValueKey('term-window-pin-chips')), findsOneWidget);
    expect(find.text('error'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('term-window-unpin-4')));
    await tester.pump();
    expect(r.of(kTermWindowUnpin), [
      {'s': 's1', 'id': 4},
    ]);
    // Unpinned in the main window's state: its marks and its chip go.
    await r.send(tester, kTermWindowState, state(marks: const [TermWindowMark(pattern: 'WARN', background: 0xFFFFCC00)]).toJson());
    await tester.pump(const Duration(milliseconds: 400));
    expect(drawn().where((d) => d.$4 == pinFill), isEmpty);
    expect(drawn(), hasLength(1));
    expect(find.byKey(const ValueKey('term-window-pin-chips')), findsNothing);

    // Find's Pin as highlight asks the main window, which says why not.
    await tester.tap(find.byType(TerminalView));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    await tester.enterText(find.descendant(of: find.byType(TerminalSearchBar), matching: find.byType(TextField)), 'disk');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byTooltip(l10n.pinnedHighlightPin));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(r.of(kTermWindowPin), [
      {'s': 's1', 'text': 'disk', 'cs': false, 'ww': false},
    ]);
    expect(find.text('That is pinned already.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('a pin a window is told is one this app would have made, or none', () {
    PinnedHighlight? told(String text, {bool regex = false, int color = 0}) => PinnedHighlight.told(
        id: 1, text: text, regex: regex, caseSensitive: false, wholeWord: false, colorIndex: color);
    final pin = told('error', color: 2)!;
    expect((pin.text, pin.colorIndex, pin.color), ('error', 2, kPinnedHighlightPalette[2]));
    expect(pin.matcher.regex.hasMatch('an ERROR'), isTrue);
    expect(told(''), isNull);
    expect(told('([', regex: true), isNull, reason: 'no regular expression');
    expect(told(r'(a+)+$', regex: true), isNull, reason: 'could hold up the app');
    expect(told('error', color: -1), isNull, reason: 'no colour of the pins');
  });

  test('a rule a window is told is compiled with the guards every rule of the app has', () {
    final rule = termWindowRuleOf(
        const TermWindowMark(pattern: 'warn', caseSensitive: false, maxLine: 300, foreground: 0xFF112233, bold: true), 0)!;
    expect(rule.regex.hasMatch('a WARN'), isTrue);
    expect((rule.maxLine, rule.drawnLook.foreground, rule.drawnLook.bold, rule.drawnLook.background), (300, 0xFF112233, true, null));
    // Never more of a line than the app's own rules read, whatever was told.
    expect(termWindowRuleOf(const TermWindowMark(pattern: 'x', maxLine: 1 << 30), 0)!.maxLine, kTriggerMaxLineChars);
    expect(termWindowRuleOf(const TermWindowMark(pattern: 'x'), 0)!.maxLine, kTriggerMaxLineChars);
    expect(termWindowRuleOf(const TermWindowMark(pattern: r'(a+)+$'), 0), isNull, reason: 'could hold up the app');
    expect(termWindowRuleOf(const TermWindowMark(pattern: '(['), 0), isNull, reason: 'no regular expression');
    expect(termWindowRuleOf(const TermWindowMark(pattern: r'(\040| )+$'), 0), isNull, reason: 'an octal escape is the character it is');
    // The app compiles no pattern in unicode mode, and the guards read none as that mode does.
    expect(termWindowRuleOf(const TermWindowMark(pattern: 'x', unicode: true), 0), isNull);
  });

  testWidgets('the command window: opened by its key under the terminals, what is written there is the main '
      'window\'s to send, to this session or the tab; what went leaves the box, what did not is said', (tester) async {
    final r = _Rig(init: {
      'state': _state().toJson(),
      'attach': [TermWindowAttach(sessionId: 's1', screen: _screen(r'$ '), columns: 40, rows: 6, seq: 0).toJson()],
    });
    Map<String, Object?> answer = {'sent': true};
    r.answers[kTermWindowCommand] = (_) => answer;
    await r.pump(tester);
    final panel = find.byKey(const ValueKey('term-window-command'));
    final field = find.byKey(const ValueKey('term-window-command-field'));
    expect(panel, findsNothing);
    Future<void> chord(List<LogicalKeyboardKey> held, LogicalKeyboardKey key) async {
      for (final k in held) {
        await tester.sendKeyDownEvent(k);
      }
      await tester.sendKeyEvent(key);
      for (final k in held.reversed) {
        await tester.sendKeyUpEvent(k);
      }
      await tester.pumpAndSettle();
    }

    await tester.tap(find.byType(TerminalView));
    await tester.pump();
    await chord([LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.shiftLeft], LogicalKeyboardKey.keyO);
    expect(panel, findsOneWidget);
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue, reason: 'it takes the keyboard');
    expect(r.of(kTermWindowTyped), isEmpty, reason: 'its key reaches no host');

    // Written, then Ctrl+Enter: sent by the main window to the session its person is in.
    await tester.enterText(field, 'uptime\nwhoami');
    await tester.pump();
    expect(r.of(kTermWindowTyped), isEmpty, reason: 'nothing goes while it is written');
    await chord([LogicalKeyboardKey.controlLeft], LogicalKeyboardKey.enter);
    expect(r.of(kTermWindowCommand), [
      {'tab': 't1', 's': 's1', 'to': 'session', 'text': 'uptime\nwhoami'},
    ]);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty, reason: 'what went leaves the box');

    // To every terminal of the tab, by its Send button; refused: the text stays and why is said.
    await tester.tap(find.byKey(const ValueKey('term-window-command-to')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<String>, l10n.commandWindowTargetTab));
    await tester.pumpAndSettle();
    answer = {'sent': false, 'say': 'Not sent to web-01: not connected'};
    await tester.enterText(field, 'date');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('term-window-command-send')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(r.of(kTermWindowCommand).last, {'tab': 't1', 's': 's1', 'to': 'tab', 'text': 'date'});
    expect(tester.widget<TextField>(field).controller!.text, 'date');
    expect(find.text('Not sent to web-01: not connected'), findsOneWidget);
    // Said under the tabs, not over the box it is written in; and gone by itself.
    expect(tester.getBottomLeft(find.byKey(const ValueKey('term-window-notice'))).dy,
        lessThan(tester.getTopLeft(panel).dy));
    await tester.pump(const Duration(seconds: 16));
    expect(find.text('Not sent to web-01: not connected'), findsNothing);

    // Escape closes it and the keyboard is the terminal's again.
    await tester.tap(field);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(r.of(kTermWindowTyped), hasLength(1));

    // The tab's menu opens it too.
    await tester.tap(find.text('web-01'), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.commandWindowTitle));
    await tester.pumpAndSettle();
    expect(panel, findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('files for a session\'s server: dropped on its terminal, picked from the tab\'s menu, or an image '
      'pasted, they are the main window\'s to send; dropped text is typed without its control characters',
      (tester) async {
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return clipboard == null ? null : <String, Object?>{'text': clipboard};
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final r = _Rig(init: {
      'state': _state().toJson(),
      'attach': [TermWindowAttach(sessionId: 's1', screen: _screen(r'$ '), columns: 40, rows: 6, seq: 0).toJson()],
    });
    r.answers[kTermWindowSendFiles] = (args) => (args as Map)['paths'] != null
        ? const TermWindowDone(say: 'notes.txt was not sent to the server.').toJson()
        : TermWindowDone.none.toJson();
    await r.pump(tester);
    final drop = tester.widget<DesktopDropTarget>(find.byType(DesktopDropTarget));
    drop.onFilesDropped!([r'C:\Users\me\notes.txt', '/tmp/b c.png']);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(r.of(kTermWindowSendFiles), [
      {'s': 's1', 'paths': [r'C:\Users\me\notes.txt', '/tmp/b c.png']},
    ]);
    expect(find.text('notes.txt was not sent to the server.'), findsOneWidget);
    expect(r.of(kTermWindowTyped), isEmpty, reason: 'a path of this computer is not typed into the host from here');

    // Dropped text: typed, with nothing in it that a terminal would obey.
    drop.onTextDropped!('ls\x1b[31m -la\x07');
    await tester.pump();
    final typed = r.of(kTermWindowTyped).cast<Map<String, dynamic>>().single['t'] as Map;
    expect(typed['t'], isNot(anyOf(contains('\x1b'), contains('\x07'))));
    expect(typed['t'], startsWith('ls'));

    // The tab's menu: picked in the main window.
    await tester.tap(find.text('web-01'), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.terminalSendFile));
    await tester.pumpAndSettle();
    expect(r.of(kTermWindowSendFiles).last, {'s': 's1'});

    // A paste with no text: the image on the clipboard, which the main window reads.
    await tester.tap(find.byType(TerminalView));
    await tester.pump();
    Future<void> paste() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    await paste();
    expect(r.of(kTermWindowSendFiles).last, {'s': 's1', 'image': true});
    // With text on it, the text is pasted and no file is asked for.
    final asked = r.of(kTermWindowSendFiles).length;
    clipboard = 'echo hi';
    await paste();
    expect(r.of(kTermWindowSendFiles), hasLength(asked));
    expect((r.of(kTermWindowTyped).last as Map)['t'], {'k': 'paste', 't': 'echo hi'});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('ZMODEM\'s line in a window: the question with the button that answers it, the file under way with its '
      'bar and Cancel', (tester) async {
    TermWindowState state(TermWindowStrip strip) => TermWindowState(
          tabs: [
            TermWindowTab(id: 't1', label: 'web-01', tree: {
              'type': 'leaf', 'id': 'l1', 'sessionIds': ['s1'], 'activeIndex': 0, 'paneType': 'terminal',
            }),
          ],
          sessions: {
            's1': TermWindowSession(id: 's1', label: 'web-01', status: TermWindowStatus.connected, strips: [strip]),
          },
        );
    final r = _Rig(init: {
      'state': state(const TermWindowStrip(
        kind: 'zmodem',
        text: 'The host wants to send you files (sz).',
        icon: 'download',
        warning: true,
        actions: [
          TermWindowStripAction('save', 'Save in Downloads', primary: true),
          TermWindowStripAction('folder', 'Choose folder'),
          TermWindowStripAction('decline', 'Decline', quiet: true),
        ],
      )).toJson(),
      'attach': [TermWindowAttach(sessionId: 's1', screen: _screen(r'$ '), columns: 40, rows: 6, seq: 0).toJson()],
    });
    await r.pump(tester);
    final bar = find.byKey(const ValueKey('term-window-strip-progress-zmodem-s1'));
    expect(find.byIcon(LucideIcons.download), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Save in Downloads'), findsOneWidget, reason: 'the button that answers');
    expect(find.widgetWithText(OutlinedButton, 'Choose folder'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Decline'), findsOneWidget);
    expect(bar, findsNothing);
    await tester.tap(find.text('Save in Downloads'));
    await tester.pump();
    expect(r.of(kTermWindowStrip), [
      {'s': 's1', 'kind': 'zmodem', 'id': 'save'},
    ]);

    await r.send(tester, kTermWindowState, state(const TermWindowStrip(
      kind: 'zmodem',
      text: 'Receiving a.bin (1 of 2)',
      icon: 'download',
      progress: 0.4,
      actions: [TermWindowStripAction('cancel', 'Cancel', danger: true)],
    )).toJson());
    await tester.pump();
    expect(tester.widget<LinearProgressIndicator>(bar).value, 0.4);
    expect(find.widgetWithText(OutlinedButton, 'Cancel'), findsOneWidget);
    // A file whose length is not known: the bar runs without saying how far.
    await r.send(tester, kTermWindowState,
        state(const TermWindowStrip(kind: 'zmodem', text: 'Receiving a.bin', icon: 'download', progress: -1)).toJson());
    await tester.pump();
    expect(tester.widget<LinearProgressIndicator>(bar).value, isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('speech to text in a window: its key and the tab\'s menu ask the main window, which listens; a line '
      'says what it hears, with Stop listening; Escape stops it, and so does its tab going behind', (tester) async {
    TermWindowState state({String? listensFor, String text = 'Say something'}) => TermWindowState(
          tabs: [
            for (final (t, s) in [('t1', 's1'), ('t2', 's2')])
              TermWindowTab(
                id: t,
                label: 'tab $s',
                tree: {'type': 'leaf', 'id': 'l-$s', 'sessionIds': [s], 'activeIndex': 0, 'paneType': 'terminal'},
              ),
          ],
          sessions: {
            for (final s in ['s1', 's2'])
              s: TermWindowSession(id: s, label: s, status: TermWindowStatus.connected, strips: [
                if (listensFor == s)
                  TermWindowStrip(
                    kind: 'dictation',
                    icon: 'mic',
                    text: text,
                    actions: const [TermWindowStripAction('stop', 'Stop listening')],
                  ),
              ]),
          },
        );
    final r = _Rig(init: {
      'state': state().toJson(),
      'look': {'look': const TermWindowLook(rightClickPaste: false, voice: true).toJson()},
      'attach': [
        for (final s in ['s1', 's2'])
          TermWindowAttach(sessionId: s, screen: _screen(r'$ '), columns: 40, rows: 6, seq: 0).toJson(),
      ],
    });
    r.answers[kTermWindowDictate] = (_) => const TermWindowDone(say: 'Speech to text is not available here.').toJson();
    await r.pump(tester);
    await tester.tap(find.byType(TerminalView));
    await tester.pump();
    // Its key (Ctrl+Shift+Space): for the terminal its person is in. Not typed.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(r.of(kTermWindowDictate), [
      {'s': 's1'},
    ]);
    expect(r.of(kTermWindowTyped), isEmpty);
    expect(find.text('Speech to text is not available here.'), findsOneWidget, reason: 'why not is said here');
    // The tab's menu has it too.
    await tester.tap(find.text('tab s1'), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.terminalSpeechToText));
    await tester.pumpAndSettle();
    expect(r.of(kTermWindowDictate), hasLength(2));

    // Escape is the terminal's while nothing listens here.
    await tester.tap(find.byType(TerminalView));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(r.of(kTermWindowTyped), hasLength(1));
    expect(r.of(kTermWindowStrip), isEmpty);

    // It listens for s1: the line, Stop listening, and Escape stops it (and is not typed).
    await r.send(tester, kTermWindowState, state(listensFor: 's1', text: 'Hearing: list the files').toJson());
    await tester.pump();
    expect(find.text('Hearing: list the files'), findsOneWidget);
    expect(find.byIcon(LucideIcons.mic), findsOneWidget);
    await tester.tap(find.text('Stop listening'));
    await tester.pump();
    expect(r.of(kTermWindowStrip), [
      {'s': 's1', 'kind': 'dictation', 'id': 'stop'},
    ]);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(r.of(kTermWindowStrip), hasLength(2));
    expect(r.of(kTermWindowTyped), hasLength(1), reason: 'that Escape reaches no host');

    // Its tab goes behind: its words would go where they are not seen.
    await tester.tap(find.byKey(const ValueKey('term-window-tab-t2')));
    await tester.pump();
    expect(r.of(kTermWindowStrip), hasLength(3));
    expect(r.of(kTermWindowStrip).last, {'s': 's1', 'kind': 'dictation', 'id': 'stop'});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('speech to text is not offered where this computer has nothing to listen with', (tester) async {
    final r = _Rig(init: {
      'state': _state().toJson(),
      'attach': [TermWindowAttach(sessionId: 's1', screen: _screen(r'$ '), columns: 40, rows: 6, seq: 0).toJson()],
    });
    await r.pump(tester);
    await tester.tap(find.byType(TerminalView));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(r.of(kTermWindowDictate), isEmpty);
    await tester.tap(find.text('web-01'), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    expect(find.text(l10n.terminalSpeechToText), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a key that sends, pressed in a session\'s terminal, is told to the main window as its key; it types '
      'nothing itself, and is no key in Find\'s field', (tester) async {
    final f9 = ShortcutKey(keyId: LogicalKeyboardKey.f9.keyId).toJson();
    final ctrlAltK = ShortcutKey(keyId: LogicalKeyboardKey.keyK.keyId, ctrl: true, alt: true).toJson();
    final r = _Rig(init: {
      'state': _state().toJson(),
      'look': {
        'look': TermWindowLook(rightClickPaste: false, sendKeys: [f9, ctrlAltK]).toJson(),
      },
      'attach': [TermWindowAttach(sessionId: 's1', screen: _screen(r'$ '), columns: 40, rows: 6, seq: 0).toJson()],
    });
    await r.pump(tester);
    await tester.tap(find.byType(TerminalView));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.f9);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(r.of(kTermWindowSendKey), [
      {'s': 's1', 'key': f9},
      {'s': 's1', 'key': ctrlAltK},
    ]);
    expect(r.of(kTermWindowTyped), isEmpty, reason: 'the key itself reaches no host');
    // A key that sends no more (taken away in Settings): typed as any key.
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.pump();
    expect(r.of(kTermWindowSendKey), hasLength(2));
    expect(r.of(kTermWindowTyped), hasLength(1));

    // With the keyboard in Find's field it is no key that sends.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(TerminalSearchBar), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.f9);
    await tester.pump();
    expect(r.of(kTermWindowSendKey), hasLength(2));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Find opens over the terminal by its key, and the tab menu moves the tab back', (tester) async {
    final r = _Rig(init: {
      'state': _state().toJson(),
      'attach': [TermWindowAttach(sessionId: 's1', screen: _screen('needle\r\n'), columns: 40, rows: 6, seq: 0).toJson()],
    });
    await r.pump(tester);
    await tester.tap(find.byType(TerminalView));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(TerminalSearchBar), findsOneWidget);
    expect(r.of(kTermWindowTyped), isEmpty, reason: 'Find\'s key reaches no host');
    await tester.tap(find.text('web-01'), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    expect(find.text(l10n.termWindowMoveBack), findsOneWidget);
    expect(find.text(l10n.termWindowMoveToNew), findsOneWidget);
    await tester.tap(find.text(l10n.termWindowMoveBack));
    await tester.pumpAndSettle();
    expect(r.of(kTermWindowBack), [
      {'tab': 't1'},
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('closing a tab offers Undo, as the main window does: its sessions end only when Undo is gone',
      (tester) async {
    final r = _Rig(init: {
      'state': _state().toJson(),
      'attach': [TermWindowAttach(sessionId: 's1', screen: _screen(r'$ '), columns: 40, rows: 6, seq: 0).toJson()],
    });
    await r.pump(tester);
    Future<void> close() async {
      await tester.tap(find.text('web-01'), buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.desktopShortcutCloseTab));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    await close();
    // (The hosts this window can open are listed in its place.)
    expect(find.byType(TerminalView), findsNothing, reason: 'the tab goes at once');
    expect(find.text(l10n.desktopShellTabClosed), findsOneWidget);
    await tester.tap(find.text(l10n.desktopShellUndo));
    await tester.pumpAndSettle();
    expect(find.byType(TerminalView), findsOneWidget, reason: 'Undo brings it back');
    expect(r.of(kTermWindowCloseTab), isEmpty, reason: 'nothing ended');

    await close();
    expect(r.of(kTermWindowCloseTab), isEmpty, reason: 'not while Undo is offered');
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(r.of(kTermWindowCloseTab), [
      {'tab': 't1'},
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a window with no tab lists the hosts, and one picked opens in it', (tester) async {
    final r = _Rig(init: {'state': const TermWindowState().toJson(), 'attach': []});
    await r.pump(tester);
    await tester.pumpAndSettle();
    expect(find.text(l10n.termWindowOpenHostTitle), findsOneWidget);
    expect(find.text('web-01'), findsOneWidget);
    expect(find.text('db-01'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'db');
    await tester.pump();
    expect(find.text('web-01'), findsNothing);
    await tester.tap(find.text('db-01'));
    await tester.pump();
    expect(r.of(kTermWindowConnect), [
      {'id': 'h2'},
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a dropped session says so, with Reconnect', (tester) async {
    final r = _Rig(init: {
      'state': _state().toJson(),
      'attach': [TermWindowAttach(sessionId: 's1', screen: _screen('x'), columns: 40, rows: 6, seq: 0).toJson()],
    });
    await r.pump(tester);
    await r.send(tester, kTermWindowState, _state(status: TermWindowStatus.disconnected).toJson());
    expect(find.text(l10n.terminalDisconnected), findsOneWidget);
    await tester.tap(find.text(l10n.terminalReconnect));
    await tester.pump();
    expect(r.of(kTermWindowReconnect), [
      {'s': 's1'},
    ]);
    unawaited(Future<void>.value());
    await tester.pumpWidget(const SizedBox());
  });
}
