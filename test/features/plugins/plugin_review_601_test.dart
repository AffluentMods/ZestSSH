import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show Archive, ArchiveFile, ZipEncoder;
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_host_scope.dart';
import 'package:zestssh/features/plugins/plugin_kv_store.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_network_guard.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_policy.dart';
import 'package:zestssh/features/plugins/plugin_providers.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';
import 'package:zestssh/features/plugins/ui/plugin_panel_renderer.dart';
import 'package:zestssh/features/plugins/ui/plugins_page.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/ui/widgets/zest_dialog.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/services/profiles/active_profile.dart';

/// What went wrong for a person using plugins, one test for each.

class _Yes implements PluginActionApprover {
  @override
  Future<bool> confirmAction({
    required String pluginId,
    required String pluginName,
    required PluginTrustTier trustTier,
    required String callName,
    required String hostId,
    required String summary,
  }) async =>
      true;
}

Uint8List _zip(String id, String js, {List<String> permissions = const [], List<String> domains = const []}) {
  final zip = Archive();
  for (final (name, text) in [
    (
      'manifest.json',
      jsonEncode({
        'id': id,
        'name': 'Check',
        'version': '1.0.0',
        'apiVersion': kPluginApiVersion,
        'entry': 'main.js',
        'description': 'A plugin for a test.',
        'author': 'Test',
        'permissions': [
          for (final p in permissions) {'name': p, 'reason': 'Needed for this test.'},
        ],
        'domains': domains,
      })
    ),
    ('main.js', js),
  ]) {
    final bytes = utf8.encode(text);
    zip.addFile(ArchiveFile(name, bytes.length, bytes));
  }
  return Uint8List.fromList(ZipEncoder().encode(zip));
}

