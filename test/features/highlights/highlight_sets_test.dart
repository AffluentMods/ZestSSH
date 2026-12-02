// Richer highlighting and named highlight sets (5.0): a highlight's look (a
// colour behind, a text colour, bold, underline, reverse) kept and read back,
// which set a session draws (host beats group beats the alerts' highlights for
// every host), and the terminal binder drawing a set's looks.

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/highlights/highlight_set_providers.dart';
import 'package:zestssh/features/highlights/highlight_sets.dart';
import 'package:zestssh/features/highlights/highlight_style.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart';
import 'package:zestssh/features/triggers/trigger_highlight_binder.dart';
import 'package:zestssh/features/triggers/trigger_runtime.dart';

TerminalTrigger _alert(String id, String pattern, {String? connectionId, String? style, int? colour}) => TerminalTrigger(
      id: id,
      name: id,
      pattern: pattern,
      caseSensitive: false,
      notify: false,
      highlight: true,
      highlightColor: colour,
      highlightStyle: style,
      playSound: false,
      connectionId: connectionId,
      enabled: true,
      sortOrder: 0,
      createdAt: DateTime(2026, 11, 24),
    );

HighlightSet _set(String id, List<HighlightRule> rules, Set<String> scopes, {DateTime? at}) =>
    HighlightSet(id: id, name: id, rules: rules, scopes: scopes, updatedAt: at ?? DateTime(2026, 11, 20));

const _error = HighlightRule(pattern: r'\berror\b', look: HighlightLook(foreground: 0xFFEF4444, bold: true));
const _prompt = HighlightRule(pattern: r'#$', look: HighlightLook(background: 0xFF3B82F6, reverse: true, underline: true));

