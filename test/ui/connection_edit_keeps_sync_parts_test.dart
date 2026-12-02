import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/theme/app_theme.dart';
import 'package:zestssh/ui/screens/connection/connection_edit_screen.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The host editor's Save and what a sync changed while it was open: a host's
/// tags, its other accounts and its overrides per network are written only
/// where the person changed them. Save wrote the ones the editor loaded, so a
/// tag, an account or an override another device added meanwhile was taken
/// away again, and that went to every device. (All names and addresses made
/// up.)
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));

  late AppDatabase db;
  final at = DateTime(2026, 11, 20);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pump(WidgetTester tester) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'), (call) async => ['wifi']);
    messenger.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
        MockStreamHandler.inline(onListen: (arguments, events) {}));
    tester.view.physicalSize = const Size(1300, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.runAsync(() async {
      for (final id in ['alex', 'deploy']) {
        await db.into(db.identities).insert(
            IdentitiesCompanion.insert(id: id, label: '$id key', username: id, authMethod: 'publicKey', createdAt: at));
      }
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'h1', label: 'web-01', host: '192.168.10.21', identityId: const Value('alex'), createdAt: at, updatedAt: at));
      await db.networksDao.insertNetwork(NetworksCompanion.insert(
          id: 'n-office', name: 'Office', iconCodePoint: 0xe318, createdAt: at));
      await db.connectionTagsDao.setTagsForConnection('h1', ['prod']);
    });
    final c = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseProvider.overrideWithValue(db),
      treeDatabaseProvider.overrideWithValue(db),
      isProProvider.overrideWith((ref) => _Pro(true)),
    ]);
    addTearDown(c.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: AppTheme.dark(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: ConnectionEditScreen(connectionId: 'h1', inDialog: true, onClose: () {})),
      ),
    ));
    await settle(tester);
  }

  /// Another device's changes, pulled while the editor is open: a tag, an account and an override.
  Future<void> syncArrives(WidgetTester tester) async {
    // Written in the test's own time, pumped until each is done (as a pull writes while the editor is up).
    Future<void> step(Future<void> Function() write) async {
      var done = false;
      final going = write().whenComplete(() => done = true);
      for (var i = 0; i < 50 && !done; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      await going;
    }

    await step(() => db.connectionTagsDao.setTagsForConnection('h1', ['prod', 'office']));
    await step(() => db.hostAccountsDao.setOtherAccounts('h1', ['deploy']));
    await step(() => db.networksDao.insertOverride(HostNetworkOverridesCompanion.insert(
        id: 'o-1', connectionId: 'h1', networkId: 'n-office', address: const Value('10.50.0.21'), createdAt: at, updatedAt: at)));
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 1));
  }

  testWidgets('a rename saved after a sync keeps the tag, the account and the override the sync brought',
      (tester) async {
    await pump(tester);
    await syncArrives(tester);
    // The person renames the host in the editor that was open all along.
    final name = find.byWidgetPredicate((w) => w is EditableText && w.controller.text == 'web-01');
    await tester.enterText(name.first, 'web-01-new');
    await settle(tester);
    await tester.ensureVisible(find.text(en.connectionSaveChanges));
    await tester.tap(find.text(en.connectionSaveChanges));
    await settle(tester);

    final (label, tags, others, overrides) = (await tester.runAsync(() async => (
          (await (db.select(db.connections)..where((c) => c.id.equals('h1'))).getSingle()).label,
          await db.connectionTagsDao.getTagsForConnection('h1'),
          await db.hostAccountsDao.otherAccountsOf('h1'),
          await db.networksDao.getOverridesForHost('h1'),
        )))!;
    expect(label, 'web-01-new');
    expect(tags.toSet(), {'prod', 'office'}, reason: 'the tag the sync added was taken away');
    expect(others, ['deploy'], reason: 'the account the sync added was taken away');
    expect([for (final o in overrides) o.address], ['10.50.0.21'], reason: 'the override the sync added was deleted');
    await finish(tester);
  });
}
