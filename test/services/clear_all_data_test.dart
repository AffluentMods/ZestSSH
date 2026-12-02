// Real Argon2id key derivation (the weakest profile deriveKey accepts).
@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';

import 'package:cryptography/cryptography.dart' show SecretKey;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/ai/ai_settings.dart' show kAiSecretNames;
import 'package:zestssh/features/command_window/command_window.dart' show CommandWindowHistoryNotifier;
import 'package:zestssh/services/auto_sync_service.dart';
import 'package:zestssh/services/clear_all_data.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync/sync_disconnect.dart';
import 'package:zestssh/services/sync_service.dart';
import 'package:zestssh/services/sync_setup_state_service.dart';

import '../helpers/memory_store_backend.dart';

/// Settings > Data > Clear all data says it deletes every host, key and password
/// for good. It deleted the rows only: the keys' private keys, passwords and
/// passphrases stayed in the system's secure storage, and with sync on nothing
/// told the other devices, so everything came back at the next sync (found in a data
/// review). It now clears what the keys hold, and with sync
/// set up here it clears this device only and turns sync off on it first: the
/// other devices and the synced data keep everything (sending the deletes would
/// have cleared every device of the account).
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const fast = {'memory': 65536, 'iterations': 3, 'parallelism': 4};
  const storage = FlutterSecureStorage();
  final t0 = DateTime.utc(2026, 10, 1, 9);

  late SettingsService settings;
  late SharedPreferences prefs;
  late AppDatabase db;
  late MemoryStore store;
  late AutoSyncService sync;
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

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    prefs = await SharedPreferences.getInstance();
    settings = SettingsService(prefs);
    await settings.setSyncMode('auto');
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = MemoryStore();
    sync = AutoSyncService(
      syncDataService: memoryDataService(db, storage, settings),
      settingsService: settings,
      secureStorage: storage,
      resolveBackend: () => MemoryStoreBackend(store),
    );
    await db.into(db.identities).insert(IdentitiesCompanion.insert(
        id: 'k-1', label: 'prod key', username: 'deploy', authMethod: 'publicKey', createdAt: t0, updatedAt: Value(t0)));
    await storage.write(key: 'identity_key_k-1', value: '-----BEGIN OPENSSH PRIVATE KEY----- made up');
    await storage.write(key: 'identity_passphrase_k-1', value: 'made-up passphrase');
    await storage.write(key: 'identity_password_k-1', value: 'made-up password');
    await storage.write(key: 'identity_cert_k-1', value: base64Encode(utf8.encode('made-up certificate')));
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
        id: 'h-1', label: 'prod', host: 'prod.example.com', identityId: const Value('k-1'), createdAt: t0, updatedAt: t0));
  });

  tearDown(() async {
    sync.dispose();
    await db.close();
  });

  /// Sync set up here, the store holding this device's data (another device's too).
  Future<void> syncSetUp() async {
    await storage.write(key: 'sync_salt', value: base64Encode(salt));
    await sync.storeSyncCredentials(dek, verHash, argon2Params: fast);
    final pushed = await MemoryStoreBackend(store).push(
      data: await memoryDataService(db, storage, settings).gatherAll(),
      dek: dek,
      salt: salt,
      verificationHash: verHash,
      wrappedDekPassword: await SyncService.wrapDek(dek, mek),
      createOnly: true,
      argon2Params: fast,
    );
    await settings.setSyncServerVersion(pushed.version);
  }

  Future<void> turnSyncOff() => disconnectSyncOnThisDevice(
        autoSync: sync,
        setup: SyncSetupStateService(storage),
        settings: settings,
        secureStorage: storage,
        lockVault: () {},
      );

  Future<List<String>> keyEntries() async =>
      [for (final k in (await storage.readAll()).keys) if (k.startsWith('identity_')) k];

  test('the keys\' private keys, passwords, passphrases and certificates go with them', () async {
    await storage.write(key: 'some_other_entry', value: 'kept');
    var orchards = 0;
    await clearAllDataOnThisDevice(tree: db, secureStorage: storage, preferences: prefs, forgetOrchards: () async => orchards++);

    expect(await db.identitiesDao.getAll(), isEmpty);
    expect(await db.connectionsDao.getAll(), isEmpty);
    expect(await keyEntries(), isEmpty, reason: 'what the dialog says is deleted for good stayed in secure storage');
    expect(await storage.read(key: 'some_other_entry'), 'kept');
    expect(orchards, 1);
  });

  test('the AI apps\' tokens and what AI apps did go too, a command with a password in it included', () async {
    await storage.write(key: 'mcp_tokens', value: '[{"id":"0123456789abcdef","label":"Claude Code","hash":"${'ab' * 32}"}]');
    await storage.write(key: 'mcp_token', value: 'zmcp_made-up-old-token');
    await db.automationHistoryDao.insert(AutomationHistoryCompanion(
        id: const Value('a1'),
        timestamp: Value(t0),
        action: const Value('mcp_run_command'),
        connectionId: const Value('h-1'),
        command: const Value('mysql -u root -pmade-up-password'),
        success: const Value(true),
        elapsedMs: const Value(0)));
    var forgotten = 0;
    await clearAllDataOnThisDevice(
        tree: db, secureStorage: storage, preferences: prefs, forgetOrchards: () async {}, forgetAiApps: () async => forgotten++);
    expect(await storage.read(key: 'mcp_tokens'), isNull);
    expect(await storage.read(key: 'mcp_token'), isNull);
    expect(await db.automationHistoryDao.getAll(), isEmpty);
    expect(forgotten, 1, reason: 'the running app is told: its tokens and the hosts chosen for them go from memory too');
  });

  test('the keys pasted for the in-app AI (5.0) go too: the keychain of this device is the only place they are', () async {
    for (final name in kAiSecretNames) {
      await storage.write(key: name, value: 'sk-made-up-$name');
    }
    await clearAllDataOnThisDevice(tree: db, secureStorage: storage, preferences: prefs, forgetOrchards: () async {});
    for (final name in kAiSecretNames) {
      expect(await storage.read(key: name), isNull, reason: name);
    }
  });

  test('with sync on, this device is cleared and sync is turned off on it: nothing comes back, and the synced data '
      'and the other devices keep everything', () async {
    await syncSetUp();
    expect(await sync.setUpHere(), isTrue);
    final writes = store.counter;

    await clearAllDataOnThisDevice(
        tree: db, secureStorage: storage, preferences: prefs, forgetOrchards: () async {}, turnSyncOff: turnSyncOff);

    expect(await sync.setUpHere(), isFalse, reason: 'sync is still on here: the next sync brings it all back');
    // The next sync (a timer, a launch, Sync now): nothing comes back, and nothing is sent.
    await sync.triggerSync();
    expect(await db.connectionsDao.getAll(), isEmpty, reason: 'what was cleared came back from the synced data');
    expect(await db.identitiesDao.getAll(), isEmpty);
    expect(store.counter, writes, reason: 'an empty copy was sent up');
    // The synced data, which the person's other devices sync with, keeps everything.
    final kept = await SyncService.decrypt((await MemoryStoreBackend(store).pull()).encryptedData, dek);
    expect([for (final c in kept['connections'] as List) (c as Map)['id']], ['h-1']);
    expect((kept['secrets'] as Map).containsKey('k-1'), isTrue);
  });

  test('sync is turned off before anything is cleared, so no sync starts on what is being cleared', () async {
    await syncSetUp();
    int? hostsWhenSyncWentOff;
    await clearAllDataOnThisDevice(
      tree: db,
      secureStorage: storage,
      preferences: prefs,
      forgetOrchards: () async {},
      turnSyncOff: () async {
        hostsWhenSyncWentOff = (await db.connectionsDao.getAll()).length;
        await turnSyncOff();
      },
    );
    expect(hostsWhenSyncWentOff, 1);
  });

  test('what was sent from the command window (5.0) goes too: it can hold what was typed at a prompt', () async {
    await prefs.setStringList(CommandWindowHistoryNotifier.kHistoryKey, ['answer typed at a prompt', 'uptime']);
    await prefs.setInt('command_window_line_delay', 100);
    await clearAllDataOnThisDevice(tree: db, secureStorage: storage, preferences: prefs, forgetOrchards: () async {});
    expect(prefs.getStringList(CommandWindowHistoryNotifier.kHistoryKey), isNull);
    expect(prefs.getInt('command_window_line_delay'), 100, reason: 'a setting stays');
  });

  // A security review: scripts, their run records (what was typed, the questions
  // and answers), the drafts and the activity log stayed.
  test('the scripts, their run records, the drafts and the activity log go too, with no tombstone', () async {
    final at = DateTime.utc(2026, 11, 24);
    await db.scriptsDao.insertScript(ScriptsCompanion.insert(id: 'sc1', name: 'Disk report', source: '1', createdAt: at, updatedAt: at));
    await db.into(db.scriptRecords).insert(ScriptRecordsCompanion.insert(
        id: 'r1', scriptId: 'sc1', startedAt: at, endedAs: 'ok', durationMs: 5, startedBy: 'person', record: '{}'));
    await db.scriptsDao.insertDraft(
        ScriptDraftsCompanion.insert(id: 'd1', name: 'Draft', source: '1', proposedBy: 'Claude Code', createdAt: at));
    await db.activityLogDao.add(
        ActivityLogCompanion.insert(id: 'a1', at: at, actor: 'person', action: 'run', outcome: 'ok'), keep: 10);
    await clearAllDataOnThisDevice(tree: db, secureStorage: storage, preferences: prefs, forgetOrchards: () async {});
    expect(await db.scriptsDao.getAll(), isEmpty);
    expect(await db.select(db.scriptRecords).get(), isEmpty);
    expect(await db.scriptsDao.getDrafts(), isEmpty);
    expect(await db.activityLogDao.getAll(), isEmpty);
    expect(await db.tombstonesDao.getAll(), isEmpty, reason: 'this device only: nothing goes to the others');
  });
}
