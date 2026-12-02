import 'package:drift/drift.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/database/tables/highlight_sets.dart';

part 'highlight_sets_dao.g.dart';

/// The highlight sets a person keeps (5.0).
@DriftAccessor(tables: [HighlightSets])
class HighlightSetsDao extends DatabaseAccessor<AppDatabase> with _$HighlightSetsDaoMixin {
  HighlightSetsDao(super.db);

  /// Every set, by name.
  Stream<List<HighlightSetRow>> watchAll() => (select(highlightSets)
        ..orderBy([(t) => OrderingTerm(expression: t.name), (t) => OrderingTerm(expression: t.id)]))
      .watch();

  Future<List<HighlightSetRow>> getAll() => select(highlightSets).get();

  Future<HighlightSetRow?> getById(String id) => (select(highlightSets)..where((t) => t.id.equals(id))).getSingleOrNull();

  /// Writes the set [id], made now where it is new, changed now where it was there. A set made again
  /// after it was deleted is no longer taken for deleted by sync.
  Future<void> put(String id, {required String name, required String rules, required String scopes, DateTime? at}) =>
      transaction(() async {
        final now = at ?? DateTime.now();
        final existing = await getById(id);
        if (existing == null) {
          await attachedDatabase.tombstonesDao.clear('highlight_sets', id);
          await into(highlightSets).insert(HighlightSetsCompanion(
            id: Value(id),
            name: Value(name),
            rules: Value(rules),
            scopes: Value(scopes),
            createdAt: Value(now),
            updatedAt: Value(now),
          ));
        } else {
          await (update(highlightSets)..where((t) => t.id.equals(id))).write(HighlightSetsCompanion(
            name: Value(name),
            rules: Value(rules),
            scopes: Value(scopes),
            updatedAt: Value(now),
          ));
        }
      });

  /// Writes [entry] as it is (a restore: its times are the ones it came with).
  Future<void> upsertRow(HighlightSetsCompanion entry) => into(highlightSets).insertOnConflictUpdate(entry);

  /// Deletes the set [id], with a tombstone so the delete syncs.
  Future<void> deleteSet(String id) => transaction(() async {
        await attachedDatabase.tombstonesDao.mark('highlight_sets', id);
        await (delete(highlightSets)..where((t) => t.id.equals(id))).go();
      });
}
