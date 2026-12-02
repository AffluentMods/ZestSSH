import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/services/identity_secret_store.dart';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/services/backup_service.dart';
import 'package:zestssh/services/settings_service.dart';
import 'package:zestssh/services/sync_data_service.dart';
import 'package:zestssh/services/sync_service.dart';

import '../../helpers/memory_store_backend.dart';

class ReviewBackupFolder extends PathProviderPlatform with MockPlatformInterfaceMixin {
  ReviewBackupFolder(this.path);
  final String path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

/// A restore of an encrypted backup while secure storage refused a key's
/// password (found in a review): the key came back, its password did not, and
/// the restore said it was done. Now it is a partial restore that names the
/// key, keeps what came back, notes the key for sync, and writes the password
/// from the backup once secure storage takes it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = lookupAppLocalizations(const Locale('en'));

  // The cheapest key derivation the app accepts.
  const fast = {'memory': 65536, 'iterations': 3, 'parallelism': 4};
  const password = 'temporary fixture passphrase';
  final when = DateTime.utc(2026, 1, 1).toIso8601String();
  final fixture = {
    'schema_version': 22,
    'identities': [
      {
        'id': 'demo',
        'label': 'Demo key',
        'username': 'demo',
        'authMethod': 'password',
        'createdAt': when,
        'updatedAt': when,
      },
      {
        'id': 'other',
        'label': 'Other key',
        'username': 'other',
        'authMethod': 'password',
        'createdAt': when,
        'updatedAt': when,
      },
    ],
    'secrets': {
      'demo': {'password': 'fixture only'},
      'other': {'password': 'fixture too'},
    },
  };

