// Who names a saved key: the one list of every way a host can name one, for
// whatever asks "is this key used elsewhere?" before it changes or moves it.
//
// A key is named by a host as its default key, as one of its other accounts
// ("Connect as"), in a network rule of the host (its key on that network),
// as the sign-in of its RD Gateway (inside the screen's options), as the
// sign-in of its proxy (the host's own, or a network rule's), and, in the
// person's own space only, by a logon action that types the saved password
// of the sign-in with the key's name.
import 'package:drift/drift.dart' show Variable;
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/features/logon_actions/logon_actions.dart';
import 'package:zestssh/features/screens/model/screen_options.dart';
import 'package:zestssh/providers/identity_providers.dart' show passwordInUseBy;

/// How a host names a key.
enum KeyUse {
  /// The key the host signs in with (`connections.identity_id`).
  defaultKey,

  /// One of the host's other accounts (`host_accounts`).
  otherAccount,

  /// The host's key on one network (`host_network_overrides.identity_id`).
  networkRule,

  /// The sign-in of the RD Gateway an RDP host goes through
  /// ([ScreenGateway.keyId], inside `connections.screen_options`).
  gateway,

  /// The sign-in of the host's proxy ([ProxySetting.identityId], inside
  /// `connections.proxy`).
  proxy,

  /// The sign-in of the host's proxy on one network (inside
  /// `host_network_overrides.proxy`).
  networkProxy,

  /// A logon action of the host types the key's saved password (it names the
  /// sign-in by its label; a team's hosts never type one).
  logonPassword,
}

/// One naming of a key: the host that names it, and how.
class KeyUser {
  const KeyUser(this.hostId, this.use);

  final String hostId;
  final KeyUse use;

  @override
  bool operator ==(Object other) => other is KeyUser && other.hostId == hostId && other.use == use;

  @override
  int get hashCode => Object.hash(hostId, use);

  @override
  String toString() => 'KeyUser($hostId, ${use.name})';
}

/// Every naming of the key [keyId] in [db], by every kind of [KeyUse]. A host
/// that names it in two ways is listed once for each.
Future<List<KeyUser>> keyUsersOf(AppDatabase db, String keyId) async {
  final users = <KeyUser>{};
  Future<void> rows(String sql, KeyUse use) async {
    for (final r in await db.customSelect(sql, variables: [Variable(keyId)]).get()) {
      users.add(KeyUser(r.read<String>('k'), use));
    }
  }

  await rows('SELECT id AS k FROM connections WHERE identity_id = ?', KeyUse.defaultKey);
  await rows('SELECT connection_id AS k FROM host_accounts WHERE identity_id = ?', KeyUse.otherAccount);
  await rows('SELECT connection_id AS k FROM host_network_overrides WHERE identity_id = ?', KeyUse.networkRule);

  // Named inside a host's JSON: read as the app reads each, so only what a
  // connection would really use counts.
  // A logon action names a sign-in of the person's own space by its label,
  // and types its password only where exactly one such sign-in keeps one.
  String? logonName;
  if (!db.isOrchard) {
    final key = await db.identitiesDao.getById(keyId);
    if (key != null && passwordInUseBy(key)) logonName = key.label;
  }
  final hosts = await db.customSelect(
    'SELECT id, screen_options, proxy, logon_actions FROM connections '
    'WHERE screen_options IS NOT NULL OR proxy IS NOT NULL OR logon_actions IS NOT NULL',
  ).get();
  for (final h in hosts) {
    final id = h.read<String>('id');
    final options = h.read<String?>('screen_options');
    if (options != null && options.contains(keyId) && ScreenOptions.decode(options).gateway?.keyId == keyId) {
      users.add(KeyUser(id, KeyUse.gateway));
    }
    final proxy = h.read<String?>('proxy');
    if (proxy != null && proxy.contains(keyId) && ProxySetting.decode(proxy)?.identityId == keyId) {
      users.add(KeyUser(id, KeyUse.proxy));
    }
    final logon = logonName == null ? null : h.read<String?>('logon_actions');
    if (logon != null &&
        (LogonActions.decode(logon)?.steps.any((s) => s.kind == LogonStepKind.password && s.text == logonName) ??
            false)) {
      users.add(KeyUser(id, KeyUse.logonPassword));
    }
  }
  final rules = await db.customSelect(
    'SELECT connection_id, proxy FROM host_network_overrides WHERE proxy IS NOT NULL',
  ).get();
  for (final r in rules) {
    final proxy = r.read<String?>('proxy');
    if (proxy != null && proxy.contains(keyId) && ProxySetting.decode(proxy)?.identityId == keyId) {
      users.add(KeyUser(r.read<String>('connection_id'), KeyUse.networkProxy));
    }
  }
  return users.toList();
}

/// The hosts of [db] that name the key [keyId] in any way ([keyUsersOf]).
Future<Set<String>> keyUserHostsOf(AppDatabase db, String keyId) async =>
    {for (final u in await keyUsersOf(db, keyId)) u.hostId};

/// Whether the key [keyId] is the host [hostId]'s alone: no other host names
/// it, in any way ([keyUsersOf]).
Future<bool> keyIsHostsAlone(AppDatabase db, String keyId, String hostId) async =>
    (await keyUserHostsOf(db, keyId)).every((id) => id == hostId);
