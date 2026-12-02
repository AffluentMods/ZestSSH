// Pinned highlights (5.0, as SecureCRT's ad hoc highlighting): what Find
// looked for stays marked in the session as new output comes, after Find
// closes, in a colour of its own per pin, until it is unpinned or the tab
// closes. Only the lines on screen are matched, a pattern that could hang the
// app is refused, and a pass over the screen has a share of time.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/utils/redactor.dart' show Redactor;
import 'package:zestssh/features/highlights/pinned_highlight_binder.dart';
import 'package:zestssh/features/highlights/pinned_highlights.dart';
import 'package:zestssh/features/highlights/pinned_highlights_ui.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/theme/app_colors.dart';
import 'package:zestssh/theme/terminal_themes.dart' as zest_themes;
import 'package:zestssh/ui/screens/terminal/widgets/terminal_search_bar.dart';
import 'package:zestssh/ui/screens/terminal/widgets/terminal_toolbar.dart';
import 'package:zestssh/utils/platform_utils.dart' show debugTouchLayout;

class _Sessions extends ActiveSessionsNotifier {
  _Sessions(super.ref);

  void set(Map<String, SessionState> s) => state = s;
}

SessionState _session() => SessionState(
      status: SessionStatus.connected,
      connectionId: 'c-1',
      connectionLabel: 'web-01',
      host: '10.50.0.11',
      port: 22,
      username: 'deploy',
    );

/// A pin's mark on the terminal: its row, its cells and its colour.
typedef _Mark = ({int row, int start, int end, Color color});

/// The pinned highlights' marks on [controller] (Find's own have colours of
/// the terminal's theme), top to bottom.
List<_Mark> _marks(TerminalController controller) {
  final fills = {for (final c in kPinnedHighlightPalette) pinnedHighlightFill(c)};
  final out = <_Mark>[
    for (final h in controller.highlights)
      if (fills.contains(h.color) && h.range != null)
        (
          row: h.range!.normalized.begin.y,
          start: h.range!.normalized.begin.x,
          end: h.range!.normalized.end.x,
          color: h.color,
        ),
  ]..sort((a, b) => a.row != b.row ? a.row - b.row : a.start - b.start);
  return out;
}

