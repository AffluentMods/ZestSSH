import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/drift.dart' show Variable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/orchards/certs/team_certificate_login.dart' show kTeamCertificateAuth;
import 'package:zestssh/features/orchards/guardrails.dart' show OrchardAccessRefused, routeOfIn;
import 'package:zestssh/features/orchards/record/local_record.dart' show latestRecordIn;
import 'package:zestssh/features/orchards/record/orchard_record.dart';
import 'package:zestssh/features/orchards/rules/confirmed_destinations.dart';
import 'package:zestssh/features/orchards/sync/crate_placement.dart';
import 'package:zestssh/features/password_managers/password_manager_requests.dart' show ProviderRead;
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/host_address.dart' show hostWithPort;
import 'package:zestssh/utils/logger.dart';

// Who chose where a team key's password goes.
//
// A team host, its jump hosts, a screen's carrier and a network's Reach via
// are items, each last written by a member. Whoever wrote one chose where a
// session through it goes: a jump host's address is the route a host is
// reached by, and a host's address is where its password is sent. A password
// is safe from someone who may see it anyway; from anyone else, the place it
// goes must not be theirs to choose without the connecting member knowing.
// So where any host on the way was last written by a member who may not see
// the key's password (by the team's record, as this device checked it), the
// connecting member is asked before it goes: shown the key's vault, where it
// goes, and who set each such host and when. Asked once for that route on
// this device, and again when any host on it is written again.
//
// A private key, a certificate or a security key never leaves the device,
// but whoever chose where it signs in may hold the session it opens: what is
// typed in it, a sudo password among it, and the agent where it is
// forwarded. So the same holds for them against a member who may not use the
// key at all (no Connect in its vault): "Sign in with this key?", once for
// that route, and again after a change.

/// The ways a key signs in by itself, with no password sent: a private key,
/// a certificate, a team certificate, a key in an agent or security key, and
/// a key in this device's secure chip (5.3).
const kKeySignIns = {'publicKey', 'certificate', kTeamCertificateAuth, 'hardwareToken', 'deviceKey'};

/// A host on the way to where a team key's password goes, last written by a
/// member who may not see that password.
class RouteSetter {
  const RouteSetter({required this.hostId, required this.hostLabel, required this.by, required this.byName, this.at});

  final String hostId;
  final String hostLabel;

  /// The member's account id.
  final String by;

  /// Their name or address as the server last listed them, else [by].
  final String byName;

  /// When they wrote it (the version's own time), where known.
  final DateTime? at;
}

/// The hosts on the way from this device to the host [connectionId] of [db]
/// ([routeOfIn], with a screen's [carrierId]) whose current version was
/// written by a member who may not see the password of the key [identityId]
/// now (no reveal in its vault, by the record as this device checked it), or
/// with [key], who may not sign in with the key at all (no Connect in its
/// vault). In your Tree none. A host this device holds no author for
/// (written here and not sent yet) counts as this account's own. Where the
/// record or the key's vault cannot be read, every host on the way with an
/// author counts.
Future<List<RouteSetter>> routeSetByOthersIn(AppDatabase db, String identityId, String connectionId,
    {String? carrierId, int? nowSeconds, bool key = false}) async {
  if (!db.isOrchard) return const [];
  final now = nowSeconds ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
  OrchardRecord? record;
  String? keyVault;
  try {
    record = await latestRecordIn(db);
    keyVault = await CratePlacement(db).crateOf('key', identityId);
  } catch (e) {
    AppLogger.warning('Orchards: who may see a key could not be read for a sign-in (${errorKind(e)})');
  }
  final names = await _memberNames(db);
  final out = <RouteSetter>[];
  for (final hostId in await routeOfIn(db, connectionId, carrierId: carrierId)) {
    final meta = await db.customSelect(
      "SELECT author, edited_at FROM crate_items_meta WHERE kind = 'host' AND item_key = ? LIMIT 1",
      variables: [Variable<String>(hostId)],
    ).getSingleOrNull();
    final by = meta?.read<String?>('author');
    if (by == null) continue;
    final mayUse = record != null &&
        keyVault != null &&
        record.switchesAt(by, keyVault, now).contains(key ? CrateSwitches.connect : CrateSwitches.reveal);
    if (mayUse) continue;
    final host = await db.connectionsDao.getById(hostId);
    final at = meta?.read<int?>('edited_at');
    out.add(RouteSetter(
      hostId: hostId,
      hostLabel: host?.label ?? hostId,
      by: by,
      byName: names[by] ?? by,
      at: at == null || at <= 0 ? null : DateTime.fromMillisecondsSinceEpoch(at),
    ));
  }
  return out;
}

Future<Map<String, String>> _memberNames(AppDatabase db) async {
  try {
    return {
      for (final r in await db.customSelect('SELECT uid, email FROM member_keys').get())
        if (r.read<String?>('email') case final String email when email.isNotEmpty) r.read<String>('uid'): email,
    };
  } catch (_) {
    return const {};
  }
}

/// What the person confirmed for a route is remembered by: the key, where
/// the password goes (or, with [key], where the key signs in), and each host
/// [setters] names with who wrote it and when. A host written again is a new
/// route.
String _routeIdentity(String identityId, List<RouteSetter> setters, {bool key = false}) {
  final parts = [
    for (final s in setters) '${s.hostId}:${s.by}:${s.at?.millisecondsSinceEpoch ?? 0}',
  ]..sort();
  final stamp = base64Url.encode(sha256.convert(utf8.encode(parts.join(','))).bytes).replaceAll('=', '');
  return '${key ? 'keyroute' : 'route'}|$identityId|$stamp';
}

