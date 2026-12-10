import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart' show kInAppAiName;
import 'package:zestssh/features/mcp/mcp_scopes.dart';
import 'package:zestssh/features/mcp/mcp_tokens.dart';
import 'package:zestssh/features/scripting/host_scope.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/services/clear_all_data.dart';
import 'package:zestssh/services/profiles/profile_preferences.dart';

import 'mcp_test_support.dart';

/// A token per AI app (5.0, the security pass's S7): the tokens are kept as hashes with the name
/// the person gave each, a token says which app calls, and the one token every app shared before
/// 5.0 goes on working as the first of them, with every host any app's name could reach with it.
/// Names and tokens are made up.
///
/// The plan in these tests: Squeezed unless a test says otherwise (the free plan has one AI app).
class _Plan extends StateNotifier<bool> implements ProStatusNotifier {
  _Plan(super.squeezed);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final en = lookupAppLocalizations(const Locale('en'));
  const keychain = FlutterSecureStorage();

  /// A start of the app on what the keychain and the preferences hold now.
  Future<ProviderContainer> again({bool database = true}) async {
    L10nGlobal.update(en);
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-me', email: 'me@example.com')),
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Plan(true)),
    ]);
    addTearDown(container.dispose);
    if (!database) return container;
    final tree = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(tree.close);
    container.read(databaseSessionProvider.notifier).seed(tree);
    final at = DateTime(2026, 11, 1);
    for (final (id, name) in const [('g1', 'Web'), ('g2', 'Databases')]) {
      await tree.into(tree.connectionGroups).insert(ConnectionGroupsCompanion.insert(id: id, name: name, createdAt: at));
    }
    for (final (id, group) in const [('h1', 'g1'), ('h2', 'g1'), ('h3', 'g2'), ('h4', null)]) {
      await tree.into(tree.connections).insert(ConnectionsCompanion.insert(
          id: id, label: id, host: '10.50.0.1', createdAt: at, updatedAt: at).copyWith(groupId: Value(group)));
    }
    return container;
  }

  /// A first start on [inKeychain] and [inPrefs].
  Future<ProviderContainer> start({
    Map<String, String> inKeychain = const {},
    Map<String, Object> inPrefs = const {},
    bool database = true,
  }) {
    FlutterSecureStorage.setMockInitialValues({...inKeychain});
    SharedPreferences.setMockInitialValues({...inPrefs});
    return again(database: database);
  }

  String scopes(Map<String, Object> byKey) => jsonEncode(byKey);
  const all = {'kind': 'all'};
  Map<String, Object> hosts(List<String> ids) => {'kind': 'hosts', 'ids': ids};
  Map<String, Object> groups(List<String> ids) => {'kind': 'groups', 'ids': ids};

  test('the free plan\'s AI app is the first of the kept list; removed, the next one is; with Squeezed or a team '
      'seat every app works', () {
    expect(kMcpFreeApps, 1);
    final a = appToken(kTokenA, 'zmcp_one');
    final b = appToken(kTokenB, 'zmcp_two', label: 'Cursor');
    final c = appToken('cccccccccccccccc', 'zmcp_three', label: 'Codex');
    expect(mcpFreeApps(const []), isEmpty);
    expect([for (final t in mcpFreeApps([a, b, c])) t.id], [kTokenA]);
    expect([for (final t in mcpFreeApps([b, c])) t.id], [kTokenB], reason: 'the first removed');
    expect([for (final t in mcpFreeApps([a, c])) t.id], [kTokenA], reason: 'another removed: the same one');
    expect(mcpAppWorks(kTokenA, [a, b, c], everyApp: false), isTrue);
    expect(mcpAppWorks(kTokenB, [a, b, c], everyApp: false), isFalse);
    expect(mcpAppWorks('cccccccccccccccc', [a, b, c], everyApp: false), isFalse);
    expect(mcpAppWorks(kTokenB, [b, c], everyApp: false), isTrue);
    for (final t in [a, b, c]) {
      expect(mcpAppWorks(t.id, [a, b, c], everyApp: true), isTrue);
    }
    // Using an app does not change which one is first.
    expect([for (final t in mcpFreeApps([a, b.usedAt(DateTime.utc(2026, 11, 21))])) t.id], [kTokenA]);
  });

  test('adding an AI app: the free plan takes one and refuses a second, with nothing added or kept; Squeezed and a '
      'team seat take more', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    L10nGlobal.update(en);
    final prefs = await SharedPreferences.getInstance();
    late _Plan plan;
    final container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-me', email: 'me@example.com')),
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => plan = _Plan(false)),
    ]);
    addTearDown(container.dispose);
    container.read(isProProvider);
    final tokens = container.read(mcpTokensProvider.notifier);
    final first = (await tokens.add('Claude Code on this PC'))!;
    final keptThen = await keychain.read(key: kMcpTokensKey);
    await expectLater(tokens.add('Cursor'), throwsA(isA<McpAppsNeedSqueezed>()));
    expect([for (final t in container.read(mcpTokensProvider).value!) t.id], [first.app.id]);
    expect(await keychain.read(key: kMcpTokensKey), keptThen, reason: 'nothing written');

    // Squeezed: a second one.
    plan.state = true;
    final second = (await tokens.add('Cursor'))!;
    // A team seat (the full app, as Squeezed): a third.
    container.read(teamSeatProvider.notifier).state = true;
    expect(container.read(accountPlanProvider), AccountPlan.teamSeat);
    final third = (await tokens.add('Codex'))!;
    expect([for (final t in container.read(mcpTokensProvider).value!) t.id],
        [first.app.id, second.app.id, third.app.id]);

    // The plan ended with three kept: none is added, each can be removed, and the oldest left is the free one.
    container.read(teamSeatProvider.notifier).state = false;
    plan.state = false;
    await expectLater(tokens.add('Windsurf'), throwsA(isA<McpAppsNeedSqueezed>()));
    await tokens.remove(first.app.id);
    final left = container.read(mcpTokensProvider).value!;
    expect([for (final t in mcpFreeApps(left)) t.id], [second.app.id]);
    await tokens.remove(second.app.id);
    await tokens.remove(third.app.id);
    expect((await tokens.add('Windsurf'))!.app.label, 'Windsurf', reason: 'the free plan\'s one again');
  });

  test('a token is found among the apps\' by its hash; anything else is nobody', () {
    final apps = [appToken(kTokenA, 'zmcp_one'), appToken(kTokenB, 'zmcp_two', label: 'Cursor')];
    expect(mcpTokenOf('Bearer zmcp_two', apps)?.id, kTokenB);
    expect(mcpTokenOf('bearer zmcp_one', apps)?.id, kTokenA);
    expect(mcpTokenOf('BEARER  zmcp_one ', apps)?.id, kTokenA);
    for (final bad in [
      null,
      '',
      'Bearer',
      'Bearer ',
      'Basic zmcp_one',
      'zmcp_one',
      'Bearer zmcp_on',
      'Bearer zmcp_onee',
      'Bearer ZMCP_ONE',
      // What is kept is not what is sent: a kept hash read out of the keychain's entry opens nothing.
      'Bearer ${apps.first.hash}',
    ]) {
      expect(mcpTokenOf(bad, apps), isNull, reason: '$bad');
    }
    expect(mcpTokenOf('Bearer zmcp_one', const []), isNull, reason: 'no app added: nobody is served');
    expect(apps.first.hash, hasLength(64));
    expect(keptTokens(apps), isNot(contains('zmcp_one')), reason: 'the token itself is never kept');
    // An entry with no hash matches nothing, whatever is sent.
    final hollow = McpAppToken(id: kTokenA, label: 'x', hash: '', createdAt: DateTime.utc(2026));
    expect(mcpTokenOf('Bearer ', [hollow]), isNull);
    expect(mcpTokenOf('Bearer zmcp_one', [hollow]), isNull);
    expect(newMcpTokenId(), matches(RegExp(r'^[0-9a-f]{16}$')));
    expect(newMcpTokenId(), isNot(newMcpTokenId()));
  });

  test('what is read back as an app\'s token: only an entry with an id and a hash of the right shape; a label '
      'comes back clean and cut', () {
    final hash = mcpTokenHash('zmcp_one');
    final override = String.fromCharCode(0x202e), zeroWidth = String.fromCharCode(0x200b);
    final read = McpAppToken.fromJson({
      'id': kTokenA,
      'hash': hash,
      'label': 'Claude${override}Desktop\n',
      'createdAt': '2026-11-20T08:00:00.000Z',
      'lastUsedAt': '2026-11-21T09:30:00.000Z',
      'fromBefore': true,
    })!;
    expect(read.label, 'ClaudeDesktop', reason: 'no direction override, no line break');
    expect((read.createdAt, read.lastUsedAt, read.fromBefore),
        (DateTime.utc(2026, 11, 20, 8), DateTime.utc(2026, 11, 21, 9, 30), true));
    expect(McpAppToken.fromJson(jsonDecode(jsonEncode(read.toJson())))!.toJson(), read.toJson());
    for (final bad in <Object?>[
      null,
      'zmcp_one',
      {'hash': hash},
      {'id': '', 'hash': hash},
      {'id': 'token', 'hash': hash},
      {'id': kTokenA},
      {'id': kTokenA, 'hash': ''},
      {'id': kTokenA, 'hash': 'zmcp_one'},
      {'id': kTokenA, 'hash': hash.toUpperCase()},
    ]) {
      expect(McpAppToken.fromJson(bad), isNull, reason: '$bad');
    }
    expect(cleanMcpTokenLabel('  ${'x' * 80} '), hasLength(kMcpTokenLabelMax));
    expect(cleanMcpTokenLabel(' $zeroWidth\t'), isEmpty);
  });

  test('a fresh install has no token until an app is added; adding one gives its token once and keeps its hash and '
      'the name', () async {
    final container = await start();
    expect(await container.read(mcpTokensProvider.future), isEmpty);
    expect(await keychain.read(key: kMcpTokensKey), '[]');
    expect(await keychain.read(key: kMcpLegacyTokenKey), isNull, reason: 'none is made for anyone');
    final notifier = container.read(mcpTokensProvider.notifier);
    expect(await notifier.add('  '), isNull, reason: 'an app needs a name');
    expect(container.read(mcpTokensProvider).value, isEmpty);

    final first = (await notifier.add(' Claude Desktop on this PC '))!;
    expect(first.token, startsWith('zmcp_'));
    expect((first.app.label, first.app.fromBefore, first.app.lastUsedAt), ('Claude Desktop on this PC', false, null));
    final second = (await notifier.add('Cursor'))!;
    expect(second.token, isNot(first.token));
    expect(second.app.id, isNot(first.app.id));
    final apps = container.read(mcpTokensProvider).value!;
    expect(mcpTokenOf('Bearer ${first.token}', apps)?.id, first.app.id);
    expect(mcpTokenOf('Bearer ${second.token}', apps)?.label, 'Cursor');
    final kept = (await keychain.read(key: kMcpTokensKey))!;
    expect(kept, allOf(isNot(contains(first.token)), isNot(contains(second.token))));
    expect(kept, allOf(contains(mcpTokenHash(first.token)), contains('Claude Desktop on this PC')));

    // The next start: the same two, by the tokens given then.
    final next = await again();
    final read = await next.read(mcpTokensProvider.future);
    expect([for (final a in read) a.id], [first.app.id, second.app.id]);
    expect(mcpTokenOf('Bearer ${first.token}', read)?.id, first.app.id);
    expect(await keychain.read(key: kMcpTokensKey), kept, reason: 'nothing is written by reading');
  });

  test('removing an app: its token is nobody\'s, the hosts chosen for it are forgotten, the others stay', () async {
    final container = await start();
    final notifier = container.read(mcpTokensProvider.notifier);
    final a = (await notifier.add('Claude Code'))!, b = (await notifier.add('Cursor'))!;
    final scopesOf = container.read(mcpScopesProvider.notifier);
    await scopesOf.set(mcpTokenScopeKey(a.app.id), const HostScope.all());
    await scopesOf.set(mcpTokenScopeKey(b.app.id), HostScope.hosts(['h1']));
    await notifier.remove(a.app.id);
    final apps = container.read(mcpTokensProvider).value!;
    expect(mcpTokenOf('Bearer ${a.token}', apps), isNull);
    expect(mcpTokenOf('Bearer ${b.token}', apps)?.id, b.app.id);
    expect(container.read(mcpScopesProvider), {mcpTokenScopeKey(b.app.id): HostScope.hosts(['h1'])});
    expect((await keychain.read(key: kMcpTokensKey))!, isNot(contains(a.app.hash)));
    await notifier.remove(a.app.id);
    await notifier.remove('ffffffffffffffff');
    expect(container.read(mcpTokensProvider).value, hasLength(1), reason: 'removing what is not there changes nothing');
    final next = await again();
    expect(mcpTokenOf('Bearer ${a.token}', await next.read(mcpTokensProvider.future)), isNull);
  });

  test('the move from the one token: it goes on working as the first app, named as from before 5.0, with every host '
      'any app\'s name could reach; the names\' scopes are gone and the in-app AI\'s is left', () async {
    final container = await start(inKeychain: {
      kMcpLegacyTokenKey: 'zmcp_the-old-one'
    }, inPrefs: {
      kMcpScopesKey: scopes({
        'Claude Code': hosts(['h1']),
        'Cursor': hosts(['h4', 'h1']),
        '': {'kind': 'none'},
        kInAppAiName: all,
      }),
    });
    final apps = await container.read(mcpTokensProvider.future);
    final app = apps.single;
    expect((app.label, app.fromBefore), (en.mcpTokenFromBefore, true));
    expect(mcpTokenOf('Bearer zmcp_the-old-one', apps)?.id, app.id, reason: 'nothing the person set up stops working');
    expect(await keychain.read(key: kMcpLegacyTokenKey), isNull);
    expect((await keychain.read(key: kMcpTokensKey))!, isNot(contains('zmcp_the-old-one')));
    expect(container.read(mcpScopesProvider), {
      kInAppAiName: const HostScope.all(),
      mcpTokenScopeKey(app.id): HostScope.hosts(['h1', 'h4']),
    });
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kMcpScopesKey), isNot(contains('Claude Code')), reason: 'nothing is kept by a name any more');

    // The next start changes nothing: the same app, the same hosts.
    final next = await again();
    expect((await next.read(mcpTokensProvider.future)).single.id, app.id);
    expect(next.read(mcpScopesProvider)[mcpTokenScopeKey(app.id)], HostScope.hosts(['h1', 'h4']));
    // A token made later starts with no host: it is not the old one.
    final added = (await next.read(mcpTokensProvider.notifier).add('Codex'))!;
    expect(next.read(mcpScopesProvider.notifier).of(mcpTokenScopeKey(added.app.id)), const HostScope.none());
  });

  test('the widest of the names\' scopes: all where one was all; groups or hosts joined; groups and hosts together '
      'as the hosts they hold now', () async {
    Future<HostScope?> moved(Map<String, Object> byName, {bool database = true}) async {
      final container = await start(
          inKeychain: {kMcpLegacyTokenKey: 'zmcp_old'}, inPrefs: {kMcpScopesKey: scopes(byName)}, database: database);
      final app = (await container.read(mcpTokensProvider.future)).single;
      expect(container.read(mcpScopesProvider).keys.where((k) => k != mcpTokenScopeKey(app.id)), isEmpty);
      return container.read(mcpScopesProvider)[mcpTokenScopeKey(app.id)];
    }

    expect(await moved({'A': hosts(['h1']), 'B': all, 'C': groups(['g2'])}), const HostScope.all());
    expect(await moved({'A': groups(['g1']), 'B': groups(['g2', 'g1'])}), HostScope.groups(['g1', 'g2']));
    expect(await moved({'A': groups(['g1']), 'B': hosts(['h4'])}), HostScope.hosts(['h1', 'h2', 'h4']),
        reason: 'the group Web holds h1 and h2 now');
    expect(await moved({'A': groups(['g1']), 'B': hosts(['h4'])}, database: false), HostScope.hosts(['h4']),
        reason: 'with the host list closed the groups cannot be read: never more than was chosen');
    expect(await moved({'A': {'kind': 'none'}, 'B': groups([])}), isNull, reason: 'none was set: none');
    expect(await moved({'A': 'not a scope'}), isNull);

    expect(await mcpWidestScope(const []), const HostScope.none());
    expect(await mcpWidestScope([HostScope.hosts(['h1']), HostScope.groups(['g1'])],
        hostsInGroups: (ids) async => {for (final g in ids) 'in-$g'}), HostScope.hosts(['h1', 'in-g1']));
  });

  test('nobody had a token: none is made, a name\'s scope left behind goes, the in-app AI\'s stays as it was',
      () async {
    final untouched = scopes({kInAppAiName: hosts(['h2'])});
    var container = await start(inPrefs: {kMcpScopesKey: untouched});
    expect(await container.read(mcpTokensProvider.future), isEmpty);
    expect((await SharedPreferences.getInstance()).getString(kMcpScopesKey), untouched, reason: 'not written again');

    container = await start(inPrefs: {kMcpScopesKey: scopes({'Claude Code': all, kInAppAiName: hosts(['h2'])})});
    expect(await container.read(mcpTokensProvider.future), isEmpty);
    expect(container.read(mcpScopesProvider), {kInAppAiName: HostScope.hosts(['h2'])});

    // What was kept as the token is not one: nothing is made of it, and it goes.
    container = await start(inKeychain: {kMcpLegacyTokenKey: 'password123'}, inPrefs: {kMcpScopesKey: scopes({'A': all})});
    expect(await container.read(mcpTokensProvider.future), isEmpty);
    expect(await keychain.read(key: kMcpLegacyTokenKey), isNull);
    expect(container.read(mcpScopesProvider), isEmpty);

    container = await start();
    expect(await container.read(mcpTokensProvider.future), isEmpty);
    expect((await SharedPreferences.getInstance()).getString(kMcpScopesKey), isNull);
  });

  test('two profiles on one computer: the hosts chosen for each AI app and for ZestSSH AI are the profile\'s own, '
      'and one profile\'s first look at its AI apps leaves the other\'s as they were', () async {
    L10nGlobal.update(en);
    FlutterSecureStorage.setMockInitialValues({});
    // What an earlier build kept in the computer's own store: no profile's in particular.
    SharedPreferences.setMockInitialValues({
      kMcpScopesKey: scopes({kInAppAiName: all, 'token:0123456789abcdef': all}),
    });
    final raw = await SharedPreferences.getInstance();
    final prefs = ProfilePreferences(raw);
    final first = AppDatabase.forTesting(NativeDatabase.memory());
    final second = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(first.close);
    addTearDown(second.close);
    final container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-me', email: 'me@example.com')),
      sharedPreferencesProvider.overrideWithValue(prefs),
    ]);
    addTearDown(container.dispose);
    // A change of profile: its settings are read, and what held a person's state is built again.
    Future<void> open(AppDatabase db, Map<String, String> itsKeychain) async {
      FlutterSecureStorage.setMockInitialValues(itsKeychain);
      await prefs.load(db);
      container
        ..invalidate(mcpScopesProvider)
        ..invalidate(mcpTokensProvider);
    }

    await open(first, {});
    expect(container.read(mcpScopesProvider), isEmpty, reason: 'all hosts is never inherited from the shared store');
    expect(raw.containsKey(kMcpScopesKey), isFalse);
    final app = (await container.read(mcpTokensProvider.notifier).add('Claude Code'))!.app;
    final scopesOf = container.read(mcpScopesProvider.notifier);
    await scopesOf.set(mcpTokenScopeKey(app.id), HostScope.hosts(['h1']));
    await scopesOf.set(kInAppAiName, const HostScope.all());
    expect(raw.containsKey(kMcpScopesKey), isFalse, reason: 'kept with the profile, not with the computer');
    final firstKeychain = await keychain.readAll();

    // Another person's profile: no AI app yet, and it looks at Settings > AI apps.
    await open(second, {});
    expect(container.read(mcpScopesProvider), isEmpty);
    expect(container.read(mcpScopesProvider.notifier).of(kInAppAiName), const HostScope.none(),
        reason: 'none until this person chooses');
    expect(await container.read(mcpTokensProvider.future), isEmpty);
    await container.read(mcpScopesProvider.notifier).set(kInAppAiName, HostScope.hosts(['h4']));

    // Back in the first: as it was left.
    await open(first, firstKeychain);
    expect((await container.read(mcpTokensProvider.future)).single.id, app.id);
    expect(container.read(mcpScopesProvider), {
      mcpTokenScopeKey(app.id): HostScope.hosts(['h1']),
      kInAppAiName: const HostScope.all(),
    });
    await open(second, {});
    expect(container.read(mcpScopesProvider), {kInAppAiName: HostScope.hosts(['h4'])});
  });

  test('Clear all data: the AI apps\' tokens stop working at once, the hosts chosen for them and for ZestSSH AI '
      'go, and so does what AI apps did', () async {
    final container = await start(inKeychain: {kMcpLegacyTokenKey: 'zmcp_the-old-one'});
    final tree = container.read(treeDatabaseProvider);
    final notifier = container.read(mcpTokensProvider.notifier);
    final added = (await notifier.add('Claude Code'))!;
    final scopesOf = container.read(mcpScopesProvider.notifier);
    await scopesOf.set(mcpTokenScopeKey(added.app.id), const HostScope.all());
    await scopesOf.set(kInAppAiName, const HostScope.all());
    await tree.automationHistoryDao.insert(AutomationHistoryCompanion(
        id: const Value('a1'),
        timestamp: Value(DateTime(2026, 11, 20)),
        action: const Value('mcp_run_command'),
        connectionId: const Value('h1'),
        command: const Value('uptime'),
        success: const Value(true),
        elapsedMs: const Value(0)));
    expect(container.read(mcpTokensProvider).value, hasLength(2));

    await clearAllDataOnThisDevice(
      tree: tree,
      secureStorage: container.read(secureStorageProvider),
      preferences: container.read(sharedPreferencesProvider),
      forgetOrchards: () async {},
      forgetAiApps: () => container.read(mcpTokensProvider.notifier).removeAll(),
    );
    final apps = container.read(mcpTokensProvider).value!;
    expect(apps, isEmpty);
    expect(mcpTokenOf('Bearer ${added.token}', apps), isNull);
    expect(mcpTokenOf('Bearer zmcp_the-old-one', apps), isNull);
    expect(container.read(mcpScopesProvider), isEmpty, reason: 'all hosts does not wait for the next host added');
    expect(await tree.automationHistoryDao.getAll(), isEmpty);
    // And at the next start: none comes back.
    final next = await again();
    expect(await next.read(mcpTokensProvider.future), isEmpty);
    expect(next.read(mcpScopesProvider), isEmpty);
    expect(await keychain.read(key: kMcpLegacyTokenKey), isNull);
  });

  test('a move cut short after the hosts were kept comes to the same at the next start', () async {
    // The hosts were kept for a token whose entry was never written; the old token is still there.
    final container = await start(inKeychain: {
      kMcpLegacyTokenKey: 'zmcp_old'
    }, inPrefs: {
      kMcpScopesKey: scopes({'token:0123456789abcdef': hosts(['h1', 'h4']), kInAppAiName: all}),
    });
    final app = (await container.read(mcpTokensProvider.future)).single;
    expect(app.id, isNot('0123456789abcdef'));
    expect(container.read(mcpScopesProvider),
        {kInAppAiName: const HostScope.all(), mcpTokenScopeKey(app.id): HostScope.hosts(['h1', 'h4'])});
  });

  test('when an app last called: noted to the minute, written to the keychain at most every five, never for an app '
      'that is gone', () async {
    final container = await start();
    final notifier = container.read(mcpTokensProvider.notifier);
    final app = (await notifier.add('Claude Code'))!.app;
    DateTime? last() => container.read(mcpTokensProvider).value!.single.lastUsedAt;
    Future<String> kept() async {
      await pumpEventQueue();
      return (await keychain.read(key: kMcpTokensKey))!;
    }

    final at = DateTime.utc(2026, 11, 25, 10);
    String iso(Duration later) => at.add(later).toIso8601String();
    notifier.used(app.id, at);
    expect(last(), at);
    expect(await kept(), contains(iso(Duration.zero)));
    notifier.used(app.id, at.add(const Duration(seconds: 30)));
    expect(last(), at, reason: 'within the minute: nothing changes');
    notifier.used(app.id, at.add(const Duration(minutes: 2)));
    expect(last(), at.add(const Duration(minutes: 2)));
    expect(await kept(), isNot(contains(iso(const Duration(minutes: 2)))), reason: 'written five minutes apart');
    notifier.used(app.id, at.add(const Duration(minutes: 6)));
    expect(await kept(), contains(iso(const Duration(minutes: 6))));

    notifier.used('ffffffffffffffff', at.add(const Duration(hours: 1)));
    await notifier.remove(app.id);
    notifier.used(app.id, at.add(const Duration(hours: 2)));
    expect(container.read(mcpTokensProvider).value, isEmpty, reason: 'a use that lands after Remove brings nothing back');
    expect(await kept(), '[]');
  });

  test('two kept entries with one id are one app: the first, never two tokens sharing what one was allowed',
      () async {
    final twice = [appToken(kTokenA, 'zmcp_one'), appToken(kTokenA, 'zmcp_two', label: 'Another'), appToken(kTokenB, 'zmcp_b')];
    final container = await start(inKeychain: {kMcpTokensKey: keptTokens(twice)});
    final apps = await container.read(mcpTokensProvider.future);
    expect([for (final a in apps) a.id], [kTokenA, kTokenB]);
    expect(mcpTokenOf('Bearer zmcp_one', apps)?.id, kTokenA);
    expect(mcpTokenOf('Bearer zmcp_two', apps), isNull);
    // What is no list at all is no app.
    for (final bad in ['{', '{"id":"x"}', '"zmcp_one"', '[3, null, "x"]']) {
      final c = await start(inKeychain: {kMcpTokensKey: bad});
      expect(await c.read(mcpTokensProvider.future), isEmpty, reason: bad);
    }
  });
}
