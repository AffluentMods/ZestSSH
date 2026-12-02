import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:zestssh/features/orchards/sessionlogs/session_log_redactor.dart'
    show SecretStreamFilter, kMinSecretLength;
import 'package:zestssh/features/session_logs/host_log_setting.dart';
import 'package:zestssh/features/terminal/terminal_text_filter.dart';
import 'package:zestssh/services/profiles/active_profile.dart';
import 'package:zestssh/utils/file_manager.dart' show restrictFileToOwner;

/// How a session's log is written, beyond its folder: the name of its files,
/// plain or raw, a new file each day, and a text on connect and disconnect
/// (5.0: a host's or a group's own setting, [HostLogSetting]). The defaults
/// are the app-wide log as it has always been.
class SessionLogOptions {
  const SessionLogOptions({
    this.template,
    this.values = const LogNameValues(),
    this.raw = false,
    this.daily = false,
    this.onConnect = '',
    this.onDisconnect = '',
  });

  /// The file name template; null for the app-wide log's name
  /// (`<label>_<date>_<time>.log`).
  final String? template;

  /// What the template's and the texts' placeholders are filled with.
  final LogNameValues values;

  /// The bytes as they came, escape codes and all, where a plain log keeps
  /// the text as the screen showed it.
  final bool raw;

  /// A new file once the date has changed, at the next output.
  final bool daily;

  /// Written after the header as the session connects (and connects
  /// again), and before the footer as it ends.
  final String onConnect;
  final String onDisconnect;
}

/// What the session header and a phone's strip show of a session's own log.
enum SessionLogStatus { writing, paused }

/// Continuous session logging: everything a session shows, written to a
/// file AS IT HAPPENS (a crash or a dropped link loses at most a second of
/// output). One file per session, opened when the session connects and
/// closed when it ends; a reconnect appends to the same file. A daily log
/// goes on in a new file once the date has changed.
///
/// This is the always-on counterpart of the transcript recorder
/// ([SessionTranscriptService], started by hand, kept in memory, saved
/// encrypted): a session log is unencrypted on purpose, because its job is
/// to be opened in any editor later, which is also why the setting is off
/// by default and its description says a session's secrets end up in the
/// file too.
///
/// It is fed what the host sent, never what was typed: a password typed at a
/// prompt that does not echo it is not in the log. (What a host echoes back
/// is output, and is.) What the app itself knows to be secret is left out
/// all the same ([addSecret]): a saved password the app typed for its
/// person, the password or passphrase the session signed in with, a sudo
/// password typed for the files, a masked snippet value. A host prints one
/// back where it was typed at a prompt that shows what is typed, and the
/// file then holds `[redacted]` in its place.
///
/// In a plain log escape sequences are stripped by [TerminalTextFilter], so
/// the file reads like the screen did; a raw log keeps the bytes. tmux panes
/// log through the same writer, with a marker line whenever output switches
/// to another pane. A log can be paused and resumed: while paused it takes
/// no output, and says when it stopped and started again.
class SessionLogService {
  SessionLogService._();

  static final Map<String, _SessionLog> _logs = {};

  /// Paths of logs opened this process, kept after close so a reconnect
  /// continues the session's file instead of starting a new one.
  static final Map<String, String> _pathBySession = {};

  /// The day (yyyymmdd) each of those files was last written on: a daily log
  /// whose session connects again on another day starts a new file.
  static final Map<String, int> _dayBySession = {};

  /// Sessions whose log is paused: kept through a reconnect, until resumed
  /// or the session is gone ([forget]).
  static final Set<String> _paused = {};

  /// Each session's own log as the header shows it: writing or paused. A
  /// session that logs nothing is not in it.
  static final ValueNotifier<Map<String, SessionLogStatus>> status = ValueNotifier(const {});

  /// Called when a session's log stops because a write failed (disk full,
  /// folder removed). The message is for the connection log.
  static void Function(String sessionId, String message)? onError;

  /// The time a log reads: stamps, file names and the date a daily log
  /// changes files on.
  @visibleForTesting
  static DateTime Function() clock = DateTime.now;

  /// Sub-folder of the app documents directory used when no folder is set.
  static const String defaultSubdir = 'ZestSSH/session-logs';

  static bool isLogging(String sessionId) => _logs.containsKey(sessionId);

