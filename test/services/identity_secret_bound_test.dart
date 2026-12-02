import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/services/identity_secret_store.dart';
import 'package:zestssh/services/ssh_cert/ssh_cert_service.dart';

/// A key's secret is held to the bound a backup or a sync restores (kMaxIdentitySecretLength)
/// wherever it is kept. Only creating and editing a key checked it: saving a password or a
/// passphrase at a connect, changing a key's passphrase and attaching a certificate kept one past
/// it, which a restore then refused (a key owed its secret for good) and a sync pull dropped.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  const storage = FlutterSecureStorage();
  final tooLong = 'x' * (kMaxIdentitySecretLength + 1);
  final longest = 'x' * kMaxIdentitySecretLength;

  Future<Map<String, String>> kept() => storage.readAll();

  test('the store of a personal key refuses a secret past the bound, and keeps nothing', () async {
    final secrets = IdentitySecretStore.forDatabase(db, storage);
    for (final secret in IdentitySecret.values) {
      await expectLater(secrets.write('k1', secret, tooLong), throwsArgumentError, reason: secret.name);
    }
    expect(await kept(), isEmpty);
    await secrets.write('k1', IdentitySecret.password, longest);
    expect(await secrets.read('k1', IdentitySecret.password), longest, reason: 'the longest one is kept');
  });

  test('the store of a team\'s key refuses one past the bound too', () async {
    final team = AppDatabase.forTesting(NativeDatabase.memory(), isOrchard: true);
    addTearDown(team.close);
    final secrets = IdentitySecretStore.forDatabase(team, storage);
    await expectLater(secrets.write('k1', IdentitySecret.passphrase, tooLong), throwsArgumentError);
    expect(await team.customSelect('SELECT * FROM orchard_secrets').get(), isEmpty);
  });

  test('a password or a passphrase saved at a connect is held to it', () async {
    final keys = IdentityCrudNotifier(db.identitiesDao, IdentitySecretStore.forDatabase(db, storage), db.connectionsDao);
    final id = await keys.create(label: 'deploy key', username: 'deploy', authMethod: 'password', password: 'demo-pass');
    await expectLater(keys.setPassword(id, tooLong), throwsArgumentError);
    await expectLater(keys.setKeyPassphrase(id, tooLong), throwsArgumentError);
    expect(await keys.getPassword(id), 'demo-pass', reason: 'what was kept stays');
    expect(await keys.getKeyPassphrase(id), isNull);
  });

  test('a certificate past the bound is not attached', () async {
    final certs = SshCertService(storage, secrets: IdentitySecretStore.forDatabase(db, storage));
    // Base64 makes four characters of every three bytes.
    final blob = Uint8List(kMaxIdentitySecretLength * 3 ~/ 4 + 3);
    await expectLater(certs.storeCertForIdentity('k1', blob), throwsArgumentError);
    expect(await kept(), isEmpty);
  });
}
