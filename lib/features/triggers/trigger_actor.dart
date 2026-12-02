import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/triggers/trigger_action.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart';
import 'package:zestssh/utils/error_kind.dart' show errorKind;
import 'package:zestssh/utils/logger.dart';

/// How a trigger's action ended, for the activity log and the tests.
enum TriggerActOutcome {
  /// It ran (a text typed, a snippet typed, a script or a workflow started).
  done,

  /// It did not run, and was not meant to: not allowed on this device, the
  /// risky command check said no, the app was locked.
  refused,

  /// It could not run: the session is gone, what it names is gone.
  failed,
}

/// Why a trigger's action did not run, for what the person is told.
enum TriggerActStop {
  /// It went past its cap in this session ([TriggerAct.perMinute]).
  capped,

  /// What it names (a snippet, a script, a workflow) is gone.
  gone,

  /// A snippet that asks for values: a trigger has nobody to answer.
  needsValues,

  /// The session cannot be typed into now.
  notConnected,

  /// What it runs (a script, a workflow) needs Squeezed, and this account has none.
  needsSqueezed,
}

/// What a trigger's action is done through: the app (trigger_act_target.dart),
/// or a test's stand-in.
abstract class TriggerActTarget {
  /// Whether the app is locked now: nothing runs.
  bool get locked;

  /// What agreeing to [trigger]'s action agrees to now ([triggerAgreement]):
  /// the trigger, and what it runs that is kept elsewhere (a snippet's
  /// command, a workflow's steps), read now.
  Future<String> agreement(CompiledTrigger trigger);

  /// Whether this device agreed to [agreement], [trigger]'s action as it
  /// stands now.
  bool agreed(CompiledTrigger trigger, String agreement);

  /// Notes that this device agreed to [agreement].
  Future<void> agree(CompiledTrigger trigger, String agreement);

  /// Asks the person whether [trigger], which arrived from somewhere else,
  /// may act on this device. False where nobody can be asked.
  Future<bool> ask(CompiledTrigger trigger);

  /// Runs [action] for [trigger] in the session [sessionId]: each kind
  /// through its own checks (a text through the risky command check, a
  /// snippet as a snippet runs, a script and a workflow through their own
  /// questions). Never while locked, never where what it runs is no longer
  /// what was agreed to ([agreement]), and a reply that waited on a question
  /// only where [stillThere] (what it answers is still on screen) says so.
  Future<TriggerActOutcome> run(
    CompiledTrigger trigger,
    ZestAction action, {
    required String sessionId,
    required String agreement,
    bool Function()? stillThere,
  });

  /// Notes a run in the activity log: the trigger by its name, the host, how
  /// it ended; never what it typed.
  void note(CompiledTrigger trigger, {required String? connectionId, required TriggerActOutcome outcome, required bool asked});

  /// Tells the person why [trigger] stopped acting, or did not.
  void say(CompiledTrigger trigger, TriggerActStop why);
}

/// Runs the actions of triggers that matched, under their guards
/// (trigger_action.dart): each trigger's cooldown and cap per session, one
/// run at a time per trigger and session, never while locked, and the
/// question once per device for one that arrived from somewhere else.
class TriggerActor {
  TriggerActor(this.target, {DateTime Function()? clock}) : _clock = clock ?? (() => (debugClock ?? DateTime.now)());

  /// The time a test's actors go by (fake time), in place of the clock.
  @visibleForTesting
  static DateTime Function()? debugClock;

  final TriggerActTarget target;
  final DateTime Function() _clock;

  /// Each trigger's gate in each session, with the action it guards (a
  /// changed action is a new gate).
  final Map<String, ({String fingerprint, TriggerActGate gate})> _gates = {};

  /// A run waiting for its cooldown to end, per trigger and session.
  final Map<String, Timer> _waiting = {};

  /// Runs going now (a question open, a script starting), per trigger and
  /// session: a match meanwhile is let go.
  final Set<String> _busy = {};

  /// Questions open now, by what they ask about.
  final Set<String> _asking = {};

  /// What the person said no to on this device in this run of the app: not
  /// asked again until it changes, or the app starts again.
  final Set<String> _declined = {};

  /// When each trigger's runs in each session were last noted in the activity
  /// log: once a minute at most, so a pager answered a hundred times is not a
  /// hundred entries.
  final Map<String, DateTime> _noted = {};

  static String _key(String sessionId, String triggerId) => '$sessionId\u0000$triggerId';

