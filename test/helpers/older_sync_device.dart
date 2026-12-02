import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart' show SecretKey;
import 'package:zestssh/services/sync/sync_backend.dart';
import 'package:zestssh/services/sync_service.dart';

/// A device on ZestSSH 4.3, as its sync treats a blob: what it reads of one,
/// what it hashes to tell whether an item changed, what it writes back, and
/// when it pushes. Written from the 4.3.1 sources
/// (lib/services/sync_data_service.dart: `contentFingerprint`, `_itemsOf`,
/// `itemHashes`, `gatherAll`, `restoreAll` with its `take`;
/// lib/services/auto_sync_service.dart: `_runOneCycle`; lib/app.dart: the
/// tables whose writes mark changes waiting), for tests of a newer version
/// against one that is still in use. It holds what such a device would
/// gather, row by row, in place of a database.
///
/// What it does not play: a store that went back, secrets owed, the stale
/// device question, settings (it keeps its own, and takes none), host keys.
class OlderSyncDevice {
  OlderSyncDevice({
    required this.backend,
    required this.dek,
    required this.salt,
    required this.verificationHash,
    required this.argon2Params,
    this.hashKey = const [0x34, 0x2e, 0x33],
  });

  final SyncBackend backend;
  final SecretKey dek;
  final Uint8List salt;
  final Uint8List verificationHash;
  final Map<String, int> argon2Params;

  /// Any key: the device compares its hashes only with its own.
  final List<int> hashKey;

  /// The columns of a row as 4.3.1 has them (`toJson` of each row class in
  /// its database.g.dart), for every kind its blob carries. A restore writes
  /// these and nothing else: a key the device does not know is dropped.
  /// `sharedPins` is a column the blob never carried.
  static const columns = <String, Set<String>>{
    'connections': {
      'id', 'label', 'host', 'port', 'identityId', 'groupId', 'colorIndex', 'colorValue', 'protocol', //
      'zlibCompression', 'startupCommand', 'snippetId', 'connectViaId', 'keepAliveSeconds', 'wolMacAddress',
      'wolBroadcastAddress', 'wolPort', 'envVars', 'forwardAgent', 'compatibilityMode', 'sortOrder', 'sizeTier',
      'iconId', 'customIcon', 'iconColor', 'pinned', 'note', 'monitored', 'pins', 'lastRemotePath', 'lastRemoteUser',
      'lastRemotePathAt', 'cloudSource', 'screenOptions', 'localProgram', 'lastConnected', 'createdAt', 'updatedAt',
    },
    'connection_groups': {
      'id', 'name', 'sortOrder', 'isExpanded', 'createdAt', 'updatedAt', 'colorIndex', 'colorValue', 'iconCodePoint', //
    },
    'host_network_overrides': {
      'id', 'connectionId', 'networkId', 'address', 'port', 'username', 'identityId', 'jumpHostId', 'jumpChainJson', //
      'skipHost', 'createdAt', 'updatedAt',
    },
    'terminal_triggers': {
      'id', 'name', 'pattern', 'caseSensitive', 'notify', 'highlight', 'highlightColor', 'playSound', 'connectionId', //
      'enabled', 'sortOrder', 'createdAt', 'updatedAt',
    },
    'identities': {
      'id', 'label', 'username', 'authMethod', 'keyType', 'publicKeyFingerprint', 'publicKeyData', 'certSerial', //
      'certKeyId', 'certPrincipals', 'certCaFingerprint', 'certValidBefore', 'certValidAfter', 'agentSocketPath',
      'usesAgent', 'agentSource', 'passwordRef', 'colorIndex', 'colorValue', 'isDefault', 'allowUnattended',
      'passwordAfterKey', 'createdAt', 'updatedAt',
    },
    'snippets': {
      'id', 'label', 'command', 'category', 'confirmBeforeRun', 'isDefault', 'metadata', 'sortOrder', 'createdAt', //
      'updatedAt',
    },
    'snippet_categories': {'name', 'sortOrder', 'colorIndex', 'colorValue', 'hidden', 'updatedAt'},
    'port_forward_rules': {
      'id', 'connectionId', 'type', 'bindAddress', 'bindPort', 'remoteHost', 'remotePort', 'autoStart', 'reconnect', //
      'exitOnFailure', 'gatewayPorts', 'sshFlags', 'label', 'networkId', 'createdAt', 'updatedAt',
    },
    'port_forward_network_overrides': {'id', 'ruleId', 'networkId', 'state', 'createdAt', 'updatedAt'},
    'networks': {
      'id', 'name', 'colorIndex', 'colorValue', 'iconCodePoint', 'iconFontFamily', 'iconFontPackage', 'triggersJson', //
      'isFallback', 'bringUpVpn', 'sortOrder', 'createdAt', 'updatedAt',
    },
    'command_history': {
      'id', 'command', 'connectionId', 'hostLabel', 'createdAt', 'updatedAt', 'exitCode', 'durationMs', 'cwd', //
    },
  };