Color _fill(int i) => pinnedHighlightFill(kPinnedHighlightPalette[i]);

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    PinnedHighlightBinder.budgetForPass = PinnedHighlightBinder.defaultBudget;
  });

  /// A session's terminal as the app shows it: Find (while [findOpen]), the
  /// row of pins, and the view under the binder.
  Future<({ProviderContainer container, TerminalController controller, GlobalKey<TerminalViewState> view})> pump(
    WidgetTester tester,
    Terminal terminal, {
    ValueNotifier<bool>? findOpen,
    Size size = const Size(900, 500),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      activeSessionsProvider.overrideWith(_Sessions.new),
    ]);
    addTearDown(container.dispose);
    (container.read(activeSessionsProvider.notifier) as _Sessions).set({'s1': _session()});
    final controller = TerminalController();
    addTearDown(controller.dispose);
    // (The tree goes first, as a screen's does before its controller.)
    addTearDown(() => tester.pumpWidget(const SizedBox()));
    final view = GlobalKey<TerminalViewState>();
    final open = findOpen ?? ValueNotifier(false);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => ValueListenableBuilder<bool>(
              valueListenable: open,
              builder: (context, isOpen, _) => Column(children: [
                if (isOpen)
                  TerminalSearchBar(
                    terminal: terminal,
                    controller: controller,
                    theme: TerminalThemes.defaultTheme,
                    onClose: () => open.value = false,
                    onPin: (text, {required caseSensitive, required wholeWord}) =>
                        pinFromFind(context, ref, 's1', text, caseSensitive: caseSensitive, wholeWord: wholeWord),
                  ),
                const PinnedHighlightChips(sessionId: 's1'),
                Expanded(
                  child: PinnedHighlightBinder(
                    sessionId: 's1',
                    terminal: terminal,
                    controller: controller,
                    viewKey: view,
                    child: TerminalView(terminal, key: view, controller: controller),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    return (container: container, controller: controller, view: view);
  }

  /// Long enough for a pass to run.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 40));
    }
  }

  /// Taps what has [key], scrolled into view first (the list's sheet is
  /// short on a small screen).
  Future<void> tapOn(WidgetTester tester, Key key) async {
    await tester.ensureVisible(find.byKey(key));
    await tester.pump();
    await tester.tap(find.byKey(key));
    await tester.pump();
  }

  PinnedHighlightsNotifier pins(ProviderContainer c) => c.read(pinnedHighlightsProvider.notifier);

  /// The row of [terminal]'s buffer that holds [text], the last one.
  int rowOf(Terminal terminal, String text) {
    for (var i = terminal.buffer.lines.length - 1; i >= 0; i--) {
      if (terminal.buffer.lines[i].getText().contains(text)) return i;
    }
    fail('no row holds "$text"');
  }

  testWidgets('Pin as highlight in Find: the words stay marked after Find closes, on what was there and on output '
      'that comes after', (tester) async {
    final terminal = Terminal(maxLines: 1000);
    terminal.write('boot ok\r\nerror: disk full\r\n');
    final open = ValueNotifier(true);
    addTearDown(open.dispose);
    final t = await pump(tester, terminal, findOpen: open);

    final pin = find.byKey(const ValueKey('find-pin-highlight'));
    expect(pin, findsOneWidget, reason: 'Find has the button');
    expect(find.byTooltip(l10n.pinnedHighlightPin), findsOneWidget);
    expect(tester.widget<IconButton>(pin).onPressed, isNull, reason: 'nothing to pin yet');

    await tester.enterText(find.byType(TextField), 'error');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(pin);
    await settle(tester);
    expect(t.container.read(sessionPinnedHighlightsProvider('s1')).map((p) => p.text), ['error']);
    expect(find.byKey(const ValueKey('pinned-highlight-chips')), findsOneWidget, reason: 'a chip says so');

    // Find closes: its marks go, the pin's stay.
    await tester.tap(find.byTooltip(l10n.terminalSearchClose));
    await settle(tester);
    expect(find.byType(TerminalSearchBar), findsNothing);
    final first = rowOf(terminal, 'error: disk');
    expect(_marks(t.controller), [(row: first, start: 0, end: 5, color: _fill(0))]);

    // New output.
    terminal.write('retry\r\n  fatal error again\r\n');
    await settle(tester);
    final second = rowOf(terminal, 'fatal error');
    expect(_marks(t.controller), [
      (row: first, start: 0, end: 5, color: _fill(0)),
      (row: second, start: 8, end: 13, color: _fill(0)),
    ]);
  });

  testWidgets('in recording mode a chip shows no pinned text: it may be a host name or an address', (tester) async {
    Redactor.instance.enabled = true;
    addTearDown(() => Redactor.instance.enabled = false);
    final terminal = Terminal(maxLines: 1000);
    final t = await pump(tester, terminal);
    expect(pins(t.container).pin('s1', 'db-prod-7.example.com'), isNull);
    terminal.write('db-prod-7.example.com is up\r\n');
    await settle(tester);
    expect(find.byKey(const ValueKey('pinned-highlight-chips')), findsOneWidget);
    expect(find.text('db-prod-7.example.com'), findsNothing, reason: 'the chip names a host while the screen is recorded');
  });

  testWidgets('several pins, each in a colour of its own, and each with its chip', (tester) async {
    final terminal = Terminal(maxLines: 1000);
    final t = await pump(tester, terminal);
    expect(pins(t.container).pin('s1', 'error'), isNull);
    expect(pins(t.container).pin('s1', 'warn'), isNull);
    expect(pins(t.container).pin('s1', 'ok'), isNull);
    terminal.write('warn: ok then error\r\n');
    await settle(tester);
    final row = rowOf(terminal, 'warn: ok');
    expect(_marks(t.controller), [
      (row: row, start: 0, end: 4, color: _fill(1)),
      (row: row, start: 6, end: 8, color: _fill(2)),
      (row: row, start: 14, end: 19, color: _fill(0)),
    ]);
    expect(find.byKey(const ValueKey('pinned-highlight-chips')), findsOneWidget);
    for (final p in t.container.read(sessionPinnedHighlightsProvider('s1'))) {
      expect(find.byKey(ValueKey('pinned-highlight-chip-${p.id}')), findsOneWidget);
    }
    // Every colour is another, and none is Find's own or the red of an error.
    expect(kPinnedHighlightPalette.toSet(), hasLength(kPinnedHighlightPalette.length));
    expect(kPinnedHighlightPalette, everyElement(isIn(AppColors.labelPalette)));
    expect(kPinnedHighlightPalette, isNot(contains(AppColors.labelPalette[0])));
  });

  testWidgets('the colours read on a dark terminal and on a light one: the text keeps its contrast over every fill',
      (tester) async {
    const ids = [
      zest_themes.TerminalThemes.zestNight,
      zest_themes.TerminalThemes.defaultDark,
      zest_themes.TerminalThemes.amoled,
      zest_themes.TerminalThemes.light,
      zest_themes.TerminalThemes.oneLight,
      zest_themes.TerminalThemes.intellijLight,
    ];
    for (final id in ids) {
      final theme = zest_themes.TerminalThemes.builtIn[id]!;
      for (final c in kPinnedHighlightPalette) {
        final under = Color.alphaBlend(pinnedHighlightFill(c), theme.background);
        expect(AppColors.contrastRatio(theme.foreground, under), greaterThanOrEqualTo(3.0),
            reason: 'pin colour $c on $id');
      }
    }
  });

  testWidgets('unpin: the chip\'s x takes the pin and its marks away, and its colour is free again; a closed tab '
      'takes its pins', (tester) async {
    final terminal = Terminal(maxLines: 1000);
    final t = await pump(tester, terminal);
    pins(t.container).pin('s1', 'error');
    pins(t.container).pin('s1', 'warn');
    terminal.write('error and warn\r\n');
    await settle(tester);
    expect(_marks(t.controller), hasLength(2));

    final error = t.container.read(sessionPinnedHighlightsProvider('s1')).first;
    await tester.tap(find.byKey(ValueKey('pinned-highlight-unpin-${error.id}')));
    await settle(tester);
    expect(t.container.read(sessionPinnedHighlightsProvider('s1')).map((p) => p.text), ['warn']);
    final row = rowOf(terminal, 'error and warn');
    expect(_marks(t.controller), [(row: row, start: 10, end: 14, color: _fill(1))]);

    pins(t.container).pin('s1', 'and');
    await settle(tester);
    expect(_marks(t.controller), [
      (row: row, start: 6, end: 9, color: _fill(0)),
      (row: row, start: 10, end: 14, color: _fill(1)),
    ], reason: 'the first colour, free again');

    final warn = t.container.read(sessionPinnedHighlightsProvider('s1')).first;
    final and = t.container.read(sessionPinnedHighlightsProvider('s1')).last;
    await tester.tap(find.byKey(ValueKey('pinned-highlight-unpin-${warn.id}')));
    await tester.tap(find.byKey(ValueKey('pinned-highlight-unpin-${and.id}')));
    await settle(tester);
    expect(_marks(t.controller), isEmpty);
    expect(find.byKey(const ValueKey('pinned-highlight-chips')), findsNothing, reason: 'no row without pins');

    pins(t.container).pin('s1', 'error');
    expect(t.container.read(pinnedHighlightsProvider), contains('s1'));
    (t.container.read(activeSessionsProvider.notifier) as _Sessions).set({});
    expect(t.container.read(pinnedHighlightsProvider), isEmpty, reason: 'the tab closed');
  });

  testWidgets('a regular expression, case and whole word, and a wide character before a match', (tester) async {
    final terminal = Terminal(maxLines: 1000);
    final t = await pump(tester, terminal);
    expect(pins(t.container).pin('s1', r'\d{3}-\d{4}', regex: true), isNull);
    expect(pins(t.container).pin('s1', 'Error', caseSensitive: true), isNull);
    expect(pins(t.container).pin('s1', 'log', wholeWord: true), isNull);
    terminal.write('call 555-0199 now\r\n');
    terminal.write('Error error ERROR\r\n');
    terminal.write('blog log logs\r\n');
    terminal.write('日本 555-0100\r\n');
    await settle(tester);
    expect(_marks(t.controller), [
      (row: rowOf(terminal, 'call'), start: 5, end: 13, color: _fill(0)),
      (row: rowOf(terminal, 'Error error'), start: 0, end: 5, color: _fill(1)),
      (row: rowOf(terminal, 'blog'), start: 5, end: 8, color: _fill(2)),
      // Two wide characters: four cells and a space before it.
      (row: rowOf(terminal, '555-0100'), start: 5, end: 13, color: _fill(0)),
    ]);

    // Without case, every way of writing it.
    pins(t.container).clear('s1');
    pins(t.container).pin('s1', 'error');
    await settle(tester);
    final row = rowOf(terminal, 'Error error');
    expect(_marks(t.controller), [
      (row: row, start: 0, end: 5, color: _fill(0)),
      (row: row, start: 6, end: 11, color: _fill(0)),
      (row: row, start: 12, end: 17, color: _fill(0)),
    ]);

    // As plain text, the characters of a pattern are only characters.
    pins(t.container).clear('s1');
    pins(t.container).pin('s1', r'555-01..');
    await settle(tester);
    expect(_marks(t.controller), isEmpty);

    expect(pins(t.container).pin('s1', '(unclosed', regex: true), PinRefusal.invalid);
    expect(pins(t.container).pin('s1', ''), PinRefusal.empty);
    expect(pins(t.container).pin('s1', r'555-01..'), PinRefusal.duplicate);
  });

  testWidgets('a pattern that could hang the app is refused, in the list too, and its output passes', (tester) async {
    final terminal = Terminal(maxLines: 1000);
    final t = await pump(tester, terminal);
    expect(pins(t.container).pin('s1', r'(a+)+$', regex: true), PinRefusal.tooSlow);
    expect(pins(t.container).pin('s1', r'^(\w+\s?)*$', regex: true), PinRefusal.tooSlow);
    expect(t.container.read(sessionPinnedHighlightsProvider('s1')), isEmpty);

    final context = tester.element(find.byType(TerminalView));
    showPinnedHighlights(context, sessionId: 's1');
    await tester.pumpAndSettle();
    await tester.enterText(find.descendant(of: find.byKey(const ValueKey('pinned-highlight-field')), matching: find.byType(TextField)), r'(a+)+$');
    await tapOn(tester, const ValueKey('pinned-highlight-regex'));
    await tapOn(tester, const ValueKey('pinned-highlight-add'));
    expect(find.text(l10n.pinnedHighlightRefusedSlow), findsOneWidget);
    expect(t.container.read(sessionPinnedHighlightsProvider('s1')), isEmpty);
    await tester.tap(find.text(l10n.done));
    await tester.pumpAndSettle();

    // The output that pattern would have hung on, with an ordinary pin.
    pins(t.container).pin('s1', 'b');
    final watch = Stopwatch()..start();
    terminal.write('${'a' * 60}b\r\n');
    await settle(tester);
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    expect(_marks(t.controller), hasLength(1));
  });

  testWidgets('a slow pin gets a share of each pass: the rest of the screen is matched in the passes after',
      (tester) async {
    final terminal = Terminal(maxLines: 1000);
    for (var i = 0; i < 40; i++) {
      terminal.write('line $i needle\r\n');
    }
    final t = await pump(tester, terminal);
    // Every match takes 1 ms on this clock: a pin's share of a pass, 6 ms,
    // is used after a few lines.
    var now = 0;
    PinnedHighlightBinder.budgetForPass = () => TriggerWorkBudget(
          perRule: const Duration(milliseconds: 6),
          total: const Duration(milliseconds: 10),
          nowMicros: () => now += 1000,
        );
    final before = PinnedHighlightBinder.linesMatched;
    pins(t.container).pin('s1', 'needle');
    // A frame tells the binder of the pin, and its first pass runs next.
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump(const Duration(milliseconds: 1));
    final firstPass = PinnedHighlightBinder.linesMatched - before;
    // Seven lines take the pin's 6 ms; the empty line under them takes none.
    expect(firstPass, inInclusiveRange(1, 8), reason: 'the pass stops at its share');
    final shown = t.view.currentState!.visibleLineRange!;
    final withNeedle = [
      for (var r = shown.first; r <= shown.last; r++)
        if (terminal.buffer.lines[r].getText().contains('needle')) r,
    ];
    expect(withNeedle.length, greaterThan(firstPass));
    for (var i = 0; i < 40 && _marks(t.controller).length < withNeedle.length; i++) {
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(_marks(t.controller).map((m) => m.row), withNeedle, reason: 'all of them, a few at a time');
  });

  testWidgets('a pin whose pattern was switched off for taking too long is passed over: the other pins still mark '
      'their lines, and no pass waits for it', (tester) async {
    TriggerSlowPatterns.debugReset();
    addTearDown(TriggerSlowPatterns.debugReset);
    final terminal = Terminal(maxLines: 1000);
    final t = await pump(tester, terminal);
    pins(t.container).pin('s1', 'needle');
    pins(t.container).pin('s1', 'other');
    await settle(tester);
    final off = t.container.read(sessionPinnedHighlightsProvider('s1')).first;
    var now = 0;
    TriggerWorkBudget(nowMicros: () => now).run(off.matcher, () => now += TriggerSlowPatterns.limit.inMicroseconds + 1);
    expect(TriggerSlowPatterns.isOff(off.matcher), isTrue);

    terminal.write('needle and other here\r\n');
    await settle(tester);
    expect(_marks(t.controller).map((m) => m.color), [_fill(1)], reason: 'only the pin still on');
    final matched = PinnedHighlightBinder.linesMatched;
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(PinnedHighlightBinder.linesMatched, matched, reason: 'nothing changed, nothing matched again');
  });

  testWidgets('100,000 lines: a pass matches only the lines on screen, at the end and wherever the view is scrolled; '
      'new output is matched as it shows', (tester) async {
    final terminal = Terminal(maxLines: 100100);
    final text = StringBuffer();
    for (var i = 0; i < 100000; i++) {
      text.write(i % 1000 == 7 ? 'line $i needle\r\n' : 'line $i\r\n');
    }
    terminal.write(text.toString());
    final t = await pump(tester, terminal);
    final view = t.view.currentState!;
    final shown = view.visibleLineRange!;
    final onScreen = shown.last - shown.first + 1;
    expect(onScreen, lessThan(60));

    // Without pins, nothing at all.
    var before = PinnedHighlightBinder.linesMatched;
    terminal.write('more\r\n');
    await settle(tester);
    expect(PinnedHighlightBinder.linesMatched, before);

    before = PinnedHighlightBinder.linesMatched;
    final watch = Stopwatch()..start();
    pins(t.container).pin('s1', 'needle');
    await settle(tester);
    watch.stop();
    expect(PinnedHighlightBinder.linesMatched - before, lessThanOrEqualTo(onScreen),
        reason: 'the screen, not the 100,000 lines behind it');
    expect(watch.elapsed, lessThan(const Duration(milliseconds: 500)));

    // Scrolled far back: those lines, once.
    before = PinnedHighlightBinder.linesMatched;
    final far = rowOf(terminal, 'line 50007 needle');
    view.scrollToLine(far);
    await settle(tester);
    expect(PinnedHighlightBinder.linesMatched - before, lessThanOrEqualTo(onScreen + 1));
    expect(_marks(t.controller).map((m) => m.row), contains(far));
    before = PinnedHighlightBinder.linesMatched;
    await settle(tester);
    expect(PinnedHighlightBinder.linesMatched, before, reason: 'nothing changed, nothing matched again');

    // Back at the end, output comes: what shows is matched.
    view.scrollToLine(terminal.buffer.lines.length - 1);
    await settle(tester);
    before = PinnedHighlightBinder.linesMatched;
    for (var chunk = 0; chunk < 20; chunk++) {
      final out = StringBuffer();
      for (var i = 0; i < 100; i++) {
        out.write(i == 50 ? 'new $chunk needle\r\n' : 'new $chunk $i\r\n');
      }
      terminal.write(out.toString());
      await tester.pump(const Duration(milliseconds: 40));
    }
    terminal.write('last needle\r\n');
    await settle(tester);
    expect(PinnedHighlightBinder.linesMatched - before, lessThanOrEqualTo(25 * (onScreen + 1)),
        reason: 'a screen a pass, not the 2,000 lines that went by');
    expect(_marks(t.controller).map((m) => m.row), contains(rowOf(terminal, 'last needle')));
  });

  group('On a phone', () {
    testWidgets('the terminal\'s menu opens Highlights, a sheet that lists the pins, adds one and removes one',
        (tester) async {
      debugTouchLayout = true;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugTouchLayout = null);
      final terminal = Terminal(maxLines: 1000);
      terminal.write('error: disk full\r\n');
      final t = await pump(tester, terminal, size: const Size(400, 800));
      try {
        await tester.pumpWidget(UncontrolledProviderScope(
          container: t.container,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: Scaffold(
              body: Builder(
                builder: (context) => Column(children: [
                  TerminalToolbar(
                    sessionId: 's1',
                    status: SessionStatus.connected,
                    onDisconnect: () {},
                    onBack: () {},
                    onSearch: () {},
                    onHighlights: () => showPinnedHighlights(context, sessionId: 's1'),
                  ),
                  const PinnedHighlightChips(sessionId: 's1'),
                ]),
              ),
            ),
          ),
        ));
        await tester.tap(find.byIcon(LucideIcons.moreVertical));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('toolbar-highlights')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('zest-sheet')), findsOneWidget, reason: 'a sheet on a phone');
        expect(find.text(l10n.pinnedHighlightsTitle), findsOneWidget);
        expect(find.text(l10n.pinnedHighlightsEmpty), findsOneWidget);

        final field = find.descendant(
            of: find.byKey(const ValueKey('pinned-highlight-field')), matching: find.byType(TextField));
        await tester.enterText(field, r'disk|full');
        await tapOn(tester, const ValueKey('pinned-highlight-regex'));
        await tapOn(tester, const ValueKey('pinned-highlight-add'));
        final added = t.container.read(sessionPinnedHighlightsProvider('s1'));
        expect(added.map((p) => (p.text, p.regex)), [(r'disk|full', true)]);
        expect(find.byKey(ValueKey('pinned-highlight-row-${added.single.id}')), findsOneWidget);
        expect(find.text(l10n.pinnedHighlightsEmpty), findsNothing);

        await tester.enterText(field, 'error');
        await tapOn(tester, const ValueKey('pinned-highlight-case'));
        await tapOn(tester, const ValueKey('pinned-highlight-add'));
        final two = t.container.read(sessionPinnedHighlightsProvider('s1'));
        expect(two.map((p) => (p.text, p.caseSensitive, p.colorIndex)), [(r'disk|full', false, 0), ('error', true, 1)]);

        await tapOn(tester, ValueKey('pinned-highlight-remove-${added.single.id}'));
        expect(t.container.read(sessionPinnedHighlightsProvider('s1')).map((p) => p.text), ['error']);
        expect(find.byKey(ValueKey('pinned-highlight-row-${added.single.id}')), findsNothing);

        // As many as there are colours.
        for (final w in ['a', 'b', 'c', 'd', 'e']) {
          pins(t.container).pin('s1', w);
        }
        await tester.pump();
        await tester.enterText(field, 'one more');
        await tapOn(tester, const ValueKey('pinned-highlight-add'));
        expect(find.text(l10n.pinnedHighlightRefusedFull), findsOneWidget);
        expect(t.container.read(sessionPinnedHighlightsProvider('s1')), hasLength(kMaxPinnedHighlights));

        await tester.tap(find.text(l10n.done));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('zest-sheet')), findsNothing);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });
}
