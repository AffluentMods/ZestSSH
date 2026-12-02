// Real Argon2id key derivation (the weakest profile deriveKey accepts),
// done once for the file. Allow for a machine busy with the whole suite.
@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';

import 'package:cryptography/cryptography.dart' show SecretKey;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/notifications/models/app_notification.dart' show NotificationSeverity;
import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/features/scripting/script_service.dart' show ScriptStore;
import 'package:zestssh/features/scripting/scripts_not_synced.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart' show treeDatabaseProvider;
import 'package:zestssh/providers/purchase_providers.dart' show ProStatusNotifier, isProProvider;
import 'package:zestssh/services/auto_sync_service.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';
import 'package:zestssh/services/sync_service.dart';

import '../../helpers/memory_store_backend.dart';

/// Scripts through the app's own sync cycle (5.0, design decisions): a push from
/// an older version, which knows no scripts and sends no list of them, takes none out of the store
/// for longer than this device's next sync (a missing list is a version that does not know
/// scripts, never "all deleted"), and a new device gets them all; and what a push has no room for
/// is named, for the person to be told, and stays where it is.
class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const fast = {'memory': 65536, 'iterations': 3, 'parallelism': 4};
  const storage = FlutterSecureStorage();
  final en = lookupAppLocalizations(const Locale('en'));

  late SettingsService settings;
  late AppDatabase deviceA;
  late MemoryStoreBackend backend;
  late AutoSyncService autoSyncA;
  late SecretKey dek;
  late SecretKey mek;
  late Uint8List salt;
  late Uint8List verHash;

  setUpAll(() async {
    salt = SyncService.generateSalt();
    dek = SyncService.generateDek();
    mek = await SyncService.deriveKey('correct-password', salt, params: fast);
    verHash = await SyncService.computeVerificationHash(mek);
  });

  Future<void> script(AppDatabase db, String id, {String source = "zest.log('hello')", DateTime? changed}) {
    final at = changed ?? DateTime.utc(2026, 11, 20);
    return db.scriptsDao.insertScript(ScriptsCompanion.insert(id: id, name: 'Script $id', source: source, createdAt: at, updatedAt: at));
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    settings = SettingsService(await SharedPreferences.getInstance());
    deviceA = AppDatabase.forTesting(NativeDatabase.memory());
    backend = MemoryStoreBackend(MemoryStore());
    final v1 = (await backend.push(
      data: await memoryDataService(deviceA, storage, settings).gatherAll(forSync: true),
      dek: dek,
      salt: salt,
      verificationHash: verHash,
      wrappedDekPassword: await SyncService.wrapDek(dek, mek),
      createOnly: true,
      argon2Params: fast,
    ))
        .version;
    await settings.setSyncServerVersion(v1);
    await settings.setLastSyncTime(DateTime.now());
    autoSyncA = AutoSyncService(
      syncDataService: memoryDataService(deviceA, storage, settings),
      settingsService: settings,
      secureStorage: storage,
      resolveBackend: () => backend,
    );
    await storage.write(key: 'sync_salt', value: base64Encode(salt));
    await autoSyncA.storeSyncCredentials(dek, verHash, argon2Params: fast);
  });

  tearDown(() async {
    autoSyncA.dispose();
    await deviceA.close();
  });

  Future<Map<String, dynamic>> store() async => SyncService.decrypt((await backend.pull()).encryptedData, dek);

  Set<Object?> scriptsIn(Map<String, dynamic> data) =>
      {for (final e in (data[SyncDataService.scriptsKey] as List?) ?? const []) (e as Map)['id']};

  test('an older version\'s push (no list of scripts) takes none out of the store past this device\'s next sync, '
      'and a new device gets every one', () async {
    await script(deviceA, 'one');
    await script(deviceA, 'two');
    await settings.setSyncDirty(true);
    await autoSyncA.syncNowManual();
    expect(scriptsIn(await store()), {'one', 'two'});

    // An older version pushes what it holds: no list of scripts at all, and the store's count one
    // up, as every version that counts pushes (so this is no store gone back).
    final held = await store();
    final older = {...held}
      ..remove(SyncDataService.scriptsKey)
      ..remove(SyncDataService.scriptsLeftOutKey)
      ..[SyncDataService.storeCountField] = (held[SyncDataService.storeCountField] as int) + 1
      ..[SyncDataService.storeCountAtField] = DateTime.now().toUtc().millisecondsSinceEpoch;
    await backend.push(
      data: older,
      dek: dek,
      salt: salt,
      verificationHash: verHash,
      expectedVersion: (await backend.getStatus()).version,
      argon2Params: fast,
    );
    expect(scriptsIn(await store()), isEmpty);

    // This device's next sync (the automatic one: nothing changed here, nothing marked to send) pulls
    // it, keeps its scripts, and sends them back at once.
    expect(settings.syncDirty, isFalse);
    await autoSyncA.triggerSync();
    expect({for (final x in await deviceA.scriptsDao.getAll()) x.id}, {'one', 'two'});
    expect(scriptsIn(await store()), {'one', 'two'}, reason: 'the store holds every script again');
    expect([for (final t in (await store())['tombstones'] as List) (t as Map)['entityType']], isNot(contains('scripts')));

    // A new device that pulls the store gets them all.
    final deviceB = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(deviceB.close);
    expect((await memoryDataService(deviceB, storage, settings).restoreAll(await store())).success, isTrue);
    expect({for (final x in await deviceB.scriptsDao.getAll()) x.id}, {'one', 'two'});
  });

  test('what a push has no room for is named for the person, and stays here', () async {
    // Four fit in the share (4 MiB), with their JSON; a fifth does not.
    final big = 'x' * 1000000;
    for (var i = 0; i < 5; i++) {
      await script(deviceA, 'big$i', source: big, changed: DateTime.utc(2026, 11, 10 + i));
    }
    await settings.setSyncDirty(true);
    await autoSyncA.syncNowManual();
    expect(autoSyncA.scriptsNotSynced.value, 'Script big0');
    expect(scriptsIn(await store()), {'big1', 'big2', 'big3', 'big4'});
    expect((await store())[SyncDataService.scriptsLeftOutKey], ['big0']);
    expect(await deviceA.scriptsDao.getById('big0'), isNotNull);

    // Room again (one deleted): every script goes, and there is nothing to tell.
    await deviceA.scriptsDao.deleteScript('big4');
    await settings.setSyncDirty(true);
    await autoSyncA.syncNowManual();
    expect(autoSyncA.scriptsNotSynced.value, isNull);
    expect(scriptsIn(await store()), {'big0', 'big1', 'big2', 'big3'});
  });

  test("a new script, an edit and a delete through the app's store each go to the store by themselves, with "
      "nothing marked to send by hand (a security review)", () async {
    await settings.setSyncMode('instant');
    final container = ProviderContainer(overrides: [
      treeDatabaseProvider.overrideWithValue(deviceA),
      isProProvider.overrideWith((ref) => _Pro()),
    ]);
    addTearDown(container.dispose);
    // As the app listens (app.dart).
    final watch = deviceA
        .tableUpdates(TableUpdateQuery.onAllTables(treeTablesThatSync(deviceA)))
        .listen((_) => autoSyncA.notifyLocalChange());
    addTearDown(watch.cancel);
    Future<Map<String, dynamic>> storeWhen(bool Function(Map<String, dynamic> data) done) async {
      for (var i = 0; i < 100; i++) {
        final data = await store();
        if (done(data)) return data;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      fail('the change did not reach the store in 10 s');
    }

    final scripts = ScriptStore(container.read);
    expect(settings.syncDirty, isFalse);
    final id = await scripts.add(name: 'Disk report', source: "zest.log('disks')");
    await storeWhen((data) => scriptsIn(data).contains(id));

    await scripts.change(id, name: 'Disk report', source: "zest.log('disks and memory')");
    final changed = await storeWhen((data) => [
          for (final e in (data[SyncDataService.scriptsKey] as List?) ?? const [])
            if ((e as Map)['id'] == id) e['source'],
        ].contains("zest.log('disks and memory')"));
    expect(scriptsIn(changed), {id});

    await scripts.delete(id);
    final gone = await storeWhen((data) => scriptsIn(data).isEmpty);
    expect([for (final t in gone['tombstones'] as List) (t as Map)['entityType']], contains('scripts'),
        reason: 'the delete goes too, for the other devices to take it out');
  });

  test('the person is told which scripts did not sync, by name, and that nothing is deleted', () {
    L10nGlobal.update(en);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    tellScriptsNotSynced(container.read(notificationCenterProvider.notifier), 'Backup all, Disk report');
    final said = container.read(notificationCenterProvider).history.single;
    expect(said.title, en.syncScriptsNotSyncedTitle);
    expect(said.body, en.syncScriptsNotSyncedBody('Backup all, Disk report'));
    expect(said.body, contains('Disk report'));
    expect(said.severity, NotificationSeverity.warning);
  });
}
