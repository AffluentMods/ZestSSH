import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:zestssh/features/highlights/highlight_style.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart';
import 'package:zestssh/features/triggers/trigger_pattern_check.dart' show kTriggerMaxPatternChars;

// Named highlight sets (5.0, as SecureCRT's keyword sets): a set of highlight
// rules with a name, put on hosts and groups. A session of a host shows the
// set put on that host where there is one, else the set put on its group,
// else the highlights of the alerts that apply to every host. (Alerts that
// watch that one host keep their highlights under any set: they were written
// for it.) Kept in the person's Tree (`highlight_sets`, schema 62), synced as
// button bars are, in a list older versions ignore; never in a team's record.

/// The most rules a set keeps.
const int kHighlightSetRulesMax = 100;

/// The longest name of a set.
const int kHighlightSetNameMax = 80;

/// The most hosts and groups one set is put on.
const int kHighlightSetScopesMax = 500;

/// One rule of a set: what it matches, and how it draws it.
@immutable
class HighlightRule {
  const HighlightRule({required this.pattern, this.caseSensitive = false, required this.look});

  final String pattern;
  final bool caseSensitive;
  final HighlightLook look;

  HighlightRule copyWith({String? pattern, bool? caseSensitive, HighlightLook? look}) => HighlightRule(
        pattern: pattern ?? this.pattern,
        caseSensitive: caseSensitive ?? this.caseSensitive,
        look: look ?? this.look,
      );

  Map<String, Object> toJson() => {
        'pattern': pattern,
        if (caseSensitive) 'caseSensitive': true,
        'fg': ?look.foreground,
        'bg': ?look.background,
        if (look.bold) 'bold': true,
        if (look.underline) 'underline': true,
        if (look.reverse) 'reverse': true,
      };

  /// [raw] read as a rule, held to what the app writes; null where it is
  /// none (no pattern, one too long, or one that draws nothing).
  static HighlightRule? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final pattern = raw['pattern'];
    if (pattern is! String || pattern.isEmpty || pattern.length > kTriggerMaxPatternChars) return null;
    final look = HighlightLook(
      foreground: keptColour(raw['fg']),
      background: keptColour(raw['bg']),
      bold: raw['bold'] == true,
      underline: raw['underline'] == true,
      reverse: raw['reverse'] == true,
    );
    if (look.isEmpty) return null;
    return HighlightRule(pattern: pattern, caseSensitive: raw['caseSensitive'] == true, look: look);
  }

  @override
  bool operator ==(Object other) =>
      other is HighlightRule && other.pattern == pattern && other.caseSensitive == caseSensitive && other.look == look;

  @override
  int get hashCode => Object.hash(pattern, caseSensitive, look);
}

/// The rules of a set as they are kept: `{"v":1,"rules":[...]}`.
String encodeHighlightRules(List<HighlightRule> rules) =>
    jsonEncode({'v': 1, 'rules': [for (final r in rules.take(kHighlightSetRulesMax)) r.toJson()]});

/// The rules kept as [raw]; what is not a rule is left out.
List<HighlightRule> decodeHighlightRules(String? raw) {
  if (raw == null || raw.isEmpty || raw.length > 1 << 20) return const [];
  try {
    final v = jsonDecode(raw);
    final list = v is Map ? v['rules'] : null;
    if (list is! List) return const [];
    final out = <HighlightRule>[];
    for (final e in list) {
      final r = HighlightRule.fromJson(e);
      if (r == null) continue;
      out.add(r);
      if (out.length >= kHighlightSetRulesMax) break;
    }
    return out;
  } catch (_) {
    return const [];
  }
}

/// A host's or a group's place in [HighlightSet.scopes]: `host:<id>` or
/// `group:<id>`.
String highlightHostScope(String connectionId) => 'host:$connectionId';
String highlightGroupScope(String groupId) => 'group:$groupId';

/// Whether [scope] is one a set may be put on.
bool isHighlightScope(String scope) {
  final colon = scope.indexOf(':');
  if (colon < 0) return false;
  final kind = scope.substring(0, colon);
  final target = scope.substring(colon + 1);
  return (kind == 'host' || kind == 'group') && target.isNotEmpty && target.length <= 128 && !target.contains(RegExp(r'\s'));
}

/// The hosts and groups a set is on, as kept: a JSON list, sorted.
String encodeHighlightScopes(Iterable<String> scopes) =>
    jsonEncode(({for (final s in scopes) if (isHighlightScope(s)) s}.toList()..sort()).take(kHighlightSetScopesMax).toList());

/// The scopes kept as [raw]; what is not one is left out.
Set<String> decodeHighlightScopes(String? raw) {
  if (raw == null || raw.isEmpty || raw.length > 1 << 20) return const {};
  try {
    final v = jsonDecode(raw);
    if (v is! List) return const {};
    return {
      for (final s in v.take(kHighlightSetScopesMax))
        if (s is String && isHighlightScope(s)) s,
    };
  } catch (_) {
    return const {};
  }
}

/// A named set of highlight rules, and where it is put.
@immutable
class HighlightSet {
  const HighlightSet({required this.id, required this.name, required this.rules, required this.scopes, this.updatedAt});

  final String id;
  final String name;
  final List<HighlightRule> rules;

  /// The hosts and groups it is on ([highlightHostScope], [highlightGroupScope]).
  final Set<String> scopes;

  /// When it was last changed: of two sets put on one host, the later wins.
  final DateTime? updatedAt;
}

/// A new set's id.
String newHighlightSetId([Random? random]) {
  final r = random ?? Random.secure();
  return List.generate(16, (_) => r.nextInt(36).toRadixString(36)).join();
}

/// The set a session of the host [connectionId] in the group [groupId] shows,
/// of [sets]: the one put on the host, else the one put on its group; null
/// where neither has one. Where two are put on the same host (two devices
/// each put one there before they synced), the one changed last wins, then
/// the first by id.
HighlightSet? highlightSetFor(Iterable<HighlightSet> sets, {String? connectionId, String? groupId}) {
  HighlightSet? pick(String scope) {
    HighlightSet? best;
    for (final s in sets) {
      if (!s.scopes.contains(scope)) continue;
      if (best == null) {
        best = s;
        continue;
      }
      final a = s.updatedAt?.millisecondsSinceEpoch ?? 0;
      final b = best.updatedAt?.millisecondsSinceEpoch ?? 0;
      if (a > b || (a == b && s.id.compareTo(best.id) < 0)) best = s;
    }
    return best;
  }

  if (connectionId != null && connectionId.isNotEmpty) {
    final host = pick(highlightHostScope(connectionId));
    if (host != null) return host;
  }
  if (groupId != null && groupId.isNotEmpty) return pick(highlightGroupScope(groupId));
  return null;
}

/// [set]'s rules compiled for the terminal: each that compiles and passes the
/// checks ([CompiledTrigger.tryCompile]), as a highlight only.
List<CompiledTrigger> compileHighlightSet(HighlightSet set) => [
      for (final (i, r) in set.rules.indexed)
        ?CompiledTrigger.tryCompile(
          id: 'set:${set.id}:$i',
          name: set.name,
          pattern: r.pattern,
          caseSensitive: r.caseSensitive,
          notify: false,
          highlight: true,
          highlightColor: r.look.background,
          playSound: false,
          connectionId: null,
          look: r.look,
        ),
    ];
