import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/keys/key_secrets_left_out.dart';
import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/services/auto_sync_service.dart';
import 'package:zestssh/services/backup_service.dart';
import 'package:zestssh/services/identity_secret_store.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';

import '../../helpers/memory_store_backend.dart';

/// A device's own secure storage, in memory.
class _Vault implements FlutterSecureStorage {
  final kept = <String, String>{};

  @override
  dynamic noSuchMethod(Invocation i) {
    final key = i.namedArguments[#key] as String?;
    switch (i.memberName) {
      case #read:
        return Future<String?>.value(kept[key]);
      case #write:
        final value = i.namedArguments[#value] as String?;
        value == null ? kept.remove(key) : kept[key!] = value;
        return Future<void>.value();
      case #delete:
        kept.remove(key);
        return Future<void>.value();
      case #readAll:
        return Future<Map<String, String>>.value(Map.of(kept));
      case #containsKey:
        return Future<bool>.value(kept.containsKey(key));
    }
    return super.noSuchMethod(i);
  }
}

class _Device {
  _Device(SettingsService settings)
      : db = AppDatabase.forTesting(NativeDatabase.memory()),
        vault = _Vault() {
    data = memoryDataService(db, vault, settings);
  }

  final AppDatabase db;
  final _Vault vault;
  late final SyncDataService data;
}

class _Folder extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Folder(this.path);
  final String path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

/// A key's secret longer than any restore takes (kMaxIdentitySecretLength),
/// saved by a version before the bound, was still sent by sync and put in
/// backups, then refused by every restore: a backup's left the key owed, a
/// pull dropped it with a line in the log. Now a sync or a backup leaves it
/// out and says which key, and the secret stays on this device, also where a
/// pull takes the key as another device changed it. Made-up keys.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = lookupAppLocalizations(const Locale('en'));
  final mergeKey = List<int>.generate(32, (i) => i * 7 % 256);
  final t0 = DateTime.utc(2026, 10, 1, 9);
  final t1 = DateTime.utc(2026, 10, 2, 9);
  final tooLong = 'p' * (kMaxIdentitySecretLength + 1);
  late SettingsService settings;
  late _Device a;
  late _Device b;

  setUp(() async {
    L10nGlobal.update(en);
    SharedPreferences.setMockInitialValues(const {});
    settings = SettingsService(await SharedPreferences.getInstance());
    a = _Device(settings);
    b = _Device(settings);
  });

  tearDown(() async {
    await a.db.close();
    await b.db.close();
  });

  Future<void> key(_Device d, {String label = 'deploy key'}) => d.db.into(d.db.identities).insertOnConflictUpdate(
      IdentitiesCompanion.insert(
          id: 'k-1', label: label, username: 'deploy', authMethod: 'publicKey', createdAt: t0, updatedAt: Value(t0)));

  test('a sync leaves the secret out and names it; the key and its other secrets go, and the secret stays here',
      () async {
    await key(a);
    a.vault.kept
      ..['identity_key_k-1'] = 'PEM, made up'
      ..['identity_passphrase_k-1'] = tooLong;

    final blob = await a.data.gatherAll(forSync: true);
    expect((blob['secrets'] as Map)['k-1'], {'privateKey': 'PEM, made up'}, reason: 'no restore takes it: not sent');
    expect(a.data.keySecretsLeftOut, [
      KeySecretLeftOut(label: 'deploy key', identityId: 'k-1', secret: IdentitySecret.passphrase, length: tooLong.length),
    ]);
    expect(a.vault.kept['identity_passphrase_k-1'], tooLong, reason: 'the secret stays on this device');
    final detail = keySecretsLeftOutDetail(a.data.keySecretsLeftOut);
    expect(detail, contains('identity_passphrase_k-1'));
    expect(detail, isNot(contains('deploy key')), reason: 'the report names the slot, not the key');
    expect(detail, isNot(contains('ppp')), reason: 'never the secret');

    // A backup restored from it is whole: nothing owed for a secret it never held.
    final restored = await b.data.restoreAll(blob, asBackup: true);
    expect(restored.success, isTrue);
    expect(restored.secretsOwed, isEmpty);
    expect(b.vault.kept['identity_key_k-1'], 'PEM, made up');

    // Once the secret is short enough, it goes again, and nothing is left out.
    a.vault.kept['identity_passphrase_k-1'] = 'a shorter passphrase';
    final again = await a.data.gatherAll(forSync: true);
    expect((again['secrets'] as Map)['k-1'], {'privateKey': 'PEM, made up', 'passphrase': 'a shorter passphrase'});
    expect(a.data.keySecretsLeftOut, isEmpty);
  });

  test('a pull of the key as another device changed it keeps the secret it never had', () async {
    await key(a);
    await key(b);
    a.vault.kept['identity_key_k-1'] = 'PEM, made up';
    b.vault.kept
      ..['identity_key_k-1'] = 'PEM, made up'
      ..['identity_passphrase_k-1'] = tooLong;
    final last = SyncDataService.itemHashes(await a.data.gatherAll(), mergeKey);
    expect(SyncDataService.itemHashes(await b.data.gatherAll(), mergeKey)['identities/k-1'], last['identities/k-1'],
        reason: 'what B sends of the key is what A has');

    // A renames the key; its push has no passphrase, since A never had it.
    await (a.db.update(a.db.identities)..where((t) => t.id.equals('k-1')))
        .write(IdentitiesCompanion(label: const Value('deploy key renamed'), updatedAt: Value(t1)));
    final pulled = await b.data.restoreAll(await a.data.gatherAll(), merge: SyncMergeBase(key: mergeKey, base: last));
    expect(pulled.success, isTrue);
    expect((await b.db.identitiesDao.getById('k-1'))!.label, 'deploy key renamed');
    expect(b.vault.kept['identity_passphrase_k-1'], tooLong, reason: 'the only copy of the secret was deleted');
  });

  test('a backup leaves the secret out and its result names it', () async {
    final dir = await Directory.systemTemp.createTemp('zest_key_secret_too_long_');
    addTearDown(() => dir.delete(recursive: true));
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Folder(dir.path);
    addTearDown(() => PathProviderPlatform.instance = previous);
    await key(a);
    a.vault.kept['identity_password_k-1'] = tooLong;

    final result = await BackupService(a.data).exportBackup('temporary fixture passphrase');
    expect(result.success, isTrue, reason: result.error);
    expect(result.keySecretsLeftOut.map((s) => (s.label, s.secret)), [('deploy key', IdentitySecret.password)]);
    expect(a.vault.kept['identity_password_k-1'], tooLong);
    final text = keySecretsNotBackedUpText(en, keySecretsLeftOutNames(result.keySecretsLeftOut));
    expect(text, contains('deploy key'));
    expect(text, endsWith('(${ErrorCodes.syncKeySecretTooLong.code})'));
  });

  test('the sync warning names the keys, carries the code and has Copy details without the names', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final center = container.read(notificationCenterProvider.notifier);
    final leftOut = [
      KeySecretLeftOut(label: 'deploy key', identityId: 'k-1', secret: IdentitySecret.privateKey, length: tooLong.length),
    ];
    tellKeySecretsNotSynced(center, leftOut, keySecretsLeftOutNames(leftOut));
    final shown = container.read(notificationCenterProvider).history.single;
    expect(shown.title, en.keySecretTooLongSyncTitle);
    expect(shown.body, contains('deploy key'));
    expect(shown.body, endsWith('(ZS-1207)'));
    expect(shown.details, contains('identity_key_k-1'));
    expect(shown.details, isNot(contains('deploy key')));

    // An automatic backup's says the same of the backup.
    tellKeySecretsNotBackedUp(center, leftOut, keySecretsLeftOutNames(leftOut));
    final backup = container.read(notificationCenterProvider).history.first;
    expect(backup.title, en.keySecretTooLongBackupTitle);
    expect(backup.body, '${en.keySecretTooLongBackupBody('deploy key')} (ZS-1207)');
    expect(backup.details, contains('identity_key_k-1'));
  });

  test('the push tells of the list once for each change of it', () {
    final auto = AutoSyncService(
      syncDataService: a.data,
      settingsService: settings,
      secureStorage: a.vault,
      resolveBackend: () => throw UnimplementedError('nothing is synced here'),
    );
    addTearDown(auto.dispose);
    final one = [
      KeySecretLeftOut(label: 'deploy key', identityId: 'k-1', secret: IdentitySecret.password, length: tooLong.length),
    ];
    var told = 0;
    auto.keySecretsNotSynced.addListener(() => told++);
    auto.noteKeySecretsLeftOut(one);
    auto.noteKeySecretsLeftOut([...one]);
    expect(told, 1, reason: 'the same list again says nothing more');
    auto.noteKeySecretsLeftOut(const []);
    expect(auto.keySecretsNotSynced.value, isNull);
    expect(told, 2);
  });
}
