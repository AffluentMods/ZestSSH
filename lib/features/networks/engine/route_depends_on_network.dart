import '../../../database/database.dart';
import '../../hosts/data/host_network_overrides_repository.dart';

/// Whether dialling [connection] as it is saved could differ from how it is
/// set to be reached on some network: it has a rule of its own for one, or
/// it has no jump host of its own and a network names a "Reach via" host
/// (which then is its jump host there).
///
/// Asked where the network the device is on, or the host's rule for it,
/// could not be read: a host this says yes for is then not connected to at
/// all, since dialled as saved it could go past a jump host or a proxy, or
/// be one to skip here. A host with no rule anywhere connects as saved.
///
/// Null for a host that is not saved in [db] (one typed into quick
/// connect, a shared session's): it has no rule to read. What cannot be
/// read counts as a rule: it is not gone past.
Future<bool?> routeDependsOnNetwork(AppDatabase db, Connection connection) async {
  // Local UART serial console hosts (distinct from Serial-over-SSH `serial`) connect directly
  // to a local serial device and never go through SSH network detection, jump hosts, or proxies.
  if (connection.protocol == 'local_serial') return false;
  try {
    final saved = await db.connectionsDao.getById(connection.id);
    if (saved == null) return null;
    // Allow-list mode denies every unlisted network by default, so dialing as
    // saved when the current network cannot be read would bypass that policy.
    if (saved.networksAllowOnly == true || connection.networksAllowOnly == true) {
      return true;
    }
    final rules = await HostNetworkOverridesRepository(db.networksDao).listForHost(connection.id);
    // On a host NOT in allow-list mode, an explicit-allow row (skipHost: false
    // with no override fields) changes nothing about routing, so it must not
    // cause a fail-closed refusal if the current network cannot be read.
    if (rules.any((rule) => !rule.isEmpty && !rule.isExplicitAllow)) return true;
    if (connection.connectViaId != null) return false;
    final networks = await db.networksDao.getAll();
    return networks.any((n) => (n.bringUpVpn ?? '').isNotEmpty && n.bringUpVpn != connection.id);
  } catch (_) {
    return true;
  }
}
