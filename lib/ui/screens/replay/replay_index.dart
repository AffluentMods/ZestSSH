import 'package:zestssh/providers/desktop_providers.dart' show RecordingEntry;

/// A command typed at a prompt in a recording: a chapter of its replay.
class ReplayChapter {
  const ReplayChapter({
    required this.frame,
    required this.at,
    required this.command,
    this.exitCode,
    this.errorLine,
  });

  /// The piece of output in which the command's line ended (its Enter): the
  /// replay jumps to just after it.
  final int frame;

  /// When that was, from the recording's start.
  final Duration at;

  final String command;

  /// What the shell said it ended with (OSC 133;D), when it says.
  final int? exitCode;

  /// The first line of its output that reads like an error, when there is one.
  final String? errorLine;

  /// Its output looks like an error: a non-zero exit where the shell said
  /// one, else a line of it that reads like one.
  bool get failed => exitCode != null ? exitCode != 0 : errorLine != null;

  ReplayChapter _with({int? exitCode, String? errorLine}) => ReplayChapter(
        frame: frame,
        at: at,
        command: command,
        exitCode: exitCode ?? this.exitCode,
        errorLine: errorLine ?? this.errorLine,
      );
}

/// What a recording's output says, read once for its replay: the commands
/// typed at a prompt (its chapters), and its text for Find.
///
/// The output is read as a terminal would draw its lines, without drawing
/// them: escape sequences are skipped, a carriage return goes back to the
/// line's start and what follows writes over it, a backspace goes back a
/// place, and a line feed ends the line. Each finished line is looked at:
///  * after a shell's own mark of where its command line starts (OSC 133;B,
///    sent by shells that have shell integration, as starship or iTerm2's
///    hooks), what follows on that line is the command;
///  * without one, a line that starts like a common prompt (`user@host:~$ `,
///    `[user@host dir]# `, `user@host dir % `, `PS C:\> `, `C:\>`) and goes
///    on is the prompt and the command typed after it.
/// A command's result is the exit code its shell said (OSC 133;D) when it
/// says one; otherwise a line of its output that reads like an error.
class ReplayIndex {
  ReplayIndex._(this.chapters, this._text, this._lineStarts, this._lineFrames);

  final List<ReplayChapter> chapters;

  /// Every finished line, each ending in a line feed (and the last line,
  /// unfinished, at the end): what Find looks in.
  final String _text;
  final List<int> _lineStarts;
  final List<int> _lineFrames;

  /// Common prompts, and what was typed after one (empty for an Enter on its
  /// own, which ends the command before it all the same).
  static final _prompts = [
    // user@host:~/dir$ cmd, with a (venv) before it, and # or % or > too.
    RegExp(r'^(?:\([^)]*\)\s*)?[\w.-]+@[\w.-]+:[^\s$#%>]*\s?[$#%>](?: (.*))?$'),
    // [user@host dir]$ cmd (Fedora, RHEL)
    RegExp(r'^(?:\([^)]*\)\s*)?\[[\w.-]+@[\w.-]+[^\]]*\][$#](?: (.*))?$'),
    // user@host dir % cmd (zsh on a Mac), user@host ~ $ cmd
    RegExp(r'^(?:\([^)]*\)\s*)?[\w.-]+@[\w.-]+ \S+ [$#%](?: (.*))?$'),
    // PS C:\Users\me> cmd (PowerShell)
    RegExp(r'^PS [A-Za-z]:\\[^>]*>(?: (.*))?$'),
    // C:\Users\me>cmd (cmd.exe)
    RegExp(r'^[A-Za-z]:\\[^>]*>(.*)$'),
  ];

  /// What reads as an error in a command's output. "0 failed" (a summary of
  /// tests that all passed) does not.
  static final _error = RegExp(
    r'\berror\b|(?<!\b0 )\bfailed\b|\bfatal\b|No such file|Permission denied|command not found',
    caseSensitive: false,
  );

  /// The longest error line kept, in characters.
  static const _maxErrorLine = 160;

  static ReplayIndex build(List<RecordingEntry> frames) => _Reader(frames).read();

  /// The pieces of output in which a line holding [query] (any case) ended,
  /// one per match, in order. Empty for an empty query.
  List<int> find(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final hay = _text.toLowerCase();
    final out = <int>[];
    var from = 0;
    while (true) {
      final at = hay.indexOf(q, from);
      if (at < 0) break;
      out.add(_frameOfLineAt(at));
      from = at + q.length;
    }
    return out;
  }

  int _frameOfLineAt(int offset) {
    var lo = 0, hi = _lineStarts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_lineStarts[mid] <= offset) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return _lineStarts.isEmpty ? 0 : _lineFrames[lo];
  }
}

enum _State { text, esc, csi, osc, oscEsc, charset }

class _Reader {
  _Reader(this.frames);

  final List<RecordingEntry> frames;

  final List<int> _line = [];
  int _col = 0;

  /// Where on the current line the shell said its command line starts
  /// (OSC 133;B), or -1.
  int _commandStart = -1;

  final _osc = StringBuffer();
  final _text = StringBuffer();
  final _lineStarts = <int>[];
  final _lineFrames = <int>[];
  final _chapters = <ReplayChapter>[];

