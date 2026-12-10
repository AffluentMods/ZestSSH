import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/core/models/host_icon_limits.dart' show hostIconBytes;
import 'package:zestssh/features/mcp/mcp_scopes.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart' show isProProvider;
import 'package:zestssh/utils/error_kind.dart';
import 'package:zestssh/utils/logger.dart';
import 'package:zestssh/utils/type_name.dart';

// A token per AI app (5.0, the security pass's S7). Until 5.0 every AI app
// used ZestSSH's one access token and was told apart by the name it gave
// itself: a program that held the token could give another app's name and
// take that app's hosts and approvals. Now each app is given a token of its
// own, and the token is who it is: its hosts, what it was allowed and its
// lines in the activity log go by the token, and the name an app gives is
// shown beside the person's own label for it, never trusted for anything.
//
// A token is shown once, when it is made. What is kept, in this computer's
// keychain, is its SHA-256, the label the person gave it and the icon they
// chose for it, if any (5.5). Like the tokens, the icon is this device's: it is
// not synced and goes in no backup.

/// Where the tokens are kept: this computer's keychain, as a JSON list.
const kMcpTokensKey = 'mcp_tokens';

/// Where the one token of before 5.0 was kept, as it was. Read once, to make
/// it the first entry of the list, and then removed.
const kMcpLegacyTokenKey = 'mcp_token';

/// The longest label a token keeps.
const kMcpTokenLabelMax = 60;

/// How many AI apps the free plan has. More than that is Squeezed's (a team seat has the full app).
const kMcpFreeApps = 1;

/// The apps of [tokens] that work on the free plan: the first [kMcpFreeApps] of the kept list, which
/// is in the order the apps were added, so the oldest. An app that is removed gives its place to the
/// next oldest. With Squeezed or a team seat every app works and this is not asked.
List<McpAppToken> mcpFreeApps(List<McpAppToken> tokens) => List.unmodifiable(tokens.take(kMcpFreeApps));

/// Whether the app [id] of [tokens] may call: every app where [everyApp] (Squeezed or a team seat),
/// else only those of [mcpFreeApps].
bool mcpAppWorks(String id, List<McpAppToken> tokens, {required bool everyApp}) =>
    everyApp || mcpFreeApps(tokens).any((t) => t.id == id);

/// Thrown by [McpTokensNotifier.add] on the free plan once it has its [kMcpFreeApps]: more AI apps
/// are Squeezed's. Nothing was added and no token made.
class McpAppsNeedSqueezed implements Exception, HasTypeName {
  const McpAppsNeedSqueezed();

  @override
  String get typeName => 'McpAppsNeedSqueezed';

  @override
  String toString() => 'McpAppsNeedSqueezed';
}

/// One AI app's token, as it is kept: never the token itself.
class McpAppToken {
  const McpAppToken({
    required this.id,
    required this.label,
    required this.hash,
    required this.createdAt,
    this.lastUsedAt,
    this.fromBefore = false,
    this.readOnly = false,
    this.iconId,
    this.customIcon,
  });

  /// A short random id: what its hosts, its approvals and its activity go by.
  final String id;

  /// What the person calls it ("Claude Desktop on this PC").
  final String label;

  /// The SHA-256 of the token, in hex.
  final String hash;
  final DateTime createdAt;

  /// When a request last came with it, to the minute or so; null where none
  /// has yet.
  final DateTime? lastUsedAt;

  /// The one token every AI app shared before 5.0, kept working: the person
  /// is asked to give each app a token of its own.
  final bool fromBefore;

  /// Read only (5.1.0): the app is offered only the tools that change nothing (ScriptMcpTool.readsOnly:
  /// list hosts, sessions and scripts, read a session or a script, each read still asked), and the
  /// others are refused before anything is asked, a call already waiting on the person included.
  final bool readOnly;

  /// The icon the person chose for the app (5.5), as a host's is kept: an icon of the picker's
  /// catalog by its id (`ai_claude`, `server`), or [customIcon]. Neither: its mark is the one its
  /// label names (McpAppMark).
  final String? iconId;

  /// A picture of the person's own for the app, as a host's: a small PNG in base64, at most
  /// kMaxHostIconChars long. It wins over [iconId].
  final String? customIcon;

