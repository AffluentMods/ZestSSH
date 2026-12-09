import 'package:drift/drift.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/database/tables/connections.dart';
import 'package:zestssh/database/tables/host_accounts.dart';
import 'package:zestssh/features/hosts/host_sign_ins.dart';
import 'package:zestssh/features/hosts/sign_in_username.dart';

part 'host_accounts_dao.g.dart';

/// The other accounts of hosts (3.0, accounts per host): identities a host
/// can also be signed in to with, beside its default (`connections.identity_id`).
///
/// From 5.4 an other sign-in can name a user of its own, and a key can be
/// on a host more than once ([otherSignInsOf], [setOtherSignIns]). The
/// table stays what it was, the host's other keys, each once: what versions
/// before 5.4 read and write, and what a team's rules are checked against.
/// What is new is beside it, in the host's `sign_ins` column.
@DriftAccessor(tables: [HostAccounts, Connections])
class HostAccountsDao extends DatabaseAccessor<AppDatabase> with _$HostAccountsDaoMixin {
  HostAccountsDao(super.db);

  /// The other keys of [connectionId], in their order, each once: the rows
  /// of the table. A sign-in that names a user of its own is not told from
  /// one that does not here ([otherSignInsOf] does).
  Future<List<String>> otherAccountsOf(String connectionId) async {
    final rows = await (select(hostAccounts)
          ..where((a) => a.connectionId.equals(connectionId))
          ..orderBy([(a) => OrderingTerm(expression: a.position), (a) => OrderingTerm(expression: a.identityId)]))
        .get();
    return [for (final r in rows) r.identityId];
  }

  /// The other sign-ins of [connectionId], in their order (5.4): each with
  /// its key and the user it names, if any ([readOtherSignIns]).
  Future<List<HostSignIn>> otherSignInsOf(String connectionId) async {
    final host = await (select(connections)..where((c) => c.id.equals(connectionId))).getSingleOrNull();
    return signInsOfRow(host, await otherAccountsOf(connectionId), keyUser: await _keyUserOf(host));
  }

  /// The other sign-ins of [host], whose other keys are [accounts].
  /// [keyUser]: the own user of its default key, where the reader has it
  /// ([isDefaultSignIn]). What rewrites the column after a list of keys from
  /// outside does not give it: a sign-in that only comes to the default's
  /// user while a key is named as it is now stays written down.
  static List<HostSignIn> signInsOfRow(Connection? host, List<String> accounts, {String? keyUser}) =>
      readOtherSignIns(
        column: host?.signIns,
        accounts: accounts,
        defaultKey: host?.identityId,
        defaultUser: host == null ? null : hostUsernameOf(host),
        defaultKeyUser: keyUser,
      );

  /// The own user of [host]'s default key; null where it has none, or the
  /// key is not here (a key of a vault this device cannot see).
  Future<String?> _keyUserOf(Connection? host) async {
    final key = host?.identityId;
    if (key == null) return null;
    return (await (select(db.identities)..where((i) => i.id.equals(key))).getSingleOrNull())?.username;
  }

  /// Every host's other accounts, in their order: what sync carries.
  Future<Map<String, List<String>>> getAllAssignments() async {
    final rows = await (select(hostAccounts)
          ..orderBy([
            (a) => OrderingTerm(expression: a.connectionId),
            (a) => OrderingTerm(expression: a.position),
            (a) => OrderingTerm(expression: a.identityId),
          ]))
        .get();
    final all = <String, List<String>>{};
    for (final r in rows) {
      (all[r.connectionId] ??= []).add(r.identityId);
    }
    return all;
  }

  /// Makes [identityIds] the other keys of [connectionId], in that order:
  /// each once, and never the host's default. What a list of keys from
  /// outside is written with (a sync, a setup file, a bulk edit): the users
  /// the host's sign-ins name are kept for the keys that stay, and go with
  /// the keys that leave ([readOtherSignIns]).
  Future<void> setOtherAccounts(String connectionId, List<String> identityIds) => transaction(() async {
        final host = await (select(connections)..where((c) => c.id.equals(connectionId))).getSingleOrNull();
        final keep = <String>[];
        for (final id in identityIds) {
          if (id != host?.identityId && !keep.contains(id)) keep.add(id);
        }
        await _writeKeys(connectionId, keep);
        // The column, where the host has one, as the keys now bear it out.
        if (host != null && host.signIns != null) {
          await _writeColumn(host, encodeHostSignIns(signInsOfRow(host, keep)), touch: false);
        }
      });

