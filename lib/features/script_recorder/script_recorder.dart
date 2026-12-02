import 'package:zestssh/features/command_history/command_capture.dart' show commandLooksSensitive;
import 'package:zestssh/features/triggers/trigger_engine.dart' show stripAnsi;

/// Record as script (5.0): what a person types into a session, line by line, with the prompt each
/// line was typed at, as steps a draft script replays (script_draft.dart: `session.waitFor` the
/// prompt, then `session.send` the line and Enter).
///
/// What is typed is followed as the command history follows it ([CommandCapture]): the keys sent,
/// and at Enter what the screen shows. A line is kept as typed only where the terminal showed it
/// back (its echo); anything typed where it did not (a password at sudo's or ssh's prompt, any
/// `read -s`), and anything typed at a prompt that asks for a password, a passphrase, a PIN or a
/// code, becomes a secret step that holds nothing of it: the draft names a saved password there
/// instead (`zest.secret`). Text typed at a prompt that asks for a password is not even held while
/// the line is typed; elsewhere a line is held until its echo is seen, or until it is clear none
/// came (at most [kRecorderEchoWait] after its Enter), and then kept or dropped.
///
/// Keys that edit the line (Tab completion, the arrows, the history, Ctrl+A and the like) leave
/// the shell knowing the line better than the keys do: such a line is kept as the screen showed
/// it at Enter, after the prompt, and the draft says so. Ctrl+C, Ctrl+D, Ctrl+Z and Ctrl+\ pressed
/// on an empty line are steps of their own (the key, sent); on a line with text Ctrl+C and Ctrl+U
/// give the line up. While a full-screen program has the screen (an editor, a pager, top), its keys
/// are not recorded: the draft says one ran there.

/// How long after a line's Enter the recorder waits for its echo before it takes the line for one
/// the terminal did not show (and keeps nothing of it).
const kRecorderEchoWait = Duration(seconds: 3);

/// The longest line a step keeps: what one `session.send` types at most, its Enter included.
const kRecorderLineMax = 4095;

/// The longest prompt a step waits for: its end, where a prompt is longer.
const kRecorderPromptMax = 200;

/// What the recorder reads of the terminal at a moment.
abstract interface class RecorderScreen {
  /// The line the cursor is on, as shown (wrapped rows joined, no colours).
  String get cursorLine;

  /// The last line at or above the cursor with anything on it, as shown.
  String get lastLineShown;

  /// A full-screen program (an editor, a pager, top) has the screen.
  bool get fullScreen;
}

/// A step of a recording.
sealed class RecordedStep {
  const RecordedStep();
}

/// A line typed at [prompt], then Enter.
class RecordedLine extends RecordedStep {
  const RecordedLine({required this.prompt, required this.text, this.edited = false, this.waitedMs = 0});

  /// The prompt it was typed at, trimmed; empty where none was read.
  final String prompt;

  /// The line, empty for an Enter alone.
  final String text;

  /// Keys that edit the line were pressed: [text] is the line as the screen showed it at Enter.
  final bool edited;

  /// How long after the step before it the person began to type it: at least how long its prompt
  /// took to come.
  final int waitedMs;

  @override
  bool operator ==(Object other) =>
      other is RecordedLine &&
      other.prompt == prompt &&
      other.text == text &&
      other.edited == edited &&
      other.waitedMs == waitedMs;

  @override
  int get hashCode => Object.hash(prompt, text, edited, waitedMs);

  /// For logs and test failures: never the line.
  @override
  String toString() => 'RecordedLine(${text.length} characters${edited ? ', edited' : ''})';
}

/// Something typed at [prompt] that is never kept: the terminal did not show it, or the prompt asks
/// for a password. The draft names a saved password here.
class RecordedSecret extends RecordedStep {
  const RecordedSecret({required this.prompt, this.waitedMs = 0});

  final String prompt;
  final int waitedMs;

  @override
  bool operator ==(Object other) => other is RecordedSecret && other.prompt == prompt && other.waitedMs == waitedMs;

  @override
  int get hashCode => Object.hash('secret', prompt, waitedMs);

  @override
  String toString() => 'RecordedSecret';
}

/// A key that does something of its own, pressed on an empty line.
enum RecordedKeyKind {
  ctrlC('Ctrl+C', 0x03),
  ctrlD('Ctrl+D', 0x04),
  ctrlZ('Ctrl+Z', 0x1a),
  ctrlBackslash('Ctrl+\\', 0x1c);

