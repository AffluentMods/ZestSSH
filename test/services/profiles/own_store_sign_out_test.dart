import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/providers/account_sign_out.dart' show signOutAccountWith;
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/profile_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/sync_providers.dart';
import 'package:zestssh/services/account/device_sessions.dart';
import 'package:zestssh/services/account_secrets.dart';
import 'package:zestssh/services/google_desktop_oauth.dart' show KeychainGoogleTokenStore;
import 'package:zestssh/services/profiles/active_profile.dart';
import 'package:zestssh/services/profiles/keychain.dart';
import 'package:zestssh/services/profiles/profile_list.dart';
import 'package:zestssh/services/profiles/profile_manager.dart';
import 'package:zestssh/services/profiles/profile_preferences.dart';
import 'package:zestssh/services/secret_seal.dart';
import 'package:zestssh/services/sync/kept_sync.dart';
import 'package:zestssh/services/sync/sync_backend.dart';
import 'package:zestssh/services/sync/sync_provider_config.dart';
import 'package:zestssh/services/sync_service.dart';

import 'profile_world.dart';

class _Tier extends StateNotifier<bool> implements ProStatusNotifier, CloudSyncStatusNotifier {
  _Tier(super.has);

  @override
  Future<void> refresh() async {}

  @override
  void signedOut() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Devices implements DeviceSessionService {
  @override
  Future<void> signOutHere({Duration within = const Duration(seconds: 6)}) async {}

  @override
  Future<void> forget() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A store that says which kind the app's own is and counts what it is asked:
/// nothing here reaches a real one.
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
    return const SyncStatus(hasData: false, version: 0, blobSize: 0);
  }
}

