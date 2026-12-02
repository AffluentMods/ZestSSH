/// Pinned highlights (5.0, as SecureCRT's ad hoc highlighting): what was
/// looked for in a terminal's Find, kept marked in that session as new output
/// comes, after Find closes, until it is unpinned or the session's tab closes.
///
/// A pin is plain text (with Find's case and whole word options) or a regular
/// expression. Each pin of a session has a colour of its own from
/// [kPinnedHighlightPalette]. Pins live in memory only: no database, no sync,
/// nothing kept on the device.
///
/// A pin matches the way an alert rule's highlight does, with the same guards
/// ([triggerRegExp], [TriggerWorkBudget]): its pattern is read before it is
/// used and refused where its shape could hold up the app, it is matched
/// against at most [kTriggerMaxLineChars] of a line, and a pass over the lines
/// on screen gives each pin a share of time ([PinnedHighlightBinder]).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart';
import 'package:zestssh/providers/terminal_providers.dart' show activeSessionsProvider;
import 'package:zestssh/theme/app_colors.dart';

/// The colours a session's pins take, in the order they are given: six of
/// the label colours ([AppColors.labelPalette]), without the red that reads as
/// an error and the orange of Find's own marks. They are painted
/// see-through ([pinnedHighlightFill]) under the terminal's text, so the text
/// keeps its own colour on a dark terminal theme and on a light one.
final List<Color> kPinnedHighlightPalette = List.unmodifiable([
  AppColors.labelPalette[4], // blue
  AppColors.labelPalette[3], // green
  AppColors.labelPalette[5], // purple
  AppColors.labelPalette[6], // pink
  AppColors.labelPalette[7], // teal
  AppColors.labelPalette[1], // yellow
]);

/// The most pins one session has: one for each colour.
int get kMaxPinnedHighlights => kPinnedHighlightPalette.length;

/// How strongly a pin's colour is painted under the text.
const double kPinnedHighlightAlpha = 0.34;

/// The fill a pin of [color] paints under the text it marks.
Color pinnedHighlightFill(Color color) => color.withValues(alpha: kPinnedHighlightAlpha);

/// One pinned highlight of a session.
@immutable
class PinnedHighlight {
  const PinnedHighlight._({
    required this.id,
    required this.text,
    required this.regex,
    required this.caseSensitive,
    required this.wholeWord,
    required this.colorIndex,
    required this.matcher,
  });

  /// Unique among every pin made while the app runs.
  final int id;

  /// What was typed: the words looked for, or the regular expression.
  final String text;

  /// [text] is a regular expression.
  final bool regex;

  final bool caseSensitive;

  /// Only where [text] stands as a whole word.
  final bool wholeWord;

  /// Its colour in [kPinnedHighlightPalette].
  final int colorIndex;

  /// The pattern compiled as an alert rule's is, with that rule's limits
  /// (how much of a line it reads, [CompiledTrigger.triggerLine]).
  final CompiledTrigger matcher;

  Color get color => kPinnedHighlightPalette[colorIndex % kPinnedHighlightPalette.length];

  /// A pin as another window of the app was told of it (a terminal window
  /// of its own marks the pins of the sessions it shows), compiled anew
  /// with the guards every pin has ([pinnedHighlightProblem]); null where it
  /// is none this app would have made.
  static PinnedHighlight? told({
    required int id,
    required String text,
    required bool regex,
    required bool caseSensitive,
    required bool wholeWord,
    required int colorIndex,
  }) {
    if (colorIndex < 0 ||
        pinnedHighlightProblem(text, regex: regex, caseSensitive: caseSensitive, wholeWord: wholeWord) != null) {
      return null;
    }
    final matcher = CompiledTrigger.tryCompile(
      id: 'pin-$id',
      name: text,
      pattern: pinnedHighlightPattern(text, regex: regex, wholeWord: wholeWord),
      caseSensitive: caseSensitive,
      notify: false,
      highlight: true,
      highlightColor: kPinnedHighlightPalette[colorIndex % kPinnedHighlightPalette.length].toARGB32(),
      playSound: false,
      connectionId: null,
    );
    if (matcher == null) return null;
    return PinnedHighlight._(
      id: id,
      text: text,
      regex: regex,
      caseSensitive: caseSensitive,
      wholeWord: wholeWord,
      colorIndex: colorIndex,
      matcher: matcher,
    );
  }
}

/// Why a pin was not made.
enum PinRefusal {
  /// Nothing to look for.
  empty,

  /// No regular expression.
  invalid,

  /// A regular expression whose shape could hold up the app on a line of
  /// output ([triggerPatternRefused]): it is not used.
  tooSlow,

  /// The session has [kMaxPinnedHighlights] pins already.
  full,

