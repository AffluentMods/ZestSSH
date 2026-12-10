import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/providers/identity_providers.dart';
import 'package:zestssh/providers/monitor_poll_providers.dart';
import 'package:zestssh/services/identity_secret_store.dart';
import 'package:zestssh/services/server_stats_service.dart';

import 'monitor_table_fixture.dart';

/// Made-up keys and hosts for the wide-window Keys page and Server monitor
/// (tests and pictures): every name, address and fingerprint is invented.

/// A long name and a long fingerprint, to see that neither runs over.
const wideLongKeyName = 'Staging deploy key for the nightly build pipeline and its runners';
const wideOpsFingerprint = 'SHA256:Hq3vR1kZ8sYdW0aJm5uT2nE7bL4xCq9oPfGpR8tWcXy';
const wideLongFingerprint = 'SHA256:Zz9yXw8vUt7sRq6pOn5mLk4jIh3gFe2dCb1aZz9yXw8vUt7sRq6pOn5mLk4jIh3gFe2dCb1a';

/// About eight keys across the four sections, on twelve hosts: returns the
/// ids by name.
Future<Map<String, String>> seedWideKeys(AppDatabase db, IdentityCrudNotifier crud, {DateTime? now}) async {
  final at = now ?? DateTime.now();
  final sep1 = DateTime(at.year, 9, 1, 10);
  final ids = <String, String>{};
  Future<String> key(String label, String user, String method,
      {String? fp, String? type, String? line, bool agent = false, DateTime? added}) async {
    final id = await crud.create(
        label: label,
        username: user,
        authMethod: method,
        keyType: type,
        publicKeyFingerprint: fp,
        publicKeyData: line,
        password: method == 'password' ? 'demo-only' : null);
    await db.identitiesDao
        .updateIdentity(IdentitiesCompanion(id: Value(id), createdAt: Value(added ?? sep1), usesAgent: Value(agent)));
    ids[label] = id;
    return id;
  }

  final ops = await key('Ops laptop', 'deploy', 'publicKey',
      type: 'ssh-ed25519',
      fp: wideOpsFingerprint,
      line: 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDemoOnlyKeyMaterialForThePictures ops@laptop');
  final build = await key('Build key', 'ci', 'publicKey',
      type: 'ssh-ed25519', fp: 'SHA256:nC7xKjMNYpi8Qe4LmV1rT6uWx9AbCdH2LmQaZ', added: DateTime(at.year, 10, 4, 9));
  await key(wideLongKeyName, 'deploy', 'publicKey', type: 'ssh-rsa', fp: wideLongFingerprint);
  final router = await key('Router admin', 'root', 'password', added: DateTime(at.year, 10, 2, 9));
  final hypervisors = await key('Hypervisors', 'root', 'password');
  await key('ops@mac-studio', 'ops', 'hardwareToken', type: 'ssh-ed25519', agent: true);
  await key('Security key', 'ops', 'hardwareToken', type: 'sk-ssh-ed25519@openssh.com', agent: true);
  await db.into(db.identities).insert(IdentitiesCompanion.insert(
        id: 'cert-prod',
        label: 'Production cert',
        username: 'deploy',
        authMethod: 'certificate',
        keyType: const Value('ssh-ed25519-cert-v01@openssh.com'),
        publicKeyFingerprint: const Value('SHA256:Ce7tFiCaTeDemo0nly9xLm2Qa5Rb8Tc1Ud4Ve7Wf0Xg'),
        certPrincipals: const Value('deploy'),
        certValidBefore: Value(DateTime(at.year + 1, 3, 1)),
        createdAt: sep1,
      ));
  ids['Production cert'] = 'cert-prod';

  var n = 0;
  Future<void> host(String label, String address, String keyId, DateTime? last, String icon) async {
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'kh${n++}',
          label: label,
          host: address,
          identityId: Value(keyId),
          iconId: Value(icon),
          lastConnected: Value(last),
          createdAt: sep1,
          updatedAt: sep1,
        ));
  }

  final fleet = [
    ('web-01.example.com', '10.50.0.11', 'ubuntu'),
    ('web-02.example.com', '10.50.0.12', 'ubuntu'),
    ('db-primary', '10.50.0.31', 'debian'),
    ('cache-01', '10.50.0.41', 'alpine'),
    ('monitoring', '10.50.0.60', 'ubuntu'),
    ('log-store', '10.50.0.51', 'rocky'),
    ('vpn-gateway', '10.50.0.1', 'alpine'),
    ('mac-studio', '10.50.0.90', 'macos'),
  ];
  for (final (i, (name, address, icon)) in fleet.indexed) {
    await host(name, address, ops, i == 0 ? at.subtract(const Duration(hours: 2)) : null, icon);
  }
  await host('build-runner', '10.50.0.70', build, DateTime(at.year, 10, 12, 15), 'debian');
  await host('edge-router', '10.50.0.2', router, at.subtract(const Duration(days: 2)), 'router');
  await host('hypervisor-a', '10.50.0.101', hypervisors, at.subtract(const Duration(hours: 3)), 'debian');
  await host('hypervisor-b', '10.50.0.102', hypervisors, null, 'debian');
  return ids;
}