/// A store of one's own stays the store through a sign-out and a sign-in on a
/// computer (a reported problem, 5.3.0, macOS: "I've switched it to my Google
/// Drive, and that works, but if I log out and back in, it makes me set up
/// sync again and defaults to your cloud for sync"). The choice, sync's keys
/// and its setup are the account's profile's, locked at the sign-out and
/// opened again at the sign-in, and were all still there; what the app held
/// in memory was the hosted default, never read again after a change of
/// profile (sync_store_after_profile_change_test.dart). Here the whole way:
/// the person's own Sign out, guest data, the same account or another one
/// signing in.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // (Two profiles' databases are open side by side at each change.)
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late ProfileWorld world;
  late Future<void> Function(String) endBefore;
  setUp(() async {
    world = await ProfileWorld.create();
    endBefore = ProfileController.endSession;
    ProfileController.endSession = (_) async {};
  });
  tearDown(() async {
    ProfileController.endSession = endBefore;
    await world.dispose();
  });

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
  };
  final none = {for (final name in keys.keys) name: null};

  /// Guest data on screen, as a computer starts. [juiced]: the account's plan
  /// includes ZestSSH Cloud.
  Future<(ProfileManager, ProviderContainer, ProfileController)> computer({bool juiced = false}) async {
    final manager = world.launch();
    await manager.start();
    final guest = await manager.openCurrent();
    SecretSeal.openTree = guest;
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(ProfilePreferences.instance!),
      secureStorageProvider.overrideWithValue(ProfileKeychain(world.device)),
      isProProvider.overrideWith((ref) => _Tier(juiced)),
      isCloudSyncProvider.overrideWith((ref) => _Tier(juiced)),
      deviceSessionServiceProvider.overrideWithValue(_Devices()),
    ]);
    c.read(databaseSessionProvider.notifier).seed(guest);
    addTearDown(c.dispose);
    return (manager, c, c.read(profileControllerProvider));
  }

  /// A browser sign-in of [uid] from what is on screen, with its session
  /// written, as storeDesktopSession does.
  Future<void> signIn(ProviderContainer c, ProfileController profiles, String uid) async {
    final label = '$uid@example.com';
    await profiles.openForAccount(uid: uid, label: label, bearer: 'fresh-$uid');
    final store = c.read(secureStorageProvider);
    await AccountSecret.sessionToken.write(store, 'session-of-$uid');
    await store.write(key: 'session_uid', value: uid);
    await store.write(key: 'session_email', value: label);
    c.read(desktopSessionProvider.notifier).state = UserProfile(uid: uid, email: label);
    await profiles.sessionKept();
  }

  /// The person on screen chooses [store] in the storage screen and sets sync
  /// up on it.
  Future<void> setUpSyncOn(ProviderContainer c, SyncProviderConfig store) async {
    final choice = c.read(syncProviderConfigProvider.notifier);
    await choice.ensureLoaded();
    await choice.save(store);
    final keychain = c.read(secureStorageProvider);
    for (final key in keys.entries) {
      await keychain.write(key: key.key, value: key.value);
    }
    await c.read(syncSetupStateServiceProvider).markCompleteViaJoin(salt: List.filled(16, 3));
    expect(await c.read(syncSetupStateServiceProvider).isSyncActive(), isTrue);
  }

  Future<SyncProviderConfig> storeOf(ProviderContainer c) async {
    await c.read(syncProviderConfigProvider.notifier).ensureLoaded();
    expect(c.read(syncProviderConfigProvider.notifier).unknown, isFalse);
    return c.read(syncProviderConfigProvider);
  }

  String said(SyncProviderConfig config) => jsonEncode(config.toJson());

  Future<Map<String, String?>> keysOf(ProviderContainer c) async => {
        for (final name in keys.keys) name: await c.read(secureStorageProvider).read(key: name),
      };

  Future<bool> syncOn(ProviderContainer c) => c.read(syncSetupStateServiceProvider).isSyncActive();

  /// What the end of the sign-in of [uid] does about sync, as the app asks it,
  /// with a stand-in for the store.
  Future<(SyncAfterSignIn, _Store)> endOfSignIn(ProviderContainer c, String uid) async {
    final store = _Store((await storeOf(c)).kind);
    final next = await syncAfterSignIn(
      uid: uid,
      kept: c.read(keptSyncProvider),
      setup: c.read(syncSetupStateServiceProvider),
      settings: c.read(settingsServiceProvider),
      backend: () => store,
    );
    return (next, store);
  }

  Future<void> close(ProviderContainer c) => c.read(databaseSessionProvider)!.close();

  for (final own in [drive, webdav, s3]) {
    test('the same account signs back in: its store is still ${own.kind.name}, sync is on, and nothing is asked',
        () async {
      final (manager, c, profiles) = await computer(juiced: true);
      await signIn(c, profiles, 'alex');
      final alex = manager.list.byUid('alex')!.id;
      await setUpSyncOn(c, own);
      // The computer's own sign-in to Google Drive (GoogleDesktopOAuth), kept
      // apart from the account's.
      const driveSignIn = KeychainGoogleTokenStore.syncKey;
      if (own.kind == SyncBackendKind.googleDrive) {
        await c.read(secureStorageProvider).write(key: driveSignIn, value: 'made-up sign-in to Drive');
      }

      await signOutAccountWith(c.read);
      expect(manager.list.byId(alex)!.state, ProfileState.locked);
      expect(await c.read(secureStorageProvider).read(key: driveSignIn), isNull, reason: 'guest data has no use of it');
      expect(manager.currentEntry!.uid, isNull, reason: 'guest data is on screen');
      // Nobody signs in: guest data has chosen no store and syncs nothing, and
      // nothing of the account's sync can be read from it.
      expect((await storeOf(c)).kind, SyncBackendKind.zestServer, reason: 'what stands for nothing chosen');
      expect(await syncOn(c), isFalse);
      expect(await keysOf(c), none);
      expect(await c.read(secureStorageProvider).read(key: AccountSecret.syncStore.slot), isNull);

      await signIn(c, profiles, 'alex');
      expect(manager.currentEntry!.id, alex, reason: 'its own profile, opened again');
      expect(said(await storeOf(c)), said(own), reason: 'it was ZestSSH Cloud, the default');
      expect(c.read(syncBackendProvider).kind, own.kind, reason: 'what sync and the storage screen go by');
      expect(c.read(syncIsBringYourOwnProvider), isTrue);
      expect(await syncOn(c), isTrue);
      expect(await keysOf(c), keys);
      if (own.kind == SyncBackendKind.googleDrive) {
        expect(await c.read(secureStorageProvider).read(key: driveSignIn), 'made-up sign-in to Drive',
            reason: 'a sign-out of the account does not end the sign-in to Drive: nothing to connect again');
      }
      final (next, store) = await endOfSignIn(c, 'alex');
      expect(next, SyncAfterSignIn.nothing);
      expect(store.asked, 0, reason: 'ZestSSH Cloud is asked nothing about a store of one\'s own');
      expect(c.read(accountTurnSyncOnRequestProvider), isFalse);

      // And once more: with ZestSSH Cloud standing for it, this sign-out took
      // the keys of the person's own store for ZestSSH Cloud's and deleted them.
      await signOutAccountWith(c.read);
      await signIn(c, profiles, 'alex');
      expect(said(await storeOf(c)), said(own));
      expect(await syncOn(c), isTrue);
      expect(await keysOf(c), keys);
      await close(c);
    });
  }

  test('another account signs in: it finds no store, no setup and no key of the one before, and the first finds '
      'its own again after', () async {
    final (manager, c, profiles) = await computer(juiced: true);
    await signIn(c, profiles, 'alex');
    final alex = manager.list.byUid('alex')!.id;
    await setUpSyncOn(c, webdav);
    await signOutAccountWith(c.read);

    await signIn(c, profiles, 'sam');
    final sam = manager.list.byUid('sam')!.id;
    expect(sam, isNot(alex), reason: 'a profile of its own');
    final store = await storeOf(c);
    expect(store.kind, SyncBackendKind.zestServer, reason: 'nothing chosen yet');
    expect(store.webdavUrl, isNull);
    expect(store.webdavPassword, isNull);
    expect(await syncOn(c), isFalse);
    expect(await keysOf(c), none, reason: "no key of Alex's is there to sync Sam's ZestSSH Cloud with");
    expect(await AccountSecret.keptSync.read(c.read(secureStorageProvider)), isNull);
    expect(world.rawNames(sam).where((name) => name.contains('sync_dek') || name.contains('sync_salt')), isEmpty);
    // Its sign-in ends as any account's on a device that is not in its sync:
    // ZestSSH Cloud is asked whether it keeps data there, with no key at hand.
    final (next, asked) = await endOfSignIn(c, 'sam');
    expect(asked.kind, SyncBackendKind.zestServer);
    expect(next, SyncAfterSignIn.nothing, reason: 'the stand-in holds no data');
    expect(await keysOf(c), none);
    // Alex's are where they were, under the names of Alex's locked profile.
    expect(world.rawNames(alex), contains('${KeychainPrefix.of(alex)}sync_dek'));
    expect(manager.list.byId(alex)!.state, ProfileState.locked);

    // Sam chooses a store of their own; neither sees the other's.
    await setUpSyncOn(c, s3);
    await signOutAccountWith(c.read);
    await signIn(c, profiles, 'alex');
    expect(said(await storeOf(c)), said(webdav));
    expect(await syncOn(c), isTrue);
    expect(await keysOf(c), keys);
    await signOutAccountWith(c.read);
    await signIn(c, profiles, 'sam');
    expect(said(await storeOf(c)), said(s3));
    await close(c);
  });

  test('two accounts signed in, switched between: each syncs with its own store', () async {
    final (manager, c, profiles) = await computer();
    await signIn(c, profiles, 'alex');
    await setUpSyncOn(c, webdav);
    await profiles.nextSignInIs(mine: true);
    await signIn(c, profiles, 'sam');
    expect((await storeOf(c)).kind, SyncBackendKind.zestServer);
    await setUpSyncOn(c, drive);

    await profiles.switchTo(manager.list.byUid('alex')!.id);
    expect(said(await storeOf(c)), said(webdav));
    expect(c.read(syncBackendProvider).kind, SyncBackendKind.webdav);
    await profiles.switchTo(manager.list.byUid('sam')!.id);
    expect(said(await storeOf(c)), said(drive));
    expect(c.read(syncBackendProvider).kind, SyncBackendKind.googleDrive);
    await profiles.switchToGuest();
    expect((await storeOf(c)).kind, SyncBackendKind.zestServer);
    expect(await syncOn(c), isFalse);
    await close(c);
  });

  test("ZestSSH Cloud's sync is still forgotten at the sign-out: the same account finds no key, and is asked again",
      () async {
    final (manager, c, profiles) = await computer(juiced: true);
    await signIn(c, profiles, 'alex');
    final alex = manager.list.byUid('alex')!.id;
    await setUpSyncOn(c, const SyncProviderConfig.zestServer());
    await c.read(settingsServiceProvider).setSyncTurnOnAsked(true);

    await signOutAccountWith(c.read);
    expect(world.rawNames(alex).where((name) => name.endsWith('.sync_dek') || name.endsWith('.sync_salt')), isEmpty,
        reason: 'deleted before the profile locked');

    await signIn(c, profiles, 'alex');
    expect((await storeOf(c)).kind, SyncBackendKind.zestServer);
    expect(await syncOn(c), isFalse);
    expect(await keysOf(c), none);
    expect(c.read(settingsServiceProvider).syncTurnOnAsked, isFalse, reason: 'the next sign-in is asked');
    final (_, asked) = await endOfSignIn(c, 'alex');
    expect(asked.asked, greaterThan(0), reason: 'ZestSSH Cloud is asked whether the account syncs there');
    await close(c);
  });

  test('signed out from another device: ZestSSH Cloud\'s sync comes back for the same account alone, and a store of '
      'one\'s own never left', () async {
    final (_, c, profiles) = await computer(juiced: true);
    await signIn(c, profiles, 'alex');
    await setUpSyncOn(c, const SyncProviderConfig.zestServer());
    await signOutAccountWith(c.read, signedOutElsewhere: true);
    await signIn(c, profiles, 'alex');
    expect(await keysOf(c), none, reason: 'set aside, not where sync looks');
    final (next, _) = await endOfSignIn(c, 'alex');
    expect(next, SyncAfterSignIn.resumed);
    expect(await keysOf(c), keys);
    expect(await syncOn(c), isTrue);
    await close(c);
  });
}
