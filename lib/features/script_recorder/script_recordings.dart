import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'package:xterm/xterm.dart' show Terminal;
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/command_history/command_capture.dart' show joinLogicalLine;
import 'package:zestssh/features/script_recorder/script_draft.dart';
import 'package:zestssh/features/script_recorder/script_recorder.dart';
import 'package:zestssh/features/script_recorder/script_recording_ui.dart' show showScriptRecordingNotice;
import 'package:zestssh/features/scripting/saved_scripts.dart';
import 'package:zestssh/l10n/l10n_global.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/security_providers.dart' show isAppLockedProvider;
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/utils/error_kind.dart' show errorKind;
import 'package:zestssh/utils/logger.dart';

/// Record as script (5.0): the recordings going on, one per session at most, and what becomes of
/// them. A recording follows what the person types into the session ([ScriptRecorder]) and ends
/// when they stop it, when the session ends, after [kRecordingMaxTime] or [kRecordingMaxLines];
/// it then lands as a draft in Scripts (the drafts AI apps propose are kept the same way: on this
/// device, never synced, never run until saved) marked as recorded ([kRecordedDraftBy]).
///
/// While ZestSSH is locked a recording pauses: nothing can be typed then, a line still waiting for
/// its echo is settled at once (nothing of it kept), and a recording whose session ended
/// meanwhile is kept once ZestSSH is open again. A change of profile discards every recording
/// ([ScriptRecordings.discardAll], before the sessions end): nothing of one person's typing lands
/// in another's Scripts. Nothing of it is in a log.

/// The longest a recording goes on.
const kRecordingMaxTime = Duration(minutes: 30);

/// The most lines a recording takes.
const kRecordingMaxLines = 500;

/// Why a recording ended.
enum ScriptRecordingEndReason {
  /// Its person stopped it.
  stopped,

  /// Its session ended (closed, or its connection dropped).
  sessionEnded,

  /// [kRecordingMaxTime] went by.
  timeCap,

  /// [kRecordingMaxLines] lines were typed.
  lineCap,
}

/// A recording as the strip shows it.
@immutable
class ScriptRecordingView {
  const ScriptRecordingView({required this.hostName, required this.started, this.lines = 0, this.paused = false});

  final String hostName;
  final DateTime started;
  final int lines;

  /// ZestSSH is locked: nothing is followed.
  final bool paused;

  ScriptRecordingView copyWith({int? lines, bool? paused}) =>
      ScriptRecordingView(hostName: hostName, started: started, lines: lines ?? this.lines, paused: paused ?? this.paused);

  @override
  bool operator ==(Object other) =>
      other is ScriptRecordingView &&
      other.hostName == hostName &&
      other.started == started &&
      other.lines == lines &&
      other.paused == paused;

  @override
  int get hashCode => Object.hash(hostName, started, lines, paused);
}

/// What became of a recording.
@immutable
class ScriptRecordingEnd {
  const ScriptRecordingEnd({
    required this.sessionId,
    required this.reason,
    this.draftId,
    this.source,
    this.name = '',
    this.secrets = 0,
    this.draftsFull = false,
  });

  final String sessionId;
  final ScriptRecordingEndReason reason;

  /// The draft it was kept as; null where nothing was typed, or Scripts held [kScriptDraftsKept]
  /// drafts already ([draftsFull]).
  final String? draftId;

  /// The draft's text; null where nothing was typed.
  final String? source;
  final String name;

  /// How many saved passwords it names for the person to choose.
  final int secrets;
  final bool draftsFull;

  /// For logs: never the text.
  @override
  String toString() => 'ScriptRecordingEnd(${reason.name}, ${source == null ? 'empty' : 'kept: ${draftId != null}'})';
}

/// Why a recording cannot start in a session.
enum ScriptRecordingRefusal {
  /// Not a terminal of an SSH session to one of the person's own saved hosts (a team's host, a
  /// quick connection, Telnet, a local shell, a remote screen, files only): a script opens only
  /// those.
  notHere,

  /// The session is not connected.
  notConnected,

  /// ZestSSH is locked.
  locked,
}

/// Told of a recording that ended without its person stopping it (its session ended, a cap):
/// where it was kept, or why not. (A provider, so that a test can listen in the app's place.)
final scriptRecordingNoticeProvider = Provider<void Function(ScriptRecordingEnd end)>(
  (ref) => (end) => showScriptRecordingNotice(ref, end),
);

/// The recordings going on, by session id.
final scriptRecordingsProvider =
    StateNotifierProvider<ScriptRecordings, Map<String, ScriptRecordingView>>((ref) {
  final recordings = ScriptRecordings(ref);
  ref.listen<bool>(isAppLockedProvider, (_, locked) => recordings._lockChanged(locked));
  ref.listen<Map<String, SessionState>>(activeSessionsProvider, (_, sessions) => recordings._sessionsChanged(sessions));
  ref.onDispose(recordings._disposeAll);
  return recordings;
});