/// An in-memory database and the identity CRUD over it.
(AppDatabase, IdentityCrudNotifier) wideKeysDatabase() {
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  final crud =
      IdentityCrudNotifier(db.identitiesDao, IdentitySecretStore.forDatabase(db, const FlutterSecureStorage()), db.connectionsDao);
  return (db, crud);
}

/// Twenty made-up hosts for the Server monitor: most healthy, a few over a
/// limit (RAM, disk, swap, one CPU critical), two not watched yet, one with
/// no saved login, a FreeBSD router and a Mac read only partly, and two
/// remote screens (VNC and RDP), which have no figures at all.
class WideFleet extends MonitorFleet {
  WideFleet({super.now});

  /// id: (label, address, port, protocol, monitored, colour of its rail or null).
  static const wideHosts = <String, (String, String, int, String, bool, int?)>{
    'web1': ('web-01.example.com', '10.50.0.11', 22, 'ssh', true, 0xFF4FAE78),
    'web2': ('web-02.example.com', '10.50.0.12', 22, 'ssh', true, 0xFF4FAE78),
    'web3': ('web-03.example.com', '10.50.0.13', 22, 'ssh', true, 0xFF4FAE78),
    'api1': ('api-01.example.com', '10.50.0.21', 22, 'ssh', true, 0xFF7AA7E0),
    'api2': ('api-02.example.com', '10.50.0.22', 22, 'ssh', true, 0xFF7AA7E0),
    'db1': ('db-primary', '10.50.0.31', 22, 'ssh', true, null),
    'db2': ('db-replica', '10.50.0.32', 22, 'ssh', true, null),
    'cache': ('cache-01', '10.50.0.41', 22, 'ssh', true, null),
    'queue': ('queue-01', '10.50.0.42', 22, 'ssh', true, null),
    'logs': ('log-store', '10.50.0.51', 22, 'ssh', true, null),
    'mon': ('monitoring', '10.50.0.60', 22, 'ssh', true, null),
    'build': ('build-runner', '10.50.0.70', 22, 'ssh', false, null),
    'stage': ('staging-web', '10.50.0.80', 22, 'ssh', false, null),
    'vpn': ('vpn-gateway', '10.50.0.1', 22, 'ssh', true, 0xFFE6A23C),
    'edge': ('edge-router', '10.50.0.2', 22, 'ssh', true, 0xFFE6A23C),
    'mac': ('mac-studio', '10.50.0.90', 22, 'ssh', true, null),
    'hva': ('hypervisor-a', '10.50.0.101', 22, 'ssh', true, 0xFFA879E8),
    'hvb': ('hypervisor-b', '10.50.0.102', 22, 'ssh', true, 0xFFA879E8),
    'kiosk': ('kiosk-screen', '10.50.0.120', 5900, 'vnc', false, null),
    'office': ('office-desktop', '10.50.0.121', 3389, 'rdp', false, null),
  };