  /// The lists of rows a 4.3.1 blob holds, each with the kind its rows are
  /// hashed as and the columns its rows are written with ([columns]).
  static const lists = <(String, String, String)>[
    ('connections', 'connections', 'connections'),
    ('ftps_hosts', 'connections', 'connections'),
    ('screen_hosts', 'connections', 'connections'),
    ('rdp_hosts', 'connections', 'connections'),
    ('identities', 'identities', 'identities'),
    ('connection_groups', 'connection_groups', 'connection_groups'),
    ('snippets', 'snippets', 'snippets'),
    ('port_forward_rules', 'port_forward_rules', 'port_forward_rules'),
    ('terminal_triggers', 'terminal_triggers', 'terminal_triggers'),
    ('command_history', 'command_history', 'command_history'),
    ('networks', 'networks', 'networks'),
    ('snippet_categories', 'snippet_categories', 'snippet_categories'),
    ('host_network_overrides', 'host_network_overrides', 'host_network_overrides'),
    ('port_forward_network_overrides', 'port_forward_network_overrides', 'port_forward_network_overrides'),
  ];

  /// The lists whose table a write to marks changes waiting (app.dart, the
  /// tables its listener is given): a pull's own writes too.
  static const _marksChanged = {
    'connections', 'ftps_hosts', 'screen_hosts', 'rdp_hosts', 'identities', 'connection_groups', 'snippets', //
    'port_forward_rules', 'networks', 'host_network_overrides', 'port_forward_network_overrides',
  };

  /// The kinds of deletion the device knows; any other is dropped.
  static const _tombstoneKinds = {
    'connections', 'connection_groups', 'identities', 'snippets', 'snippet_categories', 'networks', //
    'port_forward_rules', 'terminal_triggers', 'command_history', 'host_network_overrides',
    'port_forward_network_overrides',
  };

  /// What the device holds, as it would gather it.
  final Map<String, List<Map<String, dynamic>>> rows = {for (final (list, _, _) in lists) list: []};
  Map<String, dynamic> tags = {};
  Map<String, dynamic> accounts = {};
  Map<String, dynamic> secrets = {};
  Object? accountKeys;
  List<Map<String, dynamic>> tombstones = [];

  Map<String, String>? base;
  String? contentHash;
  int version = 0;
  bool changesWaiting = false;
  int _countSeen = 0;

  /// How many times it has pushed.
  int pushes = 0;

  /// The items it has taken from the store and written, in order.
  final List<String> taken = [];

  static const _volatile = {'updatedAt', 'createdAt', 'lastConnected', 'lastSeen', 'firstSeen', 'synced_at', 'syncedAt'};

  static Object? _scrub(Object? v) {
    if (v is Map) {
      return {
        for (final e in v.entries)
          if (!_volatile.contains(e.key)) e.key: _scrub(e.value),
      };
    }
    if (v is List) return v.map(_scrub).toList();
    return v;
  }

  static Object? _inOrder(Object? v) {
    if (v is Map) {
      final keys = [for (final k in v.keys) '$k']..sort();
      return {for (final k in keys) k: _inOrder(v[k])};
    }
    if (v is List) return v.map(_inOrder).toList();
    return v;
  }

  /// `contentFingerprint` of 4.3.1: these keys of the blob, and no other.
  String fingerprint(Map<String, dynamic> data) {
    const keys = [
      'connections', 'ftps_hosts', 'screen_hosts', 'rdp_hosts', 'identities', 'connection_groups', 'snippets', //
      'snippet_categories', 'port_forward_rules', 'terminal_triggers', 'command_history', 'secrets', 'account_keys',
      'networks', 'host_network_overrides', 'port_forward_network_overrides', 'tombstones', 'settings',
      'connection_tags', 'host_accounts',
    ];
    final stable = {
      for (final k in keys)
        if ((k != 'screen_hosts' && k != 'rdp_hosts') || (data[k] is List && (data[k] as List).isNotEmpty))
          k: _scrub(data[k]),
    };
    return crypto.Hmac(crypto.sha256, hashKey).convert(utf8.encode(jsonEncode(stable))).toString();
  }

