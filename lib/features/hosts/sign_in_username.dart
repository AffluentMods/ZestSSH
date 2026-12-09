import 'package:zestssh/database/database.dart';

/// The most characters a host's own user name holds.
const int kMaxHostUsername = 255;

/// What the `username` column of a host holds once its user name was taken
/// away again: an empty text, never null. Null is a host that never had one,
/// and is left out of what syncs; the empty text travels, so the other
/// devices take the name away too (as a proxy taken away travels as `none`).
/// Both read as no user name ([sanitizeHostUsername]).
const String kHostUsernameTakenAway = '';

/// Whether [text] holds a character a user name never does: a control
/// character (a newline and a tab among them, and the C1 range).
bool hostUsernameHasControl(String text) {
  for (final unit in text.codeUnits) {
    if (unit < 0x20 || (unit >= 0x7f && unit <= 0x9f)) return true;
  }
  return false;
}

/// A host's own user name as it is used: [raw] trimmed, or null where it is
/// no text, empty, longer than [kMaxHostUsername], or holds a control
/// character. Such a name is refused whole, never cut or cleaned: a cut name
/// is another account. A user name is no secret.
String? sanitizeHostUsername(Object? raw) {
  if (raw is! String) return null;
  final name = raw.trim();
  if (name.isEmpty || name.length > kMaxHostUsername || hostUsernameHasControl(name)) return null;
  return name;
}

/// What the `username` column takes for [raw], which came from outside (a
/// form, a sync, a record, a file): the name ([sanitizeHostUsername]);
/// [kHostUsernameTakenAway] for an empty text; null for anything else.
String? hostUsernameColumn(Object? raw) {
  final name = sanitizeHostUsername(raw);
  if (name != null) return name;
  return raw is String && raw.trim().isEmpty ? kHostUsernameTakenAway : null;
}

/// What a form's [typed] user name is saved as on a host whose column held
/// [was]: the name; where the field is empty, null on a host that never had
/// one (so it travels as it did before the column) and
/// [kHostUsernameTakenAway] on one that had (so taking it away travels).
/// Call it with what [sanitizeHostUsername] takes: a name it refuses reads as
/// an empty field.
String? hostUsernameToKeep(String? typed, String? was) =>
    sanitizeHostUsername(typed) ?? (was == null ? null : kHostUsernameTakenAway);

/// The user name the host [connection] itself names, or null where it names
/// none and signs in as its key's user.
String? hostUsernameOf(Connection connection) => sanitizeHostUsername(connection.username);

/// The user a sign-in is made as. The ONE place that orders the names a
/// sign-in can take its user from; every path that signs in, and every
/// screen that says `user@host` of a saved host, asks here.
///
/// The first of these that is there wins:
///
///  1. [chosenAccount]: the user of the account the person picked for this
///     session with "Connect as". It is given by the caller (today the
///     picked key's own user), so an account can carry a user of its own
///     later without a change here. Null where no account was picked.
///  2. [networkRule]: the user name the host's rule for the network the
///     device is on sets.
///  3. [host]: the host's own user name (5.4), as `User` in an ssh config.
///  4. [key]: the user name of the key (identity) the host signs in with.
///  5. [typed]: the user typed into Quick Connect (`user@host`).
///  6. [fallback]: the default user name of the settings.
///
/// A chosen account stands above a network rule because it did before the
/// host had a name of its own: an account picked for a session signs in as
/// its own user on any network.
///
/// A rule's, a host's and a typed name count only where they are not empty.
/// An account's and a key's count wherever there is one, an empty name too,
/// as they always did: a key with no user name signs in with none, and does
/// not fall through to the default.
String signInUsername({
  String? chosenAccount,
  String? networkRule,
  String? host,
  String? key,
  String? typed,
  String fallback = '',
}) {
  if (chosenAccount != null) return chosenAccount;
  if (networkRule != null && networkRule.isNotEmpty) return networkRule;
  final own = sanitizeHostUsername(host);
  if (own != null) return own;
  if (key != null) return key;
  if (typed != null) return typed;
  return fallback;
}

/// The user a saved host signs in as where nothing of a session is known
/// (no network rule, no chosen account): the host's own, else its key's
/// ([keyUser]); null where it has neither, for whoever shows the default
/// then or shows no user at all.
String? savedHostUser(Connection connection, String? keyUser) {
  if (hostUsernameOf(connection) == null && keyUser == null) return null;
  return signInUsername(host: connection.username, key: keyUser);
}