/// A session's screen as the recorder reads it.
class TerminalRecorderScreen implements RecorderScreen {
  TerminalRecorderScreen(this.terminal);

  final Terminal terminal;

  @override
  String get cursorLine {
    try {
      final buffer = terminal.buffer;
      return joinLogicalLine(buffer.absoluteCursorY, (y) => buffer.lines[y].toString(), (y) => buffer.lines[y].isWrapped);
    } catch (_) {
      return '';
    }
  }

  @override
  String get lastLineShown {
    try {
      final buffer = terminal.buffer;
      for (var y = buffer.absoluteCursorY; y >= 0 && y > buffer.absoluteCursorY - 50; y--) {
        final line = buffer.lines[y].toString();
        if (line.trim().isNotEmpty) return line;
      }
    } catch (_) {/* nothing shown */}
    return '';
  }

  @override
  bool get fullScreen => terminal.isUsingAltBuffer;
}

class _Recording {
  _Recording({required this.hostId, required this.hostName, required this.started, required this.recorder});

  final String hostId;
  final String hostName;
  final DateTime started;
  final ScriptRecorder recorder;

  /// The session ended while ZestSSH was locked: kept once it is open again.
  bool endedWhileLocked = false;
}

class ScriptRecordings extends StateNotifier<Map<String, ScriptRecordingView>> {
  ScriptRecordings(this._ref, {DateTime Function()? clock})
      : _clock = clock ?? DateTime.now,
        super(const {});

  final Ref _ref;
  final DateTime Function() _clock;
  final _recordings = <String, _Recording>{};
  Timer? _ticker;

  /// Whether [sessionId] is being recorded.
  bool recording(String sessionId) => _recordings.containsKey(sessionId);

  bool get _locked => _ref.read(isAppLockedProvider);

  /// Why [sessionId] cannot be recorded now, or null where it can.
  Future<ScriptRecordingRefusal?> refusal(String sessionId) async {
    if (_locked || !_ref.read(dbReadyProvider)) return ScriptRecordingRefusal.locked;
    final sessions = _ref.read(activeSessionsProvider.notifier);
    final s = sessions.state[sessionId];
    final connectionId = s?.connectionId;
    if (s == null || connectionId == null || s.session == null) return ScriptRecordingRefusal.notHere;
    if (s.status != SessionStatus.connected) return ScriptRecordingRefusal.notConnected;
    if (!s.speaksSsh ||
        sessions.isFilesOnly(sessionId) ||
        sessions.isScreen(sessionId) ||
        sessions.isXProgram(sessionId) ||
        sessions.isConsole(sessionId)) {
      return ScriptRecordingRefusal.notHere;
    }
    if (sessions.sessionDatabaseOf(connectionId)?.isOrchard ?? true) return ScriptRecordingRefusal.notHere;
    // One of the person's own saved SSH hosts: what a script's zest.session.open opens.
    final host = await _ref.read(treeDatabaseProvider).connectionsDao.getById(connectionId);
    if (host == null || host.protocol != 'ssh') return ScriptRecordingRefusal.notHere;
    return null;
  }

  /// Starts recording [sessionId] (once [refusal] said it may be). True where it started.
  Future<bool> start(String sessionId) async {
    if (_recordings.containsKey(sessionId)) return true;
    if (await refusal(sessionId) != null) return false;
    final s = _ref.read(activeSessionsProvider)[sessionId];
    if (s == null || s.connectionId == null || _recordings.containsKey(sessionId)) return false;
    final now = _clock();
    _recordings[sessionId] = _Recording(
      hostId: s.connectionId!,
      hostName: s.connectionLabel,
      started: now,
      recorder: ScriptRecorder(clock: _clock),
    );
    state = {...state, sessionId: ScriptRecordingView(hostName: s.connectionLabel, started: now)};
    _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    return true;
  }

  /// What the person typed into [sessionId] (as the terminal sends it): [screen] reads the
  /// terminal as it is.
  void typed(String sessionId, String data, RecorderScreen Function() screen) {
    final r = _recordings[sessionId];
    if (r == null || _locked) return;
    r.recorder.typed(data, screen());
    _noteLines(sessionId, r);
  }

  /// A saved password typed into [sessionId] for its person: its line keeps nothing.
  void typedSecret(String sessionId, RecorderScreen Function() screen) {
    final r = _recordings[sessionId];
    if (r == null) return;
    r.recorder.typedSecret(screen());
  }

  /// What [sessionId] printed (as it came).
  void output(String sessionId, String text) => _recordings[sessionId]?.recorder.output(text);

  void _noteLines(String sessionId, _Recording r) {
    final lines = r.recorder.lines;
    final view = state[sessionId];
    if (view != null && view.lines != lines) state = {...state, sessionId: view.copyWith(lines: lines)};
    if (lines >= kRecordingMaxLines) {
      // Not from inside the terminal's own handler of the keys.
      scheduleMicrotask(() => _endAndTell(sessionId, ScriptRecordingEndReason.lineCap));
    }
  }