  const RecordedKeyKind(this.label, this.code);

  /// As the key is named on a keyboard.
  final String label;

  /// What the terminal sends for it.
  final int code;
}

class RecordedKey extends RecordedStep {
  const RecordedKey(this.key);

  final RecordedKeyKind key;

  @override
  bool operator ==(Object other) => other is RecordedKey && other.key == key;

  @override
  int get hashCode => key.hashCode;

  @override
  String toString() => 'RecordedKey(${key.name})';
}

/// What happened where the draft cannot replay it.
enum RecordedNoteKind {
  /// A full-screen program had the screen; its keys were not recorded.
  fullScreen,

  /// A line looked like it held a password (as `mysql -p...`), so it was not kept.
  looksSecret,

  /// A line was longer than one send types.
  tooLong,

  /// Keys edited a line, and the screen did not show what it became.
  notFollowed,
}

class RecordedNote extends RecordedStep {
  const RecordedNote(this.kind, {this.prompt = ''});

  final RecordedNoteKind kind;

  /// The prompt the line it stands for was typed at, where it stands for one.
  final String prompt;

  @override
  bool operator ==(Object other) => other is RecordedNote && other.kind == kind && other.prompt == prompt;

  @override
  int get hashCode => Object.hash(kind, prompt);

  @override
  String toString() => 'RecordedNote(${kind.name})';
}

final RegExp _secretWords = RegExp(
  r'(?:\bpass(?:word|phrase|code|wd)?\b|\bpin\b|one[- ]time|\botp\b|\b2fa\b|\bmfa\b|verification|security code|auth(?:entication)? code|'
  r'\btoken\b|\bsecret\b|passwort|kennwort|mot de passe|contrase|senha|parola d|wachtwoord|has(?:ł|l)o|'
  'парол|密码|密碼|パスワード|비밀번호|कूट|'
  'كلمة المرور)',
  caseSensitive: false,
);

/// Whether [prompt] asks for something secret: a word of a password, a passphrase, a PIN or a code
/// (in the languages a system's sudo, ssh and passwd speak), and it ends as a question does (a
/// colon, a question mark). Read cautiously: a line taken for one costs a placeholder, never a
/// password.
bool promptAsksForSecret(String prompt) {
  final p = prompt.trimRight();
  if (p.isEmpty) return false;
  final last = p[p.length - 1];
  if (last != ':' && last != '?' && last != '：' && last != '？') return false;
  return _secretWords.hasMatch(p);
}

/// [line], trimmed, at most [kRecorderPromptMax] of its last characters.
String _promptOf(String line) {
  final p = line.trim();
  return p.length <= kRecorderPromptMax ? p : p.substring(p.length - kRecorderPromptMax).trimLeft();
}

/// One line entered, not yet known to be shown by the terminal or not.
class _Pending {
  _Pending({
    required this.prompt,
    required this.promptRow,
    required this.text,
    required this.edited,
    required this.waitedMs,
    required this.shownAtEnter,
    required this.since,
  });

  final String prompt;

  /// The prompt's row as the screen showed it (trimmed at its end), or null where it was not read
  /// (a line that began in the same chunk of keys as the Enter before it).
  final String? promptRow;

  /// What was typed: held until it is decided, then dropped or kept.
  String? text;
  final bool edited;
  final int waitedMs;

  /// The cursor's line as the screen showed it at Enter, where it was read.
  final String? shownAtEnter;

  /// When it began waiting for its echo.
  DateTime since;

  /// What came after its Enter (or, for one whose line was not read at Enter, since it became the
  /// first undecided), as plain text, up to [_kPendingOutputMax].
  final StringBuffer seen = StringBuffer();
}

const _kPendingOutputMax = 16 * 1024;

/// One recording of one session: [typed] and [output] as they come, [finish] for the steps.
class ScriptRecorder {
  ScriptRecorder({DateTime Function()? clock}) : _clock = clock ?? DateTime.now {
    _lastStepAt = _clock();
  }

  final DateTime Function() _clock;

  /// The steps in order: a step decided, or a line waiting for its echo.
  final List<Object> _entries = [];

  // The line being typed.
  bool _started = false;
  String _prompt = '';
  String? _promptRow;
  final StringBuffer _text = StringBuffer();
  bool _edited = false;
  bool _secret = false;
  bool _typedHidden = false;
  bool _tooLong = false;
  int _waitedMs = 0;
  late DateTime _lastStepAt;

