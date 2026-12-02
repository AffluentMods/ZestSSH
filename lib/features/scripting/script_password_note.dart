// The note a script gets as it is saved where a line of it looks like a password (5.0; a
// security review part 3): "This looks like a password: keep it as a secret". A script should hold
// no secret: zest.secret('name') types one the person saved in ZestSSH, and the value never enters
// the script. This is a best effort, never a guarantee: it finds the common ways a password is
// written into a script, and the editor says it as a note, not a refusal.
//
// It runs as the script is saved, on the app's own thread, over text of any shape (a draft an AI
// app proposed may be one line of a megabyte): every check here reads a line in time as long as
// the line. None is a pattern with a start that can match at many places followed by "anything up
// to the end" (`\bcurl\b.*\s-u`), which a regular expression engine that backtracks reads in time
// squared: where a check needs "this word, and later that", the word is found once and what
// follows it is searched once.

/// The lines (1 for the first) of [source] that look like they hold a password, in order.
List<int> scriptPasswordLines(String source) {
  final lines = source.split('\n');
  final found = <int>[];
  var promptBefore = false;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (_looksLikePassword(line) || (promptBefore && _sendsLiteral.hasMatch(line))) {
      found.add(i + 1);
    }
    // A password prompt waited for: the literal text sent next is very likely the password.
    if (_waitsForPrompt(line)) {
      promptBefore = true;
    } else if (line.trim().isNotEmpty) {
      promptBefore = false;
    }
  }
  return found;
}

bool _looksLikePassword(String line) =>
    _patterns.any((p) => p.hasMatch(line)) ||
    _later(line, _mysql, _mysqlPassword) ||
    _later(line, _curl, _curlUser) ||
    _urlWithPassword(line);

/// A quoted value of four characters or more (its quote a named group: the patterns it ends have
/// groups of their own before it).
const _quoted = r'''(?<q>['"`])[^'"`\s]{4,}\k<q>''';

/// Each starts at a word's start and reads on through runs that end where the next start could
/// be, so a line is read once.
final _patterns = <RegExp>[
  // const password = 'hunter22', pass: "…", apiKey = `…`, token = '…'
  RegExp(r'''\b(?:pass(?:word|wd)?|pwd?|secret|token|api[_-]?key)\w*\s*[:=]\s*''' + _quoted, caseSensitive: false),
  // sshpass -p 'S3cret'
  RegExp(r'''\bsshpass\s+-p\s*\S{3,}''', caseSensitive: false),
  // PGPASSWORD=S3cret psql …, MYSQL_PWD=…
  RegExp(r'''\b(PGPASSWORD|MYSQL_PWD|REDISCLI_AUTH)=\S{3,}'''),
  // echo 'S3cret' | sudo -S …
  RegExp(r'''\becho\s+''' + _quoted + r'''\s*\|\s*sudo\s+-S\b'''),
];

// mysql -pS3cret, mysql --password=S3cret: the program's name, and after it the option.
final _mysql = RegExp(r'''\bmysql(?:dump)?\b''', caseSensitive: false);
final _mysqlPassword = RegExp(r'''\s(?:-p\S{3,}|--password=\S{3,})''', caseSensitive: false);

// curl -u user:S3cret, curl --user user:S3cret
final _curl = RegExp(r'''\bcurl\b''');
final _curlUser = RegExp(r'''\s(?:-u|--user)\s+['"]?[^\s:'"]+:[^\s'"]{3,}''');

/// Whether [line] has [first] and, anywhere after it, [then]: the first place [first] matches has
/// all the others' text after it, so what follows that one is searched, once.
bool _later(String line, RegExp first, RegExp then) {
  final start = first.firstMatch(line);
  return start != null && then.hasMatch(line.substring(start.end));
}

/// What follows `://` in a URL that carries a password: user, a colon, the password, an at sign.
final _userAndPassword = RegExp(r'''[^\s/:@'"]+:[^\s/@'"]{3,}@''');

/// https://user:S3cret@host: found from each `://`, with a scheme (a letter among the scheme's
/// characters) right before it. (As one pattern it started at every letter of a long word and read
/// to that word's end each time.)
bool _urlWithPassword(String line) {
  for (var at = line.indexOf('://'); at >= 0; at = line.indexOf('://', at + 3)) {
    var hasScheme = false;
    for (var i = at - 1; i >= 0 && _schemeCharacter(line.codeUnitAt(i)); i--) {
      if (_letter(line.codeUnitAt(i))) {
        hasScheme = true;
        break;
      }
    }
    if (hasScheme && _userAndPassword.matchAsPrefix(line, at + 3) != null) return true;
  }
  return false;
}

bool _letter(int c) => (c | 0x20) >= 0x61 && (c | 0x20) <= 0x7a;

bool _digit(int c) => c >= 0x30 && c <= 0x39;

/// A character of a URL's scheme: a letter, a digit, `+`, `.` or `-`.
bool _schemeCharacter(int c) => _letter(c) || _digit(c) || c == 0x2b || c == 0x2e || c == 0x2d;

/// A character of a word, as a regular expression's `\w` has it.
bool _wordCharacter(int c) => _letter(c) || _digit(c) || c == 0x5f;

/// A space, as a regular expression's `\s` has it.
bool _space(int c) =>
    c == 0x20 ||
    (c >= 0x09 && c <= 0x0d) ||
    c == 0xa0 ||
    c == 0x1680 ||
    (c >= 0x2000 && c <= 0x200a) ||
    c == 0x2028 ||
    c == 0x2029 ||
    c == 0x202f ||
    c == 0x205f ||
    c == 0x3000 ||
    c == 0xfeff;

/// Where "wait" stands in [line] from [from] on, in either case; -1 where it does not.
int _indexOfWait(String line, int from) {
  for (var i = from; i + 4 <= line.length; i++) {
    if ((line.codeUnitAt(i) | 0x20) == 0x77 &&
        (line.codeUnitAt(i + 1) | 0x20) == 0x61 &&
        (line.codeUnitAt(i + 2) | 0x20) == 0x69 &&
        (line.codeUnitAt(i + 3) | 0x20) == 0x74) {
      return i;
    }
  }
  return -1;
}

final _promptWord = RegExp(r'''assword|passphrase|PIN''', caseSensitive: false);

/// A line that waits for a password prompt: s.wait('assword'), waitFor(/password:/i)… A call whose
/// name starts with "wait" (the rest of the word, spaces, an opening bracket), and a prompt's word
/// anywhere after it.
bool _waitsForPrompt(String line) {
  var at = _indexOfWait(line, 0);
  while (at >= 0) {
    var i = at + 4;
    while (i < line.length && _wordCharacter(line.codeUnitAt(i))) {
      i++;
    }
    final wordEnd = i;
    while (i < line.length && _space(line.codeUnitAt(i))) {
      i++;
    }
    if (i < line.length && line.codeUnitAt(i) == 0x28) return _promptWord.hasMatch(line.substring(i + 1));
    // Another "wait" inside this word ends at the same place, with the same answer.
    at = _indexOfWait(line, wordEnd);
  }
  return false;
}

/// A line that sends a literal text: s.send('hunter2\n'), session.type("…")
final _sendsLiteral = RegExp(r'''\b(?:send|type|write)\w*\s*\(\s*''' + _quoted);
