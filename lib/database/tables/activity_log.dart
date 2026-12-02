import 'package:drift/drift.dart';

/// The one activity log (5.0, step 5.7): everything done through the shared API on this device, by the
/// person, a script, an AI app, a trigger or a schedule; the host, what ran as it was written, the
/// approval it ran under, and how it ended. Never what a terminal printed, never a secret: a command
/// that looks like it carries one is not kept. On this device only (not synced); the newest
/// kActivityKept of what AI apps did unasked, and as many of everything else, counted apart.
@DataClassName('ActivityLogEntry')
@TableIndex(name: 'idx_activity_log_at', columns: {#at})
class ActivityLog extends Table {
  TextColumn get id => text()();
  DateTimeColumn get at => dateTime()();

  /// person, script, ai_app, trigger or schedule (ActivityActor).
  TextColumn get actor => text()();

  /// The script's, the AI app's, the workflow's or the task's name, where there is one.
  TextColumn get actorName => text().nullable()();
  TextColumn get hostId => text().nullable()();
  TextColumn get hostName => text().nullable()();

  /// What was done: run, send, open, read, list, connect, step, task...
  TextColumn get action => text()();

  /// The command as written (at most 512 characters); null where it is not kept.
  TextColumn get detail => text().nullable()();

  /// asked, plan, unattended or none (ActivityApproval); null where it says nothing of one.
  TextColumn get approval => text().nullable()();

  /// ok, failed or refused.
  TextColumn get outcome => text()();
  IntColumn get exitCode => integer().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