  late Directory dir;
  late File file;
  late AppDatabase db;
  late _RefusingKeychain vault;
  late SettingsService settings;
  late SyncDataService data;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('zest_restore_secrets_');
    final salt = SyncService.generateSalt();
    final sealed = await SyncService.encrypt(fixture, await SyncService.deriveKey(password, salt, params: fast), salt);
    final header = utf8.encode(jsonEncode(fast));
    file = File('${dir.path}${Platform.pathSeparator}fixture.zest')
      ..writeAsBytesSync([
        ...utf8.encode('ZEST'),
        3,
        header.length >> 8,
        header.length & 255,
        ...header,
        ...sealed,
      ]);
  });
  tearDownAll(() => dir.delete(recursive: true));

  setUp(() async {
    L10nGlobal.update(en);
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    vault = _RefusingKeychain({'identity_password_demo'});
    settings = SettingsService(await SharedPreferences.getInstance());
    data = memoryDataService(db, vault, settings);
  });
  tearDown(() => db.close());

  test('review: a password accepted by the identity editor survives an encrypted export and import', () async {
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = ReviewBackupFolder(dir.path);
    addTearDown(() => PathProviderPlatform.instance = previous);
    final identities = IdentityCrudNotifier(db.identitiesDao, IdentitySecretStore.forDatabase(db, vault), db.connectionsDao);
    final value = 'x' * 4097;
    final id = await identities.create(label: 'test identity', username: 'demo', authMethod: 'password', password: value);
    final key = 'identity_password_' + id;
    expect(vault.items[key], value);
    final backup = BackupService(data);
    final exported = await backup.exportBackup(password);
    expect(exported.success, isTrue);
    vault.items.remove(key);
    final result = await backup.importBackup(exported.filePath!, password);
    expect(await db.identitiesDao.getById(id), isNotNull);
    expect(result.success || result.partial, isTrue, reason: result.error);
    expect(result.partial || vault.items[key] == value, isTrue, reason: 'an omitted password needs a partial-restore warning');
  });

  test('a secret longer than a backup restores is refused where it is saved, and nothing is written', () async {
    final identities = IdentityCrudNotifier(db.identitiesDao, IdentitySecretStore.forDatabase(db, vault), db.connectionsDao);
    await expectLater(
      identities.create(
          label: 'test identity', username: 'demo', authMethod: 'password', password: 'x' * (kMaxIdentitySecretLength + 1)),
      throwsArgumentError,
    );
    expect(await db.identitiesDao.getAll(), isEmpty);
    expect(vault.items, isEmpty);
    // The longest one kept is accepted.
    final id = await identities.create(
        label: 'test identity', username: 'demo', authMethod: 'password', password: 'x' * kMaxIdentitySecretLength);
    await expectLater(identities.update(id: id, keyPassphrase: 'y' * (kMaxIdentitySecretLength + 1)), throwsArgumentError);
    expect(vault.items['identity_password_$id'], hasLength(kMaxIdentitySecretLength));
  });

  test('a secret past its bound in a backup is named in the partial-restore warning, never skipped quietly', () async {
    vault.refused.clear();
    final long = {
      ...fixture,
      'secrets': {
        'demo': {'password': 'x' * (kMaxIdentitySecretLength + 1)},
        'other': {'password': 'fixture too'},
      },
    };
    final salt = SyncService.generateSalt();
    final sealed = await SyncService.encrypt(long, await SyncService.deriveKey(password, salt, params: fast), salt);
    final header = utf8.encode(jsonEncode(fast));
    final longFile = File('${dir.path}${Platform.pathSeparator}long.zest')
      ..writeAsBytesSync([...utf8.encode('ZEST'), 3, header.length >> 8, header.length & 255, ...header, ...sealed]);
    final result = await BackupService(data).importBackup(longFile.path, password);
    expect(result.partial, isTrue);
    expect(result.secretsMissing, ['Demo key']);
    expect(vault.items['identity_password_other'], 'fixture too');
    expect(vault.items.containsKey('identity_password_demo'), isFalse);
    // Retry cannot keep it either: still named, never said to be done.
    final again = await BackupService(data).restoreMissingSecrets(longFile.path, password, result.secretsOwed);
    expect(again.success, isFalse);
    expect(again.secretsMissing, ['Demo key']);
  });

  test('a refused password makes a partial restore that names the key, and keeps what came back', () async {
    await settings.setSyncServerVersion(7);
    final result = await BackupService(data).importBackup(file.path, password);

    expect(await db.identitiesDao.getById('demo'), isNotNull, reason: 'the key itself is restored');
    expect(vault.items.containsKey('identity_password_demo'), isFalse);
    expect(vault.items.containsKey('identity_password_other'), isTrue);
    expect(result.success, isFalse, reason: 'the restore reported complete success despite a rejected credential');
    expect(result.partial, isTrue);
    expect(result.secretsOwed, {'identities/demo'});
    expect(result.secretsMissing, ['Demo key'], reason: 'by its label, never the secret');
    expect(result.recordCount, greaterThan(0));
    expect(result.error, en.backupPartialTitle);
    // Not sent by sync without its password: the next sync takes it again first.
    expect(await data.loadSecretsOwed(), {'identities/demo'});
    expect(settings.syncServerVersion, 0);
  });

  test('Retry writes the missing password from the backup once secure storage takes it', () async {
    final first = await BackupService(data).importBackup(file.path, password);
    expect(first.partial, isTrue);

    // Still refused: still owed, and named.
    final again = await BackupService(data).restoreMissingSecrets(file.path, password, first.secretsOwed);
    expect(again.success, isFalse);
    expect(again.secretsMissing, ['Demo key']);
    expect(again.detail, isNull, reason: 'secure storage refused it again: nothing about the file');
    expect(vault.items.containsKey('identity_password_demo'), isFalse);

    vault.refused.clear();
    final filled = await BackupService(data).restoreMissingSecrets(file.path, password, first.secretsOwed);
    expect(filled.success, isTrue);
    expect(vault.items['identity_password_demo'], 'fixture only');
    expect(await data.loadSecretsOwed(), isEmpty, reason: 'nothing waits for sync any more');
  });

  test('a backup no longer where it was is said so, to be picked again', () async {
    final first = await BackupService(data).importBackup(file.path, password);
    final moved = File('${dir.path}${Platform.pathSeparator}moved.zest');
    final gone = await BackupService(data)
        .restoreMissingSecrets('${dir.path}${Platform.pathSeparator}gone.zest', password, first.secretsOwed);
    expect(gone.fileGone, isTrue);
    expect(gone.error, en.backupPartialFileGone);
    expect(gone.secretsMissing, ['Demo key']);

    // Picked again from where it is now.
    file.copySync(moved.path);
    vault.refused.clear();
    final filled = await BackupService(data).restoreMissingSecrets(moved.path, password, first.secretsOwed);
    expect(filled.success, isTrue);
    expect(vault.items['identity_password_demo'], 'fixture only');
  });

  test('a file picked again that a password does not open asks for it', () async {
    final first = await BackupService(data).importBackup(file.path, password);
    final result = await BackupService(data).restoreMissingSecrets(file.path, 'not the password', first.secretsOwed);
    expect(result.success, isFalse);
    expect(result.passwordWrong, isTrue);
    expect(result.secretsOwed, first.secretsOwed);
    expect(result.detail, isNotNull);
  });

  test('a whole restore is a success, with nothing owed', () async {
    vault.refused.clear();
    final result = await BackupService(data).importBackup(file.path, password);
    expect(result.success, isTrue);
    expect(result.partial, isFalse);
    expect(await data.loadSecretsOwed(), isEmpty);
  });
}

/// Secure storage that refuses the names in [refused], as a locked or broken
/// keychain does, and keeps the rest in memory.
class _RefusingKeychain implements FlutterSecureStorage {
  _RefusingKeychain(this.refused);

  final Set<String> refused;
  final items = <String, String>{};

  @override
  dynamic noSuchMethod(Invocation call) {
    final key = call.namedArguments[#key] as String?;
    switch (call.memberName) {
      case #write:
        if (refused.contains(key)) return Future<void>.error(StateError('simulated unavailable keychain'));
        final value = call.namedArguments[#value] as String?;
        if (value == null) {
          items.remove(key);
        } else {
          items[key!] = value;
        }
        return Future<void>.value();
      case #delete:
        items.remove(key);
        return Future<void>.value();
      case #read:
        return Future<String?>.value(items[key]);
      case #readAll:
        return Future<Map<String, String>>.value(Map.of(items));
      case #containsKey:
        return Future<bool>.value(items.containsKey(key));
    }
    return super.noSuchMethod(call);
  }
}
