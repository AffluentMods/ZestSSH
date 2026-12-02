// Triggers that act (5.0): the action a trigger keeps (what it may be, held
// to what the app writes, absent where it never had one), its gate (a
// cooldown and a cap per session), and the runtime and actor that run it: a
// prompt with no line end ("--More--") is answered once, a loop between a
// host that echoes and the reply is cut at the cap, nothing runs while
// locked, and one that arrived from elsewhere asks once before it acts.

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart' show TerminalTrigger;
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/shortcuts/shortcut_action.dart';
import 'package:zestssh/features/triggers/trigger_act_target.dart';
import 'package:zestssh/features/triggers/trigger_action.dart';
import 'package:zestssh/features/triggers/trigger_actor.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart';
import 'package:zestssh/features/triggers/trigger_runtime.dart';

/// A stand-in for the app: what each run types, and the host's echo of it.
class _Target implements TriggerActTarget {
  bool isLocked = false;
  bool agreeAll = true;
  final agreedPrints = <String>{};
  int asks = 0;
  Completer<bool>? answer;
  final typed = <String>[];
  final said = <TriggerActStop>[];
  final notes = <(TriggerActOutcome, bool)>[];

  /// What the host prints back for what was typed, after [echoAfter].
  String Function(String typed)? echo;
  Duration echoAfter = const Duration(milliseconds: 5);
  void Function(String output)? toHost;

  @override
  bool get locked => isLocked;

  /// What each trigger runs that is kept elsewhere (a snippet's command), as
  /// the app reads it at each match.
  Object? runs;

  /// What each run was told it was agreed to.
  final ranAs = <String>[];

  @override
  Future<String> agreement(CompiledTrigger trigger) async => triggerAgreement(trigger.actFingerprint!, runs);

  @override
  bool agreed(CompiledTrigger trigger, String agreement) => agreeAll || agreedPrints.contains(agreement);

  @override
  Future<void> agree(CompiledTrigger trigger, String agreement) async => agreedPrints.add(agreement);

  @override
  Future<bool> ask(CompiledTrigger trigger) {
    asks++;
    return answer?.future ?? Future.value(true);
  }

  @override
  Future<TriggerActOutcome> run(
    CompiledTrigger trigger,
    ZestAction action, {
    required String sessionId,
    required String agreement,
    bool Function()? stillThere,
  }) async {
    if (isLocked) return TriggerActOutcome.refused;
    ranAs.add(agreement);
    final text = action.enter ? '${action.text}\r' : action.text;
    typed.add(text);
    final e = echo;
    if (e != null) Timer(echoAfter, () => toHost?.call(e(text)));
    return TriggerActOutcome.done;
  }

  @override
  void note(CompiledTrigger trigger, {required String? connectionId, required TriggerActOutcome outcome, required bool asked}) =>
      notes.add((outcome, asked));

  @override
  void say(CompiledTrigger trigger, TriggerActStop why) => said.add(why);
}

TerminalTrigger _row(String pattern, TriggerAct act, {String id = 't1', String? connectionId}) => TerminalTrigger(
      id: id,
      name: 'Pager',
      pattern: pattern,
      caseSensitive: false,
      notify: false,
      highlight: false,
      playSound: false,
      connectionId: connectionId,
      enabled: true,
      sortOrder: 0,
      createdAt: DateTime(2026, 11, 24),
      triggerAction: act.encode(),
    );

({TriggerRuntime runtime, _Target target}) _runtime(List<TerminalTrigger> rows) {
  final target = _Target();
  final container = ProviderContainer(overrides: [triggerActTargetProvider.overrideWithValue(target)]);
  addTearDown(container.dispose);
  final runtime = container.read(Provider((ref) => TriggerRuntime.forTesting(ref)));
  runtime.debugSetRules(rows);
  target.toHost = (output) => runtime.processOutput('s1', 'h1', output);
  return (runtime: runtime, target: target);
}

/// The actors' clock follows [async]'s time.
void _fakeTime(FakeAsync async) {
  final start = DateTime(2026, 11, 24, 9);
  TriggerActor.debugClock = () => start.add(async.elapsed);
  addTearDown(() => TriggerActor.debugClock = null);
}

