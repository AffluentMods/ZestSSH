import 'dart:convert';

import 'package:zestssh/features/hosts/sign_in_username.dart';

/// The most other sign-ins a host's `sign_ins` column lists: one that lists
/// more (a record or a row from outside) is read as holding none.
const int kMaxHostSignIns = 64;

/// The most characters a key's id holds in a host's `sign_ins` column.
const int kMaxSignInKeyId = 128;

/// One of a host's other sign-ins (5.4): the key (identity) it signs in
/// with and the user it signs in as. [username] is empty where it names
/// none of its own and signs in as its key's user, as every other account
/// did before a sign-in could name one.
///
/// A host's default sign-in is not one of these: it stays
/// `connections.identity_id` with `connections.username`.
class HostSignIn {
  const HostSignIn(this.identityId, [this.username = '']);

  /// `identities.id`.
  final String identityId;

  /// The user it signs in as, or empty: its key's own.
  final String username;

  /// What a session is told to sign in with ("Connect as"), and what a
  /// saved tab keeps: the key's id alone where the sign-in names no user of
  /// its own, exactly what it was before a sign-in could name one, else the
  /// id, a line end and the user. A user name never holds a line end
  /// ([sanitizeHostUsername]), nor does an id.
  String get token => username.isEmpty ? identityId : '$identityId\n$username';

  /// The sign-in [token] names, or null where it names none that can be
  /// read: no key, or after the line end a user that is no user name
  /// ([sanitizeHostUsername]: empty, too long, a control character) or is
  /// not written as [token] writes it. A token that cannot be read selects
  /// nothing: never the key alone, which on a host's default key would be
  /// its default sign-in. Whoever is given one treats the sign-in as gone.
  static HostSignIn? tryFromToken(String token) {
    final at = token.indexOf('\n');
    if (at < 0) return token.isEmpty ? null : HostSignIn(token);
    final user = sanitizeHostUsername(token.substring(at + 1));
    if (at == 0 || user == null) return null;
    final signIn = HostSignIn(token.substring(0, at), user);
    return signIn.token == token ? signIn : null;
  }

  @override
  bool operator ==(Object other) =>
      other is HostSignIn && other.identityId == identityId && other.username == username;

  @override
  int get hashCode => Object.hash(identityId, username);

  @override
  String toString() => 'HostSignIn($identityId, $username)';
}

/// What a host's `sign_ins` column holds for [signIns]: a JSON list, each
/// `{"key": id}` with `"user"` beside it where the sign-in names one. The
/// same list is always the same text.
String encodeHostSignIns(List<HostSignIn> signIns) => jsonEncode([
      for (final s in signIns)
        {
          'key': s.identityId,
          if (s.username.isNotEmpty) 'user': s.username,
        },
    ]);

/// The sign-ins a host's `sign_ins` column ([raw]) lists, or null where it
/// lists none that can be read: null itself (a host that never had a
/// sign-in with a user of its own), no text, no JSON list, more than
/// [kMaxHostSignIns] entries, or an entry that is no `{"key": id}`. Such a
/// column is refused whole, and the host's other keys then sign in as
/// their own users, as they did.
///
/// A user name that [sanitizeHostUsername] refuses reads as none (the
/// key's own user): a cut or cleaned name would be another account.
List<HostSignIn>? decodeHostSignIns(Object? raw) {
  if (raw is! String) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return null;
  }
  if (decoded is! List || decoded.length > kMaxHostSignIns) return null;
  final out = <HostSignIn>[];
  for (final e in decoded) {
    if (e is! Map) return null;
    final key = e['key'];
    if (key is! String || key.isEmpty || key.length > kMaxSignInKeyId || hostUsernameHasControl(key)) return null;
    final signIn = HostSignIn(key, sanitizeHostUsername(e['user']) ?? '');
    if (!out.contains(signIn)) out.add(signIn);
  }
  return out;
}

/// What the `sign_ins` column takes for [raw], which came from outside (a
/// sync, a record, a file): the list as this version writes it, or null
/// where it cannot be read ([decodeHostSignIns]).
String? hostSignInsColumn(Object? raw) {
  final read = decodeHostSignIns(raw);
  return read == null ? null : encodeHostSignIns(read);
}