  McpAppToken _with({
    DateTime? lastUsedAt,
    bool? readOnly,
    (String?, String?)? icon,
  }) =>
      McpAppToken(
          id: id,
          label: label,
          hash: hash,
          createdAt: createdAt,
          lastUsedAt: lastUsedAt ?? this.lastUsedAt,
          fromBefore: fromBefore,
          readOnly: readOnly ?? this.readOnly,
          iconId: icon == null ? iconId : icon.$1,
          customIcon: icon == null ? customIcon : icon.$2);

  /// This token, last used at [at].
  McpAppToken usedAt(DateTime at) => _with(lastUsedAt: at);

  /// This token, read only or not.
  McpAppToken withReadOnly(bool value) => _with(readOnly: value);

  /// This token with the icon the person chose: [iconId] of the catalog, or [customIcon] (which
  /// wins); neither, the mark its label names.
  McpAppToken withIcon({String? iconId, String? customIcon}) =>
      _with(icon: (mcpAppIconId(iconId), mcpAppCustomIcon(customIcon)));

  Map<String, Object?> toJson() => {
        'id': id,
        'label': label,
        'hash': hash,
        'createdAt': createdAt.toUtc().toIso8601String(),
        if (lastUsedAt != null) 'lastUsedAt': lastUsedAt!.toUtc().toIso8601String(),
        if (fromBefore) 'fromBefore': true,
        if (readOnly) 'readOnly': true,
        if (iconId != null) 'iconId': iconId,
        if (customIcon != null) 'customIcon': customIcon,
      };

  /// [raw] read as a kept token; null where it is none (never a token with
  /// no id or no hash, which would match nothing or everything).
  static McpAppToken? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'], hash = raw['hash'], label = raw['label'];
    if (id is! String || !_idShape.hasMatch(id)) return null;
    if (hash is! String || !_hashShape.hasMatch(hash)) return null;
    final created = raw['createdAt'] is String ? DateTime.tryParse(raw['createdAt'] as String) : null;
    final used = raw['lastUsedAt'] is String ? DateTime.tryParse(raw['lastUsedAt'] as String) : null;
    return McpAppToken(
      id: id,
      label: label is String ? cleanMcpTokenLabel(label) : '',
      hash: hash,
      createdAt: created ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      lastUsedAt: used,
      fromBefore: raw['fromBefore'] == true,
      readOnly: raw['readOnly'] == true,
      // (A record of before 5.5 has neither; one that is not of the shape a host's has is dropped.)
      iconId: mcpAppIconId(raw['iconId']),
      customIcon: mcpAppCustomIcon(raw['customIcon']),
    );
  }
}

final _iconIdShape = RegExp(r'^[a-z0-9_]{1,40}$');

/// [raw] as an AI app's [McpAppToken.iconId] is kept: an id of the shape the catalog's have, or
/// null.
String? mcpAppIconId(Object? raw) => raw is String && _iconIdShape.hasMatch(raw) ? raw : null;

/// [raw] as an AI app's [McpAppToken.customIcon] is kept: a picture a host's would be drawn from
/// (hostIconBytes: base64, a PNG, of the length and the size a host's may be), or null.
String? mcpAppCustomIcon(Object? raw) => raw is String && hostIconBytes(raw) != null ? raw : null;

final _idShape = RegExp(r'^[0-9a-f]{16}$');
final _hashShape = RegExp(r'^[0-9a-f]{64}$');

/// A new token: 32 random bytes, base64url.
String newMcpToken() {
  final random = Random.secure();
  final bytes = List<int>.generate(32, (_) => random.nextInt(256));
  return 'zmcp_${base64Url.encode(bytes).replaceAll('=', '')}';
}

/// A new token's id.
String newMcpTokenId([Random? random]) {
  final r = random ?? Random.secure();
  return List<int>.generate(8, (_) => r.nextInt(256)).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// The SHA-256 of [token], in hex: what is kept of a token.
String mcpTokenHash(String token) => sha256.convert(utf8.encode(token)).toString();

/// [label] as a token keeps it: no control character and no invisible
/// format one (a direction override could make it read as another app's),
/// trimmed, at most [kMcpTokenLabelMax] long.
String cleanMcpTokenLabel(String label) {
  final clean = label.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f]|\p{Cf}', unicode: true), '').trim();
  return clean.length > kMcpTokenLabelMax ? clean.substring(0, kMcpTokenLabelMax).trimRight() : clean;
}