  @override
  Future<AppDatabase> database() async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final at = DateTime(2026, 1, 1);
    await db.into(db.identities).insert(IdentitiesCompanion.insert(
        id: 'key-ops', label: 'Ops laptop', username: 'deploy', authMethod: 'key', createdAt: at));
    for (final MapEntry(key: id, value: (label, address, port, protocol, monitored, colour)) in wideHosts.entries) {
      await db.into(db.connections).insert(ConnectionsCompanion.insert(
            id: id,
            label: label,
            host: address,
            port: Value(port),
            protocol: Value(protocol),
            identityId: Value(id == 'vpn' || protocol != 'ssh' ? null : 'key-ops'),
            monitored: Value(monitored),
            colorValue: Value(colour),
            createdAt: at,
            updatedAt: at,
          ));
    }
    return db;
  }

  ServerStats _s({
    double? cpu,
    double? ram,
    double? swap,
    double? disk,
    double? load,
    int? ping,
    int? upDays,
    int? updates,
    bool? reboot,
    String? os,
    bool proc = true,
  }) =>
      ServerStats(
        cpuPercent: cpu,
        ramUsedMB: ram == null ? null : (ram * 160).round(),
        ramTotalMB: ram == null ? null : 16000,
        swapPercent: swap,
        noSwap: swap == null && proc,
        diskPercent: disk,
        loadAverage: load == null ? null : [load, load, load],
        pingMs: ping,
        uptimeSeconds: upDays == null ? (proc ? 3600 * 5 : null) : upDays * 86400 + 3600,
        updatesTotal: updates,
        restartRequired: reboot,
        osName: os,
        collectedAt: now.subtract(const Duration(minutes: 2)),
        source: MetricSource.ssh,
      );

  @override
  Map<String, ServerStats> get stats => {
        'web1': _s(cpu: 22, ram: 72, swap: 0, disk: 38, load: 0.42, ping: 1, upDays: 6),
        'web2': _s(cpu: 18, ram: 64, disk: 41, load: 0.37, ping: 1, upDays: 6, updates: 23, reboot: true),
        'web3': _s(cpu: 15, ram: 58, disk: 36, load: 0.29, ping: 2, upDays: 6),
        'api1': _s(cpu: 44, ram: 89, swap: 12, disk: 52, load: 2.14, ping: 3, upDays: 41),
        'api2': _s(cpu: 37, ram: 61, swap: 4, disk: 50, load: 1.62, ping: 3, upDays: 41, updates: 4),
        'db1': _s(cpu: 27, ram: 58, disk: 88, load: 0.88, ping: 1, upDays: 23),
        'db2': _s(cpu: 12, ram: 55, disk: 61, load: 0.51, ping: 1, upDays: 23),
        'cache': _s(cpu: 9, ram: 70, swap: 66, disk: 21, load: 0.31, ping: 2, upDays: 12),
        'queue': _s(cpu: 6, ram: 40, disk: 33, load: 0.14, ping: 2, upDays: 12, updates: 14, reboot: true),
        'logs': _s(cpu: 6, ram: 50, swap: 3, disk: 74, load: 0.18, ping: 2, upDays: 12, updates: 12),
        'mon': _s(cpu: 9, ram: 38, disk: 31, load: 0.31, ping: 2, upDays: 23),
        'edge': _s(disk: 21, ping: 1, os: 'FreeBSD 14.1-RELEASE', proc: false),
        'mac': _s(cpu: 11, ram: 13, disk: 13, load: 1.18, ping: 1, proc: false),
        'hva': _s(cpu: 31, ram: 66, swap: 0, disk: 54, load: 2.14, ping: 3, upDays: 41),
        'hvb': _s(cpu: 97, ram: 71, disk: 47, load: 7.62, ping: 3, upDays: 41),
      };

  @override
  Map<String, MonitorHostStatus> get statuses => {
        for (final id in stats.keys) id: MonitorHostStatus(MonitorHostState.ok, updatedAt: now),
        'vpn': MonitorHostStatus(MonitorHostState.needsCredentials, updatedAt: now),
      };

  MonitorSample _sample(String id, int i, {required bool ok, double? ram}) => MonitorSample(
        id: i,
        connectionId: id,
        capturedAt: now.subtract(Duration(minutes: (24 - i) * 5)),
        ok: ok,
        resolutionSeconds: 300,
        cpuPercent: ok ? 5 : null,
        ramPercent: ok ? (ram ?? 20) : null,
        diskPercent: ok ? 20 : null,
      );

  @override
  List<MonitorSample> samplesFor(String id) => switch (id) {
        'api1' => [for (var i = 0; i < 24; i++) _sample(id, i, ok: true, ram: i >= 18 ? 89 : 60)],
        'vpn' => [for (var i = 0; i < 6; i++) _sample(id, i, ok: false)],
        'build' || 'stage' || 'kiosk' || 'office' => const [],
        _ => [for (var i = 0; i < 24; i++) _sample(id, i, ok: true)],
      };
}
