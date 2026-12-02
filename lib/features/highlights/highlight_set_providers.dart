import 'package:flutter/painting.dart' show Color;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:xterm/xterm.dart' show TerminalHighlightStyle;
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/highlights/highlight_sets.dart';
import 'package:zestssh/features/highlights/highlight_style.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart';
import 'package:zestssh/providers/connection_providers.dart';
import 'package:zestssh/providers/core_providers.dart';

/// The person's highlight sets (their Tree's, whichever space is on screen),
/// by name; none while ZestSSH is locked.
final highlightSetsProvider = StreamProvider<List<HighlightSet>>((ref) {
  if (!ref.watch(dbReadyProvider)) return Stream.value(const []);
  return ref.watch(treeDatabaseProvider).highlightSetsDao.watchAll().map((rows) => [for (final r in rows) highlightSetOf(r)]);
});

/// [row] read as a set, held to what the app writes.
HighlightSet highlightSetOf(HighlightSetRow row) => HighlightSet(
      id: row.id,
      name: row.name,
      rules: decodeHighlightRules(row.rules),
      scopes: decodeHighlightScopes(row.scopes),
      updatedAt: row.updatedAt,
    );

/// The rules of the set a session of the host [connectionId] draws, compiled
/// ([highlightSetFor]: the host's set, else its group's); null where neither
/// has one, and the alerts' highlights are drawn
/// ([effectiveHighlightRules]).
final hostHighlightSetRulesProvider = Provider.family<List<CompiledTrigger>?, String?>((ref, connectionId) {
  if (connectionId == null || connectionId.isEmpty) return null;
  final sets = ref.watch(highlightSetsProvider).valueOrNull ?? const <HighlightSet>[];
  if (sets.isEmpty) return null;
  String? groupId;
  if (ref.watch(dbReadyProvider)) {
    groupId = ref.watch(allConnectionsProvider.select((v) {
      for (final c in v.valueOrNull ?? const <Connection>[]) {
        if (c.id == connectionId) return c.groupId;
      }
      return null;
    }));
  }
  final set = highlightSetFor(sets, connectionId: connectionId, groupId: groupId);
  return set == null ? null : compileHighlightSet(set);
});

/// The colour laid behind what [look] highlights: see-through, so the text
/// stays readable on it in a light and a dark terminal; none where it has no
/// background.
Color highlightBackgroundOf(HighlightLook look) =>
    look.background == null ? const Color(0x00000000) : Color(look.background!).withValues(alpha: 0.32);

/// How the terminal draws the text [look] highlights; null where it styles
/// no text.
TerminalHighlightStyle? terminalStyleOf(HighlightLook look) => look.stylesText
    ? TerminalHighlightStyle(
        foreground: look.foreground == null ? null : Color(look.foreground!),
        bold: look.bold,
        underline: look.underline,
        reverse: look.reverse,
      )
    : null;

/// Writes and deletes sets, in the Tree's database (a set is the person's,
/// as a button bar is). Every write syncs as button bars do.
class HighlightSetStore {
  HighlightSetStore(this._db);

  final AppDatabase _db;

  Future<void> save(HighlightSet set) => _db.highlightSetsDao.put(
        set.id,
        name: set.name.trim(),
        rules: encodeHighlightRules(set.rules),
        scopes: encodeHighlightScopes(set.scopes),
      );

  Future<void> delete(String id) => _db.highlightSetsDao.deleteSet(id);

  /// Puts the set [setId] on [scope] (a host or a group), and takes it off
  /// any other set that was on it: one set to a host or a group. A null
  /// [setId] takes any set off [scope].
  Future<void> putOn(String scope, String? setId) async {
    for (final row in await _db.highlightSetsDao.getAll()) {
      final set = highlightSetOf(row);
      final has = set.scopes.contains(scope);
      final wants = set.id == setId;
      if (has == wants) continue;
      await save(HighlightSet(
        id: set.id,
        name: set.name,
        rules: set.rules,
        scopes: wants ? {...set.scopes, scope} : ({...set.scopes}..remove(scope)),
      ));
    }
  }
}

final highlightSetStoreProvider = Provider<HighlightSetStore>((ref) => HighlightSetStore(ref.watch(treeDatabaseProvider)));
