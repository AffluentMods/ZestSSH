import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zestssh/features/button_bar/zest_action.dart';
import 'package:zestssh/features/shortcuts/shortcut_action.dart';
import 'package:zestssh/features/shortcuts/shortcut_key.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/shortcut_overrides_provider.dart';

// Keys that send (5.0): a key combination that types a text or runs a
// snippet in the terminal the keyboard is in, with the action model a button
// of a button bar has ([ZestAction]). Kept with the person's settings
// (`key_mappings`, a profile's, as the shortcuts' keys are), never synced:
// a text it types can hold anything.

/// The most keys that send a person keeps.
const int kKeyMappingsMax = 50;

/// One key that sends.
@immutable
class KeyMapping {
  const KeyMapping(this.key, this.action);

  final ShortcutKey key;

  /// A text to type, or a snippet to run.
  final ZestAction action;

  Map<String, Object> toJson() => {'key': key.toJson(), 'action': action.toJson()};

  /// [raw] read as a key that sends, held to what the app writes: a key
  /// with nothing held but Shift (it would take a letter from the terminal),
  /// or an action that is not a text or a snippet, is none.
  static KeyMapping? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final keyRaw = raw['key'];
    final key = keyRaw is Map<String, dynamic> ? ShortcutKey.fromJson(keyRaw) : null;
    final action = ZestAction.fromJson(raw['action']);
    if (key == null || key.keyId == 0 || action == null || !action.usable) return null;
    if (!kKeyMappingKinds.contains(action.kind)) return null;
    if (!keyCanSend(key)) return null;
    return KeyMapping(key, action);
  }

  @override
  bool operator ==(Object other) => other is KeyMapping && other.key == key && other.action == action;

  @override
  int get hashCode => Object.hash(key, action);
}

/// What a key that sends may do.
const Set<ZestActionKind> kKeyMappingKinds = {ZestActionKind.text, ZestActionKind.snippet};

/// The function keys, F1 to F24: a key that sends may be one of them alone.
const List<LogicalKeyboardKey> _functionKeys = [
  LogicalKeyboardKey.f1, LogicalKeyboardKey.f2, LogicalKeyboardKey.f3, LogicalKeyboardKey.f4,
    LogicalKeyboardKey.f5, LogicalKeyboardKey.f6, LogicalKeyboardKey.f7, LogicalKeyboardKey.f8,
    LogicalKeyboardKey.f9, LogicalKeyboardKey.f10, LogicalKeyboardKey.f11, LogicalKeyboardKey.f12,
    LogicalKeyboardKey.f13, LogicalKeyboardKey.f14, LogicalKeyboardKey.f15, LogicalKeyboardKey.f16,
    LogicalKeyboardKey.f17, LogicalKeyboardKey.f18, LogicalKeyboardKey.f19, LogicalKeyboardKey.f20,
    LogicalKeyboardKey.f21, LogicalKeyboardKey.f22, LogicalKeyboardKey.f23, LogicalKeyboardKey.f24,
];

bool _isOneOf(List<LogicalKeyboardKey> keys, int keyId) => keys.any((k) => k.keyId == keyId);

/// Whether [key] may be a key that sends: one with Ctrl, Alt or Cmd held, or
/// a function key. A key with nothing held but Shift is a letter, a digit or
/// a key a terminal program needs (Enter, Tab, Escape, an arrow).
bool keyCanSend(ShortcutKey key) => key.ctrl || key.alt || key.meta || _isOneOf(_functionKeys, key.keyId);

/// The keys that send, as they are kept: a JSON list.
String encodeKeyMappings(List<KeyMapping> mappings) =>
    jsonEncode([for (final m in mappings.take(kKeyMappingsMax)) m.toJson()]);

/// The keys kept as [raw]; what is not one is left out, and a key named twice
/// is kept once (the first).
List<KeyMapping> decodeKeyMappings(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  try {
    final list = jsonDecode(raw);
    if (list is! List) return const [];
    final keys = <ShortcutKey>{};
    return [
      for (final e in list)
        if (KeyMapping.fromJson(e) case final m? when keys.add(m.key)) m,
    ].take(kKeyMappingsMax).toList();
  } catch (_) {
    return const [];
  }
}

/// Why a key cannot send, where it cannot.
sealed class KeyMappingRefusal {
  const KeyMappingRefusal();
}

/// It has nothing held but Shift, and is no function key ([keyCanSend]).
class KeyNeedsModifier extends KeyMappingRefusal {
  const KeyNeedsModifier();
}

/// One of the app's shortcuts has it ([action]). [fixed]: one of a phone's
/// or a tablet's, which has no Settings to change it in.
class KeyUsedByShortcut extends KeyMappingRefusal {
  const KeyUsedByShortcut(this.action, {this.fixed = false});
  final ShortcutAction action;
  final bool fixed;
}

