import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_host_scope.dart';
import 'package:zestssh/features/plugins/plugin_kv_store.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_policy.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_providers.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';
import 'package:zestssh/features/plugins/ui/plugins_page.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/theme/zest_tokens.dart';

/// Using plugins is part of Squeezed; a plugin's two seconds are its own time,
/// never the person's or a server's; and the question before a command names
/// the server it runs on.

class _Approver implements PluginActionApprover {
  _Approver(this.answer);
  final Future<bool> Function() answer;

  @override
  Future<bool> confirmAction({
    required String pluginId,
    required String pluginName,
    required PluginTrustTier trustTier,
    required String callName,
    required String hostId,
    required String summary,
  }) =>
      answer();
}

void main() {
  late SimpleKeyPair root, publisher, market;
  late SimplePublicKey rootPub;
  late AppDatabase db;

  setUpAll(() async {
    root = await Ed25519().newKeyPair();
    publisher = await Ed25519().newKeyPair();
    market = await Ed25519().newKeyPair();
    rootPub = await root.extractPublicKey();
  });
  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await db.connectionsDao.insertConnection(
        ConnectionsCompanion.insert(id: 'host-a', label: 'Web Alpha', host: '192.0.2.10', createdAt: DateTime.utc(2026), updatedAt: DateTime.utc(2026)));
  });
  tearDown(() => db.close());

  Future<Uint8List> signed(String id, String js, {Map<String, Uint8List>? files, PluginTrustTier? tier, String version = '1.0.0'}) =>
      buildSignedPluginZip(
        files: files ??
            {
              'manifest.json': utf8.encode(jsonEncode({
                'id': id,
                'name': 'Check',
                'version': '1.0.0',
                'apiVersion': kPluginApiVersion,
                'entry': 'main.js',
                'description': 'A plugin for a test.',
                'author': 'Test',
                'permissions': [
                  {'name': 'commands.run', 'reason': 'Run a command on the chosen host.'},
                ],
              })),
              'main.js': utf8.encode(js),
            },
        pluginId: id,
        publisherId: 'affluentlabs',
        version: version,
        reviewTier: tier ?? PluginTrustTier.verified,
        rootKeyPair: root,
        publisherKeyPair: publisher,
        publisherKeyId: 'pub-1',
        marketplaceKeyPair: market,
        marketplaceKeyId: 'mkt-1',
      );

  PluginRuntimeManager runtime({
    PluginActionApprover? approver,
    Future<Map<String, Object?>> Function(String hostId, String command)? run,
    Duration budget = kPluginEventCpuBudget,
    bool Function()? mayUse,
  }) =>
      PluginRuntimeManager(
        verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
        blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
        kvStore: PluginKvStore(),
        eventCpuBudget: budget,
        mayUsePlugins: mayUse,
        stepUp: StandardStepUpAuthenticator(
          hasOsOrAppLockAuth: true,
          onOsAuth: (_, _) async => true,
          onPersonalLocalConfirm: (_, _) async => true,
        ),
        approver: approver ?? _Approver(() async => true),
        backend: ZestAppPluginBackend(
          readDatabase: () => db,
          runSshCommand: run ?? (_, _) async => {'output': 'ok', 'exitCode': 0},
        ),
      );

  test('without Squeezed nothing is installed or run, and what is installed stays', () async {
    var squeezed = false;
    final rt = runtime(mayUse: () => squeezed);
    final zip = await signed('org.example.plan', '1;');
    await expectLater(rt.install(zip),
        throwsA(isA<PluginVerificationException>().having((e) => e.message, 'message', kPluginsNeedSqueezed)));
    expect(rt.installedPlugins, isEmpty);

    squeezed = true;
    await rt.install(zip);
    expect((await rt.runPlugin('org.example.plan')).status, ScriptRunStatus.ok);

    squeezed = false;
    final refused = await rt.runPlugin('org.example.plan');
    expect(refused.status, ScriptRunStatus.refused);
    expect(refused.error?.message, kPluginsNeedSqueezed);
    expect(rt.getPlugin('org.example.plan')!.enabled, isTrue);
  });

  test('waiting on the person and on a server is not the plugin\'s time, ticks missed meanwhile included', () async {
    final rt = runtime(
      budget: const Duration(milliseconds: 1500),
      approver: _Approver(() async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        // The app busy for longer than the whole budget while the question is up.
        sleep(const Duration(milliseconds: 1800));
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return true;
      }),
      run: (_, _) async {
        await Future<void>.delayed(const Duration(milliseconds: 1800));
        return {'output': 'ok', 'exitCode': 0};
      },
    );
    await rt.install(await signed('org.example.waits', "await zest.commands.run('host-a', 'uptime');"));
    await rt.grantPermission('org.example.waits', PluginPermission.commandsRun);
    rt.setHostScope('org.example.waits', {'host-a'});
    final res = await rt.runPlugin('org.example.waits');
    expect(res.status, ScriptRunStatus.ok, reason: '${res.error?.message}');
    expect(rt.getPlugin('org.example.waits')!.watchdogViolations, 0);

    // Its own time still ends it.
    await rt.install(await signed('org.example.hog', 'for (;;) {}'));
    expect((await rt.runPlugin('org.example.hog')).status, ScriptRunStatus.timeout);
  });

  testWidgets('the page without Squeezed says so, and leads to the upgrade page', (tester) async {
    var upgrades = 0;
    final rt = runtime();
    await tester.runAsync(() async => rt.install(await signed('org.example.page', '1;')));
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: PluginsPage(runtime: rt, entitled: false, onUpgrade: () => upgrades++)),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('plugins-need-squeezed')), findsOneWidget);
    await tester.tap(find.text('Run'));
    await tester.tap(find.byKey(const ValueKey('plugins-sideload')));
    await tester.pumpAndSettle();
    expect(upgrades, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a permission of the highest risk: said in red, then given only once it is the person', (tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final l10n = lookupAppLocalizations(const Locale('en'));
    final bridge = PluginUiApprovalBridge();
    final rt = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
      kvStore: PluginKvStore(),
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: false,
        onOsAuth: bridge.requestOsStepUp,
        onPersonalLocalConfirm: bridge.requestPersonalStepUp,
      ),
      approver: bridge,
      backend: ZestAppPluginBackend(),
    );
    const id = 'org.example.ask';
    await tester.runAsync(() async => rt.install(await signed(id, '', files: {
          'manifest.json': utf8.encode(jsonEncode({
            'id': id,
            'name': 'Check',
            'version': '1.0.0',
            'apiVersion': kPluginApiVersion,
            'entry': 'main.js',
            'description': 'A plugin for a test.',
            'author': 'Test',
            'domains': ['status.example.com'],
            'permissions': [
              {'name': 'commands.run', 'reason': 'Run a command on the chosen host.'},
              {'name': 'network', 'reason': 'Send the result to the status page.'},
            ],
          })),
          'main.js': utf8.encode('1;'),
        })));
    final asked = <String>[];
    var isThem = false;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: PluginsPage(
          runtime: rt,
          approvalBridge: bridge,
          verifyPerson: (_, plugin) async {
            asked.add(plugin);
            return isThem;
          },
        ),
      ),
    ));
    await tester.pumpAndSettle();
    Future<void> turnOn(PluginPermission p, {required bool yes}) async {
      final on = find.byKey(ValueKey('plugin-permission-$id-${p.name}'));
      await tester.ensureVisible(on);
      await tester.tap(on);
      await tester.pumpAndSettle();
      final warning = tester.widget<Text>(find.byKey(const ValueKey('plugin-permission-warning')));
      expect(warning.style!.color == ZestTokens.statusCritical, p.highestRisk);
      if (p == PluginPermission.network) expect(warning.data, contains('status.example.com'));
      await tester.tap(find.text(yes ? l10n.pluginsGrantPermissionButton : l10n.cancel).last);
      await tester.pumpAndSettle();
    }

    Set<PluginPermission> given() => rt.getPlugin(id)!.grantedPermissions;
    await turnOn(PluginPermission.commandsRun, yes: false);
    expect(asked, isEmpty);
    await turnOn(PluginPermission.commandsRun, yes: true);
    expect(asked, ['Check']);
    expect(given(), isEmpty, reason: 'it was not them');
    isThem = true;
    await turnOn(PluginPermission.commandsRun, yes: true);
    expect(given(), {PluginPermission.commandsRun});
    await turnOn(PluginPermission.network, yes: true);
    expect(asked, hasLength(2), reason: 'only the highest risk is checked');
    expect(given(), {PluginPermission.commandsRun, PluginPermission.network});
  });

  testWidgets('the question before a command names the server, never its id', (tester) async {
    final bridge = PluginUiApprovalBridge();
    final rt = runtime(approver: bridge);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: PluginsPage(
          runtime: rt,
          approvalBridge: bridge,
          loadPersonalHostCatalog: () async => const PluginHostScopeCatalog(
              hosts: [PluginScopeHost(id: 'host-a', label: 'Web Alpha', address: '192.0.2.10:22')]),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final answer = bridge.confirmAction(
      pluginId: 'org.example.ask',
      pluginName: 'Check',
      trustTier: PluginTrustTier.verified,
      callName: 'commands.run',
      hostId: 'host-a',
      summary: 'uptime',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Web Alpha (192.0.2.10:22)'), findsOneWidget);
    expect(find.text('host-a'), findsNothing);
    await tester.tap(find.text('Allow once'));
    await tester.pumpAndSettle();
    expect(await answer, isTrue);
  });

  // The SSH Access Auditor as it ships, on the WSL test sshd
  // (127.0.0.1:2299, as test/services/wol_remote_command_real_shell_test.dart);
  // skips itself when that server is not running.
  test('the SSH Access Auditor audits a real OpenSSH server, each command allowed slowly', () async {
    final env = Platform.environment;
    final host = env['ZESTSSH_TEST_SSHD_HOST'] ?? '127.0.0.1';
    final port = int.tryParse(env['ZESTSSH_TEST_SSHD_PORT'] ?? '') ?? 2299;
    final user = env['ZESTSSH_TEST_SSHD_USER'] ?? env['USERNAME'] ?? env['USER'] ?? '';
    final dir = env['ZESTSSH_TEST_SSHD_DIR'] ?? '//wsl.localhost/Ubuntu/home/$user/zestssh-sshd-test';
    try {
      (await Socket.connect(host, port, timeout: const Duration(seconds: 2))).destroy();
    } catch (_) {
      markTestSkipped('no test sshd on $host:$port');
      return;
    }
    final key = SSHKeyPair.fromPem(File('$dir/client_ed25519').readAsStringSync()).single;
    final commands = <String>[];
    final rt = runtime(
      approver: _Approver(() async {
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        return true;
      }),
      run: (_, command) async {
        commands.add(command);
        final client = SSHClient(await SSHSocket.connect(host, port), username: user, identities: [key]);
        try {
          return await collectPluginSshSession(await client.execute(command));
        } finally {
          client.close();
        }
      },
    );
    const id = 'com.affluentlabs.ssh-access-auditor';
    const folder = 'tool/plugins/official/ssh-access-auditor';
    final version = (jsonDecode(File('$folder/manifest.json').readAsStringSync()) as Map)['version'] as String;
    final zip = await signed(id, '', tier: PluginTrustTier.official, version: version, files: {
      for (final f in ['manifest.json', 'main.js']) f: File('$folder/$f').readAsBytesSync(),
    });
    final plugin = await rt.install(zip);
    await rt.grantPermission(id, PluginPermission.hostsRead);
    await rt.grantPermission(id, PluginPermission.commandsRun);
    rt.setHostScope(id, {'host-a'});
    final res = await rt.runPlugin(id);
    expect(res.status, ScriptRunStatus.ok, reason: '${res.error?.message}');
    expect(commands, contains('cat ~/.ssh/authorized_keys'));
    final panel = jsonEncode(plugin.renderedPanels['main']);
    // ignore: avoid_print
    print('AUDIT ${commands.length} commands: $panel');
    expect(panel, contains('Web Alpha'));
    expect(panel, contains('Scanned hosts'));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
