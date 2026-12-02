import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/features/highlights/pinned_highlights.dart';
import 'package:zestssh/features/triggers/trigger_engine.dart';

/// Paints a session's pinned highlights ([pinnedHighlightsProvider]) on its
/// terminal, live, as output comes and as the view scrolls.
///
/// Wrap the [TerminalView] with this, as [TriggerHighlightBinder] is. Only
/// the lines on screen are matched ([TerminalViewState.visibleLineRange]),
/// never the scrollback, and a line is matched again only once its text
/// changed (its [BufferLine.textStamp]) or the pins did: new output is matched
/// as it shows, and a line scrolled back into view is matched once. A pass
/// over the lines runs at most once every [_passGap], and gives each pin a
/// share of time and all of them together a share
/// ([TriggerWorkBudget]); what is left over is matched in the next pass. A
/// complete no-op for a session without pins.
class PinnedHighlightBinder extends ConsumerStatefulWidget {
  const PinnedHighlightBinder({
    super.key,
    required this.sessionId,
    required this.terminal,
    required this.controller,
    required this.child,
    this.viewKey,
    this.pins,
  });

  /// The pins to paint, where they are not this window's own to read (a
  /// terminal window of its own is handed them); null for the session's
  /// ([sessionPinnedHighlightsProvider]).
  final List<PinnedHighlight>? pins;

  final String sessionId;
  final Terminal terminal;
  final TerminalController controller;

  /// The terminal's view, for the lines it shows; without one (or before it
  /// is laid out) the screen's lines, at the end of the buffer.
  final GlobalKey<TerminalViewState>? viewKey;

  final Widget child;

  /// The time a pass may spend: for tests, a budget on a clock of their own.
  @visibleForTesting
  static TriggerWorkBudget Function() budgetForPass = defaultBudget;

  /// Each pin 6 ms of a pass, every pin together 10: well inside a frame.
  static TriggerWorkBudget defaultBudget() => TriggerWorkBudget(
        perRule: const Duration(milliseconds: 6),
        total: const Duration(milliseconds: 10),
      );

  /// Lines matched by every pin since the app started (tests count the work
  /// of a pass).
  @visibleForTesting
  static int linesMatched = 0;

  @override
  ConsumerState<PinnedHighlightBinder> createState() => _PinnedHighlightBinderState();
}

/// The least time between two passes.
const Duration _passGap = Duration(milliseconds: 32);

/// The most marks one line has, and all the lines on screen together.
const int _maxMarksPerLine = 64;
const int _maxMarks = 1500;

/// What a pass found on one line, for as long as neither its text nor the
/// pins change.
class _LineMarks {
  _LineMarks(this.stamp, this.pins, this.marks);

  final int stamp;
  final List<PinnedHighlight> pins;
  final List<_Mark> marks;
}

class _Mark {
  const _Mark(this.start, this.end, this.color);

  /// Cells, the end not included.
  final int start;
  final int end;
  final Color color;
}

class _PinnedHighlightBinderState extends ConsumerState<PinnedHighlightBinder> {
  final List<TerminalHighlight> _highlights = [];
  final Expando<_LineMarks> _found = Expando('pinned highlight marks');
  Timer? _pass;

  /// What the last pass looked at; the next one with the same is skipped.
  List<PinnedHighlight>? _lastPins;
  Object? _lastLines;
  int _lastLength = -1, _lastFirst = -1, _lastLast = -1, _lastClock = -1;

  /// The last pass ran out of time before every line on screen was matched.
  bool _unfinished = false;

  List<PinnedHighlight> get _pins => widget.pins ?? ref.read(sessionPinnedHighlightsProvider(widget.sessionId));

  @override
  void initState() {
    super.initState();
    widget.terminal.addListener(_schedule);
  }

  @override
  void didUpdateWidget(covariant PinnedHighlightBinder old) {
    super.didUpdateWidget(old);
    if (!identical(old.terminal, widget.terminal)) {
      old.terminal.removeListener(_schedule);
      widget.terminal.addListener(_schedule);
    }
    if (!identical(old.terminal, widget.terminal) ||
        !identical(old.controller, widget.controller) ||
        old.sessionId != widget.sessionId) {
      _clear();
      _lastPins = null;
      _schedule(soon: true);
    } else if (!identical(old.pins, widget.pins)) {
      // Other pins were handed in.
      _schedule(soon: true);
    }
  }

  @override
  void dispose() {
    _pass?.cancel();
    widget.terminal.removeListener(_schedule);
    _clear();
    super.dispose();
  }

  /// A pass, after [_passGap] (at once for [soon]); none while one waits.
  void _schedule({bool soon = false}) {
    if (_highlights.isEmpty && _pins.isEmpty) return;
    if (_pass?.isActive ?? false) {
      if (!soon) return;
      _pass!.cancel();
    }
    _pass = Timer(soon ? Duration.zero : _passGap, _run);
  }

