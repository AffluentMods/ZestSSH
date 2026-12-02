// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'highlight_sets_dao.dart';

// ignore_for_file: type=lint
mixin _$HighlightSetsDaoMixin on DatabaseAccessor<AppDatabase> {
  $HighlightSetsTable get highlightSets => attachedDatabase.highlightSets;
  HighlightSetsDaoManager get managers => HighlightSetsDaoManager(this);
}

class HighlightSetsDaoManager {
  final _$HighlightSetsDaoMixin _db;
  HighlightSetsDaoManager(this._db);
  $$HighlightSetsTableTableManager get highlightSets =>
      $$HighlightSetsTableTableManager(_db.attachedDatabase, _db.highlightSets);
}