  bool _fullScreenNoted = false;
  bool _finished = false;
  String _carry = '';

  /// A step was settled before the end of the line it showed on: what is left of that line is
  /// not the next step's.
  bool _lineTaken = false;

  /// How many lines were entered (secrets and notes of lines too).
  int get lines => _entries.where((e) => e is _Pending || e is RecordedLine || e is RecordedSecret || (e is RecordedNote && e.kind != RecordedNoteKind.fullScreen)).length;

  /// Whether a line is waiting for its echo, its text held.
  bool get holdsText => _entries.any((e) => e is _Pending && e.text != null) || _text.isNotEmpty;

  /// What the person typed into the session: [data] as the terminal sends it, [screen] as it is as
  /// it is typed.
  void typed(String data, RecorderScreen screen) {
    if (_finished || data.isEmpty) return;
    if (screen.fullScreen) {
      // A full-screen program's keys are not followed, nor a line begun before it.
      if (!_fullScreenNoted) {
        _resetLine();
        _entries.add(const RecordedNote(RecordedNoteKind.fullScreen));
        _fullScreenNoted = true;
      }
      _lastStepAt = _clock();
      return;
    }
    _fullScreenNoted = false;
    // The screen is as it was before these keys: read for the first line they begin, not for one
    // after an Enter among them.
    var fresh = true;
    var i = 0;
    while (i < data.length) {
      final c = data.codeUnitAt(i);
      i++;
      if (c == 0x1b) {
        i = _escape(data, i, screen, fresh);
        continue;
      }
      if (c == 0x0d || c == 0x0a) {
        // A line end pasted as \r\n is one Enter.
        if (c == 0x0a && i >= 2 && data.codeUnitAt(i - 2) == 0x0d) continue;
        _enter(screen, fresh);
        fresh = false;
        continue;
      }
      final key = RecordedKeyKind.values.where((k) => k.code == c).firstOrNull;
      if (key != null && !_hasText) {
        // On an empty line: a key of its own (an interrupt, the end of input, a suspend).
        _resetLine();
        _entries.add(RecordedKey(key));
        _lastStepAt = _clock();
        continue;
      }
      if (!_started) _start(screen, fresh);
      if (c == 0x7f || c == 0x08) {
        final s = _text.toString();
        _text.clear();
        if (s.isNotEmpty) _text.write(s.substring(0, s.length - 1));
      } else if (c == 0x03 || c == 0x15) {
        // Ctrl+C gives the line up, Ctrl+U clears it: nothing of it was entered.
        final wasSecret = _secret;
        _text.clear();
        _typedHidden = false;
        if (c == 0x03) {
          _resetLine();
        } else {
          _secret = wasSecret;
        }
      } else if (c < 0x20) {
        // Tab completes; Ctrl+A, E, W, K, R and the like edit: the screen says what the line is.
        _edited = true;
      } else if (_secret) {
        // At a prompt that asks for a password: nothing typed there is held.
        _typedHidden = true;
      } else if (_text.length < kRecorderLineMax) {
        _text.writeCharCode(c);
      } else {
        _tooLong = true;
      }
    }
  }

  bool get _hasText => _text.isNotEmpty || _typedHidden || _edited;

  /// A saved password typed into the line for the person (Type a saved password): the line is a
  /// secret, and nothing of it is held.
  void typedSecret(RecorderScreen screen) {
    if (_finished) return;
    if (!_started) _start(screen, true);
    _secret = true;
    _typedHidden = true;
    _text.clear();
  }

  /// What the session printed, as it came (colour codes and all).
  void output(String raw) {
    if (_finished) return;
    if (!_entries.any((e) => e is _Pending)) {
      _carry = '';
      if (raw.contains('\n')) _lineTaken = false;
      return;
    }
    var text = _carry + raw;
    _carry = '';
    final esc = text.lastIndexOf('\x1B');
    if (esc >= 0 && text.length - esc <= 64 && !_escapeComplete(text.substring(esc))) {
      _carry = text.substring(esc);
      text = text.substring(0, esc);
    }
    _consume(stripAnsi(text));
  }

  static final _completeEscape = RegExp(r'^\x1B(?:\[[0-9;?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\)|[@-Z\\^_`a-z~])');

  static bool _escapeComplete(String tail) => _completeEscape.hasMatch(tail);

