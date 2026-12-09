import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/host_sign_ins.dart';
import 'package:zestssh/features/orchards/guardrails.dart' show OrchardAccessRefused, itemSwitchesIn, revealAsksAgainIn;
import 'package:zestssh/features/orchards/record/orchard_record.dart' show CrateSwitches;
import 'package:zestssh/features/orchards/rules/crate_offline.dart' show requireCratesOpenIn;
import 'package:zestssh/features/orchards/rules/route_authors.dart'
    show TeamRouteRequest, askTeamRoute, requireRouteConfirmedIn;
import 'package:zestssh/features/orchards/watch/watched_crates.dart' show requireWatchedKeyHostIn;
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/identity_providers.dart' show passwordInUseBy;
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/services/identity_secret_store.dart';

// "Type a saved password" (5.0, as SecureCRT's credentials to keys): a
// password the person saved in ZestSSH typed into a session at a sudo,
// enable or su prompt, without it being shown or copied.
//
// Which passwords: the password sign-ins (identities with a password) the
// host uses, first, then the person's own others, in their Tree. A team's
// (an Orchard's) only where the host is the team's and the Crate lets this
// member see that password (its reveal switch), the Crate does not ask again
// before it is shown, it is open on this device, and a watched Crate's key
// goes only to that Crate's hosts. A sign-in hands a password to the
// server's sign-in alone, so a team lets a member sign in with a password
// they may not see; typed into a shell, the member's own programs can read
// it, so it is as good as shown, and only one they may see is offered.
//
// How it is typed: [ActiveSessionsNotifier.typeSecret], marked secret all the
// way (no history, no typed line, no suggestion, no broadcast).

/// One saved password the picker offers: by name and user, never the
/// password.
@immutable
class SavedPasswordChoice {
  const SavedPasswordChoice({
    required this.identityId,
    required this.label,
    required this.username,
    required this.ofThisHost,
    required this.team,
  });

  final String identityId;

  /// The sign-in's name, as saved in Keys.
  final String label;

  /// The user it signs in as.
  final String username;

  /// Whether the host signs in with it (its default, the account the session
  /// was opened with, or one of its other accounts).
  final bool ofThisHost;

  /// Whether it is the host's team's (an Orchard's), not the person's own.
  final bool team;

  @override
  bool operator ==(Object other) =>
      other is SavedPasswordChoice &&
      other.identityId == identityId &&
      other.label == label &&
      other.username == username &&
      other.ofThisHost == ofThisHost &&
      other.team == team;

  @override
  int get hashCode => Object.hash(identityId, label, username, ofThisHost, team);
}

/// What the picker offers for a session: [choices], the host's own first,
/// and whether a team sign-in of the host was left out by its Crate's rules
/// ([teamLeftOut], said under the list).
typedef SavedPasswordChoices = ({List<SavedPasswordChoice> choices, bool teamLeftOut});

/// Whether the password of the team key [identityId] of [db] may be typed
/// into a session of the host [connectionId]: always in your Tree; in an
/// Orchard, only where this member may see it (the reveal switch of its
/// Crate), its Crate does not ask again before it is shown, the Crate is open
/// on this device, and a watched Crate's key is for that Crate's host. False
/// when any of it cannot be worked out.
Future<bool> teamPasswordMayBeTyped(AppDatabase db, String identityId, String connectionId) async {
  if (!db.isOrchard) return true;
  try {
    final switches = await itemSwitchesIn(db, 'key', identityId);
    if (switches == null || !switches.contains(CrateSwitches.reveal)) return false;
    if (await revealAsksAgainIn(db, identityId)) return false;
    await requireCratesOpenIn(db, hostId: connectionId, keyId: identityId);
    await requireWatchedKeyHostIn(db, identityId, connectionId);
    return true;
  } catch (_) {
    return false;
  }
}

/// The ids of the sign-ins the host of [connectionId] uses in [db], in order:
/// the account the session was opened with ([account]), the host's default,
/// then its other accounts.
Future<List<String>> _hostSignIns(AppDatabase db, String connectionId, String? account) async {
  final connection = await db.connectionsDao.getById(connectionId);
  if (connection == null) return const [];
  final ids = <String>[
    // (An account is a key and, where it names one, a user: its key.)
    if (account != null) ?HostSignIn.tryFromToken(account)?.identityId,
    ?connection.identityId,
    ...await db.hostAccountsDao.otherAccountsOf(connectionId),
  ];
  return [
    for (final (i, id) in ids.indexed)
      if (ids.indexOf(id) == i) id,
  ];
}

