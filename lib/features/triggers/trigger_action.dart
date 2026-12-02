import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';

// Triggers that act (5.0, as SecureCRT's): besides an alert and a highlight, a
// trigger can type a reply into the session whose output matched (a space for
// "--More--", Enter for "Press any key"), run a snippet there, or run a saved
// script or a workflow. The action is one of the button bar's
// ([ZestAction]), held to the kinds a trigger may have ([kTriggerActionKinds]):
// never one of the app's own actions, never a saved password.
//
// Kept as JSON in the trigger's `trigger_action` column (schema 62): null on a
// trigger that never had one, so every trigger travels exactly as it did
// before the column; `{"v":1}` once its action was taken away, so that the
// change travels to its other devices (a value missing from what syncs changes
// nothing there).
//
// Guards, each tested (test/features/triggers/trigger_action_test.dart):
// - a cooldown: the least time between two runs of one trigger in one session;
//   a match inside it waits for its end, once, and is dropped where what it
//   matched is gone by then;
// - a cap: at most [TriggerAct.perMinute] runs of one trigger in one session in
//   any minute; one more, and the trigger stops acting in that session until it
//   ends (or the trigger is changed), and the person is told. A loop between a
//   host's output and the reply (a host that echoes what is typed) is cut there;
// - nothing runs while the app is locked;
// - a typed text goes through the risky command check as a snippet does;
// - one that arrived (sync, a backup, an import) asks once per device before it
//   first acts, and again after it changes (LocalProgramTrust under
//   [triggerActionTrustKey], [TriggerAct.fingerprint]); one written on this
//   device acts without asking.

/// The kinds of action a trigger may have.
const Set<ZestActionKind> kTriggerActionKinds = {
  ZestActionKind.text,
  ZestActionKind.snippet,
  ZestActionKind.script,
  ZestActionKind.workflow,
};

/// The cooldowns a trigger's editor offers, in milliseconds.
const List<int> kTriggerCooldownChoicesMs = [200, 500, 1000, 2000, 5000, 10000, 30000, 60000];

/// The caps a trigger's editor offers: runs a minute in one session.
const List<int> kTriggerPerMinuteChoices = [5, 10, 20, 30, 60, 120];

const int kTriggerCooldownDefaultMs = 500;
const int kTriggerPerMinuteDefault = 30;

/// The bounds a cooldown and a cap are held to, whatever wrote them.
const int kTriggerCooldownMinMs = 100;
const int kTriggerCooldownMaxMs = 600000;
const int kTriggerPerMinuteMax = 240;

/// What a trigger does when its pattern matches, besides an alert and a
/// highlight: one [action], held to [cooldownMs] and [perMinute].
@immutable
class TriggerAct {
  const TriggerAct({
    required this.action,
    this.cooldownMs = kTriggerCooldownDefaultMs,
    this.perMinute = kTriggerPerMinuteDefault,
  });

  /// No action: what a trigger whose action was taken away keeps.
  static const none = TriggerAct(action: null);

  /// What it does; null for nothing.
  final ZestAction? action;

  /// The least time between two runs in one session.
  final int cooldownMs;

  /// The most runs in one session in any minute.
  final int perMinute;

  bool get isNone => action == null;

  /// Whether it types into the session (a text, a snippet).
  bool get types => action?.kind == ZestActionKind.text || action?.kind == ZestActionKind.snippet;

  Duration get cooldown => Duration(milliseconds: cooldownMs);

  TriggerAct copyWith({ZestAction? Function()? action, int? cooldownMs, int? perMinute}) => TriggerAct(
        action: action == null ? this.action : action(),
        cooldownMs: cooldownMs ?? this.cooldownMs,
        perMinute: perMinute ?? this.perMinute,
      );

  String encode() => jsonEncode({
        'v': 1,
        if (action != null) ...{
          'action': action!.toJson(),
          'cooldownMs': cooldownMs,
          'perMinute': perMinute,
        },
      });

  /// [raw] read as a trigger's action, held to what the app writes: an action
  /// of a kind a trigger may not have, or none at all, is [none]; a cooldown
  /// or a cap out of bounds is brought in. Null where [raw] is null (a
  /// trigger that never had one) or no action at all (what a restore leaves
  /// out).
  static TriggerAct? decode(String? raw) {
    if (raw == null || raw.isEmpty || raw.length > 64 * 1024) return null;
    try {
      final v = jsonDecode(raw);
      if (v is! Map) return null;
      final action = ZestAction.fromJson(v['action']);
      if (action == null || !action.usable || !kTriggerActionKinds.contains(action.kind)) return none;
      final cooldown = v['cooldownMs'];
      final perMinute = v['perMinute'];
      return TriggerAct(
        action: action,
        cooldownMs: cooldown is int ? cooldown.clamp(kTriggerCooldownMinMs, kTriggerCooldownMaxMs) : kTriggerCooldownDefaultMs,
        perMinute: perMinute is int ? perMinute.clamp(1, kTriggerPerMinuteMax) : kTriggerPerMinuteDefault,
      );
    } catch (_) {
      return null;
    }
  }