  static String _nameOf(String kind, Map row) => switch (kind) {
        'snippet_categories' => '${row['name'] ?? ''}',
        'host_network_overrides' => '${row['connectionId'] ?? ''}|${row['networkId'] ?? ''}',
        'port_forward_network_overrides' => '${row['ruleId'] ?? ''}|${row['networkId'] ?? ''}',
        _ => '${row['id'] ?? ''}',
      };

  /// `itemHashes` of 4.3.1: each row whole, every key it came with, under
  /// its name, with what goes with it (a host's tags and other accounts, a
  /// key's secrets); an override without its own id.
  Map<String, String> itemHashes(Map<String, dynamic> data) {
    final mac = crypto.Hmac(crypto.sha256, hashKey);
    String hash(Object? content) =>
        mac.convert(utf8.encode(jsonEncode(_inOrder(_scrub(content))))).toString().substring(0, 32);
    Map byId(String key) => data[key] is Map ? data[key] as Map : const {};
    final out = <String, String>{};
    for (final (list, kind, _) in lists) {
      final listed = data[list];
      if (listed is! List) continue;
      for (final row in listed) {
        if (row is! Map) continue;
        final name = _nameOf(kind, row);
        if (name.isEmpty) continue;
        final pair = kind == 'host_network_overrides' || kind == 'port_forward_network_overrides';
        out['$kind/$name'] = hash({
          'row': pair ? ({...row}..remove('id')) : row,
          'with': switch (kind) {
            'connections' => {'tags': byId('connection_tags')[name], 'accounts': byId('host_accounts')[name]},
            'identities' => byId('secrets')[name],
            _ => null,
          },
        });
      }
    }
    final settings = data['settings'];
    if (settings is Map) {
      for (final e in settings.entries) {
        out['settings/${e.key}'] = hash(e.value);
      }
    }
    return out;
  }

  static DateTime? _time(Object? v) => switch (v) {
        final String s => DateTime.tryParse(s),
        final int n => DateTime.fromMillisecondsSinceEpoch(n > 100000000000 ? n : n * 1000, isUtc: true),
        _ => null,
      };

  /// `gatherAll` of 4.3.1: what the device holds, under the keys that
  /// version writes, with the store's count one up.
  Map<String, dynamic> gather() => {
        'schema_version': 22,
        'synced_at': DateTime.now().toIso8601String(),
        'store_count': _countSeen + 1,
        'store_count_at': DateTime.now().toUtc().millisecondsSinceEpoch,
        for (final (list, _, _) in lists) list: [for (final row in rows[list]!) {...row}],
        'known_hosts': const [],
        'tombstones': [for (final t in tombstones) {...t}],
        'secrets': {...secrets},
        'settings': const <String, dynamic>{},
        'connection_tags': {...tags},
        'host_accounts': {...accounts},
        'account_keys': accountKeys,
      };

