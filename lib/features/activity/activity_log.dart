import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:uuid/uuid.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/automation/workflow_events.dart' show insideEventRun;
import 'package:zestssh/features/command_history/command_capture.dart' show commandLooksSensitive;
import 'package:zestssh/utils/error_kind.dart' show errorKind;
import 'package:zestssh/utils/logger.dart';

/// The one activity log (5.0, step 5.7): everything done through the shared API on this device, written
/// where it is done (MCP's tools, a script's calls, a workflow's steps, automation from links and other
/// apps, scheduled tasks), read on one screen (activity_screen.dart). Never what a terminal printed,
/// never a secret.

/// Who or what did it.
enum ActivityActor {
  person('person'),
  script('script'),
  aiApp('ai_app'),
  trigger('trigger'),
  schedule('schedule'),

  /// A host's logon actions (5.0), as its session connected: the host and
  /// how they ended, never what they typed.
  logonActions('logon_actions');

  const ActivityActor(this.key);

  final String key;

  static ActivityActor? fromKey(String key) => values.where((a) => a.key == key).firstOrNull;
}

/// The approval it ran under: the person allowed it, the plan they approved, a key allowed unattended
/// runs, an automation key (a link's or another app's), or nothing was asked.
enum ActivityApproval { asked, plan, unattended, key, none }

/// Who a run of automation is by: a scheduled task (its name), or the person through an automation key
/// (its label, once the key is checked); and what it asked for. Held in the run's zone
/// ([runActivityBy]), as runs overlap.
class ActivityRunBy {
  ActivityRunBy({this.task});

  final String? task;
  String? keyLabel;
  String? action;
}

const _runByKey = #zestsshActivityRunBy;

/// Runs [body] as [by]'s.
Future<T> runActivityBy<T>(ActivityRunBy by, Future<T> Function() body) => runZoned(body, zoneValues: {_runByKey: by});

/// Whose run of automation this is, inside one.
ActivityRunBy? get activityRunBy => Zone.current[_runByKey] as ActivityRunBy?;

/// What kind of thing an entry did, for the screen's filter: automation history's kinds (a command, a
/// snippet, a batch, a connection, a session opened, a workflow) and the shared API's (a script, a
/// scheduled task); anything else (a list, a read, a session closed) is other.
enum ActivityKind { command, snippet, batch, connect, open, workflow, script, task, other }

ActivityKind activityKind(String action) => switch (action) {
      'execute' || 'run_command' || 'run' || 'send' || 'sendSecret' => ActivityKind.command,
      'snippet' => ActivityKind.snippet,
      'batch' => ActivityKind.batch,
      'connect' => ActivityKind.connect,
      'open' || 'open_session' => ActivityKind.open,
      'workflow' || 'step' => ActivityKind.workflow,
      'run_script' || 'propose_script' => ActivityKind.script,
      'task' => ActivityKind.task,
      _ => ActivityKind.other,
    };

/// How many entries are kept, the newest, of each kind: what AI apps did unasked, and everything else
/// (ActivityLogDao.add).
const kActivityKept = 2000;

/// The most of a command kept.
const kActivityDetailMax = 512;

/// A command as the log keeps it: as written, on one line, cut to [kActivityDetailMax]; none where it
/// looks like it carries a secret (as the command history has it).
String? activityDetail(String? command) {
  if (command == null || command.trim().isEmpty || commandLooksSensitive(command)) return null;
  final line = command.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ').trim();
  return line.length > kActivityDetailMax ? '${line.substring(0, kActivityDetailMax)}…' : line;
}

/// Who does what runs now: a trigger, inside a run an event started; a schedule, inside a scheduled
/// task's run; else [otherwise].
ActivityActor actorNow(ActivityActor otherwise) {
  if (insideEventRun) return ActivityActor.trigger;
  if (activityRunBy?.task != null) return ActivityActor.schedule;
  return otherwise;
}

/// The approval what runs now runs under, where nobody is asked: a scheduled task's, unattended; an
/// automation key's, the key; else unattended where nobody is there ([unattended]), or none.
ActivityApproval approvalNow({required bool unattended}) {
  final by = insideEventRun ? null : activityRunBy;
  if (by?.task != null) return ActivityApproval.unattended;
  if (by?.keyLabel != null) return ActivityApproval.key;
  return unattended ? ActivityApproval.unattended : ActivityApproval.none;
}

/// Notes what was done in [db]'s log; never fails what it notes (a database closed meanwhile is left).
Future<void> logActivity(
  AppDatabase db, {
  required ActivityActor actor,
  String? actorName,
  String? hostId,
  String? hostName,
  required String action,
  String? command,
  ActivityApproval? approval,
  required String outcome,
  int? exitCode,
}) async {
  try {
    // The host by its name as it was then, where the writer had only its id.
    if (hostName == null && hostId != null && hostId.isNotEmpty) {
      hostName = (await db.connectionsDao.getById(hostId))?.label;
    }
    await db.activityLogDao.add(
      ActivityLogCompanion.insert(id: const Uuid().v4(), at: DateTime.now(), actor: actor.key, action: action, outcome: outcome)
          .copyWith(
        actorName: Value(actorName),
        hostId: Value(hostId == null || hostId.isEmpty ? null : hostId),
        hostName: Value(hostName),
        detail: Value(activityDetail(command)),
        approval: Value(approval?.name),
        exitCode: Value(exitCode),
      ),
      keep: kActivityKept,
    );
  } catch (e) {
    AppLogger.warning('Activity: not kept (${errorKind(e)})');
  }
}
