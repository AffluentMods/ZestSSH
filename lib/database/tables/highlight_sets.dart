import 'package:drift/drift.dart';

/// Named highlight sets (5.0, schema 62): a set of highlight rules with a
/// name, put on hosts and groups (lib/features/highlights/highlight_sets.dart).
/// In the person's Tree only; synced as button bars are (`highlight_sets` in
/// the sync payload, with tombstones); never in a team's record. `updated_at`
/// is set by whoever changes the set, never by a trigger.
@DataClassName('HighlightSetRow')
class HighlightSets extends Table {
  TextColumn get id => text()();

  TextColumn get name => text()();

  /// The set's rules, in their order, as JSON (encodeHighlightRules).
  TextColumn get rules => text()();

  /// The hosts and groups it is put on, as a JSON list of `host:<id>` and
  /// `group:<id>` (encodeHighlightScopes).
  TextColumn get scopes => text().withDefault(const Constant('[]'))();

  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}