/// The token of [tokens] that [authorization] (`Bearer <token>`) is; null
/// where it is none of them, or there is no token at all.
///
/// What was sent is hashed, and the hash compared with every kept one, each
/// to its end and all of them whatever matched: how long it takes says
/// nothing of which token, or how much of one, was right.
McpAppToken? mcpTokenOf(String? authorization, List<McpAppToken> tokens) {
  if (authorization == null) return null;
  const prefix = 'bearer ';
  if (authorization.length < prefix.length || authorization.substring(0, prefix.length).toLowerCase() != prefix) {
    return null;
  }
  final given = authorization.substring(prefix.length).trim();
  if (given.isEmpty) return null;
  final hash = utf8.encode(mcpTokenHash(given));
  McpAppToken? found;
  for (final token in tokens) {
    final kept = utf8.encode(token.hash);
    var diff = kept.length ^ hash.length;
    for (var i = 0; i < hash.length; i++) {
      diff |= hash[i] ^ (i < kept.length ? kept[i] : 0);
    }
    if (diff == 0) found ??= token;
  }
  return found;
}

/// The AI apps' tokens, read from the keychain the first time they are
/// needed (AI apps turned on, or Settings showing them). The one token of
/// before 5.0, where there is one, becomes the first entry then.
final mcpTokensProvider = AsyncNotifierProvider<McpTokensNotifier, List<McpAppToken>>(McpTokensNotifier.new);

class McpTokensNotifier extends AsyncNotifier<List<McpAppToken>> {
  /// When each token's last use was last written to the keychain: a busy app
  /// calls many times a minute, and one write a while is enough.
  final _usedWritten = <String, DateTime>{};

  /// How long a token's last use is kept only in memory before it is written.
  static const usedWriteEvery = Duration(minutes: 5);

  /// How much later a use must be than the last one known to be noted at all
  /// (Settings shows it to the minute).
  static const usedNotedEvery = Duration(minutes: 1);

  @override
  Future<List<McpAppToken>> build() async {
    final storage = ref.read(secureStorageProvider);
    final raw = await storage.read(key: kMcpTokensKey);
    if (raw != null) return _decode(raw);
    // The first time: the token every AI app shared until now, where there
    // is one, goes on working as the first entry. A person who never turned
    // AI apps on has none, and none is made for them.
    final before = await storage.read(key: kMcpLegacyTokenKey);
    final tokens = <McpAppToken>[
      if (before != null && before.startsWith('zmcp_'))
        McpAppToken(
          id: newMcpTokenId(),
          label: cleanMcpTokenLabel(gl10n.mcpTokenFromBefore),
          hash: mcpTokenHash(before),
          createdAt: DateTime.now(),
          fromBefore: true,
        ),
    ];
    // Its hosts first: all that any app's name could reach with that one
    // token (the names' scopes go either way: nothing goes by a name any
    // more). In this order a start that is cut short does it all again at the
    // next one and comes to the same.
    await ref.read(mcpScopesProvider.notifier).adoptNameScopes(
          tokens.firstOrNull?.id,
          hostsInGroups: ref.read(dbReadyProvider) ? _hostsInGroups : null,
        );
    await storage.write(key: kMcpTokensKey, value: _encode(tokens));
    if (before != null) await storage.delete(key: kMcpLegacyTokenKey);
    return List.unmodifiable(tokens);
  }

  /// The person's own hosts that are in the groups [groupIds] now.
  Future<Set<String>> _hostsInGroups(Set<String> groupIds) async {
    final hosts = await ref.read(treeDatabaseProvider).connectionsDao.getAll();
    return {for (final h in hosts) if (h.groupId != null && groupIds.contains(h.groupId)) h.id};
  }

  static List<McpAppToken> _decode(String raw) {
    try {
      final list = jsonDecode(raw);
      if (list is! List) return const [];
      final ids = <String>{};
      return List.unmodifiable([
        for (final e in list)
          if (McpAppToken.fromJson(e) case final t? when ids.add(t.id)) t,
      ]);
    } catch (_) {
      return const [];
    }
  }

  static String _encode(List<McpAppToken> tokens) => jsonEncode([for (final t in tokens) t.toJson()]);

  /// Written first, shown second: a change the keychain did not take throws to the caller, which
  /// says so, and is not shown as made (it would be undone at the next start: a removed app back
  /// with its token working, an added app's token lost).
  Future<void> _keep(List<McpAppToken> tokens) async {
    await ref.read(secureStorageProvider).write(key: kMcpTokensKey, value: _encode(tokens));
    state = AsyncData(List.unmodifiable(tokens));
  }