  /// The session has this very pin already.
  duplicate,
}

/// The pattern a pin of [text] is matched by: [text] itself for a regular
/// expression, else [text] as plain characters; within word bounds for
/// [wholeWord].
String pinnedHighlightPattern(String text, {required bool regex, required bool wholeWord}) {
  final core = regex ? text : RegExp.escape(text);
  return wholeWord ? '\\b(?:$core)\\b' : core;
}

/// Why [text] cannot be pinned with these options, apart from the session's
/// pins (full, duplicate), or null where it can.
PinRefusal? pinnedHighlightProblem(String text,
    {required bool regex, required bool caseSensitive, required bool wholeWord}) {
  if (text.isEmpty) return PinRefusal.empty;
  final pattern = pinnedHighlightPattern(text, regex: regex, wholeWord: wholeWord);
  if (triggerPatternError(pattern) != null) return PinRefusal.invalid;
  if (triggerPatternRefused(pattern, caseSensitive: caseSensitive)) return PinRefusal.tooSlow;
  // Anything else the engine does not take (flags with nothing after them).
  if (triggerRegExp(pattern, caseSensitive: caseSensitive) == null) return PinRefusal.invalid;
  return null;
}

/// Every session's pins, by session id, newest last. A session that closes
/// takes its pins with it.
final pinnedHighlightsProvider =
    StateNotifierProvider<PinnedHighlightsNotifier, Map<String, List<PinnedHighlight>>>(
  (ref) => PinnedHighlightsNotifier(ref),
);

/// The pins of one session.
final sessionPinnedHighlightsProvider = Provider.family<List<PinnedHighlight>, String>(
  (ref, sessionId) => ref.watch(pinnedHighlightsProvider.select((m) => m[sessionId] ?? const [])),
);

class PinnedHighlightsNotifier extends StateNotifier<Map<String, List<PinnedHighlight>>> {
  PinnedHighlightsNotifier(Ref ref) : super(const {}) {
    // The tab closed: its pins go with it.
    ref.listen(activeSessionsProvider, (_, sessions) {
      final gone = [for (final id in state.keys) if (!sessions.containsKey(id)) id];
      if (gone.isEmpty) return;
      state = {...state}..removeWhere((id, _) => gone.contains(id));
    });
  }

  static int _nextId = 0;

  /// Pins [text] in the session [sessionId], in the first colour none of its
  /// pins has. Returns why not where it is not pinned.
  PinRefusal? pin(
    String sessionId,
    String text, {
    bool regex = false,
    bool caseSensitive = false,
    bool wholeWord = false,
  }) {
    final problem =
        pinnedHighlightProblem(text, regex: regex, caseSensitive: caseSensitive, wholeWord: wholeWord);
    if (problem != null) return problem;
    final pins = state[sessionId] ?? const <PinnedHighlight>[];
    if (pins.any((p) =>
        p.text == text && p.regex == regex && p.caseSensitive == caseSensitive && p.wholeWord == wholeWord)) {
      return PinRefusal.duplicate;
    }
    if (pins.length >= kMaxPinnedHighlights) return PinRefusal.full;
    final taken = {for (final p in pins) p.colorIndex};
    var colorIndex = 0;
    while (taken.contains(colorIndex)) {
      colorIndex++;
    }
    final id = ++_nextId;
    final pattern = pinnedHighlightPattern(text, regex: regex, wholeWord: wholeWord);
    final matcher = CompiledTrigger.tryCompile(
      id: 'pin-$id',
      name: text,
      pattern: pattern,
      caseSensitive: caseSensitive,
      notify: false,
      highlight: true,
      highlightColor: kPinnedHighlightPalette[colorIndex].toARGB32(),
      playSound: false,
      connectionId: null,
    );
    if (matcher == null) return PinRefusal.invalid;
    state = {
      ...state,
      sessionId: [
        ...pins,
        PinnedHighlight._(
          id: id,
          text: text,
          regex: regex,
          caseSensitive: caseSensitive,
          wholeWord: wholeWord,
          colorIndex: colorIndex,
          matcher: matcher,
        ),
      ],
    };
    return null;
  }

  /// Unpins the pin [pinId] of the session [sessionId].
  void unpin(String sessionId, int pinId) {
    final pins = state[sessionId];
    if (pins == null || !pins.any((p) => p.id == pinId)) return;
    final left = [for (final p in pins) if (p.id != pinId) p];
    state = {...state}..[sessionId] = left;
    if (left.isEmpty) state = {...state}..remove(sessionId);
  }

  /// Unpins every pin of the session [sessionId].
  void clear(String sessionId) {
    if (!state.containsKey(sessionId)) return;
    state = {...state}..remove(sessionId);
  }
}