  /// Decides, in order, the lines waiting for their echo from [clean] (plain text that came).
  void _consume(String clean) {
    var rest = clean;
    while (rest.isNotEmpty) {
      if (_lineTaken) {
        // The rest of the line a step was settled by before its end is that step's.
        final nl = rest.indexOf('\n');
        if (nl < 0) return;
        rest = rest.substring(nl + 1);
        _lineTaken = false;
        continue;
      }
      final index = _entries.indexWhere((e) => e is _Pending);
      if (index < 0) return;
      final p = _entries[index] as _Pending;
      final nl = rest.indexOf('\n');
      final piece = nl < 0 ? rest : rest.substring(0, nl);
      rest = nl < 0 ? '' : rest.substring(nl + 1);
      if (p.seen.length < _kPendingOutputMax) p.seen.write(piece);
      if (p.shownAtEnter != null) {
        // The line it was typed on: what the screen showed at Enter and what came after it, up to
        // the line's end.
        final decided = _judge(p, p.shownAtEnter! + p.seen.toString());
        if (decided != null) {
          _entries[index] = decided;
          if (nl < 0) _lineTaken = true;
          continue;
        }
        if (nl >= 0) _entries[index] = _undecided(p);
      } else if (nl >= 0) {
        // A line that began among the keys of the one before: its own line is the next one that
        // shows its prompt. That one settles it: it, and nothing else, after the prompt.
        final line = p.seen.toString();
        p.seen.clear();
        if (p.prompt.isEmpty || !line.contains(p.prompt)) continue;
        _entries[index] = _judge(p, line) ?? _undecided(p);
      }
    }
  }

  /// The step [p] is, from [shown] (the line it was typed on, as the screen showed it), or null
  /// where [shown] does not settle it.
  RecordedStep? _judge(_Pending p, String shown) {
    final text = p.text;
    if (text == null) return null;
    final row = p.promptRow;
    String? after;
    if (row != null && row.isNotEmpty) {
      if (shown.startsWith(row)) after = shown.substring(row.length);
    } else if (row != null) {
      after = shown;
    } else if (p.prompt.isNotEmpty) {
      final at = shown.indexOf(p.prompt);
      if (at >= 0) after = shown.substring(at + p.prompt.length);
    }
    if (after == null) return null;
    if (p.edited) {
      final line = after.trim();
      if (line.isEmpty) return null;
      return _kept(p, line, edited: true);
    }
    final typed = text.trim();
    if (typed.isEmpty) return null;
    // On the line it was typed on, it shows after its prompt (a right-hand prompt may follow it);
    // a line read only from what came later must be it alone.
    if (row == null ? after.trim() != typed : !after.contains(typed)) return null;
    return _kept(p, text, edited: false);
  }

  RecordedStep _kept(_Pending p, String line, {required bool edited}) {
    p.text = null;
    if (commandLooksSensitive(line)) return RecordedNote(RecordedNoteKind.looksSecret, prompt: p.prompt);
    if (line.length > kRecorderLineMax) return RecordedNote(RecordedNoteKind.tooLong, prompt: p.prompt);
    return RecordedLine(prompt: p.prompt, text: line, edited: edited, waitedMs: p.waitedMs);
  }

  /// [p], whose echo never came: a secret (nothing of it is kept), or for a line edited past what
  /// can be followed, a note.
  RecordedStep _undecided(_Pending p) {
    final hadText = p.text?.trim().isNotEmpty ?? false;
    p.text = null;
    if (p.edited && !hadText) return RecordedNote(RecordedNoteKind.notFollowed, prompt: p.prompt);
    return RecordedSecret(prompt: p.prompt, waitedMs: p.waitedMs);
  }

  /// Lines whose echo has not come within [kRecorderEchoWait] of their Enter are decided: nothing
  /// of them is kept. Called now and then.
  void tick() {
    final now = _clock();
    for (var i = 0; i < _entries.length; i++) {
      final e = _entries[i];
      if (e is _Pending && now.difference(e.since) >= kRecorderEchoWait) {
        _entries[i] = _undecided(e);
        // The next one waits from now.
        for (final later in _entries.skip(i + 1).whereType<_Pending>()) {
          later.since = now;
        }
      } else if (e is _Pending) {
        break;
      }
    }
  }

  /// ZestSSH locked: every line still waiting for its echo is decided at once (nothing of it is
  /// kept), and a line being typed is no longer followed by its keys.
  void lock() {
    for (var i = 0; i < _entries.length; i++) {
      final e = _entries[i];
      if (e is _Pending) _entries[i] = _undecided(e);
    }
    if (_started) {
      _text.clear();
      _edited = true;
    }
  }