/// The saved passwords the picker offers for the session [sessionId]: the
/// password sign-ins its host uses first (a team host's only as
/// [teamPasswordMayBeTyped] lets), then the person's other password sign-ins
/// in their Tree, by name. Never a password: [readSavedPassword] reads the one
/// picked. [read] is a ref's or a container's read.
Future<SavedPasswordChoices> savedPasswordChoices(
  T Function<T>(ProviderListenable<T> provider) read,
  String sessionId,
) async {
  final session = read(activeSessionsProvider)[sessionId];
  final notifier = read(activeSessionsProvider.notifier);
  final connectionId = session?.connectionId;
  final tree = read(treeDatabaseProvider);
  final hostDb = connectionId == null ? null : notifier.sessionDatabaseOf(connectionId);

  final host = <SavedPasswordChoice>[];
  var teamLeftOut = false;
  if (hostDb != null && connectionId != null) {
    final team = hostDb.isOrchard;
    for (final id in await _hostSignIns(hostDb, connectionId, notifier.accountOf(sessionId))) {
      final identity = await hostDb.identitiesDao.getById(id);
      if (identity == null || !passwordInUseBy(identity)) continue;
      if (team && !await teamPasswordMayBeTyped(hostDb, id, connectionId)) {
        teamLeftOut = true;
        continue;
      }
      host.add(SavedPasswordChoice(
        identityId: id,
        label: identity.label,
        username: identity.username,
        ofThisHost: true,
        team: team,
      ));
    }
  }

  final listed = {for (final c in host) if (!c.team) c.identityId};
  final others = [
    for (final identity in await tree.identitiesDao.getAll())
      if (passwordInUseBy(identity) && !listed.contains(identity.id))
        SavedPasswordChoice(
          identityId: identity.id,
          label: identity.label,
          username: identity.username,
          ofThisHost: false,
          team: false,
        ),
  ]..sort((a, b) {
      final byName = a.label.toLowerCase().compareTo(b.label.toLowerCase());
      return byName != 0 ? byName : a.username.toLowerCase().compareTo(b.username.toLowerCase());
    });
  return (choices: [...host, ...others], teamLeftOut: teamLeftOut);
}

/// The password of [choice], read where it is kept, for typing into the
/// session [sessionId]; null where it cannot be (it is gone, it holds no
/// password now, a team's Crate no longer lets it be typed there, or its
/// store does not open it: the app's own rules for a sealed secret apply as
/// at every sign-in).
///
/// A team's password goes into a session whose way there (the host, its jump
/// hosts) was in part last set by someone who may not see it only once the
/// person says so ([requireRouteConfirmedIn], [askRoute]: "Send this
/// password?"), as at a sign-in: once for that way on this device, and again
/// after a change. A no throws [OrchardAccessRefused] and reads nothing.
Future<String?> readSavedPassword(
  T Function<T>(ProviderListenable<T> provider) read,
  String sessionId,
  SavedPasswordChoice choice, {
  Future<bool> Function(TeamRouteRequest request)? askRoute,
}) async {
  final AppDatabase db;
  final session = read(activeSessionsProvider)[sessionId];
  final connectionId = session?.connectionId;
  if (choice.team) {
    if (connectionId == null) return null;
    final team = read(activeSessionsProvider.notifier).sessionDatabaseOf(connectionId);
    if (team == null || !team.isOrchard) return null;
    if (!await teamPasswordMayBeTyped(team, choice.identityId, connectionId)) return null;
    final saved = await team.connectionsDao.getById(connectionId);
    final host = session?.host ?? saved?.host;
    if (host == null) return null;
    await requireRouteConfirmedIn(team, choice.identityId, connectionId,
        host: host,
        port: session?.port ?? saved?.port ?? 22,
        ask: askRoute ?? (request) => askTeamRoute(read, request));
    db = team;
  } else {
    db = read(treeDatabaseProvider);
  }
  final identity = await db.identitiesDao.getById(choice.identityId);
  if (identity == null || !passwordInUseBy(identity)) return null;
  try {
    final password = await IdentitySecretStore.forDatabase(db, read(secureStorageProvider))
        .read(choice.identityId, IdentitySecret.password);
    return password == null || password.isEmpty ? null : password;
  } catch (_) {
    return null;
  }
}

// ── "And press Enter" ────────────────────────────────────────────────

/// Whether the picker's "And press Enter" is on: on unless switched off on
/// this device (`type_password_press_enter`, a setting).
final typePasswordPressEnterProvider = StateNotifierProvider<TypePasswordPressEnterNotifier, bool>(
  (ref) => TypePasswordPressEnterNotifier(ref.read(sharedPreferencesProvider)),
);

class TypePasswordPressEnterNotifier extends StateNotifier<bool> {
  TypePasswordPressEnterNotifier(this._prefs) : super(_prefs.getBool(kKey) ?? true);

  final SharedPreferences _prefs;

  static const kKey = 'type_password_press_enter';

  void set(bool on) {
    state = on;
    _prefs.setBool(kKey, on);
  }
}