  /// The last chapter has had its result said by its shell, or a later
  /// prompt began: no more output belongs to it.
  bool _closed = true;

  ReplayIndex read() {
    var state = _State.text;
    for (var f = 0; f < frames.length; f++) {
      final data = frames[f].data;
      for (var i = 0; i < data.length; i++) {
        final c = data.codeUnitAt(i);
        switch (state) {
          case _State.text:
            if (c == 0x1b) {
              state = _State.esc;
            } else if (c == 0x0a) {
              _endLine(f);
            } else if (c == 0x0d) {
              _col = 0;
            } else if (c == 0x08) {
              if (_col > 0) _col--;
            } else if (c == 0x09) {
              _put(0x20);
            } else if (c >= 0x20 && c != 0x7f) {
              _put(c);
            }
          case _State.esc:
            if (c == 0x5b) {
              state = _State.csi;
              _osc.clear();
            } else if (c == 0x5d) {
              state = _State.osc;
              _osc.clear();
            } else if (c == 0x28 || c == 0x29) {
              state = _State.charset;
            } else {
              state = _State.text;
            }
          case _State.charset:
            state = _State.text;
          case _State.csi:
            if (c >= 0x40 && c <= 0x7e) {
              _csi(String.fromCharCode(c), _osc.toString());
              state = _State.text;
            } else if (_osc.length < 64) {
              _osc.writeCharCode(c);
            }
          case _State.osc:
            if (c == 0x07) {
              _oscDone(f);
              state = _State.text;
            } else if (c == 0x1b) {
              state = _State.oscEsc;
            } else if (_osc.length < 256) {
              _osc.writeCharCode(c);
            }
          case _State.oscEsc:
            // ESC \ ends it; an ESC that starts another sequence ends it too.
            _oscDone(f);
            state = switch (c) {
              0x5b => _State.csi,
              0x5d => _State.osc,
              _ => _State.text,
            };
        }
      }
    }
    if (_line.isNotEmpty) _endLine(frames.isEmpty ? 0 : frames.length - 1, finished: false);
    return ReplayIndex._(List.unmodifiable(_chapters), _text.toString(), _lineStarts, _lineFrames);
  }

  void _put(int c) {
    if (_col < _line.length) {
      _line[_col] = c;
    } else {
      while (_line.length < _col) {
        _line.add(0x20);
      }
      _line.add(c);
    }
    _col++;
  }

  void _csi(String finalByte, String params) {
    final n = int.tryParse(params.isEmpty ? '1' : params.split(';').first) ?? 1;
    switch (finalByte) {
      case 'K':
        // Erase to the end of the line (0, the default), or the whole line (2).
        if (params == '2') {
          _line.clear();
        } else if (params.isEmpty || params == '0') {
          if (_col < _line.length) _line.removeRange(_col, _line.length);
        }
      case 'C':
        _col += n;
      case 'D':
        _col = (_col - n).clamp(0, 1 << 20);
      case 'G':
        _col = (n - 1).clamp(0, 1 << 20);
      case 'P':
        // Delete n characters at the cursor (a line editor's backspace).
        final end = (_col + n).clamp(0, _line.length);
        if (_col < end) _line.removeRange(_col, end);
    }
  }

  void _oscDone(int frame) {
    final payload = _osc.toString();
    _osc.clear();
    if (!payload.startsWith('133;')) return;
    final rest = payload.substring(4);
    if (rest.startsWith('A')) {
      _closed = true;
    } else if (rest.startsWith('B')) {
      _commandStart = _col;
    } else if (rest.startsWith('D') && !_closed && _chapters.isNotEmpty) {
      final semi = rest.indexOf(';');
      final code = semi < 0 ? null : int.tryParse(rest.substring(semi + 1).split(';').first.trim());
      if (code != null) _chapters[_chapters.length - 1] = _chapters.last._with(exitCode: code);
      _closed = true;
    }
  }

  void _endLine(int frame, {bool finished = true}) {
    final line = String.fromCharCodes(_line).trimRight();
    _lineStarts.add(_text.length);
    _lineFrames.add(frame);
    _text
      ..write(line)
      ..write('\n');
    final start = _commandStart;
    _line.clear();
    _col = 0;
    _commandStart = -1;
    if (!finished) return;

    String? command;
    if (start >= 0) {
      command = start < line.length ? line.substring(start).trim() : '';
    } else {
      for (final re in ReplayIndex._prompts) {
        final m = re.firstMatch(line);
        if (m != null) {
          command = (m.group(1) ?? '').trim();
          break;
        }
      }
    }
    if (command != null) {
      _closed = command.isEmpty;
      if (command.isNotEmpty) {
        _chapters.add(ReplayChapter(frame: frame, at: frames[frame].timestamp, command: command));
      }
      return;
    }
    // A line of the last command's output.
    if (_closed || _chapters.isEmpty) return;
    final last = _chapters.last;
    if (last.errorLine == null && ReplayIndex._error.hasMatch(line)) {
      final kept = line.trim();
      _chapters[_chapters.length - 1] =
          last._with(errorLine: kept.length > ReplayIndex._maxErrorLine ? kept.substring(0, ReplayIndex._maxErrorLine) : kept);
    }
  }
}
