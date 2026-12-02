import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/services/hardware_backed_vault.dart';
import 'package:zestssh/services/security_lock_service.dart';
import 'package:zestssh/services/vault_slot_service.dart';

/// A vault whose turning off is where the app is stopped: what is in the
/// storage then is what the next start finds.
class _StoppedAfterTurningOff extends VaultSlotService {
  _StoppedAfterTurningOff(super.secure);

  @override
  Future<void> disableLock(String dbKeyHex) async {
    await super.disableLock(dbKeyHex);
    throw StateError('the app was stopped here');
  }
}

/// A hardware-backed key kept in memory, counting each time it is read (on a phone, each read is a
/// prompt for the device's own sign-in).
class _Hardware implements HardwareBackedVault {
  Uint8List? key;
  int reads = 0;

  @override
  Future<bool> isAvailable() async => true;
  @override
  Future<Uint8List> generateAndStore() async => key = Uint8List.fromList(List.filled(32, 9));
  @override
  Future<Uint8List> read() async {
    reads++;
    return key!;
  }

  @override
  Future<void> delete() async => key = null;
}

/// With the encrypting lock on, the PIN is checked against the vault's own
/// PIN slot, and no cheaper hash of it is kept beside it (found
/// in a security review): the app lock's hash (Argon2id at
/// 4 MB) lay in the same storage as the vault's slot (64 MB on a computer),
/// so a copy of that storage gave the PIN up sixteen times sooner, and the
/// PIN opened the vault.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = FlutterSecureStorage();
  const pinHash = 'security_pin_hash';

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('the vault is what the PIN is checked against; a hash left from before goes once the PIN is right', () async {
    final service = SecurityLockService(storage, LocalAuthentication());
    await service.setPin('482915');
    expect(await storage.read(key: pinHash), isNotNull, reason: 'the app lock alone keeps its hash');
    await VaultSlotService(storage).enableLock(dbKeyHex: 'ab' * 32, pin: '482915');

    expect(await service.verifyPin('000000'), isFalse);
    expect(service.failedAttempts, 1, reason: 'a wrong PIN counts toward the lockout as before');
    expect(await storage.read(key: pinHash), isNotNull, reason: 'kept until the PIN is right');
    expect(await service.verifyPin('482915'), isTrue);
    expect(service.failedAttempts, 0);
    expect(await storage.read(key: pinHash), isNull);
    expect(await service.hasPinConfigured(), isTrue, reason: 'the vault has the PIN');

    await service.setPin('135792');
    expect(await storage.read(key: pinHash), isNull, reason: 'no hash beside the vault');
  });

  test('turning the encrypting lock on drops the hash; turning it off brings it back for the app lock', () async {
    SharedPreferences.setMockInitialValues(const {});
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(await SharedPreferences.getInstance()),
    ]);
    addTearDown(container.dispose);
    container.read(databaseSessionProvider.notifier).seed(db);
    final service = container.read(securityLockServiceProvider);
    await service.setPin('482915');
    final lock = container.read(isAppLockedProvider.notifier);

    await lock.enableEncryptingLock(pin: '482915');
    expect(await storage.read(key: pinHash), isNull);
    expect(await service.verifyPin('482915'), isTrue);
    expect(await service.verifyPin('482916'), isFalse);

    await lock.disableEncryptingLock('482915');
    expect(await storage.read(key: pinHash), isNotNull);
    expect(await service.verifyPin('482915'), isTrue);
    expect(await service.verifyPin('482916'), isFalse);
  });

  // Turning the encrypting lock off unwrapped the vault with the PIN it was
  // given, outside the count the lock screen keeps: a wrong PIN there was not
  // counted, and during a wait a right one still turned the lock off.
  test('wrong PINs as the encrypting lock is turned off count toward the wait, as at the lock screen', () async {
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    ProviderContainer started() {
      final c = ProviderContainer(overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
      addTearDown(c.dispose);
      c.read(databaseSessionProvider.notifier).seed(db);
      return c;
    }

    final before = started();
    await before.read(securityLockServiceProvider).setPin('482915');
    await before.read(isAppLockedProvider.notifier).enableEncryptingLock(pin: '482915');
    // The app started again after eight wrong PINs at the lock screen.
    await storage.write(key: 'pin_failed_attempts', value: '8');
    final container = started();
    final service = container.read(securityLockServiceProvider);
    final lock = container.read(isAppLockedProvider.notifier);

    await expectLater(lock.disableEncryptingLock('000000'), throwsA(isA<VaultLockedException>()));
    expect(service.failedAttempts, 9, reason: 'counted as a wrong PIN at the lock screen is');
    expect(service.isLockedOut, isFalse);
    await expectLater(lock.disableEncryptingLock('000001'), throwsA(isA<VaultLockedException>()));
    expect(service.failedAttempts, 10);
    expect(service.isLockedOut, isTrue, reason: 'the tenth wrong PIN starts the wait');

    // During the wait even the right PIN turns nothing off, and is not counted.
    await expectLater(lock.disableEncryptingLock('482915'), throwsA(isA<VaultLockedException>()));
    expect(service.failedAttempts, 10);
    expect(await VaultSlotService(storage).isEnabled(), isTrue, reason: 'the encrypting lock is still on');
    expect(await service.verifyPin('482915'), isFalse, reason: 'the lock screen waits too');
  });

  test('turning the encrypting lock off with the hardware layer on checks the PIN before the hardware key is asked '
      'for', () async {
    SharedPreferences.setMockInitialValues(const {});
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final hardware = _Hardware();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(await SharedPreferences.getInstance()),
      hardwareVaultServiceProvider.overrideWithValue(hardware),
    ]);
    addTearDown(container.dispose);
    container.read(databaseSessionProvider.notifier).seed(db);
    final service = container.read(securityLockServiceProvider);
    await service.setPin('482915');
    final lock = container.read(isAppLockedProvider.notifier);
    await lock.enableEncryptingLock(pin: '482915');
    await lock.enableHardwareBinding();

    await expectLater(lock.disableEncryptingLock('000000'), throwsA(isA<VaultLockedException>()));
    expect(hardware.reads, 0, reason: 'a wrong PIN asks nothing of the device');
    expect(service.failedAttempts, 1);

    await lock.disableEncryptingLock('482915');
    expect(hardware.reads, 1);
    expect(hardware.key, isNull, reason: 'the hardware key goes with the lock');
    expect(await VaultSlotService(storage).isEnabled(), isFalse);
    expect(await storage.read(key: pinHash), isNotNull);
    expect(await service.verifyPin('482915'), isTrue);
    expect(await service.verifyPin('482916'), isFalse);
  });

  test('the app stopped while the encrypting lock is turned off still opens with the PIN', () async {
    SharedPreferences.setMockInitialValues(const {});
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(await SharedPreferences.getInstance()),
      vaultSlotServiceProvider.overrideWithValue(_StoppedAfterTurningOff(storage)),
    ]);
    addTearDown(container.dispose);
    container.read(databaseSessionProvider.notifier).seed(db);
    await container.read(securityLockServiceProvider).setPin('482915');
    final lock = container.read(isAppLockedProvider.notifier);
    await lock.enableEncryptingLock(pin: '482915');
    expect(await storage.read(key: pinHash), isNull);

    // Stopped just after the vault went: as the next start finds the storage.
    await expectLater(lock.disableEncryptingLock('482915'), throwsStateError);
    expect(await VaultSlotService(storage).isEnabled(), isFalse, reason: 'the vault is gone');
    final next = SecurityLockService(storage, LocalAuthentication());
    expect(await next.verifyPin('482916'), isFalse);
    expect(await next.verifyPin('482915'), isTrue, reason: 'the app lock opens with the PIN');
    expect(await next.hasPinConfigured(), isTrue);
  });
}
