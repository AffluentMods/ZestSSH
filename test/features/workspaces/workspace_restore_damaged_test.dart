import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/models/pane_tree.dart';
import 'package:zestssh/models/saved_tab_group.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/saved_tab_groups_provider.dart';
import 'package:zestssh/services/local_state_store.dart';

/// The saved workspaces as the app starts: one entry that cannot be read
/// left the whole list unread, and the next save wrote only the new
/// workspace over every saved one. A save made while the list was still
/// being read was thrown away when the reading ended. Made-up hosts.

/// A store whose import of the old preference waits for [gate].
class _SlowStore extends LocalStateStore {
  _SlowStore(super.db, this.gate);
  final Completer<void> gate;

  @override
  Future<String?> importFromPrefs(String key, String? Function() readPref, Future<void> Function() removePref) async {
    await gate.future;
    return super.importFromPrefs(key, readPref, removePref);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Map<String, dynamic> good(String id, String name, String host) => SavedTabGroup(
        id: id,
        name: name,
        tabs: [TabSnapshot(paneTreeOfConnIds: PaneLeaf(id: 'l-$id', sessionIds: [host]))],
      ).toJson();

  WorkspaceCapture capture(String host) =>
      (tabs: [TabSnapshot(paneTreeOfConnIds: PaneLeaf(id: 'l-new', sessionIds: [host]))], hostNames: {host: 'web-03'});

  Future<(ProviderContainer, AppDatabase)> start(String? stored, {Completer<void>? gate}) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    if (stored != null) await LocalStateStore(db).write(kSavedTabGroupsKey, stored);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      databaseSessionProvider.overrideWith((ref) => DatabaseSessionNotifier()..seed(db)),
      if (gate != null) localStateStoreProvider.overrideWithValue(_SlowStore(db, gate)),
    ]);
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    container.read(savedTabGroupsProvider);
    return (container, db);
  }

  Future<void> settle() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<List<String>> storedIds(AppDatabase db) async =>
      [for (final g in jsonDecode((await LocalStateStore(db).read(kSavedTabGroupsKey))!) as List) (g as Map)['id'] as String];

  Future<List<String>> keptAside(AppDatabase db) async {
    final store = LocalStateStore(db);
    return [for (final k in await store.keysWithPrefix(kSavedTabGroupsUnreadablePrefix)) (await store.read(k))!];
  }

  test('a damaged entry is left out and the others are read', () async {
    final stored = jsonEncode([
      good('w-ops', 'Ops', 'h-web'),
      {'id': 'w-bad', 'name': 'Broken', 'tabs': 'not a list'},
      good('w-db', 'Databases', 'h-db'),
    ]);
    final (container, db) = await start(stored);
    await settle();
    expect([for (final g in container.read(savedTabGroupsProvider)) g.id], ['w-ops', 'w-db']);

    container.read(savedTabGroupsProvider.notifier).saveCaptured('New', capture('h-new'));
    await settle();
    final ids = await storedIds(db);
    expect(ids.take(2), ['w-ops', 'w-db'], reason: 'a save keeps every workspace that could be read');
    expect(ids, hasLength(3));
    expect(await keptAside(db), [stored], reason: 'the list as it was, damaged entry and all, is kept aside');
  });

  test('a list that cannot be read at all is kept aside before anything is saved over it', () async {
    const stored = '[{"id": "w-ops", "name": "Ops", "tabs": [';
    final (container, db) = await start(stored);
    await settle();
    expect(container.read(savedTabGroupsProvider), isEmpty);

    container.read(savedTabGroupsProvider.notifier).saveCaptured('New', capture('h-new'));
    await settle();
    expect(await storedIds(db), hasLength(1));
    expect(await keptAside(db), [stored]);
  });

  test('a readable list keeps nothing aside', () async {
    final (container, db) = await start(jsonEncode([good('w-ops', 'Ops', 'h-web')]));
    await settle();
    expect(container.read(savedTabGroupsProvider), hasLength(1));
    expect(await keptAside(db), isEmpty);
  });

  test('a workspace saved while the list is still being read is kept, with the stored ones', () async {
    final gate = Completer<void>();
    final (container, db) = await start(jsonEncode([good('w-ops', 'Ops', 'h-web')]), gate: gate);
    await settle();
    final id = container.read(savedTabGroupsProvider.notifier).saveCaptured('Early', capture('h-new'));
    gate.complete();
    await settle();
    expect([for (final g in container.read(savedTabGroupsProvider)) g.id], ['w-ops', id]);
    expect(await storedIds(db), ['w-ops', id]);
  });
}
