/// The parts of a command that the host's shell fills in when the command runs (5.5).
///
/// A person who allows an AI app's command allows the text they read. Where that text holds
/// `$NAME` or `$(...)`, what runs is decided on the host at that moment, and ZestSSH cannot show
/// it: `rm -rf $(cat /tmp/list)` reads as one thing and removes whatever the file names. The
/// question marks those parts ([hostFilledParts]) and says so.
///
/// This is a reading aid, not a shell: it follows the quoting of sh, bash and zsh closely enough to
/// leave `'$HOME'` and `\$HOME` alone, and where it cannot tell it marks. Marking too much costs a
/// second look; marking too little hides what runs.
library;

/// What kind of part the shell fills in.
enum HostFilledKind {
  /// A value kept on the host: `$NAME`, `${NAME}`, `$1`, `$?`.
  value,

  /// Text another command, or the shell itself, produces as this one runs, which may then run:
  /// `$(...)`, a backtick span, `eval`, `$'...'`, `!!`.
  produced,
}

/// One part of a command the host fills in: the characters from [start] up to [end] (not included).
class HostFilledPart {
  const HostFilledPart(this.start, this.end, this.kind);

  final int start;
  final int end;
  final HostFilledKind kind;

  @override
  bool operator ==(Object other) =>
      other is HostFilledPart && other.start == start && other.end == end && other.kind == kind;

  @override
  int get hashCode => Object.hash(start, end, kind);

  @override
  String toString() => 'HostFilledPart($start, $end, ${kind.name})';
}

/// The parts of [command] the host's shell fills in when it runs, in order, none inside another:
///
///  * `$NAME`, `$1`, `$@`, `$?` and the like, and `${...}`: a value ([HostFilledKind.value]);
///    a `${...}` that holds a `$(` or a backtick is [HostFilledKind.produced];
///  * `$(...)` and `$((...))`, to its closing bracket, what is nested in it included;
///  * a backtick span;
///  * the word `eval`, wherever it stands (in quotes too: it is often handed on to another shell);
///  * `$'...'`, whose backslash codes can spell a command that is not the one read;
///  * `!!`, `!$`, `!name` and the like: the command is typed into a terminal, where the shell puts
///    an earlier command in their place.
///
/// Not marked: anything inside single quotes (but `eval`), and a `$`, backtick or `!` with a
/// backslash before it. A `$(`, `${`, backtick or `$'` that is never closed is marked to the end of
/// the command.
List<HostFilledPart> hostFilledParts(String command) {
  final s = command;
  final n = s.length;
  final out = <HostFilledPart>[];
  var single = false;
  var double = false;
  var i = 0;
  while (i < n) {
    final c = s[i];
    if (c == 'e' && _wordAt(s, i, 'eval')) {
      out.add(HostFilledPart(i, i + 4, HostFilledKind.produced));
      i += 4;
      continue;
    }
    if (single) {
      if (c == "'") single = false;
      i++;
      continue;
    }
    if (c == r'\') {
      i += 2;
      continue;
    }
    if (c == "'" && !double) {
      single = true;
      i++;
      continue;
    }
    if (c == '"') {
      double = !double;
      i++;
      continue;
    }
    if (c == '`') {
      final end = _afterBacktick(s, i + 1);
      out.add(HostFilledPart(i, end, HostFilledKind.produced));
      i = end;
      continue;
    }
    if (c == r'$' && i + 1 < n) {
      final next = s[i + 1];
      if (next == '(') {
        final end = _afterClosing(s, i + 2, '(', ')');
        out.add(HostFilledPart(i, end, HostFilledKind.produced));
        i = end;
        continue;
      }
      if (next == '{') {
        final end = _afterClosing(s, i + 2, '{', '}');
        final inside = s.substring(i + 2, end);
        final produced = inside.contains(r'$(') || inside.contains('`');
        out.add(HostFilledPart(i, end, produced ? HostFilledKind.produced : HostFilledKind.value));
        i = end;
        continue;
      }
      if (next == "'" && !double) {
        final end = _afterQuote(s, i + 2);
        out.add(HostFilledPart(i, end, HostFilledKind.produced));
        i = end;
        continue;
      }
      if (_nameStart(next.codeUnitAt(0))) {
        var end = i + 2;
        while (end < n && _nameChar(s.codeUnitAt(end))) {
          end++;
        }
        out.add(HostFilledPart(i, end, HostFilledKind.value));
        i = end;
        continue;
      }
      if (r'@*#?$!-0123456789'.contains(next)) {
        out.add(HostFilledPart(i, i + 2, HostFilledKind.value));
        i += 2;
        continue;
      }
    }
    // An earlier command put in this one's place (history, in a shell someone types into).
    if (c == '!' && i + 1 < n && !' \t=('.contains(s[i + 1])) {
      var end = i + 2;
      while (end < n && !' \t;|&<>()"\'`'.contains(s[end])) {
        end++;
      }
      out.add(HostFilledPart(i, end, HostFilledKind.produced));
      i = end;
      continue;
    }
    i++;
  }
  return out;
}

/// Whether part of [command] is produced on the host as it runs ([HostFilledKind.produced]): it may
/// do something other than what it reads as.
bool hostProducesPartOf(String command) => hostFilledParts(command).any((p) => p.kind == HostFilledKind.produced);

bool _nameStart(int c) => (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a) || c == 0x5f;

bool _nameChar(int c) => _nameStart(c) || (c >= 0x30 && c <= 0x39);

/// Whether [word] stands at [at] as a word of its own.
bool _wordAt(String s, int at, String word) {
  if (!s.startsWith(word, at)) return false;
  if (at > 0 && _nameChar(s.codeUnitAt(at - 1))) return false;
  final end = at + word.length;
  return end >= s.length || !_nameChar(s.codeUnitAt(end));
}

/// The index after the backtick that closes a span opened before [from], or the command's end.
int _afterBacktick(String s, int from) {
  var i = from;
  while (i < s.length) {
    if (s[i] == r'\') {
      i += 2;
      continue;
    }
    if (s[i] == '`') return i + 1;
    i++;
  }
  return s.length;
}

/// The index after the single quote that closes a `$'...'` opened before [from] (a backslash keeps
/// the character after it), or the command's end.
int _afterQuote(String s, int from) {
  var i = from;
  while (i < s.length) {
    if (s[i] == r'\') {
      i += 2;
      continue;
    }
    if (s[i] == "'") return i + 1;
    i++;
  }
  return s.length;
}

/// The index after the [close] that matches an [open] before [from], counting the ones nested
/// between and passing over what a backslash or single quotes keep; the command's end where there
/// is none.
int _afterClosing(String s, int from, String open, String close) {
  var depth = 1;
  var i = from;
  while (i < s.length) {
    final c = s[i];
    if (c == r'\') {
      i += 2;
      continue;
    }
    if (c == "'") {
      final end = s.indexOf("'", i + 1);
      if (end < 0) return s.length;
      i = end + 1;
      continue;
    }
    if (c == open) depth++;
    if (c == close && --depth == 0) return i + 1;
    i++;
  }
  return s.length;
}