  /// Makes a token for an AI app the person calls [label], and returns it
  /// with what is kept of it: the one time the token is known. Null where
  /// the label is empty. Throws, with no app added, where the keychain does
  /// not take it, and [McpAppsNeedSqueezed] on the free plan where it has its
  /// [kMcpFreeApps] already (the plan as it is when the list has been read).
  ///
  /// [iconId] and [customIcon]: the icon the person chose for it, as [McpAppToken.withIcon] takes.
  Future<({McpAppToken app, String token})?> add(String label, {String? iconId, String? customIcon}) async {
    final clean = cleanMcpTokenLabel(label);
    if (clean.isEmpty) return null;
    final tokens = await future;
    if (!ref.read(isProProvider) && tokens.length >= kMcpFreeApps) throw const McpAppsNeedSqueezed();
    final made = newMcpToken();
    var id = newMcpTokenId();
    while (tokens.any((t) => t.id == id)) {
      id = newMcpTokenId();
    }
    final app = McpAppToken(id: id, label: clean, hash: mcpTokenHash(made), createdAt: DateTime.now())
        .withIcon(iconId: iconId, customIcon: customIcon);
    await _keep([...tokens, app]);
    return (app: app, token: made);
  }

  /// The token [id] goes: the next request with it is refused, and the hosts
  /// chosen for it are forgotten. Throws, with nothing changed, where the
  /// keychain does not take it.
  Future<void> remove(String id) async {
    final tokens = await future;
    if (!tokens.any((t) => t.id == id)) return;
    await _keep([for (final t in tokens) if (t.id != id) t]);
    await ref.read(mcpScopesProvider.notifier).forget(mcpTokenScopeKey(id));
  }

  /// The app [id] made read only ([McpAppToken.readOnly]) or not: its next call, and a call of its
  /// waiting on the person, go by it. Throws, with nothing changed, where the keychain does not take it.
  Future<void> setReadOnly(String id, bool value) async {
    final tokens = await future;
    if (!tokens.any((t) => t.id == id && t.readOnly != value)) return;
    await _keep([for (final t in tokens) t.id == id ? t.withReadOnly(value) : t]);
  }

  /// The app [id] given the icon the person chose ([McpAppToken.withIcon]); neither: the mark its
  /// label names. Throws, with nothing changed, where the keychain does not take it.
  Future<void> setIcon(String id, {String? iconId, String? customIcon}) async {
    final tokens = await future;
    final token = tokens.where((t) => t.id == id).firstOrNull;
    if (token == null) return;
    final next = token.withIcon(iconId: iconId, customIcon: customIcon);
    if (next.iconId == token.iconId && next.customIcon == token.customIcon) return;
    await _keep([for (final t in tokens) t.id == id ? next : t]);
  }

  /// Every AI app goes, and every choice of hosts with them, the in-app AI's too (Clear all data):
  /// the next request with any of their tokens is refused, the one from before 5.0 included.
  Future<void> removeAll() async {
    // (What is being read from the keychain is read first: set after this, it would bring them back.)
    try {
      await future;
    } catch (_) {}
    final storage = ref.read(secureStorageProvider);
    state = const AsyncData([]);
    await storage.delete(key: kMcpLegacyTokenKey);
    await storage.write(key: kMcpTokensKey, value: _encode(const []));
    await ref.read(mcpScopesProvider.notifier).clear();
  }

  /// A request came with the token [id] at [at].
  void used(String id, DateTime at) {
    final tokens = state.valueOrNull;
    final token = tokens?.where((t) => t.id == id).firstOrNull;
    if (tokens == null || token == null) return;
    final last = token.lastUsedAt;
    if (last != null && at.difference(last) < usedNotedEvery) return;
    final next = List<McpAppToken>.unmodifiable([for (final t in tokens) t.id == id ? t.usedAt(at) : t]);
    state = AsyncData(next);
    final written = _usedWritten[id];
    if (written != null && at.difference(written) < usedWriteEvery) return;
    _usedWritten[id] = at;
    unawaited(ref.read(secureStorageProvider).write(key: kMcpTokensKey, value: _encode(next)).catchError((Object e) {
      AppLogger.warning('MCP: a token\'s last use was not kept (${errorKind(e)})');
    }));
  }
}