  /// Stops recording [sessionId] and keeps it as a draft.
  Future<ScriptRecordingEnd?> stop(String sessionId) => _end(sessionId, ScriptRecordingEndReason.stopped);

  /// Stops recording [sessionId] and keeps nothing of it.
  void discard(String sessionId) {
    if (_recordings.remove(sessionId) == null) return;
    _removed(sessionId);
  }

  /// A change of profile: every recording goes, none kept.
  void discardAll() {
    _recordings.clear();
    _ticker?.cancel();
    _ticker = null;
    if (mounted) state = const {};
  }

  void _removed(String sessionId) {
    if (mounted) state = {...state}..remove(sessionId);
    if (_recordings.isEmpty) {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  Future<void> _endAndTell(String sessionId, ScriptRecordingEndReason reason) async {
    final end = await _end(sessionId, reason);
    if (end != null) _ref.read(scriptRecordingNoticeProvider)(end);
  }

  Future<ScriptRecordingEnd?> _end(String sessionId, ScriptRecordingEndReason reason) async {
    final r = _recordings.remove(sessionId);
    if (r == null) return null;
    _removed(sessionId);
    final terminal = _ref.read(activeSessionsProvider)[sessionId]?.session?.terminal;
    final ended = reason == ScriptRecordingEndReason.sessionEnded;
    final (:steps, :endPrompt) =
        r.recorder.finish(screen: terminal == null || ended ? null : TerminalRecorderScreen(terminal));
    if (!steps.any((s) => s is! RecordedNote)) return ScriptRecordingEnd(sessionId: sessionId, reason: reason);
    final l10n = gl10n;
    // In the draft's comment as code has dates: the same in every language.
    final when = scriptDraftTime(r.started);
    final draft = writeScriptDraft(
      steps: steps,
      hostId: r.hostId,
      hostName: r.hostName,
      when: when,
      words: ScriptDraftWords.of(l10n),
      endPrompt: endPrompt,
    );
    var name = l10n.recordDraftName(r.hostName).trim();
    if (name.length > kScriptNameMax) name = name.substring(0, kScriptNameMax);
    if (name.isEmpty) name = l10n.recordStart;
    String? id;
    var full = false;
    if (scriptSourceFits(draft.source) && _ref.read(dbReadyProvider)) {
      try {
        final candidate = const Uuid().v4();
        final kept = await _ref.read(treeDatabaseProvider).scriptsDao.insertDraftWithin(
              max: kScriptDraftsKept,
              ScriptDraftsCompanion.insert(
                id: candidate,
                name: name,
                source: draft.source,
                proposedBy: kRecordedDraftBy,
                createdAt: _clock(),
              ),
            );
        if (kept) {
          id = candidate;
        } else {
          full = true;
        }
      } catch (e) {
        // ZestSSH locked meanwhile, or the database would not take it: said by its kind alone.
        AppLogger.warning('Record as script: the draft was not kept (${errorKind(e)})');
      }
    }
    return ScriptRecordingEnd(
      sessionId: sessionId,
      reason: reason,
      draftId: id,
      source: draft.source,
      name: name,
      secrets: draft.secrets,
      draftsFull: full,
    );
  }

  void _tick() {
    if (_locked) return;
    final now = _clock();
    for (final e in _recordings.entries.toList()) {
      e.value.recorder.tick();
      if (now.difference(e.value.started) >= kRecordingMaxTime) {
        unawaited(_endAndTell(e.key, ScriptRecordingEndReason.timeCap));
      }
    }
  }

  void _lockChanged(bool locked) {
    if (locked) {
      for (final r in _recordings.values) {
        r.recorder.lock();
      }
    } else {
      // Recordings whose sessions ended meanwhile are kept now.
      for (final e in _recordings.entries.toList()) {
        if (e.value.endedWhileLocked) unawaited(_endAndTell(e.key, ScriptRecordingEndReason.sessionEnded));
      }
    }
    if (mounted && state.isNotEmpty) {
      state = {for (final e in state.entries) e.key: e.value.copyWith(paused: locked)};
    }
  }

  void _sessionsChanged(Map<String, SessionState> sessions) {
    if (_recordings.isEmpty) return;
    for (final e in _recordings.entries.toList()) {
      final s = sessions[e.key];
      if (s != null && s.status == SessionStatus.connected) continue;
      if (_locked) {
        e.value.endedWhileLocked = true;
      } else {
        unawaited(_endAndTell(e.key, ScriptRecordingEndReason.sessionEnded));
      }
    }
  }

  void _disposeAll() {
    _ticker?.cancel();
    _ticker = null;
    _recordings.clear();
  }

  /// For tests: the recorder of [sessionId].
  @visibleForTesting
  ScriptRecorder? recorderOf(String sessionId) => _recordings[sessionId]?.recorder;
}
