// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'button_bars_dao.dart';

// ignore_for_file: type=lint
mixin _$ButtonBarsDaoMixin on DatabaseAccessor<AppDatabase> {
  $ButtonBarsTable get buttonBars => attachedDatabase.buttonBars;
  ButtonBarsDaoManager get managers => ButtonBarsDaoManager(this);
}

class ButtonBarsDaoManager {
  final _$ButtonBarsDaoMixin _db;
  ButtonBarsDaoManager(this._db);
  $$ButtonBarsTableTableManager get buttonBars =>
      $$ButtonBarsTableTableManager(_db.attachedDatabase, _db.buttonBars);
}
