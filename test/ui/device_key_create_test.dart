import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:zest_ssh_core/src/hostkey/hostkey_ecdsa.dart' show SSHEcdsaPublicKey, SSHEcdsaSignature;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/sync_providers.dart';
import 'package:zestssh/services/device_keys/device_key_sign_in.dart';
import 'package:zestssh/services/device_keys/device_keys.dart';
import 'package:zestssh/services/device_keys/make_device_key.dart';
import 'package:zestssh/services/identity_secret_store.dart';
import 'package:zestssh/services/local_state_store.dart';
import 'package:zestssh/ui/screens/desktop/widgets/keys_view.dart';
import 'package:zestssh/ui/screens/identity/device_key_screen.dart';
import 'package:zestssh/ui/screens/identity/identity_edit_screen.dart';
import 'package:zestssh/utils/openssh_key_serializer.dart';
import 'package:zestssh/utils/redactor.dart';

import '../helpers/soft_device_keys.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Making a key in this device's secure chip (5.3): offered on the Keys
/// page's New menu and in a phone's new key editor only where the device has
/// one; what it means is said before it is made; it is saved under the id
/// the chip made it with, with its public key and fingerprint as the app
/// computes them and no private key; its public key is shown with Copy,
/// Share and Install on hosts, and what holds it. The chip is a software
/// P-256 key (SoftDeviceKeys).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final l10n = lookupAppLocalizations(const Locale('en'));
  late AppDatabase db;
  late IdentityCrudNotifier crud;
  late SoftDeviceKeys chip;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    chip = SoftDeviceKeys();
    debugDeviceKeyPlatform = chip;
  });
  tearDown(() => debugDeviceKeyPlatform = null);

  Future<void> openDb() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    crud = IdentityCrudNotifier(
        db.identitiesDao, IdentitySecretStore.forDatabase(db, const FlutterSecureStorage()), db.connectionsDao);
  }

  group('makeDeviceKey', () {
    setUp(openDb);
    tearDown(() => db.close());

    test('saves it under the chip\'s id, with its public key and fingerprint, and signs with it', () async {
      final made = await makeDeviceKey(crud, label: 'Phone key', username: 'deploy');
      expect(chip.keys.keys, [made.id]);
      expect(RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(made.id), isTrue, reason: 'what the platforms take');
      final saved = (await db.identitiesDao.getById(made.id))!;
      expect(saved.authMethod, 'deviceKey');
      expect(saved.keyType, 'ecdsa-sha2-nistp256');
      expect(saved.publicKeyData, made.publicLine);
      expect(made.publicLine, startsWith('ecdsa-sha2-nistp256 '));
      expect(made.publicLine, endsWith(' Phone-key'));
      expect(saved.publicKeyFingerprint, OpenSSHKeySerializer.fingerprintFromPublicKeyString(made.publicLine));
      expect(saved.publicKeyFingerprint, startsWith('SHA256:'));
      expect(made.hardware, DeviceKeyHardware.secureEnclave);
      expect(await crud.getPrivateKey(made.id), isNull, reason: 'nothing private is kept by the app');
      // The saved key signs, through the chip, as a sign-in does.
      final pair = deviceKeyPairFor(l10n,
          id: saved.id, publicKeyLine: saved.publicKeyData, host: 'web-01', keyLabel: saved.label);
      final data = Uint8List.fromList(List.generate(64, (i) => i));
      final sig = await pair.signAsync(data) as SSHEcdsaSignature;
      expect((pair.toPublicKey() as SSHEcdsaPublicKey).verify(data, sig), isTrue);
    });

    test('a chip that makes none saves nothing and says why', () async {
      chip = _Refuses();
      debugDeviceKeyPlatform = chip;
      await expectLater(makeDeviceKey(crud, label: 'k', username: 'u'),
          throwsA(isA<DeviceKeyFailure>().having((f) => f.kind, 'kind', DeviceKeyFailureKind.notEnrolled)));
      expect(await db.identitiesDao.getAll(), isEmpty);
    });

    test('a save that fails erases the chip\'s key again', () async {
      await expectLater(makeDeviceKey(_SaveFails(db), label: 'k', username: 'u'), throwsStateError);
      expect(chip.keys, isEmpty);
      expect(chip.deleted, hasLength(1));
    });
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> pump(WidgetTester tester, Widget home, {Size size = const Size(1600, 1000)}) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.runAsync(openDb);
    addTearDown(() => tester.runAsync(db.close));
    tester.view.physicalSize = size;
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
        isProProvider.overrideWith((ref) => _Pro()),
        syncIsActiveProvider.overrideWith((ref) async => false),
        recordingModeProvider.overrideWith((ref) => false),
        recordingRedactLevelProvider.overrideWith((ref) => RedactLevel.layout),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: home),
      ),
    ));
    await settle(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 5));
  }

  testWidgets('the screen says what it means first, makes it, then shows its public key and what holds it',
      (tester) async {
    chip.holder = DeviceKeyHardware.strongBox;
    String? closedWith = 'not closed';
    await pump(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () async => closedWith = await DeviceKeyScreen.showAdaptive(context,
              start: (name: 'Pixel key', username: 'ops')),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settle(tester);
    expect(find.text(l10n.deviceKeyCreateExplain), findsOneWidget, reason: 'said before it is made');
    expect(find.text('StrongBox'), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const ValueKey('device-key-name'))).controller!.text, 'Pixel key');
    expect(tester.widget<TextField>(find.byKey(const ValueKey('device-key-username'))).controller!.text, 'ops');

    await tester.tap(find.byKey(const ValueKey('device-key-make')));
    await settle(tester);
    final saved = (await tester.runAsync(() => db.identitiesDao.getAll()))!;
    expect(saved.map((i) => (i.label, i.username, i.authMethod)), [('Pixel key', 'ops', 'deviceKey')]);
    expect(find.text(l10n.deviceKeyMadeTitle), findsWidgets);
    final shownLine = tester.widget<SelectableText>(find.byKey(const ValueKey('device-key-public-line'))).data;
    expect(shownLine, saved.single.publicKeyData);
    expect(find.text('${l10n.deviceKeyHeldBy}: StrongBox'), findsOneWidget);
    expect(find.byKey(const ValueKey('device-key-copy')), findsOneWidget);
    expect(find.byKey(const ValueKey('device-key-install')), findsOneWidget);

    await tester.scrollUntilVisible(find.byKey(const ValueKey('device-key-done')), 200,
        scrollable: find.descendant(of: find.byType(DeviceKeyScreen), matching: find.byType(Scrollable)).first);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('device-key-done')));
    await settle(tester);
    expect(closedWith, saved.single.id);
    await finish(tester);
  });

  testWidgets("the Keys page's New menu offers it only where the device has a secure chip for keys", (tester) async {
    for (final holder in [DeviceKeyHardware.secureEnclave, null]) {
      chip.holder = holder;
      await pump(tester, const KeysView());
      await tester.tap(find.byKey(const ValueKey('keys-new-identity')));
      await settle(tester);
      expect(find.text(l10n.deviceKeyOption), holder == null ? findsNothing : findsOneWidget, reason: '$holder');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      await finish(tester);
    }
  });

  testWidgets("a phone's new key editor offers it only where the device has a secure chip for keys", (tester) async {
    for (final holder in [DeviceKeyHardware.trustedEnvironment, null]) {
      chip.holder = holder;
      await pump(tester, IdentityEditScreen(embedded: true, onClose: (_) {}), size: const Size(500, 1800));
      await tester.tap(find.text(l10n.identitySshKey));
      await settle(tester);
      final option = find.byKey(const ValueKey('key-option-device-key'));
      expect(option, holder == null ? findsNothing : findsOneWidget, reason: '$holder');
      await finish(tester);
    }
  });
}

class _Refuses extends SoftDeviceKeys {
  @override
  Future<DeviceKeyCreated> create(String id) async =>
      throw const DeviceKeyFailure(DeviceKeyFailureKind.notEnrolled, 'no passcode');
}

class _SaveFails extends IdentityCrudNotifier {
  _SaveFails(AppDatabase db)
      : super(db.identitiesDao, IdentitySecretStore.forDatabase(db, const FlutterSecureStorage()), db.connectionsDao);

  @override
  Future<String> create({
    required String label,
    required String username,
    required String authMethod,
    String? keyType,
    String? publicKeyFingerprint,
    String? publicKeyData,
    String? password,
    String? privateKeyPem,
    String? keyPassphrase,
    int colorIndex = 0,
    int? colorValue,
    bool allowUnattended = false,
    String? passwordRef,
    String? agentSource,
    bool passwordAfterKey = false,
    String? id,
  }) async =>
      throw StateError('the database said no');
}