  /// The values no log file keeps ([addSecret]), the longest first: as
  /// text, and each as its UTF-8 bytes with one character a byte, for a raw
  /// log, which is looked through as bytes.
  static final Set<String> _secrets = {};
  static List<String> _secretsAsText = const [];
  static List<String> _secretsAsBytes = const [];

  /// Leaves [value] out of every log open now or still opening, wherever a
  /// session shows it: something the app itself knows to be secret (see the
  /// class). Kept only while a log is open or opening, and forgotten when the
  /// last one ends: with none there is nothing to keep it from. Values
  /// shorter than [kMinSecretLength] are not looked for (they would hide
  /// ordinary text).
  static void addSecret(String value) {
    if (value.length < kMinSecretLength || _idle || !_secrets.add(value)) return;
    List<String> longestFirst(Iterable<String> all) => all.toList()..sort((a, b) => b.length.compareTo(a.length));
    _secretsAsText = longestFirst(_secrets);
    _secretsAsBytes = longestFirst(_secrets.map((s) => latin1.decode(utf8.encode(s))));
  }

  /// No log is open, and none is opening ([_opens]).
  static bool get _idle => _logs.isEmpty && _opens.isEmpty;

  /// With no log open or opening, no secret is kept.
  static void _forgetSecretsIfIdle() {
    if (!_idle) return;
    _secrets.clear();
    _secretsAsText = const [];
    _secretsAsBytes = const [];
  }

  /// How many secret values are kept now (tests).
  @visibleForTesting
  static int get secretsKept => _secrets.length;

  static bool isPaused(String sessionId) => _paused.contains(sessionId);

  /// The file a session is (or was) logging to, or null.
  static String? pathOf(String sessionId) => _pathBySession[sessionId];

