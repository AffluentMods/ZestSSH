import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show Archive, ArchiveFile, ZipEncoder;
import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/plugins/plugin_blocklist.dart';
import 'package:zestssh/features/plugins/plugin_checker.dart';
import 'package:zestssh/features/plugins/plugin_kv_store.dart';
import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_package_verifier.dart';
import 'package:zestssh/features/plugins/plugin_policy.dart';
import 'package:zestssh/features/plugins/plugin_providers.dart';
import 'package:zestssh/features/plugins/plugin_runtime.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';
import 'package:zestssh/features/plugins/ui/plugin_panel_renderer.dart';
import 'package:zestssh/features/scripting/script_runner.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';

/// Our own plugins as they ship, and the example the builder kit gives, run by
/// the app's runtime: on answers of real servers kept here, and on the WSL test
/// sshd where it runs.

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

const _official = 'tool/plugins/official';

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
    for (final (id, label) in [('a', 'Web Alpha'), ('b', 'DB Beta'), ('c', 'Old Gamma')]) {
      await db.connectionsDao.insertConnection(ConnectionsCompanion.insert(
          id: id, label: label, host: '192.0.2.10', createdAt: DateTime.utc(2026), updatedAt: DateTime.utc(2026)));
    }
  });
  tearDown(() => db.close());

  Map<String, Uint8List> filesOf(String folder) => {
        for (final f in ['manifest.json', 'main.js']) f: File('$_official/$folder/$f').readAsBytesSync(),
      };

  /// Runs the plugin of [files] on [answers] (a host's id to what its command
  /// gives) and gives its panel and the commands it ran.
  Future<({Map<String, Object?> panel, List<String> commands, PluginRuntimeManager runtime, String id})> run(
    Map<String, Uint8List> files,
    Future<Map<String, Object?>> Function(String hostId, String command) answer, {
    Set<String> hosts = const {'a', 'b', 'c'},
  }) async {
    final commands = <String>[];
    final rt = PluginRuntimeManager(
      verifier: PluginPackageVerifier(pinnedRootPublicKey: rootPub),
      blocklist: PluginBlocklistStore(pinnedRootPublicKey: rootPub),
      kvStore: PluginKvStore(),
      stepUp: StandardStepUpAuthenticator(
        hasOsOrAppLockAuth: true,
        onOsAuth: (_, _) async => true,
        onPersonalLocalConfirm: (_, _) async => true,
      ),
      approver: _Yes(),
      backend: ZestAppPluginBackend(
        readDatabase: () => db,
        runSshCommand: (hostId, command) {
          commands.add('$hostId: $command');
          return answer(hostId, command);
        },
      ),
    );
    final manifest = jsonDecode(utf8.decode(files['manifest.json']!)) as Map<String, Object?>;
    final id = manifest['id']! as String;
    if (id.startsWith('com.affluentlabs.')) {
      await rt.install(await buildSignedPluginZip(
        files: files,
        pluginId: id,
        publisherId: 'affluentlabs',
        version: manifest['version']! as String,
        reviewTier: PluginTrustTier.official,
        rootKeyPair: root,
        publisherKeyPair: publisher,
        publisherKeyId: 'pub-1',
        marketplaceKeyPair: market,
        marketplaceKeyId: 'mkt-1',
      ));
    } else {
      final zip = Archive();
      for (final f in files.entries) {
        zip.addFile(ArchiveFile(f.key, f.value.length, f.value));
      }
      await rt.install(Uint8List.fromList(ZipEncoder().encode(zip)), allowSideload: true);
    }
    for (final p in rt.getPlugin(id)!.manifest.permissionSet) {
      expect((await rt.grantPermission(id, p)).approved, isTrue);
    }
    rt.setHostScope(id, hosts);
    final res = await rt.runPlugin(id);
    expect(res.status, ScriptRunStatus.ok, reason: '${res.error?.message}');
    return (panel: rt.getPlugin(id)!.renderedPanels['main']!, commands: commands, runtime: rt, id: id);
  }

  /// The rows of the table with [title] in [panel].
  List<List<Object?>> table(Map<String, Object?> panel, String title) => [
        for (final c in panel['children']! as List)
          if ((c as Map)['title'] == title) ...[for (final r in c['rows'] as List) r as List<Object?>],
      ];

  /// What the tiles of [panel] say.
  Map<Object?, Object?> tiles(Map<String, Object?> panel) => {
        for (final c in panel['children']! as List)
          if ((c as Map)['type'] == 'stat_tiles')
            for (final t in c['tiles'] as List) (t as Map)['label']: t['value'],
      };

  test('every official plugin passes the checker, has a category, and says when no server is chosen', () async {
    final categories = jsonDecode(File('$_official/categories.json').readAsStringSync()) as Map<String, Object?>;
    final ids = <String>[];
    for (final dir in Directory(_official).listSync().whereType<Directory>()) {
      final folder = dir.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
      final files = filesOf(folder);
      final report = PluginChecker.checkFiles(
        manifestJson: utf8.decode(files['manifest.json']!),
        entrySource: utf8.decode(files['main.js']!),
        allowOfficialNamespace: true,
      );
      expect(report.passed, isTrue, reason: '$folder: ${report.findings.map((f) => f.message)}');
      final empty = await run(files, (_, _) async => fail('no host, no command'), hosts: const {});
      expect(empty.panel['type'], 'empty_state', reason: folder);
      ids.add(empty.id);
    }
    expect(categories.keys.toSet(), ids.toSet());
  });

  test('Server Health reads Debian, Fedora and a server that does not answer', () async {
    const debian = '''
#disk
Filesystem     1024-blocks      Used Available Capacity Mounted on
udev               4000000         0   4000000       0% /dev
/dev/sda1         40000000  37600000   2400000      94% /
/dev/sdb1        900000000 300000000 600000000      34% /srv/my data
tmpfs               800000      1000    799000       1% /run
#memory
MemTotal:        8000000 kB
MemFree:          300000 kB
MemAvailable:    4000000 kB
#load
0.40 0.30 0.20 1/300 1234
4
#uptime
864000.55 1000000.10
#updates
apt
Inst openssl [3.0.1] (3.0.2 Debian-Security:13/stable-security [amd64])
Inst curl [8.1] (8.2 Debian:13/stable [amd64])
2 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.
#restart
needed
#end
''';
    const fedora = '''
#disk
Filesystem                1024-blocks    Used Available Capacity Mounted on
/dev/mapper/fedora-root      20000000 5000000  15000000      25% /
#memory
MemTotal:       16000000 kB
MemAvailable:   12000000 kB
#load
9.00 8.50 7.00 2/400 99
2
#uptime
90000.00 100.00
#updates
dnf

kernel.x86_64          6.18.1-200.fc43        updates
vim-minimal.x86_64     2:9.1.1-1.fc43         updates
Obsoleting Packages
old.noarch             1.0                    updates
exit 100
#restart
#end
''';
    final out = await run(filesOf('server-health'), (host, _) async {
      if (host == 'c') throw StateError('Could not open SSH exec session.');
      return {'output': host == 'a' ? debian : fedora, 'exitCode': 0};
    });
    expect(out.commands, hasLength(3), reason: 'one command, so one question, for each server');
    expect(tiles(out.panel), {'Servers checked': '2 of 3', 'Needs attention': '3', 'With updates': '2'});
    final attention = table(out.panel, 'Needs attention').map((r) => '${r[0]}: ${r[1]}').toList();
    expect(attention, contains('Web Alpha: / is 94% full, 2.3 GB left'));
    expect(attention, contains('Web Alpha: 1 security updates waiting'));
    expect(attention, contains('Web Alpha: Needs a restart to finish an update'));
    expect(attention, contains('DB Beta: Busy: load 8.5 on 2 CPUs'));
    final all = table(out.panel, 'All servers');
    expect(all[0], ['Web Alpha', '/ 94%', '50% of 7.6 GB', '0.3 on 4 CPUs', '2', '10 days']);
    expect(all[1][4], '2', reason: 'the obsoleted package is not an update');
    expect(all[2][1], 'Not checked');
  });

  test('Certificate Expiry sorts by what ends first and knows expired and self-signed ones', () async {
    String at(Duration d) {
      final t = DateTime.now().toUtc().add(d);
      const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
      String two(int n) => '$n'.padLeft(2, '0');
      return '${m[t.month - 1]} ${'${t.day}'.padLeft(2)} ${two(t.hour)}:${two(t.minute)}:${two(t.second)} ${t.year} GMT';
    }

    final web = '''
#443
notAfter=${at(const Duration(days: 60, hours: 1))}
subject=CN = www.example.com
issuer=C = US, O = Example CA, CN = Example Intermediate R3
#465
#993
notAfter=${at(const Duration(days: 5, hours: 1))}
subject=CN=mail.example.com
issuer=CN=Example Intermediate R3
#end
''';
    final old = '''
#443
#8443
notAfter=${at(const Duration(days: -3))}
subject=O = Appliance, CN = appliance.example.net
issuer=O = Appliance, CN = appliance.example.net
#end
''';
    final out = await run(filesOf('certificate-expiry'),
        (host, _) async => {'output': {'a': web, 'b': old, 'c': '#none\n'}[host], 'exitCode': 0});
    expect(tiles(out.panel), {'Certificates': '3', 'Expired': '1', 'Within 21 days': '1'});
    final rows = table(out.panel, 'Soonest first');
    expect(rows.map((r) => [r[0], r[1], r[2], r[3]]), [
      ['Expired', 'appliance.example.net', 'DB Beta', '8443'],
      ['5 days', 'mail.example.com', 'Web Alpha', '993'],
      ['60 days', 'www.example.com', 'Web Alpha', '443'],
    ]);
    expect(rows[0][5], 'Itself (self-signed)');
    expect(rows[2][5], 'Example Intermediate R3');
    expect(table(out.panel, 'Not checked in full'), [
      ['Old Gamma', 'openssl is not installed on it'],
    ]);
  });

  test('Containers puts the failing ones first and says why there are none', () async {
    const web = '#docker\n'
        'web\tnginx:1.29\tUp 3 days (healthy)\t0.0.0.0:80->80/tcp\n'
        'job\tbackup:2\tExited (137) 2 hours ago\t\n'
        'api\tapi:7\tRestarting (1) 5 seconds ago\t\n'
        'db\tpostgres:18\tUp 3 days (unhealthy)\t5432/tcp\n'
        'once\tseed:1\tExited (0) 4 weeks ago\t\n'
        '#exit 0\n#end\n';
    const denied = '#docker\npermission denied while trying to connect to the Docker daemon socket\n#exit 1\n#end\n';
    final out = await run(filesOf('containers'),
        (host, _) async => {'output': {'a': web, 'b': denied, 'c': '#end\n'}[host], 'exitCode': 0});
    expect(tiles(out.panel), {'Containers': '5', 'Running': '1', 'Need attention': '3'});
    final rows = table(out.panel, 'What needs attention first');
    expect(rows.map((r) => '${r[0]}: ${r[2]}'),
        ['api: Keeps restarting', 'db: Unhealthy', 'job: Stopped with error 137', 'once: Stopped', 'web: Running']);
    expect(table(out.panel, 'Not shown, and why'), [
      ['DB Beta', 'The user you sign in as may not use docker there'],
      ['Old Gamma', 'Neither Docker nor Podman is on it'],
    ]);
  });

  /// The badges of [panel].
  List<Object?> badges(Map<String, Object?> panel) =>
      [for (final c in panel['children']! as List) if ((c as Map)['type'] == 'badge') c['text']];

  test('none says all is well about what it could not read', () async {
    Future<Map<String, Object?>> panel(String folder, String text) async => (await run(
            filesOf(folder), (_, _) async => {'output': text, 'exitCode': 0},
            hosts: const {'a'}))
        .panel;

    // Docker answers, Podman does not.
    const up = '#docker\nweb\tnginx:1\tUp 3 days\t\n#exit 0\n';
    var out = await panel('containers', '$up#podman\npermission denied\n#exit 125\n#end\n');
    expect(badges(out), ['Not every server could be read in full']);
    expect(table(out, 'Not shown, and why').single[1], contains('may not use podman'));
    expect(badges(await panel('containers', up)), ['Not every server could be read in full'], reason: 'cut short');
    expect(badges(await panel('containers', '$up#end\n')), ['None is failing']);

    // A server whose answers hold nothing, and one whose package tools fail.
    out = await panel('server-health', '#disk\n#memory\n#load\n#uptime\n#updates\napt\n#restart\n#end\n');
    expect(badges(out), isNot(contains('Nothing needs attention')));
    expect(table(out, 'Needs attention').single[1], 'Could not be read: disks, memory, load, waiting updates');
    expect(table(out, 'All servers').single.skip(1), ['Unknown', 'Unknown', 'Unknown', 'Unknown', 'Unknown']);
    const fine = '#disk\nh\n/dev/sda1 100 20 80 20% /\n#memory\nMemTotal: 100 kB\nMemAvailable: 80 kB\n'
        '#load\n0.1 0.1 0.1 1/2 3\n2\n#uptime\n5 5\n#updates\n';
    out = await panel('server-health', '${fine}dnf\nexit 1\n#end\n');
    expect(table(out, 'Needs attention').single[1], 'Could not be read: waiting updates');
    expect(badges(await panel('server-health', '${fine}dnf\nexit 0\n#end\n')), contains('Nothing needs attention'));

    // One good certificate, one port too slow and one whose date cannot be read.
    const good = '#443\nnotAfter=Jan  5 12:00:00 2099 GMT\nsubject=CN=a.example.com\nissuer=CN=CA\n';
    out = await panel('certificate-expiry', '$good#465\n#slow\n#993\nnotAfter=soon\nsubject=CN=b\nissuer=CN=CA\n#end\n');
    expect(badges(out).first, 'Not every server could be checked in full');
    expect(table(out, 'Not checked in full').single[1], 'No certificate could be read on port 465, 993');
    expect(badges(await panel('certificate-expiry', '$good#465\n#end\n')).first, 'Nothing runs out in the next 21 days');

    // The Auditor: sshd -T that names neither setting, then files that leave them out.
    Future<Map<String, Object?>> audit(String? effective, String file) async => (await run(
            filesOf('ssh-access-auditor'),
            (_, c) async => c == 'sshd -T'
                ? {'output': effective ?? '', 'exitCode': effective == null ? 1 : 0}
                : {'output': c.contains('sshd_config') ? file : '', 'exitCode': 0},
            hosts: const {'a'}))
        .panel;
    out = await audit('port 22\n', '');
    expect(tiles(out)['Complete'], '0');
    expect(table(out, 'Findings').single[2], 'inconclusive_config');
    out = await audit(null, 'Port 22\n');
    expect(tiles(out)['Complete'], '1');
    expect(table(out, 'Findings').single[2], 'password_auth_enabled', reason: "OpenSSH's default");
    out = await audit(null, 'PermitRootLogin="no"\nPasswordAuthentication=no\n');
    expect(badges(out), ['No SSH access issues found across complete host scans']);
  });

  test('the Auditor audits once for Run and once for Re-run', () async {
    final out = await run(filesOf('ssh-access-auditor'),
        (_, c) async => {'output': c == 'sshd -T' ? 'permitrootlogin no\npasswordauthentication no\n' : '', 'exitCode': 0},
        hosts: const {'a'});
    expect(out.commands, hasLength(2));
    await out.runtime.runPlugin(out.id, dispatchEvent: 'panel.action', eventPayload: {'actionId': 'rerun_audit', 'payload': {}});
    expect(out.commands, hasLength(4));
  });

  testWidgets("the builder kit's example installs from a ZIP, runs, and its button runs it again", (tester) async {
    expect(jsonDecode(kPluginExampleManifest)['apiVersion'], kPluginApiVersion);
    final out = (await tester.runAsync(() => run({
          'manifest.json': utf8.encode(kPluginExampleManifest),
          'main.js': utf8.encode(kPluginExampleSource),
        }, (h, _) async => {'output': 'Linux 6.18.$h\n', 'stderr': '', 'exitCode': 0})))!;
    expect(out.commands, hasLength(3));
    var pressed = '';
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: PluginPanelRenderer(
          pluginName: 'Kernel versions',
          trustTier: PluginTrustTier.sideload,
          tree: out.panel,
          onAction: (id, _) => pressed = id,
        ),
      ),
    ));
    expect(find.text('Linux 6.18.a'), findsOneWidget);
    await tester.tap(find.text('Check again'));
    expect(pressed, 'again');
    await tester.runAsync(() => out.runtime
        .runPlugin(out.id, dispatchEvent: 'panel.action', eventPayload: {'actionId': pressed, 'payload': const {}}));
    expect(out.commands, hasLength(6));
  });

  test('on a real server: each plugin reads what is there', () async {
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
    Future<Map<String, Object?>> ask(String _, String command) async {
      final client = SSHClient(await SSHSocket.connect(host, port), username: user, identities: [key]);
      try {
        return await collectPluginSshSession(await client.execute(command));
      } finally {
        client.close();
      }
    }

    final health = await run(filesOf('server-health'), ask, hosts: const {'a'});
    expect(tiles(health.panel)['Servers checked'], '1 of 1');
    final row = table(health.panel, 'All servers').single;
    expect(row[1], matches(r'^/.* \d+%$'));
    expect(row[2], matches(r'^\d+% of '));
    expect(row[4], isNot('Unknown'));
    final certificates = await run(filesOf('certificate-expiry'), ask, hosts: const {'a'});
    final containers = await run(filesOf('containers'), ask, hosts: const {'a'});
    // ignore: avoid_print
    print('REAL $row\n${jsonEncode(certificates.panel)}\n${jsonEncode(containers.panel)}');
  }, timeout: const Timeout(Duration(minutes: 2)));
}
