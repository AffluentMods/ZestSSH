import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/notifications/models/app_notification.dart';
import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/features/workspaces/workspaces_kept_aside_notice.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/models/pane_tree.dart';
import 'package:zestssh/models/saved_tab_group.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/saved_tab_groups_provider.dart';
import 'package:zestssh/services/local_state_store.dart';

/// Saved workspaces that could not be read as the list was read are kept
/// aside unchanged; the person was not told (a line in the log only). They
/// are told once for each value kept aside, with Copy details that say what
/// was wrong, how many and where, never the content. Made-up hosts.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Map<String, dynamic> good(String id, String name, String host) => SavedTabGroup(
        id: id,
        name: name,
        tabs: [TabSnapshot(paneTreeOfConnIds: PaneLeaf(id: 'l-$id', sessionIds: [host]))],
      ).toJson();

  late AppDatabase db;
  late SharedPreferences prefs;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(() => db.close());
  });

  ProviderContainer start() {
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseSessionProvider.overrideWith((ref) => DatabaseSessionNotifier()..seed(db)),
    ]);
    addTearDown(container.dispose);
    container.read(savedTabGroupsProvider);
    return container;
  }

  Future<void> settle() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('a damaged entry is told of once, with how many, what was wrong and where, never the content', () async {
    final stored = jsonEncode([
      good('w-ops', 'Ops', '192.168.10.21'),
      {'id': 'w-bad', 'name': 'Broken', 'tabs': 'not a list'},
      good('w-db', 'Databases', '192.168.10.22'),
    ]);
    await LocalStateStore(db).write(kSavedTabGroupsKey, stored);

    final first = start();
    await settle();
    final notice = first.read(savedWorkspacesKeptAsideProvider);
    expect(notice, isNotNull, reason: 'the person is told');
    expect(notice!.key, savedTabGroupsUnreadableKey(stored));
    expect(notice.leftOut, 1);
    expect(notice.details, contains(notice.key));
    expect(notice.details, contains('1 entry'));
    for (final content in ['Broken', 'Ops', 'Databases', '192.168.10.2', 'w-bad']) {
      expect(notice.details, isNot(contains(content)), reason: 'Copy details holds no content');
    }

    await first.read(savedTabGroupsProvider.notifier).keptAsideTold(notice);
    expect(first.read(savedWorkspacesKeptAsideProvider), isNull);

    // The next start reads the same value, keeps it aside again, and says nothing.
    final second = start();
    await settle();
    expect(second.read(savedTabGroupsProvider), hasLength(2));
    expect(second.read(savedWorkspacesKeptAsideProvider), isNull, reason: 'told once for each value kept aside');
  });

  test('a list that cannot be read at all is told of as the whole list; another damaged value is told of again', () async {
    const unreadable = '[{"id": "w-ops", "name": "Ops", "tabs": [';
    await LocalStateStore(db).write(kSavedTabGroupsKey, unreadable);
    final first = start();
    await settle();
    final notice = first.read(savedWorkspacesKeptAsideProvider)!;
    expect(notice.leftOut, 0);
    expect(notice.details, contains('the whole list'));
    expect(notice.details, contains('FormatException'));
    await first.read(savedTabGroupsProvider.notifier).keptAsideTold(notice);

    final other = jsonEncode([good('w-db', 'Databases', '192.168.10.22'), 42]);
    await LocalStateStore(db).write(kSavedTabGroupsKey, other);
    final second = start();
    await settle();
    final again = second.read(savedWorkspacesKeptAsideProvider);
    expect(again?.key, savedTabGroupsUnreadableKey(other));
    expect(again?.details, contains('not an object'));
  });

  test('a readable list tells nothing', () async {
    await LocalStateStore(db).write(kSavedTabGroupsKey, jsonEncode([good('w-ops', 'Ops', '192.168.10.21')]));
    final container = start();
    await settle();
    expect(container.read(savedTabGroupsProvider), hasLength(1));
    expect(container.read(savedWorkspacesKeptAsideProvider), isNull);
  });

  testWidgets('the notice is a warning with Copy details', (tester) async {
    final en = lookupAppLocalizations(const Locale('en'));
    const notice = SavedWorkspacesKeptAside(
      key: '${kSavedTabGroupsUnreadablePrefix}0123456789abcdef',
      leftOut: 2,
      kind: 'an entry is not an object',
    );
    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showWorkspacesKeptAsideNotice(context, notice),
              child: const Text('start'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('start'));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold)));
    final shown = container.read(notificationCenterProvider).history.first;
    expect('${shown.title} ${shown.body ?? ''}'.trim(), en.workspacesKeptAside);
    expect(shown.severity, NotificationSeverity.warning);
    expect(shown.details, contains('2 entries'));
    expect(shown.details, contains(notice.key));
    await tester.pump(const Duration(seconds: 13));
    await tester.pumpAndSettle();
  });
}