  /// `restoreAll` of 4.3.1 with a merge: each row of [data] against this
  /// device's own and what it last synced; one taken is written with the
  /// columns the device has, and no other key.
  ({int keptHere, bool wrote}) _restore(Map<String, dynamic> data) {
    final here = gather();
    final hereHashes = itemHashes(here);
    final thereHashes = itemHashes(data);
    var keptHere = 0;
    var wrote = false;

    // Deletions: the kinds it knows are kept with its own, the newest of
    // each; a row of the blob one outranks is not taken.
    final deleted = <String, DateTime>{};
    for (final t in [...tombstones, if (data['tombstones'] is List) ...data['tombstones'] as List]) {
      if (t is! Map || !_tombstoneKinds.contains(t['entityType'])) continue;
      final at = _time(t['deletedAt']);
      if (at == null) continue;
      final name = '${t['entityType']}/${t['entityId']}';
      if (deleted[name] == null || at.isAfter(deleted[name]!)) deleted[name] = at;
    }
    tombstones = [
      for (final e in deleted.entries)
        {
          'entityType': e.key.substring(0, e.key.indexOf('/')),
          'entityId': e.key.substring(e.key.indexOf('/') + 1),
          'deletedAt': e.value.toIso8601String(),
        },
    ];
    bool outranked(String kind, Map row) {
      final at = deleted['$kind/${row[kind == 'snippet_categories' ? 'name' : 'id']}'];
      final changed = _time(row['updatedAt']);
      return at != null && (changed == null || !changed.isAfter(at));
    }

    for (final (list, kind, columnsOf) in lists) {
      final listed = data[list];
      if (listed is! List) continue;
      for (final row in listed) {
        if (row is! Map || outranked(kind, row)) continue;
        final name = _nameOf(kind, row);
        if (name.isEmpty) continue;
        final item = '$kind/$name';
        final mine = hereHashes[item];
        final theirs = thereHashes[item];
        final held = rows[list]!.indexWhere((r) => _nameOf(kind, r) == name);
        var take = true;
        if (mine != null && theirs != null) {
          final was = base?[item];
          if (mine == theirs) {
            take = false;
          } else if (was == mine) {
            take = true;
          } else if (was == theirs) {
            take = false;
            keptHere++;
          } else {
            final mineAt = held < 0 ? null : _time(rows[list]![held]['updatedAt']);
            final thereAt = _time(row['updatedAt']);
            final trusted = base != null || kind == 'connections' || kind == 'snippets';
            if (trusted && mineAt != null && thereAt != null && mineAt.isAfter(thereAt)) {
              take = false;
              keptHere++;
            }
          }
        }
        if (!take) continue;
        taken.add(item);
        final known = columns[columnsOf]!;
        final written = <String, dynamic>{
          for (final e in row.entries)
            if (known.contains(e.key)) '${e.key}': e.value,
        };
        if (held < 0) {
          rows[list]!.add(written);
        } else {
          rows[list]![held] = written;
        }
        if (_marksChanged.contains(list)) wrote = true;
        // What goes with a row taken is taken with it.
        if (kind == 'connections') {
          final itsTags = data['connection_tags'] is Map ? (data['connection_tags'] as Map)[name] : null;
          itsTags == null ? tags.remove(name) : tags[name] = itsTags;
          final others = data['host_accounts'] is Map ? (data['host_accounts'] as Map)[name] : null;
          others == null ? accounts.remove(name) : accounts[name] = others;
        }
        if (kind == 'identities') {
          final its = data['secrets'] is Map ? (data['secrets'] as Map)[name] : null;
          its == null ? secrets.remove(name) : secrets[name] = its;
        }
      }
    }
    // Rows of this device a deletion outranks go.
    for (final (list, kind, _) in lists) {
      final before = rows[list]!.length;
      rows[list]!.removeWhere((r) => outranked(kind, r));
      if (rows[list]!.length != before && _marksChanged.contains(list)) wrote = true;
    }
    return (keptHere: keptHere, wrote: wrote);
  }

  /// The person changes a row on this device: [change] is given the row of
  /// [list] named [id], and the row is stamped as changed now.
  void edit(String list, String id, void Function(Map<String, dynamic> row) change) {
    final row = rows[list]!.firstWhere((r) => r['id'] == id);
    change(row);
    row['updatedAt'] = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    if (_marksChanged.contains(list)) changesWaiting = true;
  }

  /// One cycle of `_runOneCycle` of 4.3.1: a pull where the store is ahead,
  /// merged; then a push where changes wait and what the device holds is not
  /// what it last took from or sent to the store. Whether it pushed.
  Future<bool> cycle() async {
    final status = await backend.getStatus();
    Map<String, String>? pulledBase;
    if (status.hasData && status.version > version) {
      final pulled = await backend.pull();
      final data = await SyncService.decrypt(pulled.encryptedData, dek);
      final result = _restore(data);
      // (The account's keys in the blob are kept, and sent again as they came.)
      accountKeys = data['account_keys'];
      // (A write to a table that syncs marks changes waiting, the pull's own
      // writes too.)
      if (result.wrote) changesWaiting = true;
      if (result.keptHere > 0) {
        changesWaiting = true;
      } else {
        pulledBase = itemHashes(data);
      }
      version = pulled.version;
      contentHash = fingerprint(data);
      final count = data['store_count'];
      if (count is int && count > _countSeen) _countSeen = count;
    }
    if (changesWaiting || !status.hasData) {
      final data = gather();
      final print = fingerprint(data);
      if (status.hasData && print == contentHash) {
        base = itemHashes(data);
        changesWaiting = false;
        return false;
      }
      final pushed = await backend.push(
        data: data,
        dek: dek,
        salt: salt,
        verificationHash: verificationHash,
        expectedVersion: status.hasData ? version : null,
        argon2Params: argon2Params,
      );
      version = pushed.version;
      contentHash = print;
      _countSeen = data['store_count'] as int;
      base = itemHashes(data);
      changesWaiting = false;
      pushes++;
      return true;
    }
    if (pulledBase != null) {
      base = pulledBase;
    } else {
      base ??= itemHashes(gather());
    }
    return false;
  }
}
