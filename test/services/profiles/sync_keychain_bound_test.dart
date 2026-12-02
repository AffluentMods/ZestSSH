import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/services/profiles/active_profile.dart';
import 'package:zestssh/services/profiles/keychain.dart';

/// The app's sync and backup service reads and writes the secrets of the profile whose database it
/// is built for, to the end of what it is doing, even where another profile is put on screen
/// meanwhile (a sign-out from elsewhere, an unprompted change of profile). (It followed whichever
/// profile was on screen at each call: a restore still running wrote the rest of its secrets under the
/// next profile's names, and a gather read none and sent keys as having no secret.)
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final alex = ActiveProfile(id: 'aaaa1111', dir: Directory('profiles/aaaa1111'));
  final demo = ActiveProfile(id: 'bbbb2222', dir: Directory('profiles/bbbb2222'));

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
  });
  tearDown(Profiles.debugReset);

  test("a gather and a restore under way keep to their profile's keychain when another profile comes on screen",
      () async {
    const device = FlutterSecureStorage();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    Profiles.bind(alex);
    final keychain = ProfileKeychain(device, tree: () => db);
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(await SharedPreferences.getInstance()),
      treeDatabaseProvider.overrideWithValue(db),
      secureStorageProvider.overrideWithValue(keychain),
      currentUserProvider.overrideWith((ref) => null),
    ]);
    addTearDown(c.dispose);
    await db.into(db.identities).insert(IdentitiesCompanion.insert(
        id: 'k1', label: 'deploy key', username: 'deploy', authMethod: 'password', createdAt: DateTime.utc(2026, 10, 1)));
    await keychain.write(key: 'identity_password_k1', value: 'made-up password');
    final service = c.read(syncDataServiceProvider);

    // Another profile is put on screen while the work bound to this database runs.
    Profiles.bind(demo);
    final blob = await service.gatherAll();
    expect(((blob['secrets'] as Map)['k1'] as Map?)?['password'], 'made-up password',
        reason: 'read under the next profile, the key went out as having no password');

    await db.delete(db.identities).go();
    final result = await service.restoreAll({
      ...blob,
      'identities': [
        ...blob['identities'] as List,
        {
          'id': 'k2',
          'label': 'second key',
          'username': 'alex',
          'authMethod': 'password',
          'createdAt': DateTime.utc(2026, 10, 2).toIso8601String(),
        },
      ],
      'secrets': {
        ...blob['secrets'] as Map,
        'k2': {'password': 'another made-up password'},
      },
    }, asBackup: true);
    expect(result.success, isTrue);
    final names = (await device.readAll()).keys;
    expect(names, contains(KeychainNames.full(alex.id, null, 'identity_password_k2')),
        reason: "written under this profile's names");
    expect(names.where((n) => n.startsWith(demo.prefix)), isEmpty, reason: "nothing under the other profile's");
  });
}
