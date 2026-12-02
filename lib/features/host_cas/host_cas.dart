import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';
import 'package:zest_ssh_core/dartssh2.dart' show SSHHostCertificate, SSHHostCertificateTrust;
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/host_cas/host_ca_patterns.dart';
import 'package:zestssh/features/orchards/sync/crate_placement.dart';
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/type_name.dart';

/// Trusted host certificate authorities (5.0): a host that shows an OpenSSH
/// host certificate one of them signed for the name it was reached by
/// connects with no question, and a changed host key with such a
/// certificate is taken quietly. Known host keys stay as they are: they are
/// what a host is checked against where its certificate does not count.
///
/// Each space keeps its own: an authority trusted in the Tree never counts
/// for a team's host, nor one of a team for the Tree's, and in a team one
/// counts only for the hosts of its own vault.

/// What every connect to [host] at [port] offers and checks host certificates
/// with (5.0): [HostCas.trustFor] in [db], the database of the host's own
/// space, for the saved host [hostId]. Null where no authority covers it
/// (nothing is offered then, and nothing changes), where [db] is null (the
/// space has closed), and where the authorities cannot be read (logged by
/// its kind).
Future<SSHHostCertificateTrust?> hostCertificateTrustIn(AppDatabase? db, String host, int port, {String? hostId}) async {
  if (db == null) return null;
  try {
    return await HostCas(db).trustFor(host, port, hostId: hostId);
  } catch (e) {
    AppLogger.warning('Host certificate authorities could not be read: ${errorKind(e)}');
    return null;
  }
}

/// Why an authority's key could not be read.
enum HostCaKeyProblem {
  /// Not a public key line (`type base64`).
  notAKey,

  /// A key of a kind no authority is taken with (a certificate, a key on a
  /// security key, Ed448), or an RSA key shorter than 2048 bits.
  notTaken,
}

/// An authority's key that could not be read ([HostCaKeyProblem]).
class HostCaKeyRefused implements Exception, HasTypeName {
  const HostCaKeyRefused(this.problem);

  final HostCaKeyProblem problem;

  @override
  String get typeName => 'HostCaKeyRefused';

  @override
  String toString() => 'HostCaKeyRefused(${problem.name})';
}

/// An authority's key, read from what a person pasted or a .pub file holds:
/// a public key line (`ssh-ed25519 AAAA... comment`), or a known_hosts line
/// that marks one (`@cert-authority *.corp.example ssh-ed25519 AAAA...`),
/// whose patterns come with it.
class HostCaKey {
  const HostCaKey._(this.type, this.blob, this.patterns);

  /// The key's type (`ssh-ed25519`).
  final String type;

  /// The key, encoded.
  final Uint8List blob;

  /// The patterns of a known_hosts line; null for a plain key line.
  final String? patterns;

  /// The line it is kept as: its type and the key in base64.
  String get line => '$type ${base64.encode(blob)}';

  /// Its SHA-256 fingerprint, as `ssh-keygen -l` prints it.
  String get fingerprint => SSHHostCertificate.sha256Fingerprint(blob);

  /// Reads [text]. Throws [HostCaKeyRefused].
  static HostCaKey parse(String text) {
    final lines = [
      for (final l in const LineSplitter().convert(text))
        if (l.trim().isNotEmpty && !l.trim().startsWith('#')) l.trim(),
    ];
    if (lines.length != 1) throw const HostCaKeyRefused(HostCaKeyProblem.notAKey);
    var words = lines.single.split(RegExp(r'\s+'));
    String? patterns;
    if (words.first == '@cert-authority') {
      if (words.length < 4) throw const HostCaKeyRefused(HostCaKeyProblem.notAKey);
      patterns = words[1];
      words = words.sublist(2);
    } else if (words.first.startsWith('@')) {
      // @revoked, or a marker of no meaning: not an authority to trust.
      throw const HostCaKeyRefused(HostCaKeyProblem.notAKey);
    }
    if (words.length < 2) throw const HostCaKeyRefused(HostCaKeyProblem.notAKey);
    final Uint8List blob;
    try {
      blob = base64.decode(words[1]);
    } on FormatException {
      throw const HostCaKeyRefused(HostCaKeyProblem.notAKey);
    }
    // The type written before the key is the one inside it.
    final String inner;
    try {
      final length = ByteData.sublistView(blob).getUint32(0);
      inner = utf8.decode(Uint8List.sublistView(blob, 4, 4 + length));
    } catch (_) {
      throw const HostCaKeyRefused(HostCaKeyProblem.notAKey);
    }
    if (inner != words.first) throw const HostCaKeyRefused(HostCaKeyProblem.notAKey);
    if (SSHHostCertificate.authorityKeyProblem(blob) != null) {
      throw const HostCaKeyRefused(HostCaKeyProblem.notTaken);
    }
    return HostCaKey._(inner, blob, patterns);
  }

  /// [line] read back, or null where it does not read (a team's record
  /// could hold anything).
  static HostCaKey? tryParse(String line) {
    try {
      return parse(line);
    } on HostCaKeyRefused {
      return null;
    }
  }
}

/// The authority [key] is listed in this space already.
class HostCaAlreadyListed implements Exception, HasTypeName {
  const HostCaAlreadyListed(this.name);

