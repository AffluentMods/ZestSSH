import 'package:drift/drift.dart' show QueryExecutor, QueryInterceptor, Value, ApplyInterceptor;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/providers/backup_dirty_watch.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

/// The tables each SELECT reads (FROM and JOIN), as a backup is gathered.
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

/// The automatic backup's "changed since the last one" flag (22 October
/// 2026): it followed the host list as filtered on screen, so a search set
/// it and a change to a key, a snippet or a network did not. It follows what
/// a backup holds now.
void main() {
  late AppDatabase db;
  late ProviderContainer container;
  final at = DateTime.utc(2026, 10, 22);

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer();
    container.read(databaseSessionProvider.notifier).seed(db);
    container.listen(backupDirtyWatchProvider, (_, _) {});
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  bool dirty() => container.read(backupDirtyProvider);
  void clean() => container.read(backupDirtyProvider.notifier).state = false;
  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

  test('a key, a snippet and a network changed each mark it', () async {
    await db.into(db.identities).insert(IdentitiesCompanion.insert(
        id: 'i1', label: 'deploy key', username: 'deploy', authMethod: 'publicKey', createdAt: at));
    await settle();
    expect(dirty(), isTrue, reason: 'a key');

    clean();
    await db.into(db.snippets)
        .insert(SnippetsCompanion.insert(id: 's1', label: 'Uptime', command: 'uptime', createdAt: at, updatedAt: at));
    await settle();
    expect(dirty(), isTrue, reason: 'a snippet');

    clean();
    await db.into(db.networks)
        .insert(NetworksCompanion.insert(id: 'n1', name: 'Office', iconCodePoint: 0, createdAt: at));
    await settle();
    expect(dirty(), isTrue, reason: 'a network');
  });

  // A security review: a script-only change never marked it.
  test('a script added, changed or deleted marks it; its run alone does not (how it last ran is bookkeeping)',
      () async {
    await db.scriptsDao.insertScript(
        ScriptsCompanion.insert(id: 'sc1', name: 'Disk report', source: "zest.log('disks')", createdAt: at, updatedAt: at));
    await settle();
    expect(dirty(), isTrue, reason: 'a new script');

    clean();
    await db.scriptsDao.noteLastRun('sc1', endedAs: 'ok', at: at, ms: 120);
    await settle();
    expect(dirty(), isFalse, reason: 'only how it last ran changed');

    await db.scriptsDao.updateScript(ScriptsCompanion(id: const Value('sc1'), source: const Value("zest.log('memory')"),
        updatedAt: Value(at.add(const Duration(minutes: 1)))));
    await settle();
    expect(dirty(), isTrue, reason: 'its JavaScript changed');

    clean();
    await db.scriptsDao.deleteScript('sc1');
    await settle();
    expect(dirty(), isTrue, reason: 'a script deleted');
  });

  test('nothing a backup holds changed, nothing is marked: the command history and a search do not', () async {
    await db.into(db.commandHistory).insert(CommandHistoryCompanion.insert(id: 'c1', command: 'ls', createdAt: at));
    await settle();
    expect(dirty(), isFalse);
  });

  // 3.4.2: every connect wrote when the host was last connected to and when
  // its key was last seen, and that alone marked it, so every connect ended
  // in a backup on going to the background and the history rolled over.
  test('a connect alone does not mark it: the host\'s last connect and its key\'s last seen are bookkeeping',
      () async {
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
        id: 'h1', label: 'web', host: 'web.example.com', createdAt: at, updatedAt: at));
    await db.into(db.knownHosts).insert(KnownHostsCompanion.insert(
        id: 'k1',
        host: 'web.example.com',
        port: 22,
        keyType: 'ssh-ed25519',
        fingerprint: 'SHA256:demo-one',
        publicKeyBase64: 'AAAAdemo',
        firstSeen: at,
        lastSeen: at));
    await settle();
    expect(dirty(), isTrue, reason: 'a new host and a newly trusted key are changes');

    clean();
    await db.connectionsDao.touchLastConnected('h1');
    await (db.update(db.knownHosts)..where((t) => t.id.equals('k1'))).write(KnownHostsCompanion(
        lastSeen: Value(at.add(const Duration(hours: 3))), locallyVerified: const Value(true)));
    await settle();
    expect(dirty(), isFalse, reason: 'only what a connect writes by itself changed');

    await (db.update(db.knownHosts)..where((t) => t.id.equals('k1')))
        .write(const KnownHostsCompanion(fingerprint: Value('SHA256:demo-two')));
    await settle();
    expect(dirty(), isTrue, reason: 'a host key that changed is a change');

    clean();
    await (db.update(db.connections)..where((t) => t.id.equals('h1'))).write(const ConnectionsCompanion(
        label: Value('web (prod)')));
    await settle();
    expect(dirty(), isTrue, reason: 'a host renamed is a change');
  });

  // The last folder a file pane settled in is written by the app as the person browses, as the
  // last connect is: it alone marked it, so browsing a host's files ended in a backup.
  test('the last folder a file pane settled in alone does not mark it', () async {
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
        id: 'h1', label: 'web', host: '192.168.10.20', createdAt: at, updatedAt: at));
    await settle();
    clean();
    await db.connectionsDao.setLastRemotePath('h1', path: '/srv/app', user: 'deploy', at: at);
    await settle();
    expect(dirty(), isFalse, reason: 'only what browsing writes by itself changed');

    await (db.update(db.connections)..where((t) => t.id.equals('h1')))
        .write(const ConnectionsCompanion(port: Value(2222)));
    await settle();
    expect(dirty(), isTrue, reason: 'a host\'s port changed is a change');
  });

  test('locked, it listens to nothing; unlocked again, to the database open then', () async {
    await container.read(databaseSessionProvider.notifier).close();
    final again = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(again.close);
    container.read(databaseSessionProvider.notifier).seed(again);
    await settle();
    await again.into(again.snippets)
        .insert(SnippetsCompanion.insert(id: 's2', label: 'Disk', command: 'df -h', createdAt: at, updatedAt: at));
    await settle();
    expect(dirty(), isTrue);
  });

  // A button bar or a highlight set changed alone never marked it, though a
  // backup carries both.
  test('a button bar and a highlight set changed each mark it', () async {
    await db.into(db.buttonBars).insert(
        ButtonBarsCompanion.insert(id: 'default', buttons: '[]', createdAt: at, updatedAt: at));
    await settle();
    expect(dirty(), isTrue, reason: 'a button bar');

    clean();
    await db.into(db.highlightSets).insert(
        HighlightSetsCompanion.insert(id: 'hs1', name: 'Errors', rules: '[]', createdAt: at, updatedAt: at));
    await settle();
    expect(dirty(), isTrue, reason: 'a highlight set');
  });

  test('every table a backup reads is watched, but for those left out on purpose', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final read = _TablesRead();
    final carried = AppDatabase.forTesting(NativeDatabase.memory().interceptWith(read));
    addTearDown(carried.close);
    final service = SyncDataService(
      database: carried,
      connectionsDao: carried.connectionsDao,
      identitiesDao: carried.identitiesDao,
      groupsDao: carried.connectionGroupsDao,
      knownHostsDao: carried.knownHostsDao,
      snippetsDao: carried.snippetsDao,
      snippetCategoriesDao: carried.snippetCategoriesDao,
      portForwardRulesDao: carried.portForwardRulesDao,
      networksDao: carried.networksDao,
      connectionTagsDao: carried.connectionTagsDao,
      secureStorage: const FlutterSecureStorage(),
      settingsService: SettingsService(await SharedPreferences.getInstance()),
    );
    // Opened (and made) before what the backup reads is counted.
    await carried.customSelect('SELECT 1').get();
    read.names.clear();
    await service.gatherAll();

    final tables = {for (final t in carried.allTables) t.actualTableName};
    // The command history changes with every command typed; tombstones only
    // come with a deletion from a watched table (or are pruned); this
    // device's own state is read for the sync store's count, which a backup
    // leaves out.
    final leftOut = {
      carried.commandHistory.actualTableName,
      carried.tombstones.actualTableName,
      carried.localState.actualTableName,
    };
    final readTables = read.names.intersection(tables).difference(leftOut);
    final watched = {for (final t in backupTables(carried)) t.actualTableName};
    expect(readTables.difference(watched), isEmpty, reason: 'a table a backup carries is not watched');
    expect(watched.difference(readTables), isEmpty, reason: 'a watched table is no longer in a backup');
  });
}