  /// [raw] as a restore keeps it ([decode], then [encode]); null where it is
  /// no action at all.
  static String? sanitize(Object? raw) => raw is String ? decode(raw)?.encode() : null;

  /// What the column keeps for [chosen] where it held [before]: null for a
  /// trigger that never had an action and still has none (it travels as it
  /// did before the column), `{"v":1}` once one was taken away.
  static String? toKeep(TriggerAct chosen, String? before) {
    if (!chosen.isNone) return chosen.encode();
    if (before == null) return null;
    return none.encode();
  }

  /// What stands for "this trigger was agreed to act" on this device: its
  /// pattern, its scope and its action. Any change to them is another
  /// fingerprint, and is asked about again.
  String fingerprint({required String pattern, required bool caseSensitive, required String? connectionId}) =>
      sha256
          .convert(utf8.encode(jsonEncode(['zestssh-trigger-action-v1', pattern, caseSensitive, connectionId ?? '', encode()])))
          .toString();

  @override
  bool operator ==(Object other) =>
      other is TriggerAct && other.action == action && other.cooldownMs == cooldownMs && other.perMinute == perMinute;

  @override
  int get hashCode => Object.hash(action, cooldownMs, perMinute);

  /// For logs: what kind, never what it types.
  @override
  String toString() => 'TriggerAct(${action?.kind.name ?? 'none'})';
}

/// What this device agrees to when it agrees to a trigger's action: its
/// [fingerprint] ([TriggerAct.fingerprint]: its pattern, scope and action),
/// and where the action runs something kept elsewhere (a snippet's command, a
/// workflow's steps), what that runs, read now ([runs], null for nothing kept
/// elsewhere). A snippet edited afterwards (by a team-mate, by sync) is
/// another agreement, and is asked about again.
String triggerAgreement(String fingerprint, Object? runs) => runs == null
    ? fingerprint
    : '$fingerprint|${sha256.convert(utf8.encode(jsonEncode(['zestssh-trigger-runs-v1', runs])))}';

/// Whether [agreed], what this device agreed to, is [fingerprint] with what
/// it runs as it was then: the trigger is the same, what it runs changed.
bool triggerAgreementRunsChanged(String? agreed, String fingerprint) => agreed != null && agreed.startsWith('$fingerprint|');

/// The name a trigger's action is agreed to under in `LocalProgramTrust`,
/// beside a host's own program and its logon actions.
String triggerActionTrustKey(String triggerId) => 'trigger-action:$triggerId';

/// What a trigger's gate says of a run now ([TriggerActGate.check]).
sealed class TriggerGateVerdict {
  const TriggerGateVerdict();
}

/// It may run now.
class TriggerGateGo extends TriggerGateVerdict {
  const TriggerGateGo();
}

/// It is inside its cooldown: it may run in [after].
class TriggerGateWait extends TriggerGateVerdict {
  const TriggerGateWait(this.after);
  final Duration after;
}

/// It ran its cap in the last minute: it stopped, just now.
class TriggerGateCapped extends TriggerGateVerdict {
  const TriggerGateCapped();
}

/// It stopped earlier in this session.
class TriggerGateStopped extends TriggerGateVerdict {
  const TriggerGateStopped();
}

/// One trigger's runs in one session: its cooldown and its cap.
class TriggerActGate {
  TriggerActGate(this.act);

  final TriggerAct act;
  final List<DateTime> _runs = [];

  /// Whether it went past its cap in this session: it does not act again
  /// there.
  bool get stopped => _stopped;
  bool _stopped = false;

  /// How many times it ran in this session.
  int get runs => _count;
  int _count = 0;

  /// Whether it may run at [now]; noted as a run where it may.
  TriggerGateVerdict check(DateTime now) {
    if (_stopped) return const TriggerGateStopped();
    if (_runs.isNotEmpty) {
      final since = now.difference(_runs.last);
      if (since < act.cooldown) return TriggerGateWait(act.cooldown - since);
    }
    final minuteAgo = now.subtract(const Duration(minutes: 1));
    _runs.removeWhere((t) => !t.isAfter(minuteAgo));
    if (_runs.length >= act.perMinute) {
      _stopped = true;
      return const TriggerGateCapped();
    }
    _runs.add(now);
    _count++;
    return const TriggerGateGo();
  }
}