  void _clear() {
    for (final h in _highlights) {
      h.dispose();
    }
    _highlights.clear();
  }

  void _run() {
    _pass = null;
    if (!mounted) return;
    final pins = _pins;
    if (pins.isEmpty) {
      _clear();
      _lastPins = null;
      return;
    }
    final lines = widget.terminal.buffer.lines;
    final count = lines.length;
    if (count == 0) {
      _clear();
      return;
    }
    final shown = widget.viewKey?.currentState?.visibleLineRange ??
        (first: math.max(0, count - widget.terminal.viewHeight), last: count - 1);
    final first = shown.first.clamp(0, count - 1);
    final last = shown.last.clamp(0, count - 1);
    if (!_unfinished &&
        identical(pins, _lastPins) &&
        identical(lines, _lastLines) &&
        count == _lastLength &&
        first == _lastFirst &&
        last == _lastLast &&
        BufferLine.textClock == _lastClock) {
      return;
    }
    _lastPins = pins;
    _lastLines = lines;
    _lastLength = count;
    _lastFirst = first;
    _lastLast = last;
    _lastClock = BufferLine.textClock;

    final budget = PinnedHighlightBinder.budgetForPass();
    var unfinished = false;
    final rows = <int, List<_Mark>>{};
    // The newest lines first: the end of the output is what comes in.
    for (var row = last; row >= first; row--) {
      final BufferLine line;
      try {
        line = lines[row];
      } catch (_) {
        continue;
      }
      final known = _found[line];
      if (known != null && known.stamp == line.textStamp && identical(known.pins, pins)) {
        if (known.marks.isNotEmpty) rows[row] = known.marks;
        continue;
      }
      if (budget.spent) {
        unfinished = true;
        continue;
      }
      final found = _match(line, pins, budget);
      if (found == null) {
        unfinished = true;
        continue;
      }
      _found[line] = found;
      if (found.marks.isNotEmpty) rows[row] = found.marks;
    }

    _clear();
    var made = 0;
    outer:
    for (final e in rows.entries) {
      for (final m in e.value) {
        try {
          _highlights.add(widget.controller.highlight(
            p1: widget.terminal.buffer.createAnchor(m.start, e.key),
            p2: widget.terminal.buffer.createAnchor(m.end, e.key),
            color: pinnedHighlightFill(m.color),
          ));
        } catch (_) {
          // A line the buffer no longer has.
        }
        if (++made >= _maxMarks) break outer;
      }
    }

    _unfinished = unfinished;
    // What this pass had no time for, the next one does.
    if (unfinished) _schedule();
  }

  /// [line] matched against every pin; null where a pin had no time left for
  /// it in this pass (it is matched in the next).
  _LineMarks? _match(BufferLine line, List<PinnedHighlight> pins, TriggerWorkBudget budget) {
    final (text, cells) = _textOf(line);
    final marks = <_Mark>[];
    if (text.isNotEmpty) {
      for (final pin in pins) {
        final rule = pin.matcher;
        // A pin whose pattern took too long is not matched again: it has
        // nothing to wait for in a later pass.
        if (TriggerSlowPatterns.isOff(rule)) continue;
        if (!budget.allows(rule)) return null;
        final found = budget.run(rule, () => rule.regex.allMatches(rule.triggerLine(text)).take(_maxMarksPerLine).toList());
        for (final m in found) {
          if (m.end <= m.start) continue;
          final start = cells[m.start];
          final lastCell = cells[m.end - 1];
          marks.add(_Mark(start, lastCell + math.max(1, line.getWidth(lastCell)), pin.color));
        }
      }
    }
    PinnedHighlightBinder.linesMatched++;
    return _LineMarks(line.textStamp, pins, marks);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.pins == null) {
      ref.listen(sessionPinnedHighlightsProvider(widget.sessionId), (_, _) => _schedule(soon: true));
    }
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (_) {
        _schedule();
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (_) {
          _schedule();
          return false;
        },
        child: widget.child,
      ),
    );
  }
}

/// [line]'s text as [BufferLine.getText] reads it, and the cell each UTF-16
/// unit of it is in: a wide character takes two cells and one character, so
/// the place of a match in the text is not its place on the row.
(String, List<int>) _textOf(BufferLine line) {
  var written = line.length;
  while (written > 0 && line.getCodePoint(written - 1) == 0) {
    written--;
  }
  final text = StringBuffer();
  final cells = <int>[];
  for (var i = 0; i < written; i++) {
    final codePoint = line.getCodePoint(i);
    if (codePoint == 0) {
      // The right half of a wide character is not a cell of its own.
      if (i > 0 && line.getWidth(i - 1) == 2) continue;
      text.writeCharCode(0x20);
      cells.add(i);
      continue;
    }
    text.writeCharCode(codePoint);
    cells.add(i);
    if (codePoint > 0xFFFF) cells.add(i);
  }
  return (text.toString(), cells);
}
