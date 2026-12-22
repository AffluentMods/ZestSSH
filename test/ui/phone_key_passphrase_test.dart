import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/keys/key_action_dialogs.dart';
import 'package:zestssh/features/keys/key_passphrase.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/sync_providers.dart';
import 'package:zestssh/services/identity_secret_store.dart';
import 'package:zestssh/services/key_generation_service.dart';
import 'package:zestssh/services/local_state_store.dart';
import 'package:zestssh/ui/screens/identity/identity_edit_screen.dart';
import 'package:zestssh/ui/widgets/top_snackbar.dart';
import 'package:zestssh/utils/redactor.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The system's save dialog, answered with [path].
class _SaveAt extends FilePicker {
  _SaveAt(this.path);

  final String path;

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async =>
      path;
}

/// A key with a passphrase in the dialog and the editor a phone has for it:
/// the passphrase can be taken off, its public key is copied and exported
/// (never its fingerprint in its place), and a key with none put in its place
/// drops the passphrase it kept.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final l10n = lookupAppLocalizations(const Locale('en'));

  late AppDatabase db;
  late IdentityCrudNotifier crud;
  late KeyPassphraseFlags flags;
  late SharedPreferences prefs;
  late String plainPem;
  late String sealedPem;
  late String fingerprint;
  late String line;

  setUpAll(() async {
    final made = await KeyGenerationService().generateEd25519(comment: 'ops');
    plainPem = made.privatePem;
    sealedPem = OpenSSHKeyFile.rewrite(plainPem, newPassphrase: 'old');
    fingerprint = made.fingerprint;
    line = made.publicOpenSSH.trim().split(' ').take(2).join(' ');
  });

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> until(WidgetTester tester, bool Function() done, String what) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue, reason: what);
  }

  /// The sealed key, saved as an older version did: with no public line.
  /// [kept] is the passphrase kept with it.
  Future<Identity> seed(WidgetTester tester, {String? kept = 'old'}) async {
    late Identity identity;
    await tester.runAsync(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      crud = IdentityCrudNotifier(
          db.identitiesDao, IdentitySecretStore.forDatabase(db, const FlutterSecureStorage()), db.connectionsDao);
      flags = KeyPassphraseFlags(() => LocalStateStore(db));
      final id = await crud.create(
        label: 'Ops laptop',
        username: 'ops',
        authMethod: 'publicKey',
        keyType: 'ed25519',
        publicKeyFingerprint: fingerprint,
        privateKeyPem: sealedPem,
        keyPassphrase: kept,
      );
      await flags.rememberOf(id, sealedPem);
      identity = (await db.identitiesDao.getById(id))!;
    });
    return identity;
  }

  Future<void> pump(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        databaseProvider.overrideWithValue(db),
        identitiesDaoProvider.overrideWithValue(db.identitiesDao),
        identityCrudProvider.overrideWithValue(crud),
        localStateStoreProvider.overrideWithValue(LocalStateStore(db)),
        syncIsActiveProvider.overrideWith((ref) async => true),
        isProProvider.overrideWith((ref) => _Pro()),
        recordingModeProvider.overrideWith((ref) => false),
        recordingRedactLevelProvider.overrideWith((ref) => RedactLevel.layout),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(body: child),
      ),
    ));
    await settle(tester);
  }

  Widget editor(Identity key) => IdentityEditScreen(identityId: key.id, embedded: true, onClose: (_) {});

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 5));
    await tester.runAsync(db.close);
  }

  /// What is put on the clipboard from here on.
  List<String> clipboard(WidgetTester tester) {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    return copied;
  }

  testWidgets("the passphrase dialog a phone's key opens offers to take the passphrase off, and does", (tester) async {
    final key = await seed(tester);
    await pump(tester, KeyPassphraseDialog(keyToChange: key, mode: KeyPassphraseMode.add));
    expect(find.text(l10n.keysPassChangeTitle), findsOneWidget, reason: 'it has one: changed, not added');
    await tester.tap(find.byKey(const ValueKey('keys-passphrase-remove-instead')));
    await settle(tester);
    expect(find.text(l10n.keysPassRemoveBody), findsOneWidget);
    expect(find.byKey(const ValueKey('keys-passphrase-remove-instead')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('keys-passphrase-save')));
    await until(tester, () => find.text(l10n.keysPassRemoveBody).evaluate().isEmpty, 'the dialog closed');
    final pem = (await tester.runAsync<String?>(() => crud.getPrivateKey(key.id)))!;
    expect(OpenSSHKeyFile.isSealed(pem), isFalse);
    expect(await tester.runAsync(() => crud.getKeyPassphrase(key.id)), isNull);
    await finish(tester);
  });

  testWidgets('Copy public key of a sealed key copies its public key', (tester) async {
    final key = await seed(tester);
    final copied = clipboard(tester);
    await pump(tester, editor(key));
    await tester.tap(find.text(l10n.identityManageKey));
    await settle(tester);
    await tester.tap(find.byTooltip(l10n.keysUiCopyPublicKey));
    await settle(tester);
    expect(copied.single, startsWith(line));
    await finish(tester);
  });

  testWidgets('with its passphrase not kept it says there is none, and copies no fingerprint', (tester) async {
    debugTopSnackBarOnPhone = true;
    addTearDown(() => debugTopSnackBarOnPhone = null);
    final key = await seed(tester, kept: null);
    final copied = clipboard(tester);
    await pump(tester, editor(key));
    await tester.tap(find.text(l10n.identityManageKey));
    await settle(tester);
    await tester.tap(find.byTooltip(l10n.keysUiCopyPublicKey));
    await until(tester, () => find.text(l10n.zestKeysNoPublicKey).evaluate().isNotEmpty, 'said');
    expect(copied, isEmpty);
    await finish(tester);
  });

  testWidgets('Export of a sealed key writes its public key beside it', (tester) async {
    final folder = Directory.systemTemp.createTempSync('zest_sealed_export_test_');
    addTearDown(() => folder.deleteSync(recursive: true));
    final chosen = p.join(folder.path, 'id_ops');
    FilePicker.platform = _SaveAt(chosen);
    final key = await seed(tester);
    await pump(tester, editor(key));
    await tester.tap(find.byTooltip(l10n.identityExportPrivateKey));
    await settle(tester);
    await tester.tap(find.text(l10n.settingsExportLabel));
    await until(tester, () => find.text(l10n.keysExportSavedTitle).evaluate().isNotEmpty, 'the files saved');
    expect(File(chosen).readAsStringSync().trim(), sealedPem.trim());
    final public = File(p.join(folder.path, 'Ops_laptop_id_rsa.pub'));
    expect(public.existsSync(), isTrue);
    expect(public.readAsStringSync(), startsWith(line));
    await finish(tester);
  }, skip: !(Platform.isWindows || Platform.isLinux || Platform.isMacOS));

  testWidgets('a key with no passphrase put in its place drops the passphrase it kept', (tester) async {
    final key = await seed(tester);
    await pump(tester, editor(key));
    await tester.tap(find.text(l10n.identityManageKey));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('identity-key-change')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('key-setup-go')));
    await until(tester, () => find.byKey(const ValueKey('key-setup-go')).evaluate().isEmpty, 'the new key made');
    await settle(tester);
    await tester.tap(find.byTooltip(l10n.save));
    await settle(tester);
    final pem = (await tester.runAsync<String?>(() => crud.getPrivateKey(key.id)))!;
    expect(OpenSSHKeyFile.isSealed(pem), isFalse, reason: 'the new key');
    expect(await tester.runAsync(() => crud.getKeyPassphrase(key.id)), isNull);
    expect(SSHKeyPair.fromPem(pem), hasLength(1));
    expect((await tester.runAsync(() => flags.all()))![key.id], isFalse, reason: 'its details say it has none');
    await finish(tester);
  });

  testWidgets('saved with the key as it was, it keeps its passphrase', (tester) async {
    final key = await seed(tester);
    await pump(tester, editor(key));
    await tester.enterText(find.byType(TextFormField).first, 'Ops desk');
    await tester.tap(find.byTooltip(l10n.save));
    await settle(tester);
    expect((await tester.runAsync(() => db.identitiesDao.getById(key.id)))!.label, 'Ops desk');
    expect(await tester.runAsync(() => crud.getKeyPassphrase(key.id)), 'old');
    expect((await tester.runAsync(() => flags.all()))![key.id], isTrue);
    await finish(tester);
  });
}
