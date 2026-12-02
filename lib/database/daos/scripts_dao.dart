import 'package:drift/drift.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/database/tables/scripts.dart';

part 'scripts_dao.g.dart';

/// The scripts a person keeps and the records of their last runs on this device (5.0, step 3), and
/// the drafts AI apps proposed (step 5).
@DriftAccessor(tables: [Scripts, ScriptRecords, ScriptDrafts])
class ScriptsDao extends DatabaseAccessor<AppDatabase> with _$ScriptsDaoMixin {
  ScriptsDao(super.db);

  /// Every script, by name.
  Stream<List<SavedScript>> watchAll() =>
      (select(scripts)..orderBy([(t) => OrderingTerm(expression: t.name.collate(Collate.noCase))])).watch();

  Future<List<SavedScript>> getAll() => select(scripts).get();

  Future<SavedScript?> getById(String id) => (select(scripts)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<void> insertScript(ScriptsCompanion entry) => into(scripts).insert(entry);

  /// Writes [entry] over the script of its id: the caller sets `updatedAt` (it is the script's
  /// change, which syncs).
  Future<void> updateScript(ScriptsCompanion entry) =>
      (update(scripts)..where((t) => t.id.equals(entry.id.value))).write(entry);

  /// Notes how a run ended on this device: not a change of the script (its `updatedAt` stays, and
  /// nothing of it syncs).
  Future<void> noteLastRun(String id, {required String endedAs, required DateTime at, required int ms}) =>
      (update(scripts)..where((t) => t.id.equals(id))).write(ScriptsCompanion(
        lastEndedAs: Value(endedAs),
        lastRunAt: Value(at),
        lastRunMs: Value(ms),
      ));

  /// Deletes the script and its records here, with a tombstone so the delete syncs.
  Future<void> deleteScript(String id) => transaction(() async {
        await attachedDatabase.tombstonesDao.mark('scripts', id);
        await (delete(scriptRecords)..where((t) => t.scriptId.equals(id))).go();
        await (delete(scripts)..where((t) => t.id.equals(id))).go();
      });

  /// A script's records here, newest first.
  Stream<List<KeptScriptRecord>> watchRecords(String scriptId) => (select(scriptRecords)
        ..where((t) => t.scriptId.equals(scriptId))
        ..orderBy([(t) => OrderingTerm(expression: t.startedAt, mode: OrderingMode.desc)]))
      .watch();

  Future<List<KeptScriptRecord>> getRecords(String scriptId) => (select(scriptRecords)
        ..where((t) => t.scriptId.equals(scriptId))
        ..orderBy([
          (t) => OrderingTerm(expression: t.startedAt, mode: OrderingMode.desc),
          (t) => OrderingTerm(expression: t.id, mode: OrderingMode.desc),
        ]))
      .get();

  /// Keeps [entry], then lets go of the script's oldest records past [kScriptRecordsKept].
  Future<void> keepRecord(ScriptRecordsCompanion entry) => transaction(() async {
        await into(scriptRecords).insert(entry);
        final all = await getRecords(entry.scriptId.value);
        final past = [for (final r in all.skip(kScriptRecordsKept)) r.id];
        if (past.isNotEmpty) await (delete(scriptRecords)..where((t) => t.id.isIn(past))).go();
      });

  Future<void> deleteRecord(String id) => (delete(scriptRecords)..where((t) => t.id.equals(id))).go();

  Future<void> deleteRecordsOf(String scriptId) =>
      (delete(scriptRecords)..where((t) => t.scriptId.equals(scriptId))).go();

  /// The drafts AI apps proposed, newest first.
  Stream<List<ScriptDraft>> watchDrafts() =>
      (select(scriptDrafts)..orderBy([(t) => OrderingTerm(expression: t.createdAt, mode: OrderingMode.desc)])).watch();

  Future<List<ScriptDraft>> getDrafts() =>
      (select(scriptDrafts)..orderBy([(t) => OrderingTerm(expression: t.createdAt, mode: OrderingMode.desc)])).get();

  Future<ScriptDraft?> getDraft(String id) => (select(scriptDrafts)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<int> countDrafts() async => (await select(scriptDrafts).get()).length;

  Future<void> insertDraft(ScriptDraftsCompanion entry) => into(scriptDrafts).insert(entry);

  /// Keeps [entry] where fewer than [max] drafts are kept, counted and kept in one transaction (a
  /// security review: two proposals at once each counted 19 and both were kept). False where
  /// there are [max] already.
  Future<bool> insertDraftWithin(ScriptDraftsCompanion entry, {required int max}) => transaction(() async {
        if (await countDrafts() >= max) return false;
        await insertDraft(entry);
        return true;
      });

  Future<void> deleteDraft(String id) => (delete(scriptDrafts)..where((t) => t.id.equals(id))).go();
}
