import 'package:drift/drift.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/database/tables/button_bars.dart';

part 'button_bars_dao.g.dart';

/// The button bars a person keeps (5.0): the default bar and those of hosts and groups.
@DriftAccessor(tables: [ButtonBars])
class ButtonBarsDao extends DatabaseAccessor<AppDatabase> with _$ButtonBarsDaoMixin {
  ButtonBarsDao(super.db);

  /// Every bar, by id.
  Stream<List<ButtonBarRow>> watchAll() =>
      (select(buttonBars)..orderBy([(t) => OrderingTerm(expression: t.id)])).watch();

  Future<List<ButtonBarRow>> getAll() => select(buttonBars).get();

  Future<ButtonBarRow?> getById(String id) => (select(buttonBars)..where((t) => t.id.equals(id))).getSingleOrNull();

  /// Writes the bar [id] with [buttons] (its JSON), made now where it is new, changed now where it was
  /// there. A bar made again after it was deleted is no longer taken for deleted by sync.
  Future<void> put(String id, String buttons, {DateTime? at}) => transaction(() async {
        final now = at ?? DateTime.now();
        final existing = await getById(id);
        if (existing == null) {
          await attachedDatabase.tombstonesDao.clear('button_bars', id);
          await into(buttonBars).insert(ButtonBarsCompanion(
            id: Value(id),
            buttons: Value(buttons),
            createdAt: Value(now),
            updatedAt: Value(now),
          ));
        } else {
          await (update(buttonBars)..where((t) => t.id.equals(id)))
              .write(ButtonBarsCompanion(buttons: Value(buttons), updatedAt: Value(now)));
        }
      });

  /// Writes [entry] as it is (a restore: its times are the ones it came with).
  Future<void> upsertRow(ButtonBarsCompanion entry) => into(buttonBars).insertOnConflictUpdate(entry);

  /// Deletes the bar [id], with a tombstone so the delete syncs.
  Future<void> deleteBar(String id) => transaction(() async {
        await attachedDatabase.tombstonesDao.mark('button_bars', id);
        await (delete(buttonBars)..where((t) => t.id.equals(id))).go();
      });
}