  /// The name it is listed under.
  final String name;

  @override
  String get typeName => 'HostCaAlreadyListed';

  @override
  String toString() => 'HostCaAlreadyListed';
}

/// The trusted host certificate authorities of one space's database [db].
class HostCas {
  HostCas(this.db);

  final AppDatabase db;

  /// Every authority, removed ones too, by name.
  Stream<List<HostCaRow>> watchAll() =>
      (db.select(db.hostCas)..orderBy([(t) => OrderingTerm.asc(t.name), (t) => OrderingTerm.asc(t.id)])).watch();

  Future<List<HostCaRow>> all() =>
      (db.select(db.hostCas)..orderBy([(t) => OrderingTerm.asc(t.name), (t) => OrderingTerm.asc(t.id)])).get();

  /// Lists [key] under [name] for [patterns], in a team's vault [crateId]
  /// (required in a team's database, where the write guard lets only an
  /// owner or an admin who may edit there write it). Throws
  /// [HostCaAlreadyListed] where the same key is listed already, and
  /// [ArgumentError] where the patterns cannot be saved.
  Future<String> add({required String name, required HostCaKey key, required String patterns, String? crateId}) async {
    final tidy = tidyHostCaPatterns(patterns);
    if (hostCaPatternsProblem(tidy) != null) throw ArgumentError.value(patterns, 'patterns');
    if (db.isOrchard && crateId == null) throw ArgumentError.notNull('crateId');
    for (final row in await all()) {
      if (HostCaKey.tryParse(row.publicKey)?.line == key.line) throw HostCaAlreadyListed(row.name);
    }
    final id = const Uuid().v4();
    final now = DateTime.now();
    await db.transaction(() async {
      if (db.isOrchard) await CratePlacement(db).place(kHostCaKind, id, crateId!);
      await db.into(db.hostCas).insert(HostCasCompanion.insert(
            id: id,
            name: name.trim(),
            publicKey: key.line,
            patterns: tidy,
            createdAt: now,
            updatedAt: now,
          ));
    });
    if (db.isOrchard) db.notifyOrchardItemsChanged();
    return id;
  }

  /// Changes the name and the patterns of [id].
  Future<void> edit(String id, {required String name, required String patterns}) async {
    final tidy = tidyHostCaPatterns(patterns);
    if (hostCaPatternsProblem(tidy) != null) throw ArgumentError.value(patterns, 'patterns');
    await (db.update(db.hostCas)..where((t) => t.id.equals(id))).write(HostCasCompanion(
      name: Value(name.trim()),
      patterns: Value(tidy),
      updatedAt: Value(DateTime.now()),
    ));
  }

  /// Marks [id] removed (a certificate it signed no longer counts, and
  /// connecting says so), or trusted again.
  Future<void> setRemoved(String id, bool removed) async {
    await (db.update(db.hostCas)..where((t) => t.id.equals(id)))
        .write(HostCasCompanion(removed: Value(removed), updatedAt: Value(DateTime.now())));
  }

  /// Deletes [id]: its certificates are then those of an authority nobody
  /// listed.
  Future<void> delete(String id) => (db.delete(db.hostCas)..where((t) => t.id.equals(id))).go();

  /// The vault [id] is in, in a team's database; null in the Tree, and where
  /// it is in none.
  Future<String?> crateOf(String id) async {
    if (!db.isOrchard) return null;
    final row = await db.customSelect('SELECT crate_id FROM crate_items_meta WHERE kind = ? AND item_key = ?',
        variables: [const Variable(kHostCaKind), Variable(id)]).getSingleOrNull();
    return row?.read<String>('crate_id');
  }

  /// What a connection to [host] at [port] offers and checks host
  /// certificates with: the authorities whose patterns cover it, and those
  /// of them that were removed; null where none covers it, so that nothing
  /// changes for the host. In a team's database only those of the vault of
  /// the host [hostId] count (none where it is not one of this team's).
  Future<SSHHostCertificateTrust?> trustFor(String host, int port, {String? hostId}) async {
    String? hostCrate;
    if (db.isOrchard) {
      if (hostId == null || await db.connectionsDao.getById(hostId) == null) return null;
      hostCrate = await CratePlacement(db).crateOf('host', hostId);
      if (hostCrate == null) return null;
    }
    final trusted = <Uint8List>[];
    final removed = <Uint8List>[];
    for (final row in await all()) {
      if (!hostCaPatternsCover(row.patterns, host, port)) continue;
      if (hostCrate != null && await crateOf(row.id) != hostCrate) continue;
      final key = HostCaKey.tryParse(row.publicKey);
      if (key == null || key.patterns != null) continue;
      (row.removed ? removed : trusted).add(key.blob);
    }
    if (trusted.isEmpty && removed.isEmpty) return null;
    return SSHHostCertificateTrust(authorities: trusted, removed: removed, hostName: normalizeHostCaName(host));
  }

  /// The authority listed here whose key is [authorityKey], or null.
  Future<HostCaRow?> byKey(Uint8List authorityKey) async {
    for (final row in await all()) {
      final key = HostCaKey.tryParse(row.publicKey);
      if (key != null && _same(key.blob, authorityKey)) return row;
    }
    return null;
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