  /// The default log folder, created if absent.
  static Future<Directory> defaultDirectory() async {
    final docs = await getApplicationDocumentsDirectory();
    // A folder of each profile's own on a computer: plain text by design, so
    // anyone with this OS login can read it, as ever.
    final dir = ProfilePaths.forCurrent(Directory('${docs.path}/$defaultSubdir'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  /// Resolve the folder to write into: [configured] when set and usable,
  /// else the default. Never throws.
  static Future<Directory> resolveDirectory(String configured) async {
    if (configured.trim().isNotEmpty) {
      try {
        final dir = Directory(configured.trim());
        if (!dir.existsSync()) dir.createSync(recursive: true);
        return dir;
      } catch (_) {
        // Fall through to the default.
      }
    }
    return defaultDirectory();
  }

  static int _dayOf(DateTime t) => t.year * 10000 + t.month * 100 + t.day;

  static void _setStatus(String sessionId) {
    final next = {...status.value};
    if (_logs.containsKey(sessionId)) {
      next[sessionId] = _paused.contains(sessionId) ? SessionLogStatus.paused : SessionLogStatus.writing;
    } else {
      next.remove(sessionId);
    }
    if (!mapEquals(next, status.value)) status.value = next;
  }

  /// Logs being opened ([start]), by session: one a session ending meanwhile
  /// cancels ([end]).
  static final Map<String, _Opening> _opening = {};

  /// Every open still in progress, cancelled ones too: the file each chose
  /// stays held until it is open (and, where cancelled, closed again).
  static final Set<_Opening> _opens = {};

  /// Logs ended whose footer is still being written: their files stay held
  /// until they are closed.
  static final Set<_SessionLog> _closingLogs = {};

  /// The files some log writes, is about to write, or is still finishing:
  /// no other session's log is given one of them, at its start, on a
  /// reconnect or on a new day. Each as [fileKey] gives it.
  static Set<String> _heldPaths({_Opening? except}) => {
        for (final l in _logs.values) ...l.heldPaths.map(fileKey),
        for (final l in _closingLogs) ...l.heldPaths.map(fileKey),
        for (final o in _opens)
          if (!identical(o, except) && o.path != null) fileKey(o.path!),
      };

  /// Whether two paths that differ only in case name one file, as on
  /// Windows and macOS (their file systems ignore case by default).
  @visibleForTesting
  static bool debugCaseInsensitivePaths = Platform.isWindows || Platform.isMacOS;

  /// [path] as the file system tells files apart: two logs whose names
  /// differ only in case (two hosts labelled `Web` and `web`) are one file
  /// where case is ignored, and wrote into it together.
  @visibleForTesting
  static String fileKey(String path) {
    final normal = p.normalize(path);
    return debugCaseInsensitivePaths ? normal.toLowerCase() : normal;
  }

  /// A path for [name] in [dir] that no other log holds ([_heldPaths]):
  /// `name (2).log` and on where one does (two sessions to the same host in
  /// the same second, or a template with no time in it). A file nobody
  /// writes is appended to.
  static String? _freePath(String dir, String name) {
    final open = _heldPaths();
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    for (var n = 1; n < 1000; n++) {
      final candidate = LogFileName.within(dir, n == 1 ? name : '$stem ($n)$ext');
      if (candidate == null) return null;
      if (!open.contains(fileKey(candidate))) return candidate;
    }
    return null;
  }

  /// Start logging [sessionId]. [label] names the file where [options] has
  /// no template, [target] is the `user@host:port` line in the header.
  /// Returns the path, or null when the file could not be opened (already
  /// reported through [onError]). A session that ends while its file opens
  /// ([end]) is not logging: the file is closed again as soon as it opens.
  static Future<String?> start(
    String sessionId, {
    required String label,
    required String target,
    required String directory,
    required bool timestamps,
    bool? ownerOnly,
    SessionLogOptions options = const SessionLogOptions(),
  }) {
    if (_logs.containsKey(sessionId)) return Future.value(_pathBySession[sessionId]);
    // A start already on its way for the session: the same file.
    final pending = _opening[sessionId];
    if (pending != null) return pending.result.future;
    // Held from here, before anything is awaited: a session ending meanwhile
    // finds it, and so does a second start.
    final opening = _Opening();
    _opening[sessionId] = opening;
    _opens.add(opening);
    unawaited(_startOpening(sessionId, opening,
            label: label,
            target: target,
            directory: directory,
            timestamps: timestamps,
            ownerOnly: ownerOnly,
            options: options)
        .then(opening.result.complete));
    return opening.result.future;
  }

  static Future<String?> _startOpening(
    String sessionId,
    _Opening opening, {
    required String label,
    required String target,
    required String directory,
    required bool timestamps,
    required bool? ownerOnly,
    required SessionLogOptions options,
  }) async {
    IOSink? sink;
    try {
      final now = clock();
      var resumePath = _pathBySession[sessionId];
      // A daily log does not go on in yesterday's file.
      if (resumePath != null && options.daily && _dayBySession[sessionId] != _dayOf(now)) resumePath = null;
      // Nor in a file another session's log has taken since.
      if (resumePath != null && _heldPaths(except: opening).contains(fileKey(resumePath))) resumePath = null;
      final String path;
      if (resumePath != null && File(resumePath).existsSync()) {
        path = resumePath;
        opening.path = path;
      } else {
        resumePath = null;
        final dir = await resolveDirectory(directory);
        final name = options.template == null
            ? fileNameFor(label, now)
            : LogFileName.expand(options.template!, options.values, now);
        // Chosen and held in one step: a log starting alongside is given
        // another name.
        final free = _freePath(dir.path, name);
        if (free == null) throw FileSystemException('no name for the log in the folder', dir.path);
        path = free;
        opening.path = path;
      }
      final opened = sink = await _open(path, ownerOnly);
      if (opening.cancelled) {
        // The session ended while its file opened: closed at once, with
        // nothing written, and the session is not logging.
        sink = null;
        await _closeQuietly(opened);
        return path;
      }
      final log = _SessionLog(sessionId, path, opened,
          timestamps: timestamps && !options.raw, options: options, target: target, day: _dayOf(now), ownerOnly: ownerOnly);
      _logs[sessionId] = log;
      // The log closes its file from here on.
      sink = null;
      _pathBySession[sessionId] = path;
      _dayBySession[sessionId] = _dayOf(now);
      if (resumePath == null) {
        log.writeHeader(target, _stamp(now));
      } else {
        log.writeMarker('Reconnected: ${_stamp(now)}');
      }
      log.writeText(options.onConnect, now);
      if (_paused.contains(sessionId)) log.writeMarker('Paused: ${_stamp(now)}');
      _setStatus(sessionId);
      return path;
    } catch (e) {
      final opened = sink;
      if (opened != null) await _closeQuietly(opened);
      if (!opening.cancelled) onError?.call(sessionId, 'log: could not open the session log ($e)');
      return null;
    } finally {
      _opens.remove(opening);
      if (identical(_opening[sessionId], opening)) _opening.remove(sessionId);
      // One that did not open (cancelled, or failed) may have been the last.
      _forgetSecretsIfIdle();
    }
  }

  static Future<void> _closeQuietly(IOSink sink) async {
    try {
      await sink.close();
    } catch (_) {
      // Nothing was written to it.
    }
  }

  static Future<IOSink> _open(String path, bool? ownerOnly) async {
    // On Linux and macOS a new file takes the folder's defaults, which
    // usually let every account of the computer read it, and a session log
    // is what was typed and printed, secrets among it: a new log is the
    // person's own to read (found in a security audit). Windows keeps a
    // person's Documents to them already, and a phone keeps an app's files
    // to the app. Where it cannot be done the log is written all the same.
    if ((ownerOnly ?? (Platform.isLinux || Platform.isMacOS)) && !File(path).existsSync()) {
      File(path).createSync();
      await restrictFileToOwner(File(path));
    }
    return File(path).openWrite(mode: FileMode.append);
  }

  /// Append output for a session (no-op when it is not logging, when its
  /// log is raw, which takes the bytes instead, or while it is paused).
  static void append(String sessionId, String text) {
    _logs[sessionId]?.append(text);
  }

  /// The bytes of output as they came from the host, for a raw log (no-op
  /// for any other).
  static void appendBytes(String sessionId, List<int> bytes) {
    _logs[sessionId]?.appendBytes(bytes);
  }

  /// Output from a tmux pane of the session: a marker line is written when
  /// the source pane changes, so interleaved panes stay readable.
  static void appendPane(String sessionId, String paneId, String text) {
    _logs[sessionId]?.appendPane(paneId, text);
  }

  /// Stops writing [sessionId]'s output until [resume], with a line saying
  /// so. False where the session has no log of its own.
  static bool pause(String sessionId) {
    final log = _logs[sessionId];
    if (log == null || _paused.contains(sessionId)) return false;
    _paused.add(sessionId);
    log.writeMarker('Paused: ${_stamp(clock())}');
    _setStatus(sessionId);
    return true;
  }

  /// Writes [sessionId]'s output again, after a line saying so.
  static bool resume(String sessionId) {
    if (!_paused.remove(sessionId)) return false;
    _logs[sessionId]?.writeMarker('Resumed: ${_stamp(clock())}');
    _setStatus(sessionId);
    return true;
  }

  /// Finish the session's log: the disconnect text, footer, flush, close.
  /// Safe to call twice.
  /// A log still being opened is cancelled: its file is closed as soon as it
  /// opens, and the session is not logging.
  static Future<void> end(String sessionId) async {
    _opening.remove(sessionId)?.cancelled = true;
    final log = _logs.remove(sessionId);
    if (log == null) return;
    _setStatus(sessionId);
    final now = clock();
    _dayBySession[sessionId] = log.day;
    _closingLogs.add(log);
    // What this log still holds back is looked through with the values as
    // they are now; they are forgotten once it is closed.
    try {
      await log.close('Session ended: ${_stamp(now)}', now);
    } finally {
      _closingLogs.remove(log);
      _forgetSecretsIfIdle();
    }
  }

  /// Close every open log (app shutdown, a change of profile), and forget
  /// which are paused.
  static Future<void> endAll() async {
    // Logs still opening do not open: each closes its file as it opens, and
    // nothing of them is kept (a change of profile ends every log here). They
    // are waited for, as the logs that are open are: once this returns, no
    // file of the profile is open (a wipe deletes its folder).
    final opens = _opens.toList();
    for (final opening in opens) {
      opening.cancelled = true;
    }
    _opening.clear();
    final ids = _logs.keys.toList();
    for (final id in ids) {
      await end(id);
    }
    await Future.wait([for (final o in opens) o.result.future]);
    _paused.clear();
    _dayBySession.clear();
    // The files of this profile's sessions: no session of the next goes on
    // in one of them.
    _pathBySession.clear();
    status.value = const {};
    // No log is open now, so no session's secret is kept (a change of profile
    // ends every log through here).
    _forgetSecretsIfIdle();
  }

  /// Forget a session's file so a later [start] with the same id begins a
  /// new file (the session entry was removed, not reconnected).
  static void forget(String sessionId) {
    _pathBySession.remove(sessionId);
    _dayBySession.remove(sessionId);
    _paused.remove(sessionId);
    _setStatus(sessionId);
  }

  /// `<label>_<yyyy-MM-dd>_<HH-mm-ss>.log`, with the label made safe for
  /// every filesystem (Windows reserved characters and names, control
  /// characters, path separators and `..`, leading and trailing dots and
  /// spaces) and bounded in length.
  static String fileNameFor(String label, DateTime at) =>
      LogFileName.expand(HostLogSetting.defaultTemplate, LogNameValues(label: label), at);

  static String _two(int n) => n.toString().padLeft(2, '0');

  static String _stamp(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-${_two(t.month)}-${_two(t.day)} '
      '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';

  /// Per-line prefix when timestamps are on.
  static String linePrefix(DateTime t) =>
      '[${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}] ';
}

/// A log being opened: the file it chose, once chosen, and whether its
/// session ended meanwhile.
class _Opening {
  final Completer<String?> result = Completer<String?>();
  String? path;
  bool cancelled = false;
}

class _SessionLog {
  _SessionLog(
    this.sessionId,
    this.path,
    this._sink, {
    required this.timestamps,
    required this.options,
    required this.target,
    required this.day,
    required this.ownerOnly,
  });

  final String sessionId;
  String path;
  IOSink _sink;
  final bool timestamps;
  final SessionLogOptions options;
  final String target;
  final bool? ownerOnly;

  /// The day (yyyymmdd) the current file is for.
  int day;

  /// The file a new day's change of files is still finishing, if any.
  String? _leaving;

  /// The files this log holds: its own, and the one it is leaving.
  Iterable<String> get heldPaths => [path, ?_leaving];

  final TerminalTextFilter _filter = TerminalTextFilter();

  /// One filter per tmux pane: each pane is its own byte stream, so a
  /// sequence split across chunks must not be confused with another pane's.
  final Map<String, TerminalTextFilter> _paneFilters = {};

  /// What leaves the values the app knows to be secret out of what is
  /// written ([SessionLogService.addSecret]), for the session's output and
  /// for each tmux pane's: output comes in pieces, and a value cut in two
  /// by them is left out whole.
  final SecretStreamFilter _secretsOut = SecretStreamFilter();
  final Map<String, SecretStreamFilter> _paneSecretsOut = {};
  final BytesBuilder _pending = BytesBuilder();
  Timer? _flushTimer;

  /// The flush the sink is in, if any (or a change of file, for a daily
  /// log). An IOSink takes no write and no close while a flush runs
  /// ("StreamSink is bound to a stream"), so what comes meanwhile waits in
  /// [_pending] and goes when it ends. A write into a flush stopped the log
  /// at the first burst of output (found in a code review).
  Future<void>? _flushing;
  bool _closing = false;
  bool _atLineStart = true;
  bool _failed = false;
  String? _lastPane;

  bool get _paused => SessionLogService._paused.contains(sessionId);

  /// Output is handed to the OS at most once per second, or sooner once
  /// this much is waiting, so a busy build log does not cost a syscall per
  /// network read.
  static const Duration flushEvery = Duration(seconds: 1);
  static const int flushAtBytes = 16 * 1024;

  void append(String text) {
    if (_failed || options.raw) return;
    // The filter is fed while paused too, so that a sequence cut in two by
    // a pause is not read as text afterwards; what it gives is dropped.
    final plain = _filter.feed(text);
    if (_paused) return;
    _rotateIfNewDay();
    _write(_secretsOut.feed(plain, SessionLogService._secretsAsText));
  }

  void appendBytes(List<int> bytes) {
    if (_failed || !options.raw || _paused || bytes.isEmpty) return;
    _rotateIfNewDay();
    _addRaw(_withoutSecrets(bytes));
  }

  /// [bytes] of a raw log with the values the app knows to be secret left
  /// out (looked for as their UTF-8 bytes); as they came while there is
  /// none to look for.
  List<int> _withoutSecrets(List<int> bytes) {
    final secrets = SessionLogService._secretsAsBytes;
    if (secrets.isEmpty && !_secretsOut.holds) return bytes;
    return latin1.encode(_secretsOut.feed(latin1.decode(bytes), secrets));
  }

  void _addRaw(List<int> bytes) {
    if (bytes.isEmpty) return;
    _pending.add(bytes);
    _atLineStart = bytes.last == 0x0a;
    if (_pending.length >= flushAtBytes) _flush();
    _scheduleFlush();
  }

  /// Writes what the look for secrets still holds back (the start of what
  /// might have become one): what is written next is not the session's
  /// output going on, so nothing can complete it.
  void _releaseHeld() {
    if (options.raw) {
      _addRaw(latin1.encode(_secretsOut.finish(SessionLogService._secretsAsBytes)));
    } else {
      _write(_secretsOut.finish(SessionLogService._secretsAsText));
    }
    for (final pane in _paneSecretsOut.values) {
      _write(pane.finish(SessionLogService._secretsAsText));
    }
  }

  void appendPane(String paneId, String text) {
    if (_failed) return;
    final String out;
    if (options.raw) {
      out = text;
    } else {
      final filter = _paneFilters.putIfAbsent(paneId, TerminalTextFilter.new);
      out = filter.feed(text);
    }
    if (out.isEmpty || _paused) return;
    final shown =
        _paneSecretsOut.putIfAbsent(paneId, SecretStreamFilter.new).feed(out, SessionLogService._secretsAsText);
    if (shown.isEmpty) return;
    _rotateIfNewDay();
    if (paneId != _lastPane) {
      _lastPane = paneId;
      if (!_atLineStart) _write('\n');
      _writeRaw('--- pane $paneId ---\n');
      _atLineStart = true;
    }
    _write(shown);
  }

  void writeHeader(String target, String started, {String? continuedFrom}) {
    if (_failed) return;
    _writeRaw('=== ZestSSH session log ===\n'
        'Connection: $target\n'
        'Started: $started\n'
        '${continuedFrom == null ? '' : 'Continued from: $continuedFrom\n'}\n');
    _atLineStart = true;
    _scheduleFlush();
  }

  /// A `=== text ===` line of its own, separated from the output above.
  void writeMarker(String text) {
    if (_failed) return;
    _releaseHeld();
    if (!_atLineStart) _writeRaw('\n');
    _writeRaw('\n=== $text ===\n');
    _atLineStart = true;
    _scheduleFlush();
  }

  /// A connect or disconnect text, its placeholders filled in, on lines of
  /// its own. Nothing for an empty one.
  void writeText(String text, DateTime at) {
    if (_failed || text.trim().isEmpty) return;
    final filled = LogFileName.fillText(text, options.values, at);
    _releaseHeld();
    if (!_atLineStart) _writeRaw('\n');
    _writeRaw(filled.endsWith('\n') ? filled : '$filled\n');
    _atLineStart = true;
    _scheduleFlush();
  }

  /// A daily log whose date has changed since its file was opened goes on in
  /// a new file: what came before the change is written to the old one with
  /// a line naming the next, the new one starts with a header naming the
  /// old.
  void _rotateIfNewDay() {
    if (!options.daily || _failed || _closing) return;
    final now = SessionLogService.clock();
    final today = SessionLogService._dayOf(now);
    if (today == day) return;
    day = today;
    final dir = p.dirname(path);
    var name = options.template == null
        ? SessionLogService.fileNameFor(options.values.label, now)
        : LogFileName.expand(options.template!, options.values, now);
    final oldPath = path;
    final oldName = p.basename(oldPath);
    // A template without the date would name the same file again.
    if (LogFileName.within(dir, name) == oldPath) {
      name = '${name.substring(0, name.length - 4)}_${LogFileName.date(now)}.log';
    }
    final next = SessionLogService._freePath(dir, name);
    if (next == null) return;
    final nextName = p.basename(next);
    final before = BytesBuilder()..add(_pending.takeBytes());
    before.add(utf8.encode('${_atLineStart ? '' : '\n'}\n=== Continued in: $nextName ===\n'));
    _atLineStart = true;
    _flushTimer?.cancel();
    _flushTimer = null;
    path = next;
    _leaving = oldPath;
    SessionLogService._pathBySession[sessionId] = next;
    SessionLogService._dayBySession[sessionId] = today;
    final inFlight = _flushing;
    final oldSink = _sink;
    late final Future<void> rotating;
    rotating = () async {
      if (inFlight != null) await inFlight;
      oldSink.add(before.takeBytes());
      await oldSink.flush();
      await oldSink.close();
      _sink = await SessionLogService._open(next, ownerOnly);
    }()
        .whenComplete(() => _leaving = null)
        .then((_) {
      if (identical(_flushing, rotating)) _flushing = null;
      // The header goes before what came while the file changed.
      final waiting = _pending.takeBytes();
      writeHeader(target, SessionLogService._stamp(now), continuedFrom: oldName);
      _pending.add(waiting);
      _flush();
    }, onError: (Object e) {
      if (identical(_flushing, rotating)) _flushing = null;
      _fail(e);
    });
    // While it runs, nothing else writes: a flush that was on its way, as it
    // ends, leaves this mark alone ([_flush]).
    _flushing = rotating;
  }

  /// Plain text after filtering: apply the per-line timestamp, buffer it.
  void _write(String text) {
    if (text.isEmpty) return;
    if (!timestamps) {
      _writeRaw(text);
      _atLineStart = text.endsWith('\n');
      _scheduleFlush();
      return;
    }
    final prefix = SessionLogService.linePrefix(SessionLogService.clock());
    final out = StringBuffer();
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (_atLineStart) {
        out.write(prefix);
        _atLineStart = false;
      }
      out.write(ch);
      if (ch == '\n') _atLineStart = true;
    }
    _writeRaw(out.toString());
    _scheduleFlush();
  }

  void _writeRaw(String text) {
    _pending.add(utf8.encode(text));
    if (_pending.length >= flushAtBytes) _flush();
  }

  void _scheduleFlush() {
    if (_closing) return;
    _flushTimer ??= Timer(flushEvery, _flush);
  }

  void _flush() {
    _flushTimer?.cancel();
    _flushTimer = null;
    // While closing, [close] writes what is left itself.
    if (_failed || _closing || _flushing != null || _pending.isEmpty) return;
    final chunk = _pending.takeBytes();
    try {
      _sink.add(chunk);
      // flush() returns a future that completes when the OS has the bytes;
      // a failure there is the disk telling us to stop.
      late final Future<void> flushing;
      flushing = _sink.flush().then((_) {
        // A new day's file took over while it ran ([_rotateIfNewDay]): that
        // writes what is waiting once the file has changed, and its mark
        // stays until then.
        if (!identical(_flushing, flushing)) return;
        _flushing = null;
        // What came while it ran: now when there is a lot, else within the
        // second.
        if (_pending.length >= flushAtBytes) {
          _flush();
        } else if (_pending.isNotEmpty) {
          _scheduleFlush();
        }
      }, onError: (Object e) {
        if (identical(_flushing, flushing)) _flushing = null;
        _fail(e);
      });
      _flushing = flushing;
    } catch (e) {
      _fail(e);
    }
  }

  void _fail(Object e) {
    if (_failed) return;
    _failed = true;
    _pending.clear();
    _flushTimer?.cancel();
    _flushTimer = null;
    if (identical(SessionLogService._logs[sessionId], this)) {
      SessionLogService._logs.remove(sessionId);
      SessionLogService._setStatus(sessionId);
      SessionLogService._forgetSecretsIfIdle();
    }
    SessionLogService.onError
        ?.call(sessionId, 'log: session log stopped, write failed ($e)');
    unawaited(_sink.close().catchError((_) {}));
  }

  Future<void> close(String footer, DateTime at) async {
    _closing = true;
    _flushTimer?.cancel();
    _flushTimer = null;
    // The flush in flight ends first: the sink takes nothing until then.
    while (_flushing != null) {
      await _flushing;
    }
    if (_failed) return;
    if (!options.raw && !_paused) _write(_secretsOut.feed(_filter.finish(), SessionLogService._secretsAsText));
    _releaseHeld();
    writeText(options.onDisconnect, at);
    if (!_atLineStart) _pending.add(utf8.encode('\n'));
    _pending.add(utf8.encode('=== $footer ===\n'));
    final chunk = _pending.takeBytes();
    try {
      _sink.add(chunk);
      await _sink.flush();
      await _sink.close();
    } catch (_) {
      // Nothing left to do for a log that is being closed anyway.
    }
  }
}
