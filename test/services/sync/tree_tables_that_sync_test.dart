import 'package:drift/drift.dart' show QueryExecutor, QueryInterceptor, ApplyInterceptor, TableUpdateQuery;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/services/auto_sync_service.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

/// The tables each SELECT reads (FROM and JOIN), as the sync payload is gathered.
class _TablesRead extends QueryInterceptor {
  final names = <String>{};
  static final _from = RegExp(r'\b(?:FROM|JOIN)\s+"?(\w+)"?', caseSensitive: false);

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) {
    for (final m in _from.allMatches(statement)) {
      names.add(m.group(1)!);
    }
    return super.runSelect(executor, statement, args);
  }
}

/// A write to a table of the Tree that syncs nudges auto-sync (treeTablesThatSync). Terminal
/// triggers, a host's other accounts and snippet categories travel in the sync payload but were not
/// watched, so a change to one alone waited for an unrelated edit or the next timed cycle.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every table the sync payload reads is watched, but for those left out on purpose', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final read = _TablesRead();
    final db = AppDatabase.forTesting(NativeDatabase.memory().interceptWith(read));
    addTearDown(db.close);
    final service = SyncDataService(
      database: db,
      connectionsDao: db.connectionsDao,
      identitiesDao: db.identitiesDao,
      groupsDao: db.connectionGroupsDao,
      knownHostsDao: db.knownHostsDao,
      snippetsDao: db.snippetsDao,
      snippetCategoriesDao: db.snippetCategoriesDao,
      portForwardRulesDao: db.portForwardRulesDao,
      networksDao: db.networksDao,
      connectionTagsDao: db.connectionTagsDao,
      secureStorage: const FlutterSecureStorage(),
      settingsService: SettingsService(await SharedPreferences.getInstance()),
    );
    // Opened (and made) before what the payload reads is counted.
    await db.customSelect('SELECT 1').get();
    read.names.clear();
    await service.gatherAll(forSync: true);

    final tables = {for (final t in db.allTables) t.actualTableName};
    // Known hosts are written by every connect (when a key was last seen) and the command history
    // by every command typed: watched, each would start a cycle (the unfiltered firing that froze
    // the window in 1.5.26); both ride the next cycle. Tombstones come only with a deletion from
    // a watched table (or are pruned); this device's own state is not a change of the person's.
    final leftOut = {
      db.knownHosts.actualTableName,
      db.commandHistory.actualTableName,
      db.tombstones.actualTableName,
      db.localState.actualTableName,
    };
    final readTables = read.names.intersection(tables).difference(leftOut);
    final watched = {for (final t in treeTablesThatSync(db)) t.actualTableName};
    expect(readTables.difference(watched), isEmpty, reason: 'a table the sync payload carries is not watched');
    expect(watched.difference(readTables), isEmpty, reason: 'a watched table is no longer in the sync payload');
  });

  test('a trigger, a host\'s other accounts and a snippet category changed each nudge auto-sync', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    var nudges = 0;
    final sub = db.tableUpdates(TableUpdateQuery.onAllTables(treeTablesThatSync(db))).listen((_) => nudges++);
    addTearDown(sub.cancel);
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

    await db.terminalTriggersDao.upsert(
        TerminalTriggersCompanion.insert(id: 't1', name: 'Errors', pattern: 'error', createdAt: DateTime.utc(2026, 11, 30)));
    await settle();
    expect(nudges, 1, reason: 'a trigger');

    await db.snippetCategoriesDao.setHidden('Deploy', true);
    await settle();
    expect(nudges, 2, reason: 'a snippet category');

    await db.hostAccountsDao.setOtherAccounts('c1', const ['i2']);
    await settle();
    expect(nudges, greaterThanOrEqualTo(3), reason: 'a host\'s other accounts');
  });
}
