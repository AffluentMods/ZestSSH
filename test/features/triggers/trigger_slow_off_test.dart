import 'dart:io' show sleep;
import 'dart:ui' show Locale;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart' show TerminalTrigger;
import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart';
import 'package:zestssh/features/triggers/trigger_runtime.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';

/// A pattern whose match really takes too long (measured, by the clock every
/// match is measured by) is switched off for every rule that has it, and its
/// person is told once, by the rule's name, with the pattern.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  TerminalTrigger row(String id, String name, String pattern, {bool highlight = false}) => TerminalTrigger(
        id: id,
        name: name,
        pattern: pattern,
        caseSensitive: false,
        notify: true,
        highlight: highlight,
        playSound: false,
        enabled: true,
        sortOrder: 0,
        createdAt: DateTime(2026, 11, 26),
      );

  late ProviderContainer container;
  late TriggerRuntime runtime;

  setUp(() {
    L10nGlobal.update(en);
    TriggerSlowPatterns.debugReset();
    container = ProviderContainer();
    runtime = container.read(Provider((ref) {
      final runtime = TriggerRuntime.forTesting(ref);
      ref.onDispose(runtime.dispose);
      return runtime;
    }));
  });

  tearDown(() {
    container.dispose();
    TriggerSlowPatterns.debugReset();
  });

  List<(String, String?)> notices() => [for (final n in container.read(notificationCenterProvider).history) (n.title, n.body)];

  test('the alert stops matching, its person is told once, and every other rule goes on', () {
    runtime.debugSetRules([
      row('slow', 'From a teammate', r'slow\tline.*x'),
      row('same', 'The same pattern again', r'slow\tline.*x', highlight: true),
      row('fine', 'Errors', 'error'),
    ]);
    runtime.processOutput('s1', null, 'slow\tline x and an error\n');
    expect(runtime.statsFor('slow')?.count, 1);
    expect(runtime.statsFor('fine')?.count, 1);
    final before = notices().length;

    // One match of it that takes 0.6 s, as the binder of a terminal's
    // highlights would make it.
    final slow = runtime.highlightRulesFor(null).single;
    expect(slow.id, 'same');
    TriggerWorkBudget().run(slow, () => sleep(TriggerSlowPatterns.limit + const Duration(milliseconds: 100)));

    final told = notices().where((n) => n.$2 == en.trgSlowOffBody(r'slow\tline.*x')).toList();
    expect(told, [('The same pattern again', en.trgSlowOffBody(r'slow\tline.*x'))]);
    expect(notices(), hasLength(before + 1));

    // No rule with that pattern matches now: no count, no alert, no highlight.
    runtime.processOutput('s1', null, 'slow\tline x and an error\n');
    expect(runtime.statsFor('slow')?.count, 1);
    expect(runtime.statsFor('same')?.count, 1);
    expect(runtime.statsFor('fine')?.count, 2);
    expect(TriggerWorkBudget().allows(slow), isFalse);
    expect(notices().where((n) => n.$2 == en.trgSlowOffBody(r'slow\tline.*x')), hasLength(1), reason: 'said once');

    // Until its pattern changes: another pattern is another matter.
    runtime.debugSetRules([row('slow', 'From a teammate', r'slow\tline.*y')]);
    runtime.processOutput('s1', null, 'slow\tline y\n');
    expect(runtime.statsFor('slow')?.count, 2);
  });

  test('a rule with no name of its own is told by what it is, with its pattern, every character shown', () {
    final hidden = String.fromCharCode(0x202e);
    final pin = CompiledTrigger.tryCompile(
      id: 'pin-1',
      name: '',
      pattern: 'abc${hidden}def',
      caseSensitive: true,
      notify: false,
      highlight: true,
      highlightColor: null,
      playSound: false,
      connectionId: null,
    )!;
    TriggerWorkBudget().run(pin, () => sleep(TriggerSlowPatterns.limit + const Duration(milliseconds: 100)));
    final notice = notices().single;
    expect(notice.$1, en.trgSlowOffTitle);
    expect(notice.$2, isNot(contains(hidden)), reason: 'a character that hides is shown as what it is');
    expect(notice.$2, contains('abc'));
  });
}
