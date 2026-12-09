import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/profile_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/sync_providers.dart';
import 'package:zestssh/services/secret_seal.dart';
import 'package:zestssh/services/sync/kept_sync.dart';
import 'package:zestssh/services/sync/sync_backend.dart';
import 'package:zestssh/services/sync/sync_provider_config.dart';
import 'package:zestssh/services/sync_service.dart';

import '../services/profiles/profile_world.dart' show MemoryKeychain;

class _Tier extends StateNotifier<bool> implements ProStatusNotifier, CloudSyncStatusNotifier {
  _Tier(super.has);

  @override
  Future<void> refresh() async {}

  @override
  void signedOut() => state = false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A keychain whose reads of the kept sync store wait until the test lets each
/// one end, with what it is to say.
class _Waiting extends MemoryKeychain {
  _Waiting(super.initial);

  final reads = <Completer<String?>>[];

  @override
  dynamic noSuchMethod(Invocation i) {
    if (i.memberName == #read && i.namedArguments[#key] == 'sync_backend_config') {
      final read = Completer<String?>();
      reads.add(read);
      return read.future;
    }
    return super.noSuchMethod(i);
  }
}

/// A store that says which kind it is and counts what it is asked: nothing
/// here reaches a real one.
class _Store extends Fake implements SyncBackend {
  _Store(this.kind);

  @override
  final SyncBackendKind kind;
  var asked = 0;

  @override
  Future<void> verifyEntitlement() async => asked++;

  @override
  Future<SyncStatus> getStatus() async {
    asked++;
    return const SyncStatus(hasData: true, version: 3, blobSize: 2048);
  }
}

/// The store sync uses is read again for the profile that opens (a reported
/// problem, 5.3.0, macOS: "if I log out and back in, it makes me set up sync
/// again and defaults to your cloud"). A change of profile on a computer
/// builds every provider again, and Riverpod keeps the notifier's object
/// through it: its load counted as done, so the hosted default it starts
/// from stood for the rest of the run, for whoever signed in, switched or
/// signed out. Sync then went to ZestSSH Cloud with the keys of the person's
/// own store, the storage screen opened on ZestSSH Cloud, and choosing their
/// own store again there took sync apart as a change of store does.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const drive = SyncProviderConfig(kind: SyncBackendKind.googleDrive);
  const webdav = SyncProviderConfig(
    kind: SyncBackendKind.webdav,
    webdavUrl: 'https://dav.example.com/zest',
    webdavUsername: 'alex',
    webdavPassword: 'dav-pass-demo',
  );
  const s3 = SyncProviderConfig(
    kind: SyncBackendKind.s3,
    s3Endpoint: 'https://s3.example.com',
    s3Region: 'us-east-1',
    s3Bucket: 'zest-demo',
    s3AccessKeyId: 'demo-key',
    s3SecretAccessKey: 'demo-secret',
  );
  final keys = {
    'sync_dek': base64Encode(List.filled(32, 7)),
    'sync_verification_hash': base64Encode(List.filled(32, 9)),
    'sync_salt': base64Encode(List.filled(16, 3)),
    'sync_setup_step': 'complete',
    'sync_setup_complete': 'true',
  };