  /// How many times [trigger] ran in the session [sessionId].
  @visibleForTesting
  int runsOf(String sessionId, String triggerId) => _gates[_key(sessionId, triggerId)]?.gate.runs ?? 0;

  /// Whether [trigger] stopped acting in the session [sessionId].
  bool stoppedIn(String sessionId, String triggerId) => _gates[_key(sessionId, triggerId)]?.gate.stopped ?? false;

  /// [trigger] matched in the session [sessionId] of the host [connectionId]:
  /// its action runs where its guards let it. Where it is inside its
  /// cooldown it runs once the cooldown ends, if [stillThere] (what it
  /// matched is still on screen) says so then.
  void matched(
    CompiledTrigger trigger, {
    required String sessionId,
    required String? connectionId,
    bool Function()? stillThere,
  }) {
    final act = trigger.act;
    final action = act?.action;
    final fingerprint = trigger.actFingerprint;
    if (act == null || action == null || fingerprint == null) return;
    if (!kTriggerActionKinds.contains(action.kind)) return;
    final key = _key(sessionId, trigger.id);
    if (_busy.contains(key) || _waiting.containsKey(key)) return;
    if (target.locked) return;
    var entry = _gates[key];
    if (entry == null || entry.fingerprint != fingerprint) {
      entry = (fingerprint: fingerprint, gate: TriggerActGate(act));
      _gates[key] = entry;
    }
    switch (entry.gate.check(_clock())) {
      case TriggerGateGo():
        unawaited(_run(trigger, action, key, sessionId: sessionId, connectionId: connectionId, stillThere: stillThere));
      case TriggerGateWait(:final after):
        _waiting[key] = Timer(after, () {
          _waiting.remove(key);
          if (stillThere != null && !stillThere()) return;
          matched(trigger, sessionId: sessionId, connectionId: connectionId, stillThere: stillThere);
        });
      case TriggerGateCapped():
        AppLogger.warning('A trigger went past its cap in a session and stopped acting there');
        target.say(trigger, TriggerActStop.capped);
        target.note(trigger, connectionId: connectionId, outcome: TriggerActOutcome.refused, asked: false);
      case TriggerGateStopped():
        return;
    }
  }

  Future<void> _run(
    CompiledTrigger trigger,
    ZestAction action,
    String key, {
    required String sessionId,
    required String? connectionId,
    bool Function()? stillThere,
  }) async {
    _busy.add(key);
    var asked = false;
    try {
      // The trigger, with what it runs as it is now: a snippet changed since
      // it was agreed to is asked about again.
      final agreement = await target.agreement(trigger);
      if (!target.agreed(trigger, agreement)) {
        // Asked once, whichever session matched first.
        if (_declined.contains(agreement) || !_asking.add(agreement)) return;
        final bool yes;
        try {
          yes = await target.ask(trigger);
        } finally {
          _asking.remove(agreement);
        }
        asked = true;
        if (!yes) {
          _declined.add(agreement);
          target.note(trigger, connectionId: connectionId, outcome: TriggerActOutcome.refused, asked: true);
          return;
        }
        await target.agree(trigger, agreement);
        // What types answers what was on screen as it matched, and the
        // question may have been open for a while: it types now only where
        // the prompt it matched is still there. A line that ended has
        // nothing to look at again: it acts from its next match.
        if (trigger.act!.types && (stillThere == null || !stillThere())) return;
      }
      if (target.locked) return;
      final outcome = await target.run(trigger, action, sessionId: sessionId, agreement: agreement, stillThere: stillThere);
      final now = _clock();
      final last = _noted[key];
      if (asked || outcome != TriggerActOutcome.done || last == null || now.difference(last) >= const Duration(minutes: 1)) {
        _noted[key] = now;
        target.note(trigger, connectionId: connectionId, outcome: outcome, asked: asked);
      }
    } catch (e) {
      AppLogger.warning('A trigger action did not run (${errorKind(e)})');
      target.note(trigger, connectionId: connectionId, outcome: TriggerActOutcome.failed, asked: asked);
    } finally {
      _busy.remove(key);
    }
  }

  /// The session [sessionId] ended: its gates and waiting runs go.
  void endSession(String sessionId) {
    final prefix = '$sessionId\u0000';
    _gates.removeWhere((k, _) => k.startsWith(prefix));
    _noted.removeWhere((k, _) => k.startsWith(prefix));
    for (final k in [..._waiting.keys.where((k) => k.startsWith(prefix))]) {
      _waiting.remove(k)?.cancel();
    }
  }

  void dispose() {
    for (final t in _waiting.values) {
      t.cancel();
    }
    _waiting.clear();
  }
}
