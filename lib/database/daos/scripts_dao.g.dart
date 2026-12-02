// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'scripts_dao.dart';

// ignore_for_file: type=lint
mixin _$ScriptsDaoMixin on DatabaseAccessor<AppDatabase> {
  $ScriptsTable get scripts => attachedDatabase.scripts;
  $ScriptRecordsTable get scriptRecords => attachedDatabase.scriptRecords;
  $ScriptDraftsTable get scriptDrafts => attachedDatabase.scriptDrafts;
  ScriptsDaoManager get managers => ScriptsDaoManager(this);
}

class ScriptsDaoManager {
  final _$ScriptsDaoMixin _db;
  ScriptsDaoManager(this._db);
  $$ScriptsTableTableManager get scripts =>
      $$ScriptsTableTableManager(_db.attachedDatabase, _db.scripts);
  $$ScriptRecordsTableTableManager get scriptRecords =>
      $$ScriptRecordsTableTableManager(_db.attachedDatabase, _db.scriptRecords);
  $$ScriptDraftsTableTableManager get scriptDrafts =>
      $$ScriptDraftsTableTableManager(_db.attachedDatabase, _db.scriptDrafts);
}