  /// Makes [signIns] the other sign-ins of [connectionId], in that order
  /// (5.4): the same key and user once, and never the host's default
  /// sign-in over again ([isDefaultSignIn]). Its other keys (the table) follow, each once. The
  /// column is written where it is needed to tell them ([signInsNeedColumn])
  /// or the host has one already, so a host whose other keys each sign in
  /// as their own user, and never did otherwise, stays exactly what it was.
  Future<void> setOtherSignIns(String connectionId, List<HostSignIn> signIns) => transaction(() async {
        final host = await (select(connections)..where((c) => c.id.equals(connectionId))).getSingleOrNull();
        final hostUser = host == null ? null : hostUsernameOf(host);
        final keyUser = await _keyUserOf(host);
        final keep = <HostSignIn>[];
        for (final s in signIns) {
          final user = sanitizeHostUsername(s.username) ?? '';
          final signIn = HostSignIn(s.identityId, user);
          // The default sign-in over again is no other one.
          if (host != null &&
              isDefaultSignIn(signIn, defaultKey: host.identityId, defaultUser: hostUser, defaultKeyUser: keyUser)) {
            continue;
          }
          if (!keep.contains(signIn)) keep.add(signIn);
        }
        await _writeKeys(connectionId, otherKeysOf(keep, host?.identityId));
        if (host != null && (host.signIns != null || signInsNeedColumn(keep, host.identityId))) {
          await _writeColumn(host, encodeHostSignIns(keep), touch: true);
        }
      });

  /// Writes [keys] as the rows of [connectionId], where they are not that
  /// already.
  Future<void> _writeKeys(String connectionId, List<String> keys) async {
    final now = await otherAccountsOf(connectionId);
    if (_same(now, keys)) return;
    await (delete(hostAccounts)..where((a) => a.connectionId.equals(connectionId))).go();
    for (var i = 0; i < keys.length; i++) {
      await into(hostAccounts).insert(HostAccountsCompanion.insert(
        connectionId: connectionId,
        identityId: keys[i],
        position: i,
      ));
    }
  }

  /// Writes [column] as the `sign_ins` of [host], where it is not that
  /// already. [touch]: the person changed it here, so the host is newer.
  Future<void> _writeColumn(Connection host, String column, {required bool touch}) async {
    if (host.signIns == column) return;
    await (update(connections)..where((c) => c.id.equals(host.id))).write(ConnectionsCompanion(
      signIns: Value(column),
      updatedAt: touch ? Value(DateTime.now()) : const Value.absent(),
    ));
  }

  /// Forgets the other accounts of [connectionId] (it is being deleted).
  Future<void> deleteForConnection(String connectionId) =>
      (delete(hostAccounts)..where((a) => a.connectionId.equals(connectionId))).go();

  /// [identityId] is being deleted: it leaves every host, with every
  /// sign-in that uses it. A host whose default it was is signed in to with
  /// its first other sign-in from now on, as the user that one names, or
  /// with none where it has none.
  Future<void> removeIdentity(String identityId) => transaction(() async {
        // The hosts that list it among their other keys, or whose sign-ins
        // may name it: their column is written again below.
        final listing = <String>{
          for (final a in await (select(hostAccounts)..where((a) => a.identityId.equals(identityId))).get())
            a.connectionId,
        };
        final hosts = await (select(connections)..where((c) => c.identityId.equals(identityId))).get();
        for (final host in hosts) {
          listing.remove(host.id);
          final others = [
            for (final s in await otherSignInsOf(host.id))
              if (s.identityId != identityId) s,
          ];
          final next = others.isEmpty ? null : others.first;
          await (update(connections)..where((c) => c.id.equals(host.id))).write(ConnectionsCompanion(
            identityId: Value(next?.identityId),
            // The sign-in that takes its place signs in as the user it
            // named, not as the one that left with the key.
            username: next == null ? const Value.absent() : Value(hostUsernameToKeep(next.username, host.username)),
          ));
          await setOtherSignIns(host.id, others.isEmpty ? const [] : others.sublist(1));
        }
        await (delete(hostAccounts)..where((a) => a.identityId.equals(identityId))).go();
        for (final hostId in listing) {
          final host = await (select(connections)..where((c) => c.id.equals(hostId))).getSingleOrNull();
          if (host == null || host.signIns == null) continue;
          await _writeColumn(host, encodeHostSignIns(signInsOfRow(host, await otherAccountsOf(hostId))), touch: false);
        }
        // Nor does a network's settings for a host name it any more: the
        // host signs in there as it does elsewhere. (It kept naming a key
        // that was gone, and signed in with nothing.)
        await (update(db.hostNetworkOverrides)..where((o) => o.identityId.equals(identityId)))
            .write(const HostNetworkOverridesCompanion(identityId: Value(null)));
      });

  /// Every place that names a key no longer here (one deleted on another
  /// device, or by a restore, whose hosts this device kept): as [removeIdentity]
  /// leaves them. For your Tree's database only: a team space's hosts can
  /// name keys of Crates this device cannot see, which stay named.
  Future<void> forgetMissingIdentities() async {
    final here = {for (final i in await select(db.identities).get()) i.id};
    final named = <String>{
      for (final c in await select(connections).get()) ?c.identityId,
      for (final a in await select(hostAccounts).get()) a.identityId,
      for (final o in await select(db.hostNetworkOverrides).get()) ?o.identityId,
    };
    for (final gone in named.difference(here)) {
      await removeIdentity(gone);
    }
  }

  static bool _same(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
