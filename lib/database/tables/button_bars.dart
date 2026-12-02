import 'package:drift/drift.dart';

/// Button bars (5.0): rows of buttons under a session's header on a computer
/// and on a page of the key row on a phone, each button one action of the
/// shared action model (lib/features/button_bar). One row per bar: the
/// person's default bar, and a bar of a host or of a group, named by its id
/// (`default`, `host:<id>`, `group:<id>`), so the same bar has the same id on
/// every device. Synced in the Tree as snippets are (`button_bars` in the sync
/// payload, with tombstones); never in a team's record. `updated_at` is set by
/// whoever changes the bar, never by a trigger.
@DataClassName('ButtonBarRow')
class ButtonBars extends Table {
  /// `default`, `host:<connection id>` or `group:<group id>` (ButtonBarScope).
  TextColumn get id => text()();

  /// The bar's buttons, in their order, as JSON (ButtonBar.encode): each a
  /// label, an optional icon and colour, and one action.
  TextColumn get buttons => text()();

  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}