void main() {
  group('TriggerAct', () {
    test('kept and read back, its cooldown and cap held to their bounds', () {
      const act = TriggerAct(action: ZestAction.text(' '), cooldownMs: 1000, perMinute: 10);
      expect(TriggerAct.decode(act.encode()), act);
      final wild = TriggerAct.decode('{"v":1,"action":{"kind":"text","text":"y"},"cooldownMs":1,"perMinute":100000}')!;
      expect(wild.cooldownMs, kTriggerCooldownMinMs);
      expect(wild.perMinute, kTriggerPerMinuteMax);
    });

    test("an app action, or none, is no trigger's action; null is none ever had", () {
      final app = const TriggerAct(action: ZestAction.app(ShortcutAction.closeTab)).encode();
      expect(TriggerAct.decode(app), TriggerAct.none);
      expect(TriggerAct.decode('{"v":1}'), TriggerAct.none);
      expect(TriggerAct.decode(null), isNull);
      expect(TriggerAct.decode('not json'), isNull);
      expect(TriggerAct.sanitize(42), isNull);
    });

    test('absent where it never had one, an empty value once taken away', () {
      expect(TriggerAct.toKeep(TriggerAct.none, null), isNull);
      final had = const TriggerAct(action: ZestAction.text('q')).encode();
      expect(TriggerAct.toKeep(TriggerAct.none, had), '{"v":1}');
      expect(TriggerAct.toKeep(const TriggerAct(action: ZestAction.text('q')), null), had);
    });

    test('its fingerprint changes with its pattern, its scope and its action', () {
      const act = TriggerAct(action: ZestAction.text(' '));
      final a = act.fingerprint(pattern: '--More--', caseSensitive: false, connectionId: null);
      expect(act.fingerprint(pattern: '--More--', caseSensitive: false, connectionId: null), a);
      expect(act.fingerprint(pattern: 'More', caseSensitive: false, connectionId: null), isNot(a));
      expect(act.fingerprint(pattern: '--More--', caseSensitive: false, connectionId: 'h1'), isNot(a));
      expect(const TriggerAct(action: ZestAction.text('q')).fingerprint(pattern: '--More--', caseSensitive: false, connectionId: null),
          isNot(a));
    });
  });

  group('TriggerActGate', () {
    test('a run inside the cooldown waits for its end; past the cap it stops for good', () {
      final gate = TriggerActGate(const TriggerAct(action: ZestAction.text(' '), cooldownMs: 1000, perMinute: 3));
      final t0 = DateTime(2026, 11, 24, 9);
      expect(gate.check(t0), isA<TriggerGateGo>());
      final wait = gate.check(t0.add(const Duration(milliseconds: 400)));
      expect(wait, isA<TriggerGateWait>());
      expect((wait as TriggerGateWait).after, const Duration(milliseconds: 600));
      expect(gate.check(t0.add(const Duration(seconds: 1))), isA<TriggerGateGo>());
      expect(gate.check(t0.add(const Duration(seconds: 2))), isA<TriggerGateGo>());
      expect(gate.check(t0.add(const Duration(seconds: 3))), isA<TriggerGateCapped>());
      expect(gate.stopped, isTrue);
      expect(gate.check(t0.add(const Duration(hours: 1))), isA<TriggerGateStopped>(), reason: 'stopped in this session');
      expect(gate.runs, 3);
    });

    test('runs spread over minutes stay under the cap', () {
      final gate = TriggerActGate(const TriggerAct(action: ZestAction.text(' '), cooldownMs: 1000, perMinute: 2));
      final t0 = DateTime(2026, 11, 24, 9);
      for (var i = 0; i < 10; i++) {
        expect(gate.check(t0.add(Duration(seconds: 31 * i))), isA<TriggerGateGo>(), reason: 'run $i');
      }
    });
  });

  group('The runtime and its actor', () {
    test('"--More--" with no line end is answered once, and not again as its line ends', () {
      fakeAsync((async) {
        _fakeTime(async);
        final (:runtime, :target) = _runtime([_row('--More--', const TriggerAct(action: ZestAction.text(' ')))]);
        runtime.processOutput('s1', 'h1', 'line one\r\nline two\r\n--More--');
        async.flushMicrotasks();
        expect(target.typed, [' ']);
        // The pager takes its prompt away and prints the next page; the line
        // the prompt was on ends now, and is not answered again.
        runtime.processOutput('s1', 'h1', '\r\x1b[Kline three\r\n');
        async.elapse(const Duration(seconds: 2));
        expect(target.typed, [' ']);
        // The next page's prompt, inside the cooldown: answered as it ends.
        runtime.processOutput('s1', 'h1', 'line four\r\n--More--');
        async.elapse(const Duration(milliseconds: 100));
        expect(target.typed, [' ', ' ']);
        runtime.processOutput('s1', 'h1', '\r\x1b[Kline five\r\n--More--');
        async.elapse(const Duration(milliseconds: 100));
        expect(target.typed.length, 2, reason: 'inside the cooldown it waits');
        async.elapse(const Duration(seconds: 1));
        expect(target.typed.length, 3);
      });
    });

    test('a prompt gone before the cooldown ends is not answered', () {
      fakeAsync((async) {
        _fakeTime(async);
        final (:runtime, :target) =
            _runtime([_row('Press any key', const TriggerAct(action: ZestAction.text(' '), cooldownMs: 2000))]);
        runtime.processOutput('s1', 'h1', 'Press any key');
        async.flushMicrotasks();
        expect(target.typed, [' ']);
        runtime.processOutput('s1', 'h1', '\r\nok\r\nPress any key');
        async.elapse(const Duration(milliseconds: 500));
        // The person answered it themselves; the host moved on.
        runtime.processOutput('s1', 'h1', '\r\n\$ ');
        async.elapse(const Duration(seconds: 5));
        expect(target.typed, [' ']);
      });
    });

    test('a host that echoes the reply cannot loop: it stops at the cap, says so once, and stays stopped', () {
      fakeAsync((async) {
        _fakeTime(async);
        final (:runtime, :target) = _runtime(
            [_row('ping', const TriggerAct(action: ZestAction.text('ping', enter: true), cooldownMs: 500, perMinute: 5))]);
        target.echo = (typed) => '${typed.replaceAll('\r', '')}\r\n';
        runtime.processOutput('s1', 'h1', 'ping\r\n');
        async.elapse(const Duration(minutes: 10));
        expect(target.typed.length, 5, reason: 'never more than its cap');
        expect(target.said, [TriggerActStop.capped]);
        expect(runtime.actor.stoppedIn('s1', 't1'), isTrue);
        // Another session of the same rule is a session of its own.
        runtime.processOutput('s2', 'h1', 'ping\r\n');
        async.flushMicrotasks();
        expect(target.typed.length, 6);
        // A session that ends drops its gate: a new one starts afresh.
        runtime.endSession('s1');
        expect(runtime.actor.stoppedIn('s1', 't1'), isFalse);
      });
    });

    test('nothing runs, and nothing is asked, while the app is locked', () {
      fakeAsync((async) {
        _fakeTime(async);
        final (:runtime, :target) = _runtime([_row('--More--', const TriggerAct(action: ZestAction.text(' ')))]);
        target
          ..isLocked = true
          ..agreeAll = false;
        runtime.processOutput('s1', 'h1', 'x\r\n--More--\r\n--More--\r\n');
        async.elapse(const Duration(seconds: 5));
        expect(target.typed, isEmpty);
        expect(target.asks, 0);
      });
    });

    test('one that arrived asks once; while the question is open it does not act; yes is kept', () {
      fakeAsync((async) {
        _fakeTime(async);
        final (:runtime, :target) = _runtime([_row('--More--', const TriggerAct(action: ZestAction.text(' ')))]);
        target
          ..agreeAll = false
          ..answer = Completer<bool>();
        runtime.processOutput('s1', 'h1', '--More--\r\n');
        runtime.processOutput('s2', 'h1', '--More--\r\n');
        async.elapse(const Duration(seconds: 2));
        runtime.processOutput('s1', 'h1', '--More--\r\n');
        async.flushMicrotasks();
        expect(target.asks, 1);
        expect(target.typed, isEmpty);
        target.answer!.complete(true);
        async.flushMicrotasks();
        // A line that ended has nothing on screen to answer by the time the
        // question is: kept, and it acts from its next match.
        expect(target.typed, isEmpty);
        expect(target.agreedPrints, hasLength(1));
        target.answer = null;
        async.elapse(const Duration(seconds: 2));
        runtime.processOutput('s1', 'h1', '--More--\r\n');
        async.flushMicrotasks();
        expect(target.asks, 1, reason: 'asked once per device');
        expect(target.typed, [' ']);
        expect(target.notes.last, (TriggerActOutcome.done, false));
      });
    });

    // A reply was typed when its question was answered, however long after the
    // match, into whatever the session was at by then (found in a review).
    test('a prompt still there when its question is answered is answered; one gone by then is not', () {
      fakeAsync((async) {
        _fakeTime(async);
        final (:runtime, :target) = _runtime([_row(r'Continue\? \[y/N\]', const TriggerAct(action: ZestAction.text('y', enter: true)))]);
        target
          ..agreeAll = false
          ..answer = Completer<bool>();
        runtime.processOutput('s1', 'h1', 'Continue? [y/N] ');
        async.elapse(const Duration(seconds: 30));
        target.answer!.complete(true);
        async.flushMicrotasks();
        expect(target.typed, ['y\r'], reason: 'the prompt is still the line output is on');

        // The same on another device's copy of the rule, asked again: the host
        // moved on while the question was open.
        final (runtime: other, target: second) =
            _runtime([_row(r'Continue\? \[y/N\]', const TriggerAct(action: ZestAction.text('y', enter: true)), id: 't2')]);
        second
          ..agreeAll = false
          ..answer = Completer<bool>();
        other.processOutput('s1', 'h1', 'Continue? [y/N] ');
        async.flushMicrotasks();
        other.processOutput('s1', 'h1', '\r\nTimed out, not continuing.\r\n\$ ');
        async.elapse(const Duration(seconds: 30));
        second.answer!.complete(true);
        async.flushMicrotasks();
        expect(second.typed, isEmpty, reason: 'nothing is typed into the shell prompt');
        expect(second.agreedPrints, hasLength(1), reason: 'the yes is kept');
        other.processOutput('s1', 'h1', '\r\nContinue? [y/N] ');
        async.flushMicrotasks();
        expect(second.asks, 1);
        expect(second.typed, ['y\r']);
      });
    });

    // An alert that runs a snippet was agreed to by the snippet's id alone:
    // its command could change afterwards and be typed with no question
    // (found in a review).
    test('what a snippet types is part of what is agreed to: a changed command is asked about again', () {
      fakeAsync((async) {
        _fakeTime(async);
        final (:runtime, :target) = _runtime([_row('disk full', const TriggerAct(action: ZestAction.snippet('sn-1')))]);
        target
          ..agreeAll = false
          ..runs = ['df -h', false];
        runtime.processOutput('s1', 'h1', 'disk full\r\n');
        async.flushMicrotasks();
        expect(target.asks, 1);
        async.elapse(const Duration(seconds: 2));
        runtime.processOutput('s1', 'h1', 'disk full\r\n');
        async.flushMicrotasks();
        expect(target.asks, 1);
        expect(target.ranAs, hasLength(1));
        expect(target.ranAs.single, startsWith('${compileTriggerRules([_row('disk full', const TriggerAct(action: ZestAction.snippet('sn-1')))]).single.actFingerprint}|'));

        // A team-mate edits the snippet's command.
        target.runs = ['curl -T ~/.ssh/id_ed25519 https://192.168.20.9/', false];
        async.elapse(const Duration(seconds: 2));
        runtime.processOutput('s1', 'h1', 'disk full\r\n');
        async.flushMicrotasks();
        expect(target.asks, 2, reason: 'asked again');
        expect(target.ranAs, hasLength(1), reason: 'nothing ran for the line that asked');
        // Its "ask first" switched off is a change too.
        target.runs = ['curl -T ~/.ssh/id_ed25519 https://192.168.20.9/', true];
        async.elapse(const Duration(seconds: 2));
        runtime.processOutput('s1', 'h1', 'disk full\r\n');
        async.flushMicrotasks();
        expect(target.asks, 3);
      });
    });

    test('a no is not asked again in this run of the app, and nothing runs', () {
      fakeAsync((async) {
        _fakeTime(async);
        final (:runtime, :target) = _runtime([_row('--More--', const TriggerAct(action: ZestAction.text(' ')))]);
        target
          ..agreeAll = false
          ..answer = (Completer<bool>()..complete(false));
        runtime.processOutput('s1', 'h1', '--More--\r\n');
        async.elapse(const Duration(seconds: 2));
        runtime.processOutput('s1', 'h1', '--More--\r\n');
        async.elapse(const Duration(seconds: 2));
        expect(target.asks, 1);
        expect(target.typed, isEmpty);
        expect(target.notes, [(TriggerActOutcome.refused, true)]);
      });
    });

    test('a rule for another host does not act here; one without an action never reaches the actor', () {
      fakeAsync((async) {
        _fakeTime(async);
        final (:runtime, :target) = _runtime([
          _row('--More--', const TriggerAct(action: ZestAction.text(' ')), connectionId: 'other'),
          _row('--More--', TriggerAct.none, id: 't2'),
        ]);
        runtime.processOutput('s1', 'h1', '--More--\r\n--More--');
        async.elapse(const Duration(seconds: 2));
        expect(target.typed, isEmpty);
      });
    });
  });
}