/// Whether the password of the key [identityId] may go to [host]:[port]
/// ([via] a screen's carrier route) when [setters] chose part of the way: at
/// once when there are none, or the person confirmed this very route on this
/// device before; otherwise once [ask] says so, which is then remembered.
/// [key]: a sign-in with the key itself, remembered apart from its password.
Future<bool> confirmRouteSetByOthers(
  AppDatabase db, {
  required String identityId,
  required String host,
  required int port,
  String? via,
  required List<RouteSetter> setters,
  required Future<bool> Function() ask,
  bool key = false,
}) async {
  if (setters.isEmpty) return true;
  final destination =
      destinationOf(identityId: _routeIdentity(identityId, setters, key: key), host: host, port: port, via: via);
  if (await destinationConfirmedIn(db, destination)) return true;
  if (!await ask()) return false;
  await rememberDestinationIn(db, destination);
  return true;
}

/// Throws [OrchardAccessRefused] unless the password of the key [identityId]
/// may go to the host [connectionId] of [db] at [host]:[port] as far as who
/// chose the way there goes ([routeSetByOthersIn]): at once where nobody who
/// may not see it chose any of it, or the person confirmed this very route on
/// this device before; otherwise once [ask] (the question, put to the
/// person) says so. [carrierId] and [via] are a remote screen's carrier and
/// its route. In your Tree nothing is asked.
///
/// With [key], the same for a sign-in with the key itself (a private key, a
/// certificate, a team certificate, a security key): against hosts last
/// written by a member who may not sign in with it, asking "Sign in with
/// this key?".
Future<void> requireRouteConfirmedIn(
  AppDatabase db,
  String identityId,
  String connectionId, {
  required String host,
  required int port,
  String? carrierId,
  String? via,
  required Future<bool> Function(TeamRouteRequest request) ask,
  void Function(String line)? onLog,
  bool key = false,
}) async {
  final setters = await routeSetByOthersIn(db, identityId, connectionId, carrierId: carrierId, key: key);
  if (setters.isEmpty) return;
  onLog?.call(key
      ? 'identity: Part of the way to this host was set by someone who cannot use this key...'
      : 'identity: Part of the way to this host was set by someone who cannot see this password...');
  final vault = await keyVaultNameIn(db, identityId);
  final ok = await confirmRouteSetByOthers(db,
      identityId: identityId,
      host: host,
      port: port,
      via: via,
      setters: setters,
      key: key,
      ask: () => ask(TeamRouteRequest(
            vaultName: vault,
            destination: via == null ? hostWithPort(host, port) : '$via → ${hostWithPort(host, port)}',
            setters: setters,
            key: key,
          )));
  if (!ok) {
    onLog?.call(key
        ? 'identity: Not confirmed, so the key was not used'
        : 'identity: Not confirmed, so the password was not sent');
    throw OrchardAccessRefused(key ? gl10n.teamRouteKeyNotUsed : gl10n.teamRouteNotSent);
  }
}

// ── Asked by a session ──────────────────────────────────────────────────

/// A session's question to the person before a team key's password goes
/// along a route someone who may not see it chose, or with [key], before the
/// key itself signs in along one someone who may not use it chose. A session
/// has no screen of its own: the app answers it on screen.
class TeamRouteRequest {
  TeamRouteRequest({required this.vaultName, required this.destination, required this.setters, this.key = false});

  /// A sign-in with the key itself ("Sign in with this key?"), not its
  /// password ("Send this password?").
  final bool key;

  /// The key's vault, by name.
  final String vaultName;

  /// Where the password goes, "host:port" (or "carrier → host:port").
  final String destination;

  final List<RouteSetter> setters;

  final _answer = Completer<bool>();

  Future<bool> get answer => _answer.future;

  bool get isOpen => !_answer.isCompleted;

  void reply(bool value) {
    if (isOpen) _answer.complete(value);
  }
}

/// The question waiting for the person, if any.
final teamRouteRequestProvider = StateProvider<TeamRouteRequest?>((ref) => null);

/// How long a question waits: nothing answering counts as no.
const kTeamRouteRequestTimeout = Duration(minutes: 2);

/// Puts [request] to the person, after any question already open, and waits
/// for the answer. No answer in time is a no.
Future<bool> askTeamRoute(ProviderRead read, TeamRouteRequest request) async {
  while (true) {
    final open = read(teamRouteRequestProvider);
    if (open == null || !open.isOpen) break;
    await open.answer;
  }
  final controller = read(teamRouteRequestProvider.notifier);
  controller.state = request;
  try {
    return await request.answer.timeout(kTeamRouteRequestTimeout, onTimeout: () {
      AppLogger.warning('Orchards: nobody answered in time; the password was not sent');
      request.reply(false);
      return false;
    });
  } finally {
    if (identical(controller.state, request)) controller.state = null;
  }
}

/// The name of the vault [identityId] of [db] is in, for the question.
Future<String> keyVaultNameIn(AppDatabase db, String identityId) async {
  try {
    final crateId = await CratePlacement(db).crateOf('key', identityId);
    if (crateId == null) return '';
    final row = await db.customSelect('SELECT name FROM orchard_crates WHERE crate_id = ?',
        variables: [Variable<String>(crateId)]).getSingleOrNull();
    return row?.read<String?>('name') ?? '';
  } catch (_) {
    return '';
  }
}
