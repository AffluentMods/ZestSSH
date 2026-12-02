import 'package:drift/drift.dart';

/// Trusted host certificate authorities (5.0, schema 65): an authority's
/// public key, and the hosts it vouches for (OpenSSH known_hosts patterns),
/// as `@cert-authority` lines of a known_hosts file have them. A host that
/// shows a certificate one of them signed for it connects with no question
/// (lib/features/host_cas/host_cas.dart).
///
/// In the Tree: this device's only (neither synced nor in a backup): a
/// trust anchor that came by sync or a restore would vouch for hosts
/// nobody on this device chose. In a team's database: an Orchard item
/// (kind `hostca`, kHostCaKind) of a vault, that only owners and admins
/// write; it counts only for the hosts of its own vault.
@DataClassName('HostCaRow')
class HostCas extends Table {
  TextColumn get id => text()();

  /// What the person calls it.
  TextColumn get name => text()();

  /// The authority's public key, as a line of a .pub file: its type and its
  /// key in base64 (a comment left off).
  TextColumn get publicKey => text()();

  /// The hosts it vouches for: OpenSSH known_hosts patterns, separated by
  /// commas (`*` and `?`, `!` before one that must not match; a host on
  /// another port than 22 as `[name]:port`).
  TextColumn get patterns => text()();

  /// The authority was removed: a certificate it signed does not count, and
  /// connecting says so. Kept, so that it is said, rather than deleted.
  BoolColumn get removed => boolean().withDefault(const Constant(false))();

  DateTimeColumn get createdAt => dateTime()();

  /// Set by whoever changes it; stays on each device in a team's record.
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}