void main() {
  group('A highlight look', () {
    test('a rule is kept and read back; one that draws nothing is none; a colour is kept opaque', () {
      expect(decodeHighlightRules(encodeHighlightRules([_error, _prompt])), [_error, _prompt]);
      expect(HighlightRule.fromJson({'pattern': 'x'}), isNull);
      expect(HighlightRule.fromJson({'pattern': '', 'bold': true}), isNull);
      expect(HighlightRule.fromJson({'pattern': 'x', 'fg': 0x00112233})!.look.foreground, 0xFF112233);
      expect(decodeHighlightRules('{"v":1,"rules":"junk"}'), isEmpty);
    });

    test("an alert's style: kept and read back, absent where never had, empty once taken away", () {
      const style = TriggerHighlightStyle(foreground: 0xFF10B981, underline: true, noBackground: true);
      expect(TriggerHighlightStyle.decode(style.encode()), style);
      expect(TriggerHighlightStyle.toKeep(TriggerHighlightStyle.plain, null), isNull);
      expect(TriggerHighlightStyle.toKeep(TriggerHighlightStyle.plain, style.encode()), '{"v":1}');
      expect(style.lookWith(0xFFE8600A), const HighlightLook(foreground: 0xFF10B981, underline: true));
      expect(const TriggerHighlightStyle(bold: true).lookWith(0xFFE8600A),
          const HighlightLook(background: 0xFFE8600A, bold: true));
    });

    test('an alert compiles with its look; one with no style keeps the colour alone, as before', () {
      final rules = compileTriggerRules([
        _alert('plain', 'warn', colour: 0xFFEAB308),
        _alert('styled', 'error', style: const TriggerHighlightStyle(bold: true, reverse: true).encode()),
      ]);
      expect(rules[0].look, isNull);
      expect(rules[0].drawnLook, const HighlightLook(background: 0xFFEAB308));
      expect(rules[1].drawnLook, const HighlightLook(background: kTriggerDefaultHighlightArgb, bold: true, reverse: true));
    });
  });

  group('Which set a session draws', () {
    final web = _set('web', [_error], {'group:g1'});
    final edge = _set('edge', [_prompt], {'host:h1'});

    test("the host's set beats its group's; a group's applies to its hosts; none, no set", () {
      expect(highlightSetFor([web, edge], connectionId: 'h1', groupId: 'g1')!.id, 'edge');
      expect(highlightSetFor([web, edge], connectionId: 'h2', groupId: 'g1')!.id, 'web');
      expect(highlightSetFor([web, edge], connectionId: 'h3', groupId: 'g9'), isNull);
      expect(highlightSetFor([web, edge], connectionId: null, groupId: null), isNull);
    });

    test('two sets on one host (two devices before they synced): the one changed last wins', () {
      final older = _set('a', [_error], {'host:h1'}, at: DateTime(2026, 11, 20));
      final newer = _set('b', [_prompt], {'host:h1'}, at: DateTime(2026, 11, 22));
      expect(highlightSetFor([older, newer], connectionId: 'h1')!.id, 'b');
      expect(highlightSetFor([newer, older], connectionId: 'h1')!.id, 'b');
    });

    test("a set takes the place of the alerts' highlights for every host; the host's own alerts stay", () {
      final alerts = compileTriggerRules([_alert('everywhere', 'warn'), _alert('this host', 'disk', connectionId: 'h1')]);
      final set = compileHighlightSet(edge);
      expect([for (final r in effectiveHighlightRules(triggerRules: alerts, setRules: null)) r.id], ['everywhere', 'this host']);
      expect([for (final r in effectiveHighlightRules(triggerRules: alerts, setRules: set)) r.id], ['set:edge:0', 'this host']);
    });

    test('a rule whose pattern is no regular expression, or one the app will not run, is left out', () {
      final set = _set('x', [
        const HighlightRule(pattern: '([unclosed', look: HighlightLook(bold: true)),
        const HighlightRule(pattern: '(a+)+b', look: HighlightLook(bold: true)),
        _error,
      ], const {});
      expect([for (final r in compileHighlightSet(set)) r.id], ['set:x:2']);
    });

    test('scopes are held to a host or a group', () {
      expect(decodeHighlightScopes('["host:h1","group:g1","tab:t","host:","host:a b",4]'), {'host:h1', 'group:g1'});
    });
  });

  group('The store', () {
    test('a host or a group carries one set: putting one there takes it off the other', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final store = HighlightSetStore(db);
      await store.save(_set('a', [_error], {'host:h1', 'group:g1'}));
      await store.save(_set('b', [_prompt], const {}));
      await store.putOn('host:h1', 'b');
      Future<Set<String>> scopesOf(String id) async => highlightSetOf((await db.highlightSetsDao.getById(id))!).scopes;
      expect(await scopesOf('a'), {'group:g1'});
      expect(await scopesOf('b'), {'host:h1'});
      await store.putOn('host:h1', null);
      expect(await scopesOf('b'), isEmpty);
      await store.delete('a');
      expect(await db.highlightSetsDao.getById('a'), isNull);
    });
  });

  testWidgets("the binder draws a set's looks on the host it is on, in place of the alerts' highlights", (tester) async {
    final terminal = Terminal();
    final controller = TerminalController();
    terminal.write('error: link down\r\nwarn: fan\r\nswitch-01#');
    final container = ProviderContainer(overrides: [
      triggerRuntimeProvider.overrideWith((ref) => TriggerRuntime.forTesting(ref)),
      hostHighlightSetRulesProvider.overrideWith((ref, id) => id == 'h1' ? compileHighlightSet(_set('edge', [_error, _prompt], {'host:h1'})) : null),
    ]);
    addTearDown(container.dispose);
    container.read(triggerRuntimeProvider).debugSetRules([_alert('everywhere', 'warn', colour: 0xFFEAB308)]);

    Future<void> show(String connectionId) async {
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: TriggerHighlightBinder(
            key: ValueKey(connectionId),
            terminal: terminal,
            controller: controller,
            connectionId: connectionId,
            child: TerminalView(terminal, controller: controller),
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 300));
    }

    await show('h1');
    final drawn = [for (final h in controller.highlights) (h.p1.y, h.style, h.color)];
    expect(drawn, hasLength(2), reason: "the set's two rules; the alert for every host is not drawn here");
    final error = drawn.firstWhere((d) => d.$1 == 0);
    expect(error.$2, const TerminalHighlightStyle(foreground: Color(0xFFEF4444), bold: true));
    expect(error.$3.a, 0, reason: 'no colour behind it');
    final prompt = drawn.firstWhere((d) => d.$1 == 2);
    expect(prompt.$2, const TerminalHighlightStyle(reverse: true, underline: true));
    expect(prompt.$3.a, greaterThan(0));

    // Another host, with no set: the alert's highlight, its colour alone, as before.
    await show('h2');
    final other = [for (final h in controller.highlights) (h.p1.y, h.style)];
    expect(other, [(1, null)]);
  });
}
