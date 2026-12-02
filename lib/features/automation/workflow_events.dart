import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/utils/error_kind.dart' show errorKind;
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/models/workflow.dart';
import 'package:zestssh/models/workflow_event.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart' show isProProvider;
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/workflow_provider.dart';
import 'package:zestssh/services/workflow_service.dart' show WorkflowNoticeKind;
import 'package:zestssh/utils/logger.dart';

/// Events as triggers (5.0, step 5.5): what this device saw (a host connected, a session closed, a
/// command or script failed, a scheduled task failed, a backup or sync failed, a monitor alert) starts
/// the workflows whose triggers name it, as a schedule starts one: with nobody there, by the unattended
/// rules (keys allowed unattended runs, a Script step held to its approved plan). On the device that
/// saw it, on the person's own (Personal) workflows and hosts.
///
/// - Loops are refused: nothing done for a run an event started fires an event that starts a run (it
///   runs in a zone that says so), and while such a run is going no event starts another.
/// - A trigger starts at most its maxPerHour runs in an hour; past it, it is turned off, with a notice.
/// - What the run is told is named data only (its kind, a host's id, a session's id, an exit code), as
///   tokens in its steps' text; never a secret, never what a terminal printed.

/// [workflow] for a run [data] started: the event's tokens put in its steps' commands and messages.
Workflow withEventData(Workflow workflow, WorkflowEventData data) {
  final tokens = data.tokens;
  String? put(String? text) {
    if (text == null || !text.contains('{{event.')) return text;
    var out = text;
    tokens.forEach((k, v) => out = out.replaceAll(k, v));
    return out;
  }

  return workflow.copyWith(steps: [for (final s in workflow.steps) s.copyWith(command: put(s.command))]);
}

const _eventRun = #zestsshWorkflowEventRun;

/// Whether the code running now is a run an event started, or done for one.
bool get insideEventRun => Zone.current[_eventRun] == true;

/// Starts the workflows an event's triggers name.
class WorkflowEventHub {
  WorkflowEventHub({
    required this.workflows,
    required this.isOwnHost,
    required this.groupOf,
    required this.run,
    required this.turnOff,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// The person's own workflows, as they are now.
  final Future<List<Workflow>> Function() workflows;
  final Future<bool> Function(String hostId) isOwnHost;
  final Future<String?> Function(String hostId) groupOf;

  /// Runs [thisRun] with nobody there.
  final Future<void> Function(Workflow thisRun) run;

  /// Turns trigger [index] of [workflow] off, past its limit, and says so.
  final Future<void> Function(Workflow workflow, int index) turnOff;
  final DateTime Function() _clock;
  final _started = <String, List<DateTime>>{};
  var _going = 0;

  /// How many runs the event in [data] started.
  Future<int> fire(WorkflowEventData data) async {
    // Loops are refused: an event of a run an event started, or one while such a run is going.
    if (insideEventRun || _going > 0) return 0;
    final hostId = data.hostId;
    if (data.event.ofAHost && (hostId == null || !await isOwnHost(hostId))) return 0;
    var started = 0;
    for (final w in await workflows()) {
      if (!w.enabled) continue;
      for (final (i, t) in w.onEvents.indexed) {
        if (!t.enabled || t.event != data.event || !await _watches(t, hostId)) continue;
        final key = '${w.id}#$i';
        final now = _clock();
        final recent = (_started[key] ??= [])..removeWhere((at) => now.difference(at) >= const Duration(hours: 1));
        if (recent.length >= t.maxPerHour) {
          await turnOff(w, i);
          continue;
        }
        recent.add(now);
        started++;
        _going++;
        unawaited(runZoned(() => run(withEventData(w, data)), zoneValues: {_eventRun: true})
            .catchError((Object e) => AppLogger.warning('Workflow event: a run did not start (${errorKind(e)})'))
            .whenComplete(() => _going--));
      }
    }
    return started;
  }

  Future<bool> _watches(WorkflowEventTrigger t, String? hostId) async {
    if (!t.event.ofAHost || (t.hostIds.isEmpty && t.groupIds.isEmpty)) return true;
    if (hostId == null) return false;
    if (t.hostIds.contains(hostId)) return true;
    if (t.groupIds.isEmpty) return false;
    final group = await groupOf(hostId);
    return group != null && t.groupIds.contains(group);
  }
}

/// The app's hub: on the person's own workflows, attached to [WorkflowEvents] while it is up, and
/// watching sessions for a host connected and a session closed. The app's root keeps it up.
final workflowEventHubProvider = Provider<WorkflowEventHub>((ref) {
  final hub = WorkflowEventHub(
    workflows: () async {
      // Starting by itself is Squeezed's, as running a workflow is: without it nothing starts, and
      // nothing is counted towards a trigger's limit or turned off for it.
      if (!ref.read(isProProvider)) return const [];
      try {
        return [for (final row in await ref.read(treeDatabaseProvider).workflowsDao.getAll()) WorkflowNotifier.fromDbRow(row)];
      } catch (e) {
        // No database (ZestSSH locked): nothing starts.
        AppLogger.info('Workflow event: the workflows could not be read (${errorKind(e)})');
        return const [];
      }
    },
    isOwnHost: (id) async => await ref.read(treeDatabaseProvider).connectionsDao.getById(id) != null,
    groupOf: (id) async => (await ref.read(treeDatabaseProvider).connectionsDao.getById(id))?.groupId,
    run: (w) async {
      try {
        await ref.read(workflowsProvider.notifier).runWorkflow(w.id, unattended: true, thisRun: w);
      } on StateError {
        // Another workflow is running: this event's run does not start.
      }
    },
    turnOff: (w, index) async {
      // Through the notifier: the list on screen has the trigger off too.
      await ref.read(workflowsProvider.notifier).turnOffEvents(w.id, index: index);
      showWorkflowNotice(ref, WorkflowNoticeKind.failed, w.name, gl10n.wfEventTurnedOff(w.onEvents[index].maxPerHour));
    },
  );
  void sink(WorkflowEventData data) {
    // (Read here, in the zone of what fired it, before anything waits.)
    if (insideEventRun) return;
    unawaited(hub.fire(data));
  }

  WorkflowEvents.attach(sink);
  ref.onDispose(() => WorkflowEvents.detach(sink));
  ref.listen<Map<String, SessionState>>(activeSessionsProvider, (before, now) {
    for (final MapEntry(key: id, value: s) in now.entries) {
      final host = s.connectionId;
      if (host == null) continue;
      final was = before?[id]?.status;
      if (s.status == SessionStatus.connected && was != SessionStatus.connected) {
        sink(WorkflowEventData(WorkflowEvent.hostConnected, hostId: host, sessionId: id));
      } else if ((s.status == SessionStatus.disconnected || s.status == SessionStatus.error) && was == SessionStatus.connected) {
        sink(WorkflowEventData(WorkflowEvent.sessionClosed, hostId: host, sessionId: id));
      }
    }
    for (final MapEntry(key: id, value: s) in (before ?? const <String, SessionState>{}).entries) {
      final host = s.connectionId;
      if (!now.containsKey(id) && s.status == SessionStatus.connected && host != null) {
        sink(WorkflowEventData(WorkflowEvent.sessionClosed, hostId: host, sessionId: id));
      }
    }
  });
  return hub;
});