/// A host's other sign-ins, in their order. The ONE place that reads them:
/// from its `sign_ins` column ([column]), its other keys as `host_accounts`
/// lists them ([accounts], in their order), and its default sign-in: the key
/// it signs in with by default ([defaultKey]), the user the host names for
/// it ([defaultUser], `connections.username`, or none) and, where it is
/// known, that key's own user ([defaultKeyUser]).
///
/// A host whose column is null (or cannot be read) has exactly its other
/// keys, each signing in as its own user: every host before 5.4, and every
/// host since that never gave an other sign-in a user.
///
/// Otherwise the column is the list, as far as the host's keys still bear
/// it out. `host_accounts` is what versions before 5.4 read and write, and
/// what a team's rules are checked against, so it decides which keys are on
/// the host at all:
///
///  * a sign-in whose key is neither among [accounts] nor [defaultKey] is
///    not one (the key was taken off the host, or deleted, where the column
///    was not known);
///  * a key among [accounts] that no sign-in names is one, signing in as its
///    own user, after the others (it was added where the column was not
///    known);
///  * a sign-in that is the default sign-in over again is not another one
///    ([isDefaultSignIn]): it would stand twice under "Connect as".
List<HostSignIn> readOtherSignIns({
  required String? column,
  required List<String> accounts,
  required String? defaultKey,
  required String? defaultUser,
  String? defaultKeyUser,
}) {
  final listed = decodeHostSignIns(column);
  if (listed == null) return [for (final id in accounts) HostSignIn(id)];
  bool isDefault(HostSignIn s) =>
      isDefaultSignIn(s, defaultKey: defaultKey, defaultUser: defaultUser, defaultKeyUser: defaultKeyUser);
  final out = <HostSignIn>[];
  for (final s in listed) {
    if (s.identityId == defaultKey) {
      if (isDefault(s)) continue;
    } else if (!accounts.contains(s.identityId)) {
      continue;
    }
    if (!out.contains(s)) out.add(s);
  }
  for (final id in accounts) {
    if (isDefault(HostSignIn(id))) continue;
    if (!out.any((s) => s.identityId == id)) out.add(HostSignIn(id));
  }
  return out;
}

/// Whether [signIn] is a host's default sign-in over again: its key is the
/// default key ([defaultKey]) and it signs in as the same user.
///
/// The same user is the same name written down: the user [signIn] names is
/// the one the host names ([defaultUser]), or neither names one. Where the
/// key's own user is known ([defaultKeyUser]), it is also the same user they
/// come to: one that names none signs in as the key's own, so it equals a
/// default that names that very user, and the other way round. That is what
/// the host editor refuses as two cards that sign in the same, so what it
/// refuses is never read back as two. Where the key's user is not known (a
/// key of a vault this device cannot see), only the names are compared.
bool isDefaultSignIn(
  HostSignIn signIn, {
  required String? defaultKey,
  required String? defaultUser,
  String? defaultKeyUser,
}) {
  if (signIn.identityId != defaultKey) return false;
  final own = sanitizeHostUsername(defaultUser) ?? '';
  if (signIn.username == own) return true;
  if (defaultKeyUser == null) return false;
  String user(String named) => named.isEmpty ? defaultKeyUser : named;
  return user(signIn.username) == user(own);
}


/// `host_accounts` lists them: each key once, in the order it first comes,
/// and never [defaultKey] (which `connections.identity_id` names).
List<String> otherKeysOf(List<HostSignIn> signIns, String? defaultKey) {
  final out = <String>[];
  for (final s in signIns) {
    if (s.identityId != defaultKey && !out.contains(s.identityId)) out.add(s.identityId);
  }
  return out;
}

/// Whether [signIns] need the `sign_ins` column to be told from a plain
/// list of other keys: one names a user of its own, uses the default key
/// ([defaultKey]), or a key comes twice.
bool signInsNeedColumn(List<HostSignIn> signIns, String? defaultKey) {
  final keys = <String>{};
  for (final s in signIns) {
    if (s.username.isNotEmpty || s.identityId == defaultKey || !keys.add(s.identityId)) return true;
  }
  return false;
}

/// [column] with every key as [mapped] names it in another place (a host
/// moved or copied between a person's own space and a team's, a key
/// replaced by another): a sign-in whose key [mapped] gives none for is
/// dropped, and two that come to the same are one. Null stays null.
String? remapSignInKeys(String? column, String? Function(String key) mapped) {
  final listed = decodeHostSignIns(column);
  if (listed == null) return null;
  final out = <HostSignIn>[];
  for (final s in listed) {
    final key = mapped(s.identityId);
    if (key == null) continue;
    final signIn = HostSignIn(key, s.username);
    if (!out.contains(signIn)) out.add(signIn);
  }
  return encodeHostSignIns(out);
}

/// The user [signIn] signs in as: its own, else its key's ([keyUser]).
String signInUserOf(HostSignIn signIn, String? keyUser) =>
    signInUsername(host: signIn.username, key: keyUser ?? '');

/// The account a session is opened with where [asked] ([HostSignIn.token])
/// is asked for on a host whose default sign-in is [defaultKey] as
/// [hostUser] (its own user name, if it names one): null where [asked] is
/// that default sign-in itself, which is no other account; else [asked].
String? accountBesideDefault(String? asked, {required String? defaultKey, required String? hostUser}) {
  if (asked == null) return null;
  // One that cannot be read is no sign-in at all, and so not the default:
  // it is passed on, and refused as a sign-in the host does not have.
  final signIn = HostSignIn.tryFromToken(asked);
  if (signIn == null) return asked;
  return isDefaultSignIn(signIn, defaultKey: defaultKey, defaultUser: hostUser) ? null : asked;
}
