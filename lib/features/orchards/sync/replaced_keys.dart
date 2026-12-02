import 'package:zestssh/database/database.dart' show kHostCaKind, kHostKeyKind;
import 'package:zestssh/features/orchards/crypto/orchard_crypto.dart';
import 'package:zestssh/features/orchards/record/local_record.dart';
import 'package:zestssh/features/orchards/record/orchard_record.dart';

// What a member signed with keys they have replaced since.
//
// A member's account keys move on when the member replaces them (member.keys)
// or two owners give the member's access back under new ones
// (member.recover). What the member wrote before stays signed with the keys
// of its time, and nobody may be left to sign it again: after a recovery the
// member holds none of the old keys. A device that reads such a version
// afresh (a new device, a new member, the trash, the version history) would
// find no author for it and pass it over, while devices that took it earlier
// go on showing it.
//
// So a version signed with an earlier key version of its author still
// counts, within these bounds:
//
// - The key comes from the Orchard's record as this device checked it, and
//   only where this device trusts the keys that record shows for the author
//   now (its own keys, or the member's pin with no hard stop). Nothing the
//   server says is taken for it.
// - The version names no state of the record in which the keys were already
//   replaced, and says it was edited no later than this device first saw the
//   entry that replaced them. A device that still has the old keys, in
//   whoever's hands, signs nothing that names or is dated after the
//   replacement.
// - It is no host key the team trusts and no host certificate authority:
//   those vouch for servers to everyone in the vault with no question asked,
//   so they count only under their author's current keys.
//
// The record does not say why keys were replaced (a lost device, or only a
// new one), so every replaced version is held to the same bounds. Like a
// version by someone who has lost access since (writtenWhileAllowed), one
// that claims an earlier state and an earlier time cannot be told from one
// written then; it still loses to every version edited since.

/// [current] (the keys this device trusts now, by account and version), and
/// behind it the keys [record] holds for an earlier version of an author
/// whose current keys in [record] are the ones [current] trusts. Whatever is
/// opened with it must then stand against the record
/// ([signedWithKeysOfItsTime], which checkVersionAnchor asks).
SigningKeyLookup withEarlierKeys(SigningKeyLookup current, OrchardRecord record) => (uid, version) async {
      final known = await current(uid, version);
      if (known != null) return known;
      final member = record.members[uid];
      final earlier = member?.keys[version];
      if (member == null || earlier == null) return null;
      final now = member.currentKeys;
      if (now.version <= version) return null;
      final trusted = await current(uid, now.version);
      if (trusted == null || !_same(trusted, now.signingKey)) return null;
      return earlier.signingKey;
    };

/// Whether [rec] is signed with keys its author held when it was written, as
/// this device can tell: with the version [record] shows for them now, or
/// one it does not hold (the signer lookup decided, a pin kept through a
/// hard stop say); or with a version they replaced since, within the bounds
/// above.
Future<bool> signedWithKeysOfItsTime(LocalRecord record, ItemRecord rec) async {
  final member = record.latest.members[rec.author];
  final version = rec.authorKeyVersion;
  if (member == null || !member.keys.containsKey(version) || member.currentKeys.version <= version) return true;
  if (rec.kind == kHostKeyKind || rec.kind == kHostCaKind) return false;
  final replaced = await _replacedAt(record, rec.author, version);
  if (replaced == null) return false;
  final named = rec.recordSeq;
  if (named != null && named >= replaced) return false;
  // To the second, as first sight is kept. Null for an entry kept before
  // that was noted: this device cannot tell, so the version does not count.
  final seen = record.firstSeen[replaced - 1];
  return seen != null && rec.editedAt ~/ 1000 <= seen;
}

/// What [_replacedAt] worked out, by record (each a new one per extend); 0
/// for none.
final _replacedCache = Expando<Map<String, int>>();

/// The number of the entry of [record] that took [uid]'s keys past
/// [version], or null when it holds none.
Future<int?> _replacedAt(LocalRecord record, String uid, int version) async {
  final cache = _replacedCache[record] ??= <String, int>{};
  final key = '$version|$uid';
  final known = cache[key];
  if (known != null) return known == 0 ? null : known;
  var found = 0;
  final since = record.latest.members[uid]?.since;
  if (since != null && since >= 1 && since <= record.seq) {
    final state = (await record.stateAt(since)).copy();
    bool past() => (state.members[uid]?.currentKeys.version ?? 0) > version;
    if (past()) found = since;
    for (var i = since; i < record.seq && found == 0; i++) {
      await state.append(record.entries[i], trusted: true);
      if (past()) found = i + 1;
    }
  }
  cache[key] = found;
  return found == 0 ? null : found;
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}