/// Another key that sends has it.
class KeyUsedByMapping extends KeyMappingRefusal {
  const KeyUsedByMapping();
}

/// The app keeps it for itself: the palette's second key (Ctrl+Shift+P),
/// Ctrl and a digit (a tab), Alt and an arrow (a pane).
class KeyReserved extends KeyMappingRefusal {
  const KeyReserved();
}

const List<LogicalKeyboardKey> _digits = [
    LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2, LogicalKeyboardKey.digit3, LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5, LogicalKeyboardKey.digit6, LogicalKeyboardKey.digit7, LogicalKeyboardKey.digit8,
    LogicalKeyboardKey.digit9,
];

const List<LogicalKeyboardKey> _arrows = [
    LogicalKeyboardKey.arrowLeft, LogicalKeyboardKey.arrowRight, LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
];

/// Whether the app keeps [key] for itself whatever Settings binds.
bool keyReservedByApp(ShortcutKey key) {
  if (key.keyId == LogicalKeyboardKey.keyP.keyId && key.shift && (key.ctrl || key.meta) && !key.alt) return true;
  if (_isOneOf(_digits, key.keyId) && key.ctrl && !key.shift && !key.alt) return true;
  if (_isOneOf(_arrows, key.keyId) && key.alt && !key.ctrl && !key.shift) return true;
  return false;
}

/// Why [key] cannot be a key that sends, given the app's [bindings] and the
/// person's [mappings] ([replacing]: the one being changed, which may keep
/// its key); null where it can.
///
/// [fixedKeys]: on a phone's and a tablet's own screens, the keys the app has
/// there for a keyboard plugged in or paired, each with its action
/// (tabletShortcutKeys). They stand in for [bindings], which are a
/// computer's shell's: on an iPad Find is Cmd+F, and Ctrl+F is free.
KeyMappingRefusal? keyMappingRefusal(
  ShortcutKey key, {
  required ShortcutBindings bindings,
  required List<KeyMapping> mappings,
  ShortcutKey? replacing,
  Map<ShortcutKey, ShortcutAction>? fixedKeys,
}) {
  if (!keyCanSend(key)) return const KeyNeedsModifier();
  if (keyReservedByApp(key)) return const KeyReserved();
  if (fixedKeys != null) {
    final action = fixedKeys[key];
    if (action != null) return KeyUsedByShortcut(action, fixed: true);
  } else {
    for (final a in ShortcutAction.values) {
      if (bindings.bindingFor(a) == key) return KeyUsedByShortcut(a);
    }
  }
  if (key != replacing && mappings.any((m) => m.key == key)) return const KeyUsedByMapping();
  return null;
}

/// The person's keys that send.
final keyMappingsProvider = StateNotifierProvider<KeyMappingsNotifier, List<KeyMapping>>(
  (ref) => KeyMappingsNotifier(ref.read(sharedPreferencesProvider)),
);

class KeyMappingsNotifier extends StateNotifier<List<KeyMapping>> {
  KeyMappingsNotifier(this._prefs) : super(decodeKeyMappings(_prefs.getString(kKey)));

  final SharedPreferences _prefs;

  static const kKey = 'key_mappings';

  Future<void> _write(List<KeyMapping> next) async {
    state = List.unmodifiable(next);
    if (next.isEmpty) {
      await _prefs.remove(kKey);
    } else {
      await _prefs.setString(kKey, encodeKeyMappings(next));
    }
  }

  /// Adds [mapping], or writes it over the one with the key [replacing].
  /// The caller asked [keyMappingRefusal] first.
  Future<void> put(KeyMapping mapping, {ShortcutKey? replacing}) {
    final next = [
      for (final m in state)
        if (m.key != (replacing ?? mapping.key) && m.key != mapping.key) m,
    ];
    final at = state.indexWhere((m) => m.key == (replacing ?? mapping.key));
    if (at >= 0 && at <= next.length) {
      next.insert(at, mapping);
    } else {
      if (next.length >= kKeyMappingsMax) return Future.value();
      next.add(mapping);
    }
    return _write(next);
  }

  Future<void> remove(ShortcutKey key) => _write([for (final m in state) if (m.key != key) m]);

  /// The key that sends matched by [event], where one is.
  KeyMapping? matching(KeyEvent event) => keyThatSends(event, state, locked: false, inTerminal: true);
}

/// The key that sends of [mappings] that [event] fires, where one does: only
/// a key pressed down (not held, not let go), only while ZestSSH is not
/// [locked], and only where the keyboard is in a session's own terminal
/// ([inTerminal]: never a field, a dialog, the command window or a window
/// that is no terminal).
KeyMapping? keyThatSends(KeyEvent event, List<KeyMapping> mappings,
    {required bool locked, required bool inTerminal}) {
  if (locked || !inTerminal || event is! KeyDownEvent) return null;
  for (final m in mappings) {
    if (m.key.matches(event)) return m;
  }
  return null;
}
