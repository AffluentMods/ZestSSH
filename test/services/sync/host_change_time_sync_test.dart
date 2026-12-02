import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

import '../../helpers/memory_store_backend.dart';

/// A change of a host made outside its editor (pins, the pin and monitor switches, the note, the order
/// and card size, a jump host, group or snippet cleared because it was deleted) is a change of the host
/// for sync: it carries the time it was made. (It kept the host's old time: it lost the whole row to
/// an older edit of the host on another device, and a store that went back rolled it back.)
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const storage = FlutterSecureStorage();
  const key = [9, 9, 9];
  final made = DateTime.utc(2026, 10, 1, 9);

  late SettingsService settings;
  late AppDatabase pc;
  late AppDatabase phone;

  Future<void> host(AppDatabase db, String id, {String? via, String? group, String? snippet}) =>
      db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: id,
          label: id,
          host: '192.168.10.${id.length}',
          connectViaId: Value(via),
          groupId: Value(group),
          snippetId: Value(snippet),
          createdAt: made,
          updatedAt: made));

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    settings = SettingsService(await SharedPreferences.getInstance());
    pc = AppDatabase.forTesting(NativeDatabase.memory());
    phone = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await pc.close();
    await phone.close();
  });

  Future<DateTime> changedAt(String id) async => (await pc.connectionsDao.getById(id))!.updatedAt;

  test('each such write stamps the host as changed now', () async {
    final dao = pc.connectionsDao;
    final writes = <String, Future<void> Function()>{
      'pins': () => dao.setPins('h', '[{"label":"logs","path":"/var/log"}]'),
      'pinned': () => dao.setPinned('h', true),
      'monitored': () => dao.setMonitored('h', true),
      'note': () => dao.updateNote('h', 'rack 4'),
      'order': () => dao.updateSortOrder('h', 3),
      'card size': () => dao.updateSizeTier('h', 1),
      'layout': () => dao.applyLayout([(id: 'h', sortOrder: 1, pinned: false, sizeTier: 0)]),
      'group gone': () => dao.clearGroupReferences('g'),
      'jump host gone': () => dao.clearConnectViaReferences('gw'),
      'snippet gone': () => dao.clearSnippetReferences('s'),
    };
    for (final MapEntry(key: what, value: write) in writes.entries) {
      await pc.delete(pc.connections).go();
      await host(pc, 'h', via: 'gw', group: 'g', snippet: 's');
      final before = DateTime.now().subtract(const Duration(seconds: 2));
      await write();
      expect((await changedAt('h')).isAfter(before), isTrue, reason: what);
    }
    // Not a connect, nor the last folder.
    await pc.delete(pc.connections).go();
    await host(pc, 'h');
    await dao.touchLastConnected('h');
    await dao.setLastRemotePath('h', path: '/srv', user: 'deploy');
    expect((await changedAt('h')).isAtSameMomentAs(made), isTrue);
  });

  test('SFTP pins added here today are not lost to a rename made on another device last week', () async {
    final pcSync = memoryDataService(pc, storage, settings);
    final phoneSync = memoryDataService(phone, storage, settings);
    await host(pc, 'web');
    final first = await pcSync.gatherAll();
    expect((await phoneSync.restoreAll(first)).success, isTrue);
    final base = SyncDataService.itemHashes(first, key);

    // Last week on the phone: the host renamed. Today on the PC: SFTP pins added.
    await (phone.update(phone.connections)..where((t) => t.id.equals('web'))).write(ConnectionsCompanion(
        label: const Value('web renamed'), updatedAt: Value(DateTime.now().subtract(const Duration(days: 7)))));
    await pc.connectionsDao.setPins('web', '[{"label":"logs","path":"/var/log"}]');

    final result = await pcSync.restoreAll(await phoneSync.gatherAll(), merge: SyncMergeBase(key: key, base: base));
    expect(result.success, isTrue);
    final web = (await pc.connectionsDao.getById('web'))!;
    expect(web.pins, '[{"label":"logs","path":"/var/log"}]', reason: 'the later change stands');
    expect(result.keptHere, 1, reason: 'and goes to the other devices with the next push');
  });
}
