import 'package:flutter/foundation.dart';

/// The terminal screens a phone or a tablet showing the tabs has standing
/// now (each a route over the one before), the last the one on top: the
/// session in front for the Setup part of support's diagnostics. A session's
/// id only, in memory; a computer's shell knows its own front.
class TerminalsShown {
  TerminalsShown._();

  static final List<String> _ids = [];

  /// A terminal screen of [sessionId] stands now.
  static void add(String sessionId) => _ids.add(sessionId);

  /// That screen went.
  static void remove(String sessionId) {
    final i = _ids.lastIndexOf(sessionId);
    if (i >= 0) _ids.removeAt(i);
  }

  /// The session of the terminal screen on top, or null where none stands.
  static String? get front => _ids.isEmpty ? null : _ids.last;

  @visibleForTesting
  static void clear() => _ids.clear();
}
