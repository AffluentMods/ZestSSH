import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/identity/identity_kind.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/sync_providers.dart';
import 'package:zestssh/services/device_keys/device_key_sign_in.dart';
import 'package:zestssh/services/device_keys/device_keys.dart';
import 'package:zestssh/services/identity_secret_store.dart';
import 'package:zestssh/services/local_state_store.dart';
import 'package:zestssh/ui/screens/desktop/widgets/keys_controller.dart';
import 'package:zestssh/ui/screens/desktop/widgets/keys_list_pane.dart';
import 'package:zestssh/ui/screens/desktop/widgets/keys_view.dart';
import 'package:zestssh/utils/openssh_key_serializer.dart';
import 'package:zestssh/utils/redactor.dart';

import '../helpers/soft_device_keys.dart';

/// How a key in this device's secure chip (5.3) is named and shown: "Key on
/// this device", tagged This device, a fingerprint icon, its secret "In this
/// device's secure chip"; in the Keys list with the SSH keys; its details
/// say it never syncs and never runs unattended, with no passphrase,
/// Export, Duplicate, Move to or Copy to, and its public key to copy and
/// install.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final l10n = lookupAppLocalizations(const Locale('en'));
  late String line;
  late String fingerprint;

  setUpAll(() async {
    final chip = SoftDeviceKeys();
    line = deviceKeyPublicLine((await chip.create('dk')).publicPoint, 'Phone key');
    fingerprint = OpenSSHKeySerializer.fingerprintFromPublicKeyString(line);
  });

  Identity deviceKey({String? fp}) => Identity(
        id: 'dk',
        label: 'Phone key',
        username: 'deploy',
        authMethod: 'deviceKey',
        keyType: kDeviceKeyType,
        publicKeyFingerprint: fp,
        publicKeyData: line,
        colorIndex: 0,
        isDefault: false,
        allowUnattended: false,
        usesAgent: false,
        passwordAfterKey: false,
        createdAt: DateTime(2026, 12, 5),
      );

  test('its kind, tag, icon and where its secret is, in every language its own words', () {
    final id = deviceKey(fp: fingerprint);
    expect(identityTypeLabel(l10n, id), 'Key on this device');
    expect(keyTag(l10n, id), 'This device');
    expect(keyKindIcon(id), LucideIcons.fingerprint);
    expect(keySecretWhere(l10n, id, team: false), isNull, reason: 'its fingerprint is shown');
    expect(keySecretWhere(l10n, deviceKey(), team: false), "In this device's secure chip");
    expect(sshKeysOf([id]), [id], reason: 'listed with the SSH keys');
    expect(keysMetaKeyCount([id]), 1);
    for (final locale in AppLocalizations.supportedLocales) {
      if (locale.languageCode == 'en') continue;
      final other = lookupAppLocalizations(locale);
      expect(other.identityDeviceKey, isNot(l10n.identityDeviceKey), reason: '$locale');
      expect(other.keysUiInDeviceChip, isNot(l10n.keysUiInDeviceChip), reason: '$locale');
    }
  });

  testWidgets('the Keys page lists it and its details hold nothing that would take it off the device',
      (tester) async {
    late AppDatabase db;
    late IdentityCrudNotifier crud;
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.runAsync(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      crud = IdentityCrudNotifier(
          db.identitiesDao, IdentitySecretStore.forDatabase(db, const FlutterSecureStorage()), db.connectionsDao);
      await db.into(db.identities).insert(IdentitiesCompanion.insert(
          id: 'dk',
          label: 'Phone key',
          username: 'deploy',
          authMethod: 'deviceKey',
          keyType: const Value(kDeviceKeyType),
          publicKeyFingerprint: Value(fingerprint),
          publicKeyData: Value(line),
          createdAt: DateTime(2026, 12, 5)));
    });
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        databaseProvider.overrideWithValue(db),
        identitiesDaoProvider.overrideWithValue(db.identitiesDao),
        identityCrudProvider.overrideWithValue(crud),
        localStateStoreProvider.overrideWithValue(LocalStateStore(db)),
        syncIsActiveProvider.overrideWith((ref) async => true),
        recordingModeProvider.overrideWith((ref) => false),
        recordingRedactLevelProvider.overrideWith((ref) => RedactLevel.layout),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: const Scaffold(body: KeysView()),
      ),
    ));
    Future<void> settle() async {
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await settle();
    expect(find.text('Phone key'), findsWidgets);
    expect(find.text('THIS DEVICE'), findsWidgets, reason: 'its tag in the list (shown in capitals)');
    await tester.tap(find.text('Phone key').first);
    await settle();

    String fact(String key) => tester
        .widgetList<Text>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(Text)))
        .map((t) => t.data)
        .join(' | ');
    expect(fact('keys-inspector-secret'), contains(l10n.keysUiInDeviceChip));
    expect(fact('keys-inspector-sync'), contains(l10n.deviceKeySyncNever));
    expect(fact('keys-inspector-unattended'), contains(l10n.deviceKeyUnattendedNever));
    expect(find.byKey(const ValueKey('keys-inspector-passphrase')), findsNothing);
    expect(find.byKey(const ValueKey('keys-export')), findsNothing);
    expect(find.byKey(const ValueKey('keys-inspector-public-key')), findsOneWidget, reason: 'its public key to copy');

    await tester.tap(find.byKey(const ValueKey('keys-inspector-more')));
    await settle();
    for (final item in ['duplicate', 'move_to', 'copy_to', 'replace']) {
      expect(find.byKey(ValueKey('keys-inspector-$item')), findsNothing, reason: item);
    }
    expect(find.byKey(const ValueKey('keys-inspector-delete')), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 5));
    await tester.runAsync(db.close);
  });
}