  /// The recording ends: what is still undecided keeps nothing of what was typed. [screen], where
  /// the session is still there, for the prompt it ends at.
  ({List<RecordedStep> steps, String endPrompt}) finish({RecorderScreen? screen}) {
    _finished = true;
    for (var i = 0; i < _entries.length; i++) {
      final e = _entries[i];
      if (e is _Pending) _entries[i] = _undecided(e);
    }
    var endPrompt = '';
    if (screen != null && !screen.fullScreen) {
      endPrompt = _started ? _prompt : _promptOf(_shownPrompt(screen));
    }
    _resetLine();
    _carry = '';
    return (steps: List.unmodifiable(_entries.cast<RecordedStep>()), endPrompt: endPrompt);
  }

  static String _shownPrompt(RecorderScreen screen) {
    final line = screen.cursorLine.trimRight();
    return line.trim().isNotEmpty ? line : screen.lastLineShown.trimRight();
  }

  void _start(RecorderScreen screen, bool fresh) {
    _started = true;
    final now = _clock();
    _waitedMs = now.difference(_lastStepAt).inMilliseconds;
    if (fresh) {
      final row = screen.cursorLine.trimRight();
      _promptRow = row;
      _prompt = _promptOf(row.trim().isNotEmpty ? row : screen.lastLineShown);
    } else {
      // Among the keys of the line before: its prompt is taken for this one's too.
      _promptRow = null;
      _prompt = _lastPrompt();
    }
    _secret = promptAsksForSecret(_prompt);
  }

  String _lastPrompt() {
    for (final e in _entries.reversed) {
      switch (e) {
        case _Pending(:final prompt) || RecordedLine(:final prompt) || RecordedSecret(:final prompt):
          if (prompt.isNotEmpty) return prompt;
      }
    }
    return '';
  }

  void _enter(RecorderScreen screen, bool fresh) {
    if (!_started) _start(screen, fresh);
    final prompt = _prompt;
    final waited = _waitedMs;
    if (_secret) {
      _entries.add(_typedHidden
          ? RecordedSecret(prompt: prompt, waitedMs: waited)
          : RecordedLine(prompt: prompt, text: '', waitedMs: waited));
    } else if (_tooLong) {
      _entries.add(RecordedNote(RecordedNoteKind.tooLong, prompt: prompt));
    } else if (_text.isEmpty && !_edited) {
      _entries.add(RecordedLine(prompt: prompt, text: '', waitedMs: waited));
    } else {
      final p = _Pending(
        prompt: prompt,
        promptRow: _promptRow,
        text: _text.toString(),
        edited: _edited,
        waitedMs: waited,
        shownAtEnter: fresh ? screen.cursorLine : null,
        since: _clock(),
      );
      // Shown already (typed by hand, its echo back before Enter): kept now.
      final now = fresh && !_entries.any((e) => e is _Pending) ? _judge(p, screen.cursorLine) : null;
      _entries.add(now ?? p);
    }
    // A line settled at its Enter ends in what comes next: that end is not the next line's.
    if (_entries.last is! _Pending) _lineTaken = true;
    _resetLine();
    _lastStepAt = _clock();
  }

  void _resetLine() {
    _started = false;
    _prompt = '';
    _promptRow = null;
    _text.clear();
    _edited = false;
    _secret = false;
    _typedHidden = false;
    _tooLong = false;
    _waitedMs = 0;
  }

  /// Passes over the escape sequence that begins before [at] (the ESC is read) and returns where it
  /// ends. The two marks a paste is wrapped in change nothing; any other key (an arrow, Home, the
  /// history, a key with Alt) edits the line.
  int _escape(String input, int at, RecorderScreen screen, bool fresh) {
    if (!_started) _start(screen, fresh);
    if (at >= input.length) {
      _edited = true;
      return at;
    }
    final kind = input.codeUnitAt(at);
    if (kind == 0x5b) {
      var i = at + 1;
      while (i < input.length) {
        final c = input.codeUnitAt(i);
        if (c < 0x20) break;
        i++;
        if (c >= 0x40 && c <= 0x7e) {
          final sequence = input.substring(at + 1, i);
          if (sequence != '200~' && sequence != '201~') _edited = true;
          return i;
        }
      }
      _edited = true;
      return i;
    }
    _edited = true;
    if (kind == 0x4f && at + 1 < input.length) return at + 2;
    return at + 1;
  }
}