  late AppDatabase db;
  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    SecretSeal.openTree = null;
  });
  tearDown(() async {
    SecretSeal.openTree = null;
    await db.close();
  });

  Future<ProviderContainer> app(FlutterSecureStorage keychain, {bool juiced = false}) async {
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(await SharedPreferences.getInstance()),
      secureStorageProvider.overrideWithValue(keychain),
      isProProvider.overrideWith((ref) => _Tier(juiced)),
      isCloudSyncProvider.overrideWith((ref) => _Tier(juiced)),
    ]);
    addTearDown(c.dispose);
    c.read(databaseSessionProvider.notifier).seed(db);
    return c;
  }

  String stored(SyncProviderConfig config) => jsonEncode(config.toJson());

  for (final own in [drive, webdav, s3]) {
    test('after a change of profile the store is the one kept for the profile open now (${own.kind.name})', () async {
      final keychain = MemoryKeychain({'sync_backend_config': stored(own), ...keys});
      final c = await app(keychain);
      final store = c.read(syncProviderConfigProvider.notifier);
      await store.ensureLoaded();
      expect(c.read(syncProviderConfigProvider).kind, own.kind);

      // The same person back (a sign-out and a sign-in, a switch away and back).
      refreshPersonState(c);
      await c.read(syncProviderConfigProvider.notifier).ensureLoaded();
      expect(stored(c.read(syncProviderConfigProvider)), stored(own), reason: 'the hosted default stood in its place');
      expect(c.read(syncBackendProvider).kind, own.kind, reason: 'sync went to ZestSSH Cloud with this store\'s keys');
      expect(c.read(syncIsBringYourOwnProvider), isTrue);
      expect(c.read(syncStoreKnownHostedProvider), isFalse);
      expect(await c.read(syncSetupStateServiceProvider).isSyncActive(), isTrue);

      // Someone who chose nothing (guest data, another account): no store of
      // the person before is theirs.
      keychain.kept.clear();
      refreshPersonState(c);
      await c.read(syncProviderConfigProvider.notifier).ensureLoaded();
      expect(c.read(syncProviderConfigProvider).kind, SyncBackendKind.zestServer);
      expect(c.read(syncProviderConfigProvider).webdavPassword, isNull);
      expect(c.read(syncProviderConfigProvider).s3SecretAccessKey, isNull);
    });
  }

  test('a store chosen after a change of profile is kept, and is the one read at the next', () async {
    final keychain = MemoryKeychain();
    final c = await app(keychain);
    await c.read(syncProviderConfigProvider.notifier).ensureLoaded();
    refreshPersonState(c);
    await c.read(syncProviderConfigProvider.notifier).save(webdav);
    await c.read(syncProviderConfigProvider.notifier).ensureLoaded();
    expect(c.read(syncProviderConfigProvider).kind, SyncBackendKind.webdav, reason: 'a late read wrote over the choice');
    refreshPersonState(c);
    await c.read(syncProviderConfigProvider.notifier).ensureLoaded();
    expect(stored(c.read(syncProviderConfigProvider)), stored(webdav));
  });

  test('a read that waited through a change of profile says nothing of the next person, and takes none of their '
      'sync apart', () async {
    final keychain = _Waiting(keys);
    final c = await app(keychain);
    final first = c.read(syncProviderConfigProvider.notifier).ensureLoaded();
    await pumpEventQueue();
    expect(keychain.reads, hasLength(1), reason: 'the read for the person before is under way');

    refreshPersonState(c);
    final second = c.read(syncProviderConfigProvider.notifier).ensureLoaded();
    await pumpEventQueue();
    expect(keychain.reads, hasLength(2), reason: 'read again for the profile open now');
    // A sign-out made while the store was not known owes sync's keys.
    await c.read(settingsServiceProvider).setSyncDisconnectOwed('');

    // The read for the person before ends with none kept, which stands for
    // ZestSSH Cloud.
    keychain.reads[0].complete(null);
    await first;
    await pumpEventQueue();
    expect(keychain.kept['sync_dek'], keys['sync_dek'], reason: "taken for ZestSSH Cloud's, the keys of the next person went");
    expect(keychain.kept['sync_setup_complete'], 'true');

    keychain.reads[1].complete(stored(webdav));
    await second;
    expect(c.read(syncProviderConfigProvider).kind, SyncBackendKind.webdav);
    expect(c.read(syncProviderConfigProvider.notifier).unknown, isFalse);
    expect(keychain.kept['sync_dek'], keys['sync_dek'], reason: "a store of one's own keeps its keys");
    expect(c.read(settingsServiceProvider).syncDisconnectOwed, isNull);
  });

  test('a read for the person before that fails does not make the next person\'s store unknown', () async {
    final keychain = _Waiting(keys);
    final c = await app(keychain);
    final first = c.read(syncProviderConfigProvider.notifier).ensureLoaded();
    await pumpEventQueue();
    refreshPersonState(c);
    final second = c.read(syncProviderConfigProvider.notifier).ensureLoaded();
    await pumpEventQueue();
    keychain.reads[1].complete(stored(s3));
    await second;
    keychain.reads[0].completeError(StateError('the keychain did not answer'));
    await first;
    await pumpEventQueue();
    expect(c.read(syncProviderConfigProvider.notifier).unknown, isFalse);
    expect(c.read(syncStoreUnreadProvider), isNull);
    expect(c.read(syncProviderConfigProvider).kind, SyncBackendKind.s3);
    expect(c.read(syncBackendProvider).kind, SyncBackendKind.s3);
  });

  // "Now that I have a bought license, it looks like it wants to sync to your
  // cloud": a plan that includes ZestSSH Cloud moves nobody to it.
  for (final own in [drive, webdav, s3]) {
    test('a plan with ZestSSH Cloud arriving leaves a store of one\'s own the store, and asks nothing '
        '(${own.kind.name})', () async {
      final keychain = MemoryKeychain({'sync_backend_config': stored(own), ...keys});
      final c = await app(keychain, juiced: true);
      await c.read(syncProviderConfigProvider.notifier).ensureLoaded();
      // The profile opens with the plan there (a sign-in), as the app does it.
      refreshPersonState(c);
      await c.read(syncProviderConfigProvider.notifier).ensureLoaded();
      expect(c.read(isCloudSyncProvider), isTrue);
      await c.read(isCloudSyncProvider.notifier).refresh();
      expect(stored(c.read(syncProviderConfigProvider)), stored(own));
      expect(keychain.kept['sync_backend_config'], stored(own), reason: 'nothing wrote ZestSSH Cloud over the choice');

      final asked = _Store(c.read(syncBackendProvider).kind);
      final settings = c.read(settingsServiceProvider);
      final next = await syncAfterSignIn(
        uid: 'alex',
        kept: c.read(keptSyncProvider),
        setup: c.read(syncSetupStateServiceProvider),
        settings: settings,
        backend: () => asked,
      );
      expect(next, SyncAfterSignIn.nothing);
      expect(asked.kind, own.kind);
      expect(asked.asked, 0, reason: 'ZestSSH Cloud was asked whether the account syncs there');
      expect(settings.syncTurnOnAsked, isFalse, reason: 'the question about ZestSSH Cloud was not spent on it either');
      expect(c.read(accountTurnSyncOnRequestProvider), isFalse);
      expect(keychain.kept['sync_dek'], keys['sync_dek']);
      expect(await c.read(syncSetupStateServiceProvider).isSyncActive(), isTrue);
    });
  }
}
