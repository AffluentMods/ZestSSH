import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/cloud_import/csv/ansible_inventory.dart';
import 'package:zestssh/features/cloud_import/csv/csv_import_view.dart';
import 'package:zestssh/features/cloud_import/csv/other_app_hosts.dart';
import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/features/orchards/spaces.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/ui/screens/settings/ansible_inventory_export.dart';
import 'package:zestssh/ui/widgets/zest_modal.dart';
import 'package:zestssh/utils/redactor.dart';

class _NoOrchards implements OrchardDatabaseStorage {
  @override
  Future<bool> exists(String orchardId) async => false;

  @override
  Future<AppDatabase> open(String orchardId, String keyHex) async => throw StateError('no Orchard here');

  @override
  Future<void> delete(String orchardId) async {}

  @override
  Future<List<String>> list() async => const [];
}

class _SavePicker extends FilePicker {
  _SavePicker(this.path);

  final String? path;
  int asked = 0;
  String? lastFileName;

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    asked++;
    lastFileName = fileName;
    return path;
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final l10n = lookupAppLocalizations(const Locale('en'));
  final at = DateTime.utc(2026, 12, 5, 12);

  late AppDatabase db;
  late Directory tmp;
  late SharedPreferences prefs;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    tmp = Directory.systemTemp.createTempSync('zest_ansible_test_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tmp.path,
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), null);
    await db.close();
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('Ansible import review widget tests', () {
    testWidgets('shows skipped secrets, handles duplicates and range checkboxes independently, and imports selected hosts',
        (tester) async {
      tester.view.physicalSize = const Size(1400, 1300);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      // Existing duplicate host in database.
      await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
        id: 'existing-1',
        label: 'Existing Bastion',
        host: '10.50.0.10',
        port: const Value(22),
        createdAt: at,
        updatedAt: at,
      ));

      const inventory = '''
[web]
web[01:02].example.com ansible_user=deploy ansible_password=never-show-this-secret

[infra]
bastion ansible_host=10.50.0.10
broken.example.com ansible_port=notaport

[infra:vars]
ansible_become_pass=also-never-shown
''';
      CsvImportResult? result;
      await tester.pumpWidget(ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          recordingModeProvider.overrideWith((ref) => false),
          databaseSessionProvider.overrideWith((ref) => DatabaseSessionNotifier()..seed(db)),
          orchardDatabaseStorageProvider.overrideWithValue(_NoOrchards()),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showZestModal<CsvImportResult>(
                    context: context,
                    size: ZestModalSize.large,
                    barrierDismissible: false,
                    child: CsvImportDialog(
                      kind: HostFileKind.ansible,
                      pickFile: () async => (name: 'hosts.ini', bytes: utf8.encode(inventory)),
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text(l10n.ansibleImpHelp), findsOneWidget);
      // The button names the file it reads (it said "Choose a CSV file" in 5.3.0).
      expect(find.descendant(of: find.byKey(const ValueKey('csv-choose')), matching: find.text(l10n.csvImpChooseInventory)),
          findsOneWidget);
      expect(find.text(l10n.csvImpChoose), findsNothing);

      await tester.tap(find.byKey(const ValueKey('csv-choose')));
      await tester.pumpAndSettle();

      // Skipped secrets warning shown, secret values never rendered.
      expect(find.byKey(const ValueKey('csv-secrets-skipped')), findsOneWidget);
      expect(find.text(l10n.ansibleImpSecretsSkipped(2)), findsOneWidget);
      expect(find.textContaining('never-show-this-secret'), findsNothing);
      expect(find.textContaining('also-never-shown'), findsNothing);

      // 4 rows total: 2 fresh from range, 1 already here, 1 bad port.
      expect(find.text(l10n.csvImpFound(4, 1, 1)), findsOneWidget);
      expect(find.text(l10n.cloudImpImportN(2)), findsOneWidget);

      // Untick web02 only: web01 remains ticked (unique line keys).
      final web02Check = find.descendant(of: find.byKey(const ValueKey('csv-row-3')), matching: find.byType(Checkbox));
      await tester.tap(web02Check);
      await tester.pump();
      expect(find.text(l10n.cloudImpImportN(1)), findsOneWidget);

      await tester.tap(find.text(l10n.cloudImpImportN(1)).last);
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.outcome.added, 1);
      final hosts = await db.connectionsDao.getAll();
      expect(hosts.map((h) => h.host).toSet(), {'10.50.0.10', 'web01.example.com'});
      final groups = await db.connectionGroupsDao.getAll();
      expect(groups.map((g) => g.name), ['web']);
      final ids = await db.identitiesDao.getAll();
      expect(ids.single.username, 'deploy');
    });

    testWidgets('shows range-capped warning and respects recording mode', (tester) async {
      tester.view.physicalSize = const Size(1400, 1300);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      Redactor.instance
        ..enabled = true
        ..level = RedactLevel.layout;
      addTearDown(() => Redactor.instance.enabled = false);

      const inventory = 'all:\n  hosts:\n    payroll[001:250].example.com:\n      ansible_user: secretuser\n';
      await tester.pumpWidget(ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          recordingModeProvider.overrideWith((ref) => true),
          recordingRedactLevelProvider.overrideWith((ref) => RedactLevel.layout),
          databaseSessionProvider.overrideWith((ref) => DatabaseSessionNotifier()..seed(db)),
          orchardDatabaseStorageProvider.overrideWithValue(_NoOrchards()),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showZestModal<CsvImportResult>(
                  context: context,
                  size: ZestModalSize.large,
                  child: CsvImportDialog(
                    kind: HostFileKind.ansible,
                    picked: (name: 'payroll-inventory.yml', bytes: utf8.encode(inventory)),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('csv-range-capped')), findsOneWidget);
      expect(find.text(l10n.ansibleImpRangeCapped(kAnsibleMaxRangeExpand)), findsOneWidget);
      expect(find.textContaining('payroll'), findsNothing);
      expect(find.textContaining('secretuser'), findsNothing);
    });
  });

  group('Ansible export and round-trip', () {
    Future<void> seedFleet() async {
      await db.connectionGroupsDao.insertGroup(ConnectionGroupsCompanion.insert(
        id: 'g-prod',
        name: 'Production',
        createdAt: at,
      ));
      await db.identitiesDao.insertIdentity(IdentitiesCompanion.insert(
        id: 'id-deploy',
        label: 'Deploy Key',
        username: 'deploy',
        authMethod: 'password',
        createdAt: at,
      ));
      FlutterSecureStorage.setMockInitialValues({
        'identity_password_id-deploy': 'top-secret-password-never-export',
        'identity_private_key_id-deploy': '-----BEGIN OPENSSH PRIVATE KEY-----',
      });
      await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
        id: 'c-bastion',
        label: 'bastion',
        host: '10.50.0.10',
        port: const Value(22),
        identityId: const Value('id-deploy'),
        createdAt: at,
        updatedAt: at,
      ));
      await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
        id: 'c-web',
        label: 'web 01',
        host: '10.50.0.11',
        port: const Value(2222),
        groupId: const Value('g-prod'),
        identityId: const Value('id-deploy'),
        note: const Value('internal note never exported'),
        createdAt: at,
        updatedAt: at,
      ));
      // Local shell must be skipped cleanly.
      await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
        id: 'c-local',
        label: 'Local',
        host: 'localhost',
        protocol: const Value('local'),
        createdAt: at,
        updatedAt: at,
      ));
    }

    test('YAML export excludes all secrets and round-trips through readAnsibleInventory', () async {
      await seedFleet();
      final yaml = buildAnsibleYaml(
        await db.connectionsDao.getAll(),
        await db.connectionGroupsDao.getAll(),
        await db.identitiesDao.getAll(),
        at,
      );

      expect(yaml, contains('all:\n'));
      expect(yaml, contains('ansible_host: 10.50.0.10'));
      expect(yaml, contains('ansible_host: 10.50.0.11'));
      expect(yaml, contains('ansible_port: 2222'));
      expect(yaml, contains('ansible_user: deploy'));
      expect(yaml, contains('Production:'));
      expect(yaml, isNot(contains('top-secret-password-never-export')));
      expect(yaml, isNot(contains('PRIVATE KEY')));
      expect(yaml, isNot(contains('ansible_password')));
      expect(yaml, isNot(contains('internal note never exported')));
      expect(yaml, isNot(contains('Local')));

      // Round-trip back into parser.
      expect(isAnsibleInventory(yaml), isTrue);
      final parsed = readAnsibleInventory(yaml);
      expect(parsed.problem, isNull);
      expect(parsed.secretsSkipped, 0);
      expect(parsed.rows, hasLength(2));
      final byName = {for (final r in parsed.rows) r.name: r};
      expect((byName['bastion']!.host, byName['bastion']!.port, byName['bastion']!.user, byName['bastion']!.group),
          ('10.50.0.10', 22, 'deploy', null));
      expect((byName['web_01']!.host, byName['web_01']!.port, byName['web_01']!.user, byName['web_01']!.group),
          ('10.50.0.11', 2222, 'deploy', 'Production'));
    });

    test("the export's ansible_user is the user a host signs in as: its own user name (5.4) above its key's",
        () async {
      await seedFleet();
      final hosts = await db.connectionsDao.getAll();
      final named = [
        for (final c in hosts) c.host == '10.50.0.11' ? c.copyWith(username: const Value('ops')) : c,
      ];
      final yaml = buildAnsibleYaml(named, await db.connectionGroupsDao.getAll(), await db.identitiesDao.getAll(), at);
      final byName = {for (final r in readAnsibleInventory(yaml).rows) r.name: r};
      expect(byName['web_01']!.user, 'ops');
      expect(byName['bastion']!.user, 'deploy', reason: "none named: its key's, as before");
    });

    test('INI export excludes all secrets and round-trips through readAnsibleInventory', () async {
      await seedFleet();
      final ini = buildAnsibleIni(
        await db.connectionsDao.getAll(),
        await db.connectionGroupsDao.getAll(),
        await db.identitiesDao.getAll(),
        at,
      );

      expect(ini, contains('[Production]'));
      expect(ini, contains('bastion ansible_host=10.50.0.10 ansible_user=deploy'));
      expect(ini, contains('web_01 ansible_host=10.50.0.11 ansible_port=2222 ansible_user=deploy'));
      expect(ini, isNot(contains('top-secret-password-never-export')));
      expect(ini, isNot(contains('PRIVATE KEY')));
      expect(ini, isNot(contains('ansible_password')));

      // Round-trip back into parser.
      expect(isAnsibleInventory(ini), isTrue);
      final parsed = readAnsibleInventory(ini);
      expect(parsed.problem, isNull);
      expect(parsed.secretsSkipped, 0);
      expect(parsed.rows, hasLength(2));
      final byName = {for (final r in parsed.rows) r.name: r};
      expect((byName['bastion']!.host, byName['bastion']!.port, byName['bastion']!.user, byName['bastion']!.group),
          ('10.50.0.10', 22, 'deploy', null));
      expect((byName['web_01']!.host, byName['web_01']!.port, byName['web_01']!.user, byName['web_01']!.group),
          ('10.50.0.11', 2222, 'deploy', 'Production'));
    });

    testWidgets('desktop export lets the person choose YAML or INI and writes the file', (tester) async {
      await seedFleet();
      final iniPath = '${tmp.path}${Platform.pathSeparator}$ansibleIniFileName';
      final picker = _SavePicker(iniPath);
      FilePicker.platform = picker;

      await tester.pumpWidget(ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          recordingModeProvider.overrideWith((ref) => false),
          treeDatabaseProvider.overrideWithValue(db),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => exportAnsibleInventory(context, ref),
                child: const Text('export'),
              ),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('export'));
      await tester.pumpAndSettle();

      expect(find.text(l10n.ansibleExportDialogTitle), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ansible-export-format-ini')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('ansible-export-confirm')));

      for (var i = 0; i < 100 && find.text(l10n.ansibleExportSavedBody).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      expect(picker.asked, 1);
      expect(picker.lastFileName, ansibleIniFileName);
      expect(find.text(l10n.ansibleExportSavedBody), findsOneWidget);
      expect(File(iniPath).readAsStringSync(), contains('[Production]\nweb_01 ansible_host=10.50.0.11 ansible_port=2222 ansible_user=deploy'));
    });

    testWidgets('empty database shows notice without opening format picker', (tester) async {
      final picker = _SavePicker('${tmp.path}${Platform.pathSeparator}$ansibleYamlFileName');
      FilePicker.platform = picker;

      await tester.pumpWidget(ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          recordingModeProvider.overrideWith((ref) => false),
          treeDatabaseProvider.overrideWithValue(db),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => exportAnsibleInventory(context, ref),
                child: const Text('export'),
              ),
            ),
          ),
        ),
      ));
      final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold)));
      await tester.tap(find.text('export'));
      for (var i = 0; i < 50 && container.read(notificationCenterProvider).history.isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      expect(container.read(notificationCenterProvider).history.first.title, l10n.settingsNoConnectionsToExport);
      expect(picker.asked, 0);
      await tester.pump(const Duration(seconds: 8));
    });
  });

  test('every language translates the new Ansible strings', () {
    for (final locale in AppLocalizations.supportedLocales) {
      if (locale.languageCode == 'en') continue;
      final t = lookupAppLocalizations(locale);
      expect(t.ansibleImpDesc, isNot(l10n.ansibleImpDesc), reason: '$locale');
      expect(t.ansibleImpHelp, isNot(l10n.ansibleImpHelp), reason: '$locale');
      expect(t.importFoundAnsible, isNot(l10n.importFoundAnsible), reason: '$locale');
      expect(t.ansibleImpSecretsSkipped(2), isNot(l10n.ansibleImpSecretsSkipped(2)), reason: '$locale');
      expect(t.ansibleImpRangeCapped(200), isNot(l10n.ansibleImpRangeCapped(200)), reason: '$locale');
      expect(t.ansibleExportTitle, isNot(l10n.ansibleExportTitle), reason: '$locale');
      expect(t.ansibleExportSavedBody, isNot(l10n.ansibleExportSavedBody), reason: '$locale');
      expect(t.ansibleExportNotSaved, isNot(l10n.ansibleExportNotSaved), reason: '$locale');
    }
  });
}
