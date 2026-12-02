import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'package:zestssh/database/daos/terminal_triggers_dao.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/button_bar/zest_action.dart' show ZestAction;
import 'package:zestssh/features/highlights/highlight_style.dart';
import 'package:zestssh/features/triggers/trigger_act_target.dart' show triggerActionRunsOf;
import 'package:zestssh/features/triggers/trigger_action.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/services/local_program_failure.dart' show LocalProgramTrust;

/// All trigger / highlight rules, newest sort order first (drives the
/// management list).
final triggersProvider = StreamProvider<List<TerminalTrigger>>((ref) {
  return ref.watch(terminalTriggersDaoProvider).watchAll();
});

/// Connections available as a per-host scope in the trigger editor.
final triggerScopeConnectionsProvider =
    StreamProvider<List<Connection>>((ref) {
  return ref.watch(connectionsDaoProvider).watchAll();
});

final triggerCrudProvider = Provider<TriggerCrud>((ref) {
  SharedPreferences? prefs;
  try {
    prefs = ref.read(sharedPreferencesProvider);
  } catch (_) {
    // (A test with no preferences: nothing is agreed, a rule asks first.)
  }
  return TriggerCrud(
    ref.watch(terminalTriggersDaoProvider),
    prefs: prefs,
    runsOf: (action) => triggerActionRunsOf(ref.read, action),
  );
});

/// Create / update / toggle / delete helper for trigger rules.
///
/// A rule written here, with an action (5.0), is agreed to act on this
/// device as it is saved: its person wrote it ([LocalProgramTrust] under
/// [triggerActionTrustKey], with what it runs read now: [triggerAgreement]).
/// One that arrives from elsewhere asks first, and saving it in its editor
/// unchanged (its name, its colour) does not agree to the action it arrived
/// with.
class TriggerCrud {
  TriggerCrud(this._dao, {SharedPreferences? prefs, Future<Object?> Function(ZestAction action)? runsOf})
      : _prefs = prefs,
        _runsOf = runsOf;

  final TerminalTriggersDao _dao;
  final SharedPreferences? _prefs;
  final Future<Object?> Function(ZestAction action)? _runsOf;
  static const _uuid = Uuid();

  /// What agreeing to [act] on a rule of [pattern] agrees to now; null where
  /// what it runs cannot be read (nothing is agreed: it asks at its first
  /// match).
  Future<String?> _agreementOf(TriggerAct act, {required String pattern, required bool caseSensitive, String? connectionId}) async {
    final action = act.action;
    if (action == null) return null;
    final Object? runs;
    try {
      runs = await _runsOf?.call(action);
    } catch (_) {
      return null;
    }
    return triggerAgreement(act.fingerprint(pattern: pattern, caseSensitive: caseSensitive, connectionId: connectionId), runs);
  }

  Future<void> _agree(String id, TriggerAct act, {required String pattern, required bool caseSensitive, String? connectionId}) async {
    final prefs = _prefs;
    if (prefs == null || act.isNone) return;
    final agreement = await _agreementOf(act, pattern: pattern, caseSensitive: caseSensitive, connectionId: connectionId);
    if (agreement == null) return;
    await LocalProgramTrust(prefs).agree(triggerActionTrustKey(id), agreement);
  }

  Future<String> create({
    required String name,
    required String pattern,
    bool caseSensitive = false,
    bool notify = true,
    bool highlight = false,
    int? highlightColor,
    bool playSound = false,
    String? connectionId,
    bool enabled = true,
    TriggerHighlightStyle highlightStyle = TriggerHighlightStyle.plain,
    TriggerAct act = TriggerAct.none,
  }) async {
    final id = _uuid.v4();
    await _dao.upsert(TerminalTriggersCompanion.insert(
      id: id,
      name: name,
      pattern: pattern,
      caseSensitive: Value(caseSensitive),
      notify: Value(notify),
      highlight: Value(highlight),
      highlightColor: Value(highlightColor),
      playSound: Value(playSound),
      connectionId: Value(connectionId),
      enabled: Value(enabled),
      highlightStyle: Value(TriggerHighlightStyle.toKeep(highlightStyle, null)),
      triggerAction: Value(TriggerAct.toKeep(act, null)),
      createdAt: DateTime.now(),
      // updatedAt left absent: the universal newest-wins trigger stamps it.
    ));
    await _agree(id, act, pattern: pattern, caseSensitive: caseSensitive, connectionId: connectionId);
    return id;
  }

  /// Update every editable field of an existing rule. `updatedAt` is left absent
  /// so the auto-bump trigger records the edit time for newest-wins sync.
  Future<void> update({
    required String id,
    required String name,
    required String pattern,
    required bool caseSensitive,
    required bool notify,
    required bool highlight,
    required int? highlightColor,
    required bool playSound,
    required String? connectionId,
    required bool enabled,
    TriggerHighlightStyle highlightStyle = TriggerHighlightStyle.plain,
    TriggerAct act = TriggerAct.none,
  }) async {
    final before = await _dao.getById(id);
    // Whether this device had agreed to the rule as it was loaded, read
    // before it is written.
    final beforeAct = TriggerAct.decode(before?.triggerAction);
    final prefs = _prefs;
    var wasAgreed = false;
    if (before != null && beforeAct != null && !beforeAct.isNone && prefs != null) {
      final agreement = await _agreementOf(beforeAct,
          pattern: before.pattern, caseSensitive: before.caseSensitive, connectionId: before.connectionId);
      wasAgreed = agreement != null && LocalProgramTrust(prefs).agreed(triggerActionTrustKey(id), agreement);
    }
    await _dao.updateRule(id, TerminalTriggersCompanion(
      name: Value(name),
      pattern: Value(pattern),
      caseSensitive: Value(caseSensitive),
      notify: Value(notify),
      highlight: Value(highlight),
      // Explicit Value(null) so clearing a custom colour persists.
      highlightColor: Value(highlightColor),
      playSound: Value(playSound),
      connectionId: Value(connectionId),
      enabled: Value(enabled),
      // Null where the rule never had one, an empty value once taken away
      // (so the change travels).
      highlightStyle: Value(TriggerHighlightStyle.toKeep(highlightStyle, before?.highlightStyle)),
      triggerAction: Value(TriggerAct.toKeep(act, before?.triggerAction)),
    ));
    // A save agrees to an action its person chose here, or to one this
    // device had agreed to already (its pattern or scope edited here). One
    // that arrived and was never agreed to is not agreed to by a save of its
    // name or colour: it asks at its first match.
    if (before == null || beforeAct?.action != act.action || wasAgreed) {
      await _agree(id, act, pattern: pattern, caseSensitive: caseSensitive, connectionId: connectionId);
    }
  }

  Future<void> setEnabled(String id, bool enabled) =>
      _dao.setEnabled(id, enabled);

  Future<void> delete(String id) => _dao.deleteTrigger(id);
}
