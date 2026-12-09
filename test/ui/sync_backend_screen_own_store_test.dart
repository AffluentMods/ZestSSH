import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/profile_providers.dart';
import 'package:zestssh/providers/sync_providers.dart';
import 'package:zestssh/services/auto_sync_service.dart';
import 'package:zestssh/services/sync/sync_backend.dart';
import 'package:zestssh/services/sync/sync_provider_config.dart';
import 'package:zestssh/ui/screens/settings/sync_backend_screen.dart';

import '../services/profiles/profile_world.dart' show MemoryKeychain;

/// Sync's own service, as far as taking sync apart asks it: its keys go from
/// the keychain, as the real one's do (sync_disconnect_test.dart).
class _Sync extends Fake implements AutoSyncService {
  _Sync(this.keychain);

  final MemoryKeychain keychain;

  @override
  void stopAutoSync() {}

  @override
  Future<void> clearSyncCredentials() async {
    await keychain.delete(key: 'sync_dek');
    await keychain.delete(key: 'sync_verification_hash');
  }

  @override
  void resetFailures() {}
}

/// The storage screen opens on the store that was chosen, after a change of
/// profile too (a reported problem, 5.3.0: after a sign-out and a sign-in on a
/// computer it opened on ZestSSH Cloud for someone who syncs with Google
/// Drive, and choosing Google Drive again there was a change of store, which
/// takes sync apart to be set up again).
void main() {
  const drive = SyncProviderConfig(kind: SyncBackendKind.googleDrive);
  const webdav = SyncProviderConfig(
    kind: SyncBackendKind.webdav,
    webdavUrl: 'https://dav.northwind.example/zest',
    webdavUsername: 'demo',
    webdavPassword: 'demo-pass-for-tests',
    webdavPath: '/zest',
  );
  const s3 = SyncProviderConfig(
    kind: SyncBackendKind.s3,
    s3Endpoint: 'https://s3.northwind.example',
    s3Region: 'us-east-1',
    s3Bucket: 'zest-demo',
    s3AccessKeyId: 'demo-key',
    s3SecretAccessKey: 'demo-secret',
  );

  for (final own in [drive, webdav, s3]) {
    testWidgets('after a sign-out and a sign-in it opens on ${own.kind.name}, as chosen, with its settings',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 1700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final keychain = MemoryKeychain({
        'sync_backend_config': jsonEncode(own.toJson()),
        'sync_setup_step': 'complete',
        'sync_setup_complete': 'true',
      });
      await tester.pumpWidget(ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          secureStorageProvider.overrideWithValue(keychain),
          isSignedInProvider.overrideWithValue(true),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => SyncBackendScreen.showModal(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      final c = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
      await c.read(syncProviderConfigProvider.notifier).ensureLoaded();
      expect(c.read(syncProviderConfigProvider).kind, own.kind);

      // The sign-out and the sign-in: the profile is opened again, and every
      // provider built again for it.
      refreshPersonState(c);
      await tester.pump();
      await c.read(syncProviderConfigProvider.notifier).ensureLoaded();

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byType(SyncBackendScreen), findsOneWidget);
      final picked = tester.widget<RadioGroup<SyncBackendKind>>(find.byType(RadioGroup<SyncBackendKind>));
      expect(picked.groupValue, own.kind, reason: 'it opened on ZestSSH Cloud');
      if (own.kind == SyncBackendKind.webdav) expect(find.text(own.webdavUrl!), findsOneWidget);
      if (own.kind == SyncBackendKind.s3) expect(find.text(own.s3Bucket!), findsOneWidget);
      expect(find.byKey(const ValueKey('own-storage-note')), findsOneWidget);
    });
  }

  // A phone keeps no profiles: what is on it stays through a sign-out, the
  // store of one's own and its keys with the hosts. Whoever signs in next and
  // chooses ZestSSH Cloud changes the store, and that takes those keys away
  // before ZestSSH Cloud is the store: none of them ever syncs the next
  // account's ZestSSH Cloud.
  testWidgets("choosing ZestSSH Cloud over the store of the one before forgets that store's keys first",
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final en = lookupAppLocalizations(const Locale('en'));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final keychain = MemoryKeychain({
      'sync_backend_config': jsonEncode(webdav.toJson()),
      'sync_dek': base64Encode(List.filled(32, 7)),
      'sync_verification_hash': base64Encode(List.filled(32, 9)),
      'sync_salt': base64Encode(List.filled(16, 3)),
      'sync_setup_step': 'complete',
      'sync_setup_complete': 'true',
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        secureStorageProvider.overrideWithValue(keychain),
        isSignedInProvider.overrideWithValue(true),
        autoSyncServiceProvider.overrideWithValue(_Sync(keychain)),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => SyncBackendScreen.showModal(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    final c = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    await c.read(syncProviderConfigProvider.notifier).ensureLoaded();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final cloud = find.byKey(const ValueKey('sync-store-radio-zestServer'));
    await tester.ensureVisible(cloud);
    await tester.pumpAndSettle();
    await tester.tap(cloud);
    await tester.pumpAndSettle();
    expect(tester.widget<RadioGroup<SyncBackendKind>>(find.byType(RadioGroup<SyncBackendKind>)).groupValue,
        SyncBackendKind.zestServer);
    await tester.ensureVisible(find.text(en.save));
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.save));
    await tester.pumpAndSettle();
    expect(find.text(en.syncBackendSwitchStorageTitle), findsOneWidget);
    expect(keychain.kept['sync_dek'], isNotNull, reason: 'nothing changes before the yes');
    await tester.tap(find.text(en.syncBackendSwitch));
    await tester.pumpAndSettle();
    expect(c.read(syncProviderConfigProvider).kind, SyncBackendKind.zestServer);
    expect(keychain.kept['sync_dek'], isNull);
    expect(keychain.kept['sync_verification_hash'], isNull);
    expect(keychain.kept['sync_salt'], isNull);
    expect(keychain.kept['sync_setup_complete'], isNull, reason: 'ZestSSH Cloud is set up or joined from its start');
    final order = keychain.log;
    expect(order.indexOf('delete:sync_dek'), lessThan(order.lastIndexOf('write:sync_backend_config')),
        reason: 'the keys went before ZestSSH Cloud was the store');
    await tester.pump(const Duration(seconds: 8));
  });
}