void main() {
  late Directory dir;
  late SimplePublicKey root;
  late AppDatabase db;

  setUpAll(() async => root = await (await Ed25519().newKeyPair()).extractPublicKey());
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('zest_plugins_601_');
    db = AppDatabase.forTesting(NativeDatabase.memory());
    for (final id in ['a', 'b']) {
      await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
          id: id, label: 'Host $id', host: '192.0.2.10', createdAt: DateTime.utc(2026), updatedAt: DateTime.utc(2026)));
    }
  });
  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  PluginRuntimeManager runtime({
    PluginActionApprover? approver,
    Future<SecretKey> Function()? key,
    Future<Map<String, Object?>> Function(String hostId, String command)? run,
    Future<List<InternetAddress>> Function(String host)? dns,
    Duration budget = kPluginEventCpuBudget,
  }) =>
      PluginRuntimeManager(
        verifier: PluginPackageVerifier(pinnedRootPublicKey: root),
        blocklist: PluginBlocklistStore(pinnedRootPublicKey: root),
        kvStore: PluginKvStore(
          backingFile: File('${dir.path}/plugin_kv.enc.json'),
          encryptionKeyLoader: key ?? () async => SecretKey(List.filled(32, 1)),
        ),
        registryFile: File('${dir.path}/installed_plugins.json'),
        consentMacKeyLoader: key ?? () async => SecretKey(List.filled(32, 1)),
        eventCpuBudget: budget,
        dnsLookup: dns,
        stepUp: StandardStepUpAuthenticator(
          hasOsOrAppLockAuth: true,
          onOsAuth: (_, _) async => true,
          onPersonalLocalConfirm: (_, _) async => true,
        ),
        approver: approver ?? _Yes(),
        backend: ZestAppPluginBackend(
          readDatabase: () => db,
          runSshCommand: run ?? (_, _) async => {'output': 'ok', 'stderr': '', 'exitCode': 0},
        ),
      );

  Widget app(Widget page) => MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: page),
      );

  group('where plugins are kept', () {
    tearDown(() => ProfilePaths.debugBase = null);

    test('on a device without profiles: in the folder the system gives the app', () async {
      expect(Profiles.current, isNull);
      ProfilePaths.debugBase = dir;
      await preparePluginStorage();
      expect(resolveDurablePluginStorageDir().path.replaceAll(r'\', '/'), '${dir.path.replaceAll(r'\', '/')}/plugins');
    });

    test('a key that is not in the keychain is not replaced while there are files it made', () async {
      await expectLater(loadOrCreatePluginKvSecretKey(keychain: _NoKeychain(), mayCreate: false), throwsStateError);
      expect((await (await loadOrCreatePluginKvSecretKey(keychain: _NoKeychain())).extractBytes()).length, 32);
    });
  });

  test('the runtime of a profile that closed runs and saves nothing more', () async {
    final rt = runtime();
    await rt.install(_zip('org.example.one', '1;'), allowSideload: true);
    await rt.flushRegistry();
    final saved = File('${dir.path}/installed_plugins.json').readAsStringSync();
    final going = runtime(run: (_, _) => Completer<Map<String, Object?>>().future);
    await going.install(_zip('org.example.wait', "await zest.commands.run('a', 'x');", permissions: ['commands.run']),
        allowSideload: true);
    await going.flushRegistry();
    rt.close();
    rt.setEnabled('org.example.one', false);
    await rt.flushRegistry();
    expect(File('${dir.path}/installed_plugins.json').readAsStringSync(), isNot(saved), reason: 'the other one saved');
    expect(File('${dir.path}/installed_plugins.json').readAsStringSync(), contains('org.example.wait'));
    await going.grantPermission('org.example.wait', PluginPermission.commandsRun);
    going.setHostScope('org.example.wait', {'a'});
    final run = going.runPlugin('org.example.wait');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    going.close();
    expect((await run).status, ScriptRunStatus.stopped);
  });

  test('another profile is another runtime', () async {
    final open = StateProvider<AppDatabase?>((_) => null);
    final container = ProviderContainer(overrides: [
      pluginStorageDirProvider.overrideWith((ref) {
        final which = ref.watch(open) == null ? 'one' : 'two';
        return Directory('${dir.path}/$which');
      }),
      pluginKvKeyLoaderProvider.overrideWithValue(() async => SecretKey(List.filled(32, 1))),
      pluginRootPublicKeyProvider.overrideWithValue(root),
    ]);
    addTearDown(container.dispose);
    final first = container.read(pluginRuntimeProvider);
    container.read(open.notifier).state = db;
    final second = container.read(pluginRuntimeProvider);
    expect(identical(first, second), isFalse);
    expect(second.registryFile!.path, contains('two'));
    expect(container.read(databaseSessionProvider), isNull);
  });

  test('a keychain that was locked is tried again; one whose key is gone can be started over', () async {
    final first = runtime();
    await first.install(_zip('org.example.one', '1;', permissions: ['hosts.read']), allowSideload: true);
    await first.grantPermission('org.example.one', PluginPermission.hostsRead);
    first.setHostScope('org.example.one', {'a'});
    await first.flushRegistry();

    var locked = true;
    final rt = runtime(key: () async => locked ? throw StateError('locked') : SecretKey(List.filled(32, 1)));
    await rt.initializeFromDisk();
    expect(rt.consentUnverified, isTrue);
    expect(rt.getPlugin('org.example.one')!.grantedHostIds, isEmpty);
    expect(await rt.retryConsent(), isFalse);
    locked = false;
    expect(await rt.retryConsent(), isTrue);
    expect(rt.getPlugin('org.example.one')!.grantedHostIds, {'a'});
    expect(rt.getPlugin('org.example.one')!.enabled, isTrue);

    var newKey = false;
    Future<SecretKey> lost() async => newKey ? SecretKey(List.filled(32, 2)) : throw StateError('gone');
    final over = runtime(key: lost);
    await over.initializeFromDisk();
    await over.startConsentOver(() async => newKey = true);
    expect(over.consentUnverified, isFalse);
    expect(over.getPlugin('org.example.one')!.grantedPermissions, isEmpty);
    over.setHostScope('org.example.one', {'b'});
    await over.flushRegistry();
    final again = runtime(key: lost);
    await again.initializeFromDisk();
    expect(again.consentUnverified, isFalse);
    expect(again.getPlugin('org.example.one')!.grantedHostIds, {'b'});
  });

  test('starting over leaves a plugin that was off switched off', () async {
    final first = runtime();
    for (final id in ['org.example.on', 'org.example.off']) {
      await first.install(_zip(id, '1;'), allowSideload: true);
    }
    first.setEnabled('org.example.off', false);
    await first.flushRegistry();
    var gone = true;
    final rt = runtime(key: () async => gone ? throw StateError('gone') : SecretKey(List.filled(32, 2)));
    await rt.initializeFromDisk();
    await rt.startConsentOver(() async => gone = false);
    expect(rt.getPlugin('org.example.on')!.enabled, isTrue);
    expect(rt.getPlugin('org.example.off')!.enabled, isFalse);
  });

  test('data that could not be read for a moment is kept and read later; data that is damaged starts over', () async {
    final first = runtime();
    await first.install(_zip('org.example.one', "await zest.storage.set('k', 'kept');"), allowSideload: true);
    expect((await first.runPlugin('org.example.one')).status, ScriptRunStatus.ok);
    await first.flushRegistry();
    await first.kvStore.flush();
    final file = File('${dir.path}/plugin_kv.enc.json');

    // The keychain does not answer the first question, and does the next ones.
    var asked = 0;
    final rt = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: root),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: root),
      kvStore: PluginKvStore(
        backingFile: file,
        encryptionKeyLoader: () async => asked++ == 0 ? throw StateError('busy') : SecretKey(List.filled(32, 1)),
      ),
      registryFile: File('${dir.path}/installed_plugins.json'),
      consentMacKeyLoader: () async => SecretKey(List.filled(32, 1)),
      stepUp: runtime().stepUp,
      approver: _Yes(),
      backend: ZestAppPluginBackend(),
    );
    await rt.initializeFromDisk();
    expect(rt.consentUnverified, isFalse);
    expect(file.existsSync(), isTrue);
    expect(rt.kvStore.isDamaged, isFalse);
    await rt.runPlugin('org.example.one');
    expect(rt.kvStore.get(rt.getPlugin('org.example.one')!.lineage, 'k'), 'kept');
    await rt.kvStore.flush();

    file.writeAsStringSync('{"v":1');
    final again = runtime();
    await again.initializeFromDisk();
    expect(again.kvStore.isLockedOrCorrupted, isFalse);
    expect(file.existsSync(), isFalse);
  });

  test('a redirect to another server takes no token along', () {
    const headers = {'authorization': 'Bearer t', 'x-api-key': 'k', 'accept': 'text/plain'};
    final from = Uri.parse('https://api.example.com/a');
    expect(pluginHeadersAfterRedirect(headers, from, Uri.parse('https://api.example.com/b')), headers);
    for (final to in ['https://files.example.com/a', 'https://api.example.com:8443/a']) {
      expect(pluginHeadersAfterRedirect(headers, from, Uri.parse(to)), {'accept': 'text/plain'});
    }
  });

  test('a name in a package cannot stand for more than a name', () {
    Uint8List zip(String name) {
      final a = Archive();
      for (final f in ['manifest.json', name]) {
        a.addFile(ArchiveFile(f, 1, [32]));
      }
      return Uint8List.fromList(ZipEncoder().encode(a));
    }

    expect(PluginPackageVerifier.extractSafeZip(zip('main.js')).keys, contains('main.js'));
    for (final name in ['a\t1\t${'0' * 64}\nmain.js', 'a\nb', 'a\tb', 'a\x7fb']) {
      expect(() => PluginPackageVerifier.extractSafeZip(zip(name)),
          throwsA(isA<PluginVerificationException>().having((e) => e.code, 'code', 'bad_path')));
    }
  });

  test('a download that is another plugin than the one chosen is not installed', () async {
    final rt = runtime();
    await expectLater(rt.install(_zip('org.example.other', '1;'), allowSideload: true, expectId: 'org.example.chosen'),
        throwsA(isA<PluginVerificationException>().having((e) => e.code, 'code', 'other_plugin')));
    expect(rt.installedPlugins, isEmpty);
  });

  test('a redirect to another server does not take what was sent to the first', () {
    final from = Uri.parse('https://api.example.com/a');
    final other = Uri.parse('https://files.example.com/a');
    for (final status in [301, 302, 307, 308]) {
      expect(
        () => pluginRequestAfterRedirect(status: status, from: from, to: other, method: 'POST', body: 'hosts'),
        throwsA(isA<PluginNetworkBlockedException>().having((e) => e.code, 'code', 'redirect_with_body')),
        reason: '$status',
      );
      final same = pluginRequestAfterRedirect(
          status: status, from: from, to: Uri.parse('https://api.example.com/b'), method: 'POST', body: 'hosts');
      expect((same.method, same.body), ('POST', 'hosts'), reason: '$status');
      final get = pluginRequestAfterRedirect(status: status, from: from, to: other, method: 'GET');
      expect((get.method, get.body), ('GET', null), reason: '$status');
    }
    final seeOther = pluginRequestAfterRedirect(status: 303, from: from, to: other, method: 'POST', body: 'hosts');
    expect((seeOther.method, seeOther.body), ('GET', null));
  });

  test('an update asks for what its own package adds, and for nothing where network was only never turned on', () async {
    final rootKey = await Ed25519().newKeyPair();
    final publisher = await Ed25519().newKeyPair();
    final market = await Ed25519().newKeyPair();
    final pub = await rootKey.extractPublicKey();
    Future<Uint8List> signed(String version, List<String> domains) => buildSignedPluginZip(
          files: {
            'manifest.json': utf8.encode(jsonEncode({
              'id': 'org.example.net',
              'name': 'Check',
              'version': version,
              'apiVersion': kPluginApiVersion,
              'entry': 'main.js',
              'description': 'A plugin for a test.',
              'author': 'Test',
              'permissions': [
                {'name': 'network', 'reason': 'Needed for this test.'}
              ],
              'domains': domains,
            })),
            'main.js': utf8.encode('1;'),
          },
          pluginId: 'org.example.net',
          publisherId: 'example',
          version: version,
          reviewTier: PluginTrustTier.unverified,
          rootKeyPair: rootKey,
          publisherKeyPair: publisher,
          publisherKeyId: 'pub-1',
          marketplaceKeyPair: market,
          marketplaceKeyId: 'mkt-1',
        );
    final rt = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: pub),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: pub),
      kvStore: PluginKvStore(),
      stepUp: runtime().stepUp,
      approver: _Yes(),
      backend: ZestAppPluginBackend(),
    );
    await rt.install(await signed('1.0.0', ['api.example.com']));
    String version() => rt.getPlugin('org.example.net')!.manifest.version;

    await rt.update(await signed('1.0.1', ['api.example.com']), askConsent: (_) async => fail('nothing is new'));
    expect(version(), '1.0.1');

    final more = await signed('1.0.2', ['api.example.com', 'other.example.com']);
    final asked = <Set<String>>[];
    Future<void> update(bool answer) => rt.update(more, askConsent: (diff) async {
          asked.add(diff.addedDomains);
          return answer;
        });
    await expectLater(update(false), throwsA(isA<PluginVerificationException>()));
    expect(version(), '1.0.1');
    await update(true);
    expect(version(), '1.0.2');
    expect(rt.getPlugin('org.example.net')!.approvedDomains, isEmpty, reason: 'what is new starts off');
    expect(asked, [{'other.example.com'}, {'other.example.com'}]);

    // A team's policy that no longer allows it, set while the question was open: the old one stays.
    final teamKey = await Ed25519().newKeyPair();
    await expectLater(
        rt.update(await signed('1.0.3', ['third.example.com']), askConsent: (_) async {
          final policy = await signTeamPluginPolicy(
              TeamPluginPolicy(
                  teamId: 'team', seq: 1, issuedAtUtc: DateTime.utc(2026, 12, 15), blockedPluginIds: const {'org.example.net'}),
              teamKey);
          expect((await rt.applySignedTeamPolicy(policy, await teamKey.extractPublicKey())).accepted, isTrue);
          return true;
        }),
        throwsA(isA<PluginVerificationException>().having((e) => e.code, 'code', 'team_policy_denied')));
    expect(version(), '1.0.2');
    final open = await signTeamPluginPolicy(
        TeamPluginPolicy(
            teamId: 'team', seq: 2, issuedAtUtc: DateTime.utc(2026, 12, 16), allowUnverifiedPlugins: true, allowSideload: true),
        teamKey);
    expect((await rt.applySignedTeamPolicy(open, await teamKey.extractPublicKey())).accepted, isTrue);

    // Removed while the question was open: nothing comes back.
    final last = await signed('1.0.3', ['third.example.com']);
    await expectLater(
        rt.update(last, askConsent: (_) async {
          rt.uninstall('org.example.net');
          return true;
        }),
        throwsA(isA<PluginVerificationException>().having((e) => e.code, 'code', 'changed_meanwhile')));
    expect(rt.getPlugin('org.example.net'), isNull);
  });

  test('one record that was changed does not hold up the others', () async {
    final first = runtime();
    for (final id in ['org.example.one', 'org.example.two']) {
      await first.install(_zip(id, '1;', permissions: ['hosts.read']), allowSideload: true);
      await first.grantPermission(id, PluginPermission.hostsRead);
      first.setHostScope(id, {'a'});
    }
    await first.flushRegistry();
    final file = File('${dir.path}/installed_plugins.json');
    final saved = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    ((saved['plugins'] as List).first as Map)['grantedHostIds'] = ['a', 'b'];
    file.writeAsStringSync(jsonEncode(saved));

    final rt = runtime();
    await rt.initializeFromDisk();
    expect(rt.consentUnverified, isFalse);
    expect(rt.getPlugin('org.example.one')!.grantedHostIds, isEmpty);
    expect(rt.getPlugin('org.example.one')!.enabled, isFalse);
    expect(rt.getPlugin('org.example.two')!.grantedHostIds, {'a'});
  });

  test('what was allowed is for the very package it was allowed to', () async {
    final first = runtime();
    await first.install(_zip('org.example.one', '1;', permissions: ['hosts.read']), allowSideload: true);
    await first.grantPermission('org.example.one', PluginPermission.hostsRead);
    first.setHostScope('org.example.one', {'a'});
    await first.flushRegistry();
    final file = File('${dir.path}/installed_plugins.json');
    final saved = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    ((saved['plugins'] as List).single as Map)['zipBase64'] =
        base64Encode(_zip('org.example.one', '2;', permissions: ['hosts.read']));
    file.writeAsStringSync(jsonEncode(saved));
    final rt = runtime();
    await rt.initializeFromDisk();
    expect(rt.getPlugin('org.example.one')!.enabled, isFalse);
    expect(rt.getPlugin('org.example.one')!.grantedPermissions, isEmpty);
    expect(rt.getPlugin('org.example.one')!.grantedHostIds, isEmpty);
  });

  test('network taken back during the name lookup: nothing is sent', () async {
    final lookup = Completer<List<InternetAddress>>();
    final rt = runtime(dns: (_) => lookup.future);
    await rt.install(
        _zip('org.example.net', "await zest.network.fetch('https://api.example.com/');",
            permissions: ['network'], domains: ['api.example.com']),
        allowSideload: true);
    await rt.grantPermission('org.example.net', PluginPermission.network, approveDomains: {'api.example.com'});
    final run = rt.runPlugin('org.example.net');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    rt.revokePermission('org.example.net', PluginPermission.network);
    lookup.complete([InternetAddress('93.184.216.34')]);
    expect((await run).error?.message, contains('changed meanwhile'));
    await rt.flushRegistry();
  });

  test('the same blocklist again voids no open question', () async {
    final keys = await Ed25519().newKeyPair();
    final pub = await keys.extractPublicKey();
    final rt = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: pub),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: pub),
      kvStore: PluginKvStore(),
      stepUp: runtime().stepUp,
      approver: _Yes(),
      backend: ZestAppPluginBackend(),
    );
    await rt.install(_zip('org.example.one', '1;'), allowSideload: true);
    final list = await signPluginBlocklist(
        seq: 2, issuedAtUtc: DateTime.utc(2026), expiresAtUtc: DateTime.utc(2100), rootKeyPair: keys);
    final before = rt.getPlugin('org.example.one')!.authRevision;
    expect((await rt.applyBlocklistUpdate(list)).accepted, isTrue);
    expect((await rt.applyBlocklistUpdate(list)).accepted, isTrue);
    expect(rt.getPlugin('org.example.one')!.authRevision, before);
  });

  test('a slow name lookup is not the plugin\'s time, and headers that frame a request are refused', () async {
    final rt = runtime(
      budget: const Duration(milliseconds: 1500),
      dns: (_) async {
        await Future<void>.delayed(const Duration(milliseconds: 1800));
        return const [];
      },
    );
    const js = '''
const said = [];
for (const headers of [undefined, { Host: 'other.example.com' }, { 'X-A': 'a\\r\\nHost: b' }]) {
  try { await zest.network.fetch('https://api.example.com/', { headers }); said.push('ok'); } catch (e) { said.push(e.message); }
}
await zest.storage.set('said', JSON.stringify(said));
''';
    await rt.install(_zip('org.example.net', js, permissions: ['network'], domains: ['api.example.com']),
        allowSideload: true);
    await rt.grantPermission('org.example.net', PluginPermission.network, approveDomains: {'api.example.com'});
    final res = await rt.runPlugin('org.example.net');
    expect(res.status, ScriptRunStatus.ok, reason: '${res.error?.message}');
    expect(rt.getPlugin('org.example.net')!.watchdogViolations, 0);
    final said = jsonDecode(rt.kvStore.get(rt.getPlugin('org.example.net')!.lineage, 'said')!) as List;
    expect(said[1], contains('cannot set the header "host"'));
    expect(said[2], contains('cannot be sent'));
  });

  test('a failed run leaves no panel of the one before, and a second run waits its turn', () async {
    final rt = runtime(run: (_, _) async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return {'output': '', 'exitCode': 0};
    });
    const js = '''
const n = Number((await zest.storage.get('n')) || 0);
await zest.storage.set('n', String(n + 1));
await zest.commands.run('a', 'true');
if (n > 0) throw new Error('broken now');
await zest.panels.render('main', { type: 'badge', text: 'first' });
''';
    await rt.install(_zip('org.example.one', js, permissions: ['commands.run']), allowSideload: true);
    await rt.grantPermission('org.example.one', PluginPermission.commandsRun);
    rt.setHostScope('org.example.one', {'a'});
    final first = rt.runPlugin('org.example.one');
    expect((await rt.runPlugin('org.example.one')).error?.message, 'It is still running.');
    expect((await first).status, ScriptRunStatus.ok);
    expect(rt.getPlugin('org.example.one')!.renderedPanels, isNotEmpty);
    final second = await rt.runPlugin('org.example.one');
    expect(second.error?.message, contains('broken now'));
    expect(rt.getPlugin('org.example.one')!.renderedPanels, isEmpty);
  });

  test('a plugin learns of open terminals only on its hosts, and reads one by the order the kit gives', () async {
    final rt = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: root),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: root),
      kvStore: PluginKvStore(),
      stepUp: runtime().stepUp,
      approver: _Yes(),
      backend: ZestAppPluginBackend(
        readDatabase: () => db,
        readSessions: () => [(id: 's1', title: 'Host a'), (id: 's2', title: 'Host b')],
        readSessionHostId: (s) => {'s1': 'a', 's2': 'b'}[s],
        readSessionTerminal: (s, lines) => '$s:$lines',
      ),
    );
    const js = '''
const open = await zest.terminal.sessions();
await zest.storage.set('open', JSON.stringify(open));
await zest.storage.set('text', await zest.terminal.read(open[0].hostId, open[0].id, 5));
''';
    await rt.install(_zip('org.example.term', js, permissions: ['terminal.read']), allowSideload: true);
    await rt.grantPermission('org.example.term', PluginPermission.terminalRead);
    rt.setHostScope('org.example.term', {'b'});
    final res = await rt.runPlugin('org.example.term');
    expect(res.status, ScriptRunStatus.ok, reason: '${res.error?.message}');
    final lineage = rt.getPlugin('org.example.term')!.lineage;
    expect(jsonDecode(rt.kvStore.get(lineage, 'open')!), [
      {'id': 's2', 'hostId': 'b', 'title': 'Host b'},
    ]);
    expect(rt.kvStore.get(lineage, 'text'), 's2:5');
  });

  group('the page', () {
    const js = '''
async function show(text) {
  await zest.panels.render('main', { type: 'section', title: 'T', children: [
    { type: 'badge', text }, { type: 'banner', message: 'm', actionLabel: 'Go', actionId: 'go' }] });
}
async function ask() { for (const h of ['a', 'b']) await zest.commands.run(h, 'uptime\\u202e'); }
zest.events.on('panel.action', async () => {
  const n = Number((await zest.storage.get('n')) || 0) + 1;
  await zest.storage.set('n', String(n));
  if (n === 2) throw new Error('that went wrong');
  await show('pressed ' + n);
});
if (zest.run.event === null) { await ask(); await show('ran'); }
''';

    Future<(PluginRuntimeManager, List<String>)> pump(WidgetTester tester, {Size size = const Size(1280, 800)}) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final bridge = PluginUiApprovalBridge();
      final ran = <String>[];
      final rt = PluginRuntimeManager(
        verifier: PluginPackageVerifier(pinnedRootPublicKey: root),
        blocklist: PluginBlocklistStore(pinnedRootPublicKey: root),
        kvStore: PluginKvStore(),
        stepUp: runtime().stepUp,
        approver: bridge,
        backend: ZestAppPluginBackend(
          readDatabase: () => db,
          runSshCommand: (h, c) async {
            ran.add(h);
            return {'output': '', 'exitCode': 0};
          },
        ),
      );
      await tester.runAsync(() async {
        await rt.install(_zip('org.example.one', js, permissions: ['commands.run']), allowSideload: true);
        await rt.grantPermission('org.example.one', PluginPermission.commandsRun);
      });
      rt.setHostScope('org.example.one', {'a', 'b'});
      await tester.pumpWidget(app(PluginsPage(
        runtime: rt,
        approvalBridge: bridge,
        loadPersonalHostCatalog: () async => const PluginHostScopeCatalog(hosts: [
          PluginScopeHost(id: 'a', label: 'Alpha', address: '192.0.2.10:22'),
          PluginScopeHost(id: 'b', label: 'Beta', address: '192.0.2.11:22'),
        ]),
      )));
      await tester.pumpAndSettle();
      return (rt, ran);
    }

    Future<void> until(WidgetTester tester, Finder finder) async {
      for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(finder, findsWidgets);
    }

    for (final size in [const Size(1280, 800), const Size(360, 640)]) {
      testWidgets('run, allow a command for all hosts at once, use the panel, close it: $size', (tester) async {
        final (_, ran) = await pump(tester, size: size);
        await tester.ensureVisible(find.text('Run'));
        await tester.tap(find.text('Run'));
        await until(tester, find.textContaining('Alpha (192.0.2.10:22)'));
        expect(find.textContaining(r'\u202e'), findsWidgets, reason: 'what turns text around is shown, not obeyed');
        await tester.ensureVisible(find.byKey(const ValueKey('plugin-ask-repeat')));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.byKey(const ValueKey('plugin-ask-repeat')));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('Allow once'));
        await until(tester, find.text('ran'));
        expect(ran, ['a', 'b'], reason: 'the second host was not asked about again');
        expect(find.textContaining('Beta (192.0.2.11:22)'), findsNothing);

        // Not wider or taller than it needs, and it can be closed.
        await tester.ensureVisible(find.text('Go'));
        await tester.pumpAndSettle();
        // Tapped twice at once: one run.
        await tester.tap(find.text('Go'));
        await tester.tap(find.text('Go'), warnIfMissed: false);
        await until(tester, find.text('pressed 1'));
        expect(find.byKey(const ValueKey('plugin-panel-failed')), findsNothing);
        await tester.ensureVisible(find.text('Go'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Go'));
        await until(tester, find.byKey(const ValueKey('plugin-panel-failed')));
        expect(find.textContaining('that went wrong'), findsOneWidget);
        // In a wide window it is on the page, beside the list; in a narrow one in a pop-up.
        expect(find.byType(ZestDialogShell), size.width > 1000 ? findsNothing : findsOneWidget);
        await tester.ensureVisible(find.text('Close').last);
        await tester.tap(find.text('Close').last);
        await tester.pumpAndSettle();
        expect(find.text('pressed 1'), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('removing asks first', (tester) async {
      final (rt, _) = await pump(tester);
      expect(find.text('Test, version 1.0.0, Local file'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('plugin-remove-org.example.one')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(rt.getPlugin('org.example.one'), isNotNull);
    });
  });

  testWidgets("a form's next step has its own fields, with nothing of the last one", (tester) async {
    Map<String, Object?>? sent;
    Widget panel(String field) => app(SingleChildScrollView(
          child: PluginPanelRenderer(
            pluginName: 'P',
            trustTier: PluginTrustTier.sideload,
            tree: {
              'type': 'form',
              'id': 'steps',
              'submitLabel': 'Next',
              'fields': [
                {'name': field, 'label': field},
              ],
            },
            onAction: (_, payload) => sent = payload,
          ),
        ));
    await tester.pumpWidget(panel('city'));
    await tester.enterText(find.byType(TextField), 'Oslo');
    await tester.pumpWidget(panel('street'));
    await tester.enterText(find.byType(TextField), 'Main');
    await tester.tap(find.text('Next'));
    expect(sent, {'street': 'Main'});
  });

  testWidgets('a panel with a value of another kind says what is wrong, and never breaks the page', (tester) async {
    for (final tree in <Map<String, Object?>>[
      {'type': 'chart', 'series': [{'label': 'a', 'value': '5'}]},
      {'type': 'list', 'items': 'one'},
      {'type': 'table', 'columns': ['a'], 'rows': [{'a': 1}]},
      {'type': 'section', 'title': {'x': 1}, 'children': <Object?>[]},
      {'type': 'tabs', 'tabs': ['one']},
      {'type': 'progress', 'label': 'x', 'value': 'half'},
    ]) {
      expect(validatePluginPanelTree(tree), isNotEmpty, reason: '$tree');
      await tester.pumpWidget(app(SingleChildScrollView(
          child: PluginPanelRenderer(pluginName: 'P', trustTier: PluginTrustTier.sideload, tree: tree))));
      expect(tester.takeException(), isNull, reason: '$tree');
      expect(find.textContaining('cannot be shown'), findsOneWidget);
    }
    final numbers = {
      'type': 'section',
      'title': 7,
      'children': [
        {'type': 'stat_tiles', 'tiles': [{'label': 'n', 'value': 3}]},
        {'type': 'table', 'columns': ['a'], 'rows': [[1]]},
      ],
    };
    expect(validatePluginPanelTree(numbers), isEmpty);
    await tester.pumpWidget(app(SingleChildScrollView(
        child: PluginPanelRenderer(pluginName: 'P', trustTier: PluginTrustTier.sideload, tree: numbers))));
    expect(tester.takeException(), isNull);
  });
}

class _NoKeychain extends Fake implements FlutterSecureStorage {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      invocation.memberName == #read ? Future<String?>.value() : Future<void>.value();
}
