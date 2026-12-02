// Uploads to an FTPS server that broke off with the connection, kept across a restart of the app
// (3.4), so the same upload again goes on from what the server has in its `.zestpart` rather than
// from the start. Each upload stages under a name of its own; the tag in that name is kept here,
// so that the upload finds its own part again and no other one's.
//
// Kept in the preferences of the profile that is open (its database on a computer, so another
// profile neither sees nor goes on with them), on this device only, and nothing readable: each
// entry is found by a SHA-256 of the server, account and path, and holds a SHA-256 of the local
// file's path with its size and time (the same file, unchanged, is all that may go on). Entries
// older than a week go, and at most [FtpsUploadResume.maxEntries] are kept.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/services/profiles/profile_preferences.dart';

/// One upload that broke off: which file of this device (by a hash of its path), at which size and
/// time, when it broke off, and the tag in the name its bytes went under on the server ([tag];
/// none in an entry of a version that staged every upload under the plain `<file>.zestpart`).
class FtpsBrokenUpload {
  const FtpsBrokenUpload({
    required this.localHash,
    required this.size,
    required this.modifiedMs,
    required this.atMs,
    this.tag,
  });

  final String localHash;
  final int size;
  final int modifiedMs;
  final int atMs;
  final String? tag;

  Map<String, Object> toJson() => {'l': localHash, 's': size, 'm': modifiedMs, 't': atMs, 'g': ?tag};

  static final _tag = RegExp(r'^[0-9a-f]{8}$');

  static FtpsBrokenUpload? fromJson(Object? json) {
    if (json is! Map) return null;
    final l = json['l'], s = json['s'], m = json['m'], t = json['t'], g = json['g'];
    if (l is! String || s is! int || m is! int || t is! int) return null;
    // (A tag becomes part of a file name on the server: only what one is made of.)
    if (g != null && (g is! String || !_tag.hasMatch(g))) return null;
    return FtpsBrokenUpload(localHash: l, size: s, modifiedMs: m, atMs: t, tag: g as String?);
  }

  /// Whether [localPath], now [size] bytes modified at [modified], is the file that broke off.
  bool isOf(String localPath, int size, DateTime modified) =>
      localHash == FtpsUploadResume.hashOf(localPath) && this.size == size && modifiedMs == modified.millisecondsSinceEpoch;
}

/// The store of [FtpsBrokenUpload]s, in the preferences under [prefsKey].
class FtpsUploadResume {
  FtpsUploadResume({Future<SharedPreferences> Function()? prefs, DateTime Function()? now})
      : _prefs = prefs ?? appPreferences,
        _now = now ?? DateTime.now;

  /// The preference key (SettingsService.keptKeys: the app's own work, no setting; and
  /// SettingsService.profileKeys: the open profile's, read through [appPreferences]).
  static const prefsKey = 'ftps_partial_uploads';

  /// The most entries kept; the oldest go first.
  static const maxEntries = 100;

  /// How long an entry is kept.
  static const keepFor = Duration(days: 7);

  final Future<SharedPreferences> Function() _prefs;
  final DateTime Function() _now;

  /// The SHA-256 of [text], in hex.
  static String hashOf(String text) => sha256.convert(utf8.encode(text)).toString();

  /// The key of the upload to [path] on [user]@[host]:[port]: the file's own path. (An entry of a
  /// version that staged under the plain name is under that name's key, `<path>.zestpart`.)
  static String keyOf({required String host, required int port, required String user, required String path}) =>
      hashOf('$user@$host:$port|$path');

  Future<Map<String, FtpsBrokenUpload>> _read(SharedPreferences prefs) async {
    final raw = prefs.getString(prefsKey);
    if (raw == null) return {};
    final out = <String, FtpsBrokenUpload>{};
    try {
      final json = jsonDecode(raw);
      if (json is Map) {
        final oldest = _now().subtract(keepFor).millisecondsSinceEpoch;
        for (final e in json.entries) {
          final u = FtpsBrokenUpload.fromJson(e.value);
          if (u != null && e.key is String && u.atMs >= oldest) out[e.key as String] = u;
        }
      }
    } catch (_) {
      // A store that does not read is no store: started again.
    }
    return out;
  }

  Future<void> _write(SharedPreferences prefs, Map<String, FtpsBrokenUpload> all) async {
    if (all.isEmpty) {
      await prefs.remove(prefsKey);
      return;
    }
    final kept = all.entries.toList()..sort((a, b) => b.value.atMs.compareTo(a.value.atMs));
    await prefs.setString(prefsKey, jsonEncode({for (final e in kept.take(maxEntries)) e.key: e.value.toJson()}));
  }

  /// Notes that the upload [key] of [localPath] ([size] bytes, modified at [modified]) broke off,
  /// with the [tag] of the name its bytes are under on the server.
  Future<void> remember(
    String key, {
    required String localPath,
    required int size,
    required DateTime modified,
    String? tag,
  }) async {
    final prefs = await _prefs();
    final all = await _read(prefs);
    all[key] = FtpsBrokenUpload(
      localHash: hashOf(localPath),
      size: size,
      modifiedMs: modified.millisecondsSinceEpoch,
      atMs: _now().millisecondsSinceEpoch,
      tag: tag,
    );
    await _write(prefs, all);
  }

  /// The upload [key] that broke off, taken out of the store (whatever comes of it now, it is
  /// noted again only if it breaks off again).
  Future<FtpsBrokenUpload?> take(String key) async {
    final prefs = await _prefs();
    final all = await _read(prefs);
    final found = all.remove(key);
    await _write(prefs, all);
    return found;
  }
}
