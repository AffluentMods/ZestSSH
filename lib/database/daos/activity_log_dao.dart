import 'package:drift/drift.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/database/tables/activity_log.dart';

part 'activity_log_dao.g.dart';

/// The one activity log (5.0, step 5.7).
@DriftAccessor(tables: [ActivityLog])
class ActivityLogDao extends DatabaseAccessor<AppDatabase> with _$ActivityLogDaoMixin {
  ActivityLogDao(super.db);

  /// Every entry, newest first.
  Stream<List<ActivityLogEntry>> watchAll() =>
      (select(activityLog)..orderBy([(t) => OrderingTerm.desc(t.at), (t) => OrderingTerm.desc(t.id)])).watch();

  Future<List<ActivityLogEntry>> getAll() =>
      (select(activityLog)..orderBy([(t) => OrderingTerm.desc(t.at), (t) => OrderingTerm.desc(t.id)])).get();

  /// Keeps [entry], then lets go of the oldest past [keep] of each of two kinds, counted apart: what an AI
  /// app did that nobody allowed ([unaskedOfAiApp]: a list, a read, a refusal), and everything else. Calls
  /// an AI app makes for free never push out what a person did or allowed (a security review:
  /// 2,000 list_hosts calls pushed out the run_command allowed before them).
  Future<void> add(ActivityLogCompanion entry, {required int keep}) => transaction(() async {
        await into(activityLog).insert(entry);
        final all = await getAll();
        var unasked = 0;
        var others = 0;
        final past = [
          for (final e in all)
            if ((unaskedOfAiApp(e) ? ++unasked : ++others) > keep) e.id,
        ];
        if (past.isNotEmpty) await (delete(activityLog)..where((t) => t.id.isIn(past))).go();
      });

  /// What an AI app did that nobody allowed: no approval, or none given (ActivityActor.aiApp's key,
  /// ActivityApproval's names).
  static bool unaskedOfAiApp(ActivityLogEntry e) => e.actor == 'ai_app' && (e.approval == null || e.approval == 'none');

  Future<int> deleteAll() => delete(activityLog).go();
}
