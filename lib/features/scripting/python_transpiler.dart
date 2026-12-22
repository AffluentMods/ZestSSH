import 'dart:convert';

import 'package:zestssh/utils/type_name.dart';

/// Compile-time refusal or syntax error from the Python 3 transpiler (6.0 plan item A3).
class PythonTranspileError implements Exception, HasTypeName {
  const PythonTranspileError(this.code, this.message, {this.line});

  final String code;
  final String message;
  final int? line;

  @override
  String get typeName => 'PythonTranspileError';

  @override
  String toString() => line == null ? '$code: $message' : '$code (line $line): $message';
}

/// Modules allowlisted in the ZestSSH Python 3 sandbox.
const Set<String> kAllowedPythonModules = {
  're',
  'json',
  'math',
  'time',
  'os',
  'os.path',
  'csv',
  'datetime',
  'sys',
  'string',
};

/// Builtins refused before the script runs: the dangerous ones, Python 2's, and those the sandbox does not
/// have.
const Set<String> _kRefusedBuiltins = {
  'eval', 'exec', 'compile', '__import__', 'breakpoint', 'raw_input', 'xrange', 'execfile', 'unicode', 'unichr', //
  'reduce', 'input', 'vars', 'globals', 'locals', 'dir', 'hash', 'id', 'bytes', 'bytearray', 'memoryview', //
  'complex', 'frozenset', 'delattr', 'help', 'ascii', 'aiter', 'anext', 'exit', 'quit', 'Ellipsis', 'NotImplemented',
};

/// The builtins there are (`__py.b`, python_runtime.dart).
const Set<String> _kPyBuiltins = {
  'print', 'len', 'range', 'enumerate', 'zip', 'sorted', 'reversed', 'map', 'filter', 'sum', 'min', 'max', 'any', //
  'all', 'abs', 'round', 'divmod', 'pow', 'int', 'float', 'str', 'bool', 'list', 'dict', 'tuple', 'set', 'chr', //
  'ord', 'hex', 'bin', 'oct', 'isinstance', 'issubclass', 'type', 'repr', 'open', 'getattr', 'setattr', 'hasattr', //
  'callable', 'iter', 'next', 'format', 'object', 'super', 'staticmethod', 'classmethod', 'property', '__name__',
};

/// Allowed member names for `from os import ...` (refuse `system`, `popen`, `exec*`, etc. at compile time).
const Set<String> _kAllowedOsExports = {
  'path',
  'sep',
  'linesep',
  'listdir',
  'makedirs',
  'mkdir',
  'remove',
  'unlink',
};

/// Built-in Python exception classes (`__py.b` too).
const Set<String> _kPyExceptions = {
  'BaseException', 'SystemExit', 'KeyboardInterrupt', 'Exception', 'LookupError', 'KeyError', 'IndexError', //
  'ArithmeticError', 'ZeroDivisionError', 'OverflowError', 'ValueError', 'TypeError', 'RuntimeError', //
  'RecursionError', 'NotImplementedError', 'OSError', 'IOError', 'EnvironmentError', 'FileNotFoundError', //
  'FileExistsError', 'PermissionError', 'TimeoutError', 'ConnectionError', 'EOFError', 'AttributeError', //
  'NameError', 'UnboundLocalError', 'StopIteration', 'AssertionError', 'ImportError', 'ModuleNotFoundError', //
  'UnicodeError', 'UnicodeDecodeError', 'UnicodeEncodeError', 'SyntaxError', 'Warning',
};

const Set<String> _kKeywords = {
  'False', 'None', 'True', 'and', 'as', 'assert', 'async', 'await', 'break', 'class', 'continue', 'def', 'del', //
  'elif', 'else', 'except', 'finally', 'for', 'from', 'global', 'if', 'import', 'in', 'is', 'lambda', 'nonlocal', //
  'not', 'or', 'pass', 'raise', 'return', 'try', 'while', 'with', 'yield',
};

/// A Python script as the engine runs it: [js], and for each of its lines the script's own line it came from
/// (0: none), so that an error names the line its author sees.
class PythonProgram {
  const PythonProgram(this.js, this._lines);

  final String js;
  final List<int> _lines;

  /// The script's line that line [jsLine] of [js] came from (both from 1), or null.
  int? lineOf(int? jsLine) {
    if (jsLine == null || jsLine < 1 || jsLine > _lines.length) return null;
    final line = _lines[jsLine - 1];
    return line == 0 ? null : line;
  }

  static final _place = RegExp(r'script\.js:(\d+)(?::\d+)?');

  /// A stack of [js], with the script's own lines in it.
  String? stackOf(String? stack) => stack?.replaceAllMapped(_place, (m) {
        final line = lineOf(int.parse(m[1]!));
        return line == null ? 'script.py' : 'script.py:$line';
      });
}

/// Transpiles a Python 3 script (supported subset) into strict JavaScript targeting
/// `__py` ([pythonRuntimeLayer]) plus `crt` and `zest`.
///
/// Refuses Python 2 syntax, disallowed stdlib/third-party modules, and unsupported dynamic
/// primitives (`eval`, `exec`, `compile`, `__import__`) with line numbers before execution: what is not
/// certainly run as Python runs it is refused, never guessed.
PythonProgram transpilePython(String source) {
  final body = _PythonParser(_PythonLexer(source).tokenize()).parseProgram();
  return _Emitter().program(body);
}

/// The JavaScript of [transpilePython].
String transpilePythonToJs(String source) => transpilePython(source).js;

// =============================================================================
// Lexer
// =============================================================================

enum _TokKind {
  ident,
  number,
  string,
  fstring,
  op,
  newline,
  indent,
  dedent,
  eof,
}

class _Tok {
  const _Tok(this.kind, this.text, this.line, {this.parts});
  final _TokKind kind;
  final String text;
  final int line;

  /// An f-string's parts: text ([String]) and fields ([_FieldSrc]).
  final List<Object>? parts;

  String get shown => switch (kind) {
        _TokKind.newline => 'the end of the line',
        _TokKind.eof => 'the end of the script',
        _TokKind.indent => 'an indented line',
        _TokKind.dedent => 'the end of the block',
        _TokKind.string || _TokKind.fstring => 'a string',
        _ => '"$text"',
      };
}

/// One `{...}` of an f-string, as written.
class _FieldSrc {
  const _FieldSrc(this.source, this.line, this.conversion, this.spec);
  final String source;
  final int line;

  /// '', 'r' or 's'.
  final String conversion;
  final List<Object>? spec;
}

final _kLetter = RegExp(r'[\p{L}\p{Nl}]', unicode: true);
final _kLetterPart = RegExp(r'[\p{L}\p{Nl}\p{Mn}\p{Mc}\p{Nd}\p{Pc}]', unicode: true);

class _PythonLexer {
  _PythonLexer(String raw)
      : _src = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').replaceFirst(RegExp('^\ufeff'), '');

  /// The expression of an f-string's field, which starts at [line].
  _PythonLexer.field(this._src, int line)
      : _line = line,
        _open = [('(', line)],
        _atLineStart = false;

  final String _src;
  var _pos = 0;
  var _line = 1;
  var _atLineStart = true;

  /// The brackets open now, each with its line.
  List<(String, int)> _open = [];
  final _indentStack = <int>[0];

  /// The same indents with a tab counted as one column: where the two disagree, the indent is ambiguous.
  final _altStack = <int>[0];
  final _tokens = <_Tok>[];

  Never _bad(String message, {int? line, String code = 'SyntaxError'}) =>
      throw PythonTranspileError(code, message, line: line ?? _line);

  List<_Tok> tokenize() {
    final field = _open.isNotEmpty;
    while (_pos < _src.length) {
      if (_atLineStart) {
        _handleIndentation();
        continue;
      }
      final ch = _src[_pos];
      if (ch == ' ' || ch == '\t' || ch == '\f') {
        _pos++;
        continue;
      }
      if (ch == '#') {
        while (_pos < _src.length && _src[_pos] != '\n') {
          _pos++;
        }
        continue;
      }
      if (ch == '\\') {
        if (_pos + 1 < _src.length && _src[_pos + 1] == '\n') {
          _pos += 2;
          _line++;
          continue;
        }
        _bad('unexpected character after line continuation character');
      }
      if (ch == '\n') {
        _pos++;
        final nlLine = _line;
        _line++;
        if (_open.isEmpty) {
          if (_tokens.isNotEmpty && _tokens.last.kind != _TokKind.newline) {
            _tokens.add(_Tok(_TokKind.newline, '\n', nlLine));
          }
          _atLineStart = true;
        }
        continue;
      }
      // String prefixes: r, f, u, b (and rf/fr)
      if (_startsString()) {
        _readString();
        continue;
      }
      if (_isDigit(ch) || (ch == '.' && _pos + 1 < _src.length && _isDigit(_src[_pos + 1]))) {
        _readNumber();
        continue;
      }
      if (_isIdentStart(_pos)) {
        _readIdent();
        continue;
      }
      _readOperator();
    }
    if (_open.length > (field ? 1 : 0)) {
      final (bracket, line) = _open.last;
      _bad("'$bracket' was never closed", line: line);
    }
    if (field) {
      _tokens.add(_Tok(_TokKind.eof, '', _line));
      return _tokens;
    }
    if (_tokens.isNotEmpty && _tokens.last.kind != _TokKind.newline) {
      _tokens.add(_Tok(_TokKind.newline, '\n', _line));
    }
    while (_indentStack.length > 1) {
      _indentStack.removeLast();
      _tokens.add(_Tok(_TokKind.dedent, '', _line));
    }
    _tokens.add(_Tok(_TokKind.eof, '', _line));
    return _tokens;
  }

  void _handleIndentation() {
    var col = 0;
    var alt = 0;
    while (_pos < _src.length) {
      final ch = _src[_pos];
      if (ch == ' ') {
        col++;
        alt++;
        _pos++;
      } else if (ch == '\t') {
        col = ((col ~/ 8) + 1) * 8;
        alt++;
        _pos++;
      } else if (ch == '\f') {
        col = 0;
        alt = 0;
        _pos++;
      } else {
        break;
      }
    }
    if (_pos >= _src.length) {
      _atLineStart = false;
      return;
    }
    final next = _src[_pos];
    if (next == '\n') {
      _pos++;
      _line++;
      return; // blank line
    }
    if (next == '#') {
      while (_pos < _src.length && _src[_pos] != '\n') {
        _pos++;
      }
      if (_pos < _src.length && _src[_pos] == '\n') {
        _pos++;
        _line++;
      }
      return; // comment-only line
    }
    _atLineStart = false;
    void consistent(bool yes) {
      if (!yes) _bad('inconsistent use of tabs and spaces in indentation', code: 'IndentationError');
    }

    if (col > _indentStack.last) {
      consistent(alt > _altStack.last);
      _indentStack.add(col);
      _altStack.add(alt);
      _tokens.add(_Tok(_TokKind.indent, '', _line));
    } else {
      while (_indentStack.length > 1 && _indentStack.last > col) {
        _indentStack.removeLast();
        _altStack.removeLast();
        _tokens.add(_Tok(_TokKind.dedent, '', _line));
      }
      if (_indentStack.last != col) {
        _bad('unindent does not match any outer indentation level', code: 'IndentationError');
      }
      consistent(alt == _altStack.last);
    }
  }

  bool _startsString() {
    final ch = _src[_pos];
    if (ch == '"' || ch == "'") return true;
    if (!'rRfFuUbB'.contains(ch)) return false;
    var end = _pos + 1;
    if (end < _src.length && 'rRfFbB'.contains(_src[end])) end++;
    return end < _src.length && (_src[end] == '"' || _src[end] == "'");
  }

  bool _closes(String quote, bool triple) => _src.startsWith(triple ? quote * 3 : quote, _pos);

  void _readString() {
    final startLine = _line;
    var prefix = '';
    while (_src[_pos] != '"' && _src[_pos] != "'") {
      prefix += _src[_pos].toLowerCase();
      _pos++;
    }
    if (prefix.contains('b')) {
      _bad('Python bytes literals (b"...") are not supported in the ZestSSH sandbox; use str.', code: 'not_supported');
    }
    if (!const {'', 'r', 'f', 'u', 'rf', 'fr'}.contains(prefix)) _bad('invalid string prefix "$prefix"');
    final raw = prefix.contains('r');
    final quote = _src[_pos];
    final triple = _src.startsWith(quote * 3, _pos);
    _pos += triple ? 3 : 1;
    if (prefix.contains('f')) {
      _tokens.add(_Tok(_TokKind.fstring, '', startLine, parts: _fParts(quote, triple, raw, startLine)));
      return;
    }
    final buf = StringBuffer();
    while (!_closes(quote, triple)) {
      _stringChar(buf, raw, triple, startLine);
    }
    _pos += triple ? 3 : 1;
    _tokens.add(_Tok(_TokKind.string, buf.toString(), startLine));
  }

  /// One character of a string, its escape read.
  void _stringChar(StringBuffer buf, bool raw, bool triple, int startLine) {
    if (_pos >= _src.length) _bad('unterminated string literal', line: startLine);
    final c = _src[_pos++];
    if (c == '\n') {
      if (!triple) _bad('unterminated string literal', line: startLine);
      _line++;
    }
    if (c != '\\') {
      buf.write(c);
      return;
    }
    if (_pos >= _src.length) _bad('unterminated string literal', line: startLine);
    final next = _src[_pos++];
    if (raw) {
      if (next == '\n') _line++;
      buf
        ..write('\\')
        ..write(next);
      return;
    }
    switch (next) {
      case '\n':
        _line++;
      case 'n':
        buf.write('\n');
      case 'r':
        buf.write('\r');
      case 't':
        buf.write('\t');
      case 'a':
        buf.write('\x07');
      case 'b':
        buf.write('\b');
      case 'f':
        buf.write('\f');
      case 'v':
        buf.write('\v');
      case '\\' || "'" || '"':
        buf.write(next);
      case 'x':
        buf.writeCharCode(_hex(2, 'x'));
      case 'u':
        buf.writeCharCode(_hex(4, 'u'));
      case 'U':
        final code = _hex(8, 'U');
        if (code > 0x10ffff) _bad('illegal Unicode character');
        buf.writeCharCode(code);
      case 'N':
        _bad('Named characters (\\N{...}) are not supported here; write the character, or \\u and its number.',
            code: 'not_supported');
      default:
        if ('01234567'.contains(next)) {
          var digits = next;
          while (digits.length < 3 && _pos < _src.length && '01234567'.contains(_src[_pos])) {
            digits += _src[_pos++];
          }
          final code = int.parse(digits, radix: 8);
          if (code > 255) _bad('invalid octal escape sequence');
          buf.writeCharCode(code);
        } else {
          // (Not an escape: both characters stay, as in Python.)
          buf
            ..write('\\')
            ..write(next);
        }
    }
  }

  int _hex(int digits, String kind) {
    final text = _pos + digits <= _src.length ? _src.substring(_pos, _pos + digits) : '';
    if (!RegExp('^[0-9a-fA-F]{$digits}\$').hasMatch(text)) _bad('truncated \\$kind escape');
    _pos += digits;
    return int.parse(text, radix: 16);
  }

  /// An f-string's parts up to its closing quote; with [inSpec], a format spec's, up to its closing brace.
  List<Object> _fParts(String quote, bool triple, bool raw, int startLine, {bool inSpec = false}) {
    final parts = <Object>[];
    final text = StringBuffer();
    void endText() {
      if (text.isNotEmpty) parts.add(text.toString());
      text.clear();
    }

    while (true) {
      if (_pos >= _src.length) _bad('unterminated f-string literal', line: startLine);
      if (_closes(quote, triple)) {
        if (inSpec) _bad("f-string: expecting '}'");
        _pos += triple ? 3 : 1;
        endText();
        return parts;
      }
      final c = _src[_pos];
      if (c == '}' && inSpec) {
        endText();
        return parts;
      }
      if (c == '{') {
        if (!inSpec && _src.startsWith('{{', _pos)) {
          text.write('{');
          _pos += 2;
          continue;
        }
        endText();
        _field(parts, quote, triple, raw, startLine, inSpec);
        continue;
      }
      if (c == '}') {
        if (!_src.startsWith('}}', _pos)) _bad("f-string: single '}' is not allowed");
        text.write('}');
        _pos += 2;
        continue;
      }
      // A backslash before a brace is one, raw or not, and the brace is still a brace.
      if (c == '\\' && (_src.startsWith('{', _pos + 1) || _src.startsWith('}', _pos + 1))) {
        text.write(c);
        _pos++;
        continue;
      }
      _stringChar(text, raw, triple, startLine);
    }
  }

  void _field(List<Object> parts, String quote, bool triple, bool raw, int startLine, bool inSpec) {
    final line = _line;
    _pos++; // {
    final start = _pos;
    var depth = 0;
    // The expression ends at a !, : or } outside its brackets and strings.
    while (true) {
      if (_pos >= _src.length) _bad("f-string: expecting '}'", line: startLine);
      final c = _src[_pos];
      if (c == '\n') {
        if (!triple) _bad("f-string: expecting '}'", line: startLine);
        _line++;
      }
      if (depth == 0 && _closes(quote, triple)) _bad("f-string: expecting '}'", line: startLine);
      if (c == '"' || c == "'") {
        final q = _src.startsWith(c * 3, _pos) ? c * 3 : c;
        final end = _endOfNested(_pos + q.length, q);
        if (end < 0) _bad("f-string: expecting '}'", line: startLine);
        _line += '\n'.allMatches(_src.substring(_pos, end)).length;
        _pos = end;
        continue;
      }
      if (c == '#') _bad("f-string expression part cannot include '#'");
      if (c == '(' || c == '[' || c == '{') depth++;
      if (depth > 0 && (c == ')' || c == ']' || c == '}')) {
        depth--;
        _pos++;
        continue;
      }
      if (depth == 0) {
        if (c == '}' || c == ':') break;
        if (c == '!' && !_src.startsWith('!=', _pos)) break;
      }
      _pos++;
    }
    var source = _src.substring(start, _pos);
    // {x=}: the text of it, then its repr.
    final shown = RegExp(r'^(.*[^=!<>])=\s*$', dotAll: true).firstMatch(source);
    var conversion = '';
    if (shown != null) {
      parts.add(source);
      source = shown[1]!;
      conversion = 'r';
    }
    if (_src[_pos] == '!') {
      final m = RegExp(r'!([rs])\s*(?=[:}])').matchAsPrefix(_src, _pos);
      if (m == null) _bad('f-string: only the conversions !r and !s are supported', code: 'not_supported');
      conversion = m[1]!;
      _pos = m.end;
    }
    List<Object>? spec;
    if (_src[_pos] == ':') {
      if (inSpec) _bad('f-string: expressions nested too deeply');
      _pos++;
      spec = _fParts(quote, triple, raw, startLine, inSpec: true);
      if (shown != null && conversion == 'r' && spec.isNotEmpty) conversion = '';
    }
    if (_pos >= _src.length || _src[_pos] != '}') _bad("f-string: expecting '}'", line: startLine);
    _pos++;
    if (source.trim().isEmpty) _bad("f-string: valid expression required before '}'", line: line);
    parts.add(_FieldSrc(source, line, conversion, spec));
  }

  /// Where a string inside an f-string's field, whose text starts at [at], ends (past its [quote]), or -1.
  int _endOfNested(int at, String quote) {
    for (var i = at; i < _src.length; i++) {
      if (_src[i] == '\\') {
        i++;
      } else if (_src.startsWith(quote, i)) {
        return i + quote.length;
      } else if (_src[i] == '\n' && quote.length == 1) {
        return -1;
      }
    }
    return -1;
  }

  static final _number = RegExp(r'0[xX](?:_?[0-9a-fA-F])+|0[oO](?:_?[0-7])+|0[bB](?:_?[01])+'
      r'|(?:\d(?:_?\d)*)?\.\d(?:_?\d)*(?:[eE][+-]?\d(?:_?\d)*)?|\d(?:_?\d)*\.?(?:[eE][+-]?\d(?:_?\d)*)?');

  void _readNumber() {
    final m = _number.matchAsPrefix(_src, _pos)!;
    final text = m[0]!.replaceAll('_', '');
    _pos = m.end;
    if (_pos < _src.length && _isIdentStart(_pos)) {
      final tail = _src[_pos].toLowerCase();
      if (tail == 'j') _bad('Complex numbers are not supported.', code: 'not_supported');
      if (tail == 'l') _bad('Python 2 long numbers (10L) are not supported; write 10 (Python 3).', code: 'not_supported');
      _bad('invalid decimal literal');
    }
    if (RegExp(r'^0\d*[1-9]\d*$').hasMatch(text)) {
      _bad('leading zeros in decimal integer literals are not permitted; use an 0o prefix for octal integers');
    }
    _tokens.add(_Tok(_TokKind.number, text, _line));
  }

  void _readIdent() {
    final start = _pos;
    while (_pos < _src.length && _isIdentPart(_pos)) {
      _pos++;
    }
    _tokens.add(_Tok(_TokKind.ident, _src.substring(start, _pos), _line));
  }

  void _readOperator() {
    final c = _src[_pos];
    for (final op in const ['//=', '**=', '<<=', '>>=', '...']) {
      if (_src.startsWith(op, _pos)) {
        _pos += 3;
        _tokens.add(_Tok(_TokKind.op, op, _line));
        return;
      }
    }
    final t2 = _pos + 2 <= _src.length ? _src.substring(_pos, _pos + 2) : '';
    if (t2 == '<>') {
      _bad('Python 2 operator "<>" is not supported; use "!=" (Python 3).', code: 'not_supported');
    }
    if (const {'//', '**', '==', '!=', '<=', '>=', '+=', '-=', '*=', '/=', '%=', '|=', '&=', '^=', '<<', '>>', '->', ':='}
        .contains(t2)) {
      _pos += 2;
      _tokens.add(_Tok(_TokKind.op, t2, _line));
      return;
    }
    if (c == '`') {
      _bad('Python 2 backquotes are not supported; use repr(...) (Python 3).', code: 'not_supported');
    }
    if (!'()[]{}:,.;=+-*/%&|^~<>@'.contains(c)) {
      final rune = _src.substring(_pos).runes.first;
      _bad("invalid character '${String.fromCharCode(rune)}' (U+${rune.toRadixString(16).toUpperCase().padLeft(4, '0')})");
    }
    if (c == '(' || c == '[' || c == '{') _open.add((c, _line));
    if (c == ')' || c == ']' || c == '}') {
      final want = c == ')' ? '(' : (c == ']' ? '[' : '{');
      if (_open.isEmpty) _bad("unmatched '$c'");
      if (_open.last.$1 != want) _bad("closing parenthesis '$c' does not match opening parenthesis '${_open.last.$1}'");
      _open.removeLast();
    }
    _pos++;
    _tokens.add(_Tok(_TokKind.op, c, _line));
  }

  static bool _isDigit(String c) => c.codeUnitAt(0) >= 0x30 && c.codeUnitAt(0) <= 0x39;

  bool _isIdentStart(int at) {
    final u = _src.codeUnitAt(at);
    if (u > 0x7f) return _kLetter.matchAsPrefix(_src, at) != null;
    return (u >= 0x41 && u <= 0x5a) || (u >= 0x61 && u <= 0x7a) || u == 0x5f;
  }

  bool _isIdentPart(int at) =>
      _isDigit(_src[at]) ||
      _isIdentStart(at) ||
      (_src.codeUnitAt(at) > 0x7f && _kLetterPart.matchAsPrefix(_src, at) != null);
}

// =============================================================================
// Syntax tree
// =============================================================================

sealed class _Ex {
  const _Ex(this.line);
  final int line;
}

class _Name extends _Ex {
  const _Name(super.line, this.id);
  final String id;
}

/// None, True, False or a number, as JavaScript.
class _Lit extends _Ex {
  const _Lit(super.line, this.js);
  final String js;
}

/// A string: its parts are text ([String]) and fields ([_Field]).
class _StrEx extends _Ex {
  const _StrEx(super.line, this.parts);
  final List<Object> parts;
}

class _Field {
  const _Field(this.value, this.conversion, this.spec);
  final _Ex value;
  final String conversion;
  final _StrEx? spec;
}

enum _SeqKind { list, tuple, set }

class _Seq extends _Ex {
  const _Seq(super.line, this.kind, this.items);
  final _SeqKind kind;
  final List<_Ex> items;
}

/// The items between brackets, and whether there was a comma (only between the parser's own calls).
class _Items extends _Ex {
  const _Items(super.line, this.items, this.comma);
  final List<_Ex> items;
  final bool comma;
}

class _DictEx extends _Ex {
  const _DictEx(super.line, this.pairs);

  /// A null key: `**value`.
  final List<(_Ex?, _Ex)> pairs;
}

class _Star extends _Ex {
  const _Star(super.line, this.value);
  final _Ex value;
}

class _Bin extends _Ex {
  const _Bin(super.line, this.fn, this.a, this.b);
  final String fn;
  final _Ex a;
  final _Ex b;
}

class _Un extends _Ex {
  const _Un(super.line, this.fn, this.a);
  final String fn;
  final _Ex a;
}

class _Logic extends _Ex {
  const _Logic(super.line, this.a, this.b, {required this.and});
  final bool and;
  final _Ex a;
  final _Ex b;
}

class _Cmp extends _Ex {
  const _Cmp(super.line, this.first, this.rest);
  final _Ex first;
  final List<(String, _Ex)> rest;
}

class _Cond extends _Ex {
  const _Cond(super.line, this.test, this.yes, this.no);
  final _Ex test;
  final _Ex yes;
  final _Ex no;
}

class _Attr extends _Ex {
  const _Attr(super.line, this.of, this.name);
  final _Ex of;
  final String name;
}

class _Sub extends _Ex {
  const _Sub(super.line, this.of, this.index);
  final _Ex of;
  final _Ex index;
}

class _SliceEx extends _Ex {
  const _SliceEx(super.line, this.start, this.stop, this.step);
  final _Ex? start;
  final _Ex? stop;
  final _Ex? step;
}

class _Call extends _Ex {
  const _Call(super.line, this.fn, this.args, this.named);
  final _Ex fn;
  final List<_Ex> args;

  /// A null name: `**value`.
  final List<(String?, _Ex)> named;
}

class _Lambda extends _Ex {
  const _Lambda(super.line, this.params, this.body);
  final _Params params;
  final _Ex body;
}

class _Walrus extends _Ex {
  const _Walrus(super.line, this.name, this.value);
  final String name;
  final _Ex value;
}

enum _CompKind { list, set, dict, generator }

class _Comp extends _Ex {
  const _Comp(super.line, this.kind, this.element, this.value, this.clauses);
  final _CompKind kind;
  final _Ex element;

  /// A dict comprehension's value.
  final _Ex? value;
  final List<_CompFor> clauses;
}

class _CompFor {
  const _CompFor(this.target, this.over, this.ifs);
  final _Ex target;
  final _Ex over;
  final List<_Ex> ifs;
}

class _Params {
  final names = <String>[];
  var positionalOnly = 0;
  final defaults = <_Ex>[];
  String? star;
  final keywordOnly = <(String, _Ex?)>[];
  String? doubleStar;

  /// Every name, in the order the function's body is given them.
  Iterable<String> get all => [
        ...names,
        if (star != null) star!,
        for (final (name, _) in keywordOnly) name,
        if (doubleStar != null) doubleStar!,
      ];
}

sealed class _St {
  const _St(this.line);
  final int line;
}

class _ExprSt extends _St {
  const _ExprSt(super.line, this.value);
  final _Ex value;
}

class _Assign extends _St {
  const _Assign(super.line, this.targets, this.value);
  final List<_Ex> targets;
  final _Ex value;
}

/// `x: int`, with no value: it only makes the name local.
class _Declared extends _St {
  const _Declared(super.line, this.target);
  final _Ex target;
}

class _Aug extends _St {
  const _Aug(super.line, this.target, this.fn, this.value);
  final _Ex target;
  final String fn;
  final _Ex value;
}

class _Del extends _St {
  const _Del(super.line, this.targets);
  final List<_Ex> targets;
}

class _Return extends _St {
  const _Return(super.line, this.value);
  final _Ex? value;
}

class _Raise extends _St {
  const _Raise(super.line, this.value, this.cause);
  final _Ex? value;
  final _Ex? cause;
}

/// `break` or `continue`.
class _Jump extends _St {
  const _Jump(super.line, this.word);
  final String word;
}

class _Pass extends _St {
  const _Pass(super.line);
}

/// `global` or `nonlocal`.
class _Outer extends _St {
  const _Outer(super.line, this.names, {required this.global});
  final List<String> names;
  final bool global;
}

class _Import extends _St {
  const _Import(super.line, this.module, this.name);
  final String module;
  final String name;
}

class _FromImport extends _St {
  const _FromImport(super.line, this.module, this.names);
  final String module;
  final List<(String, String)> names;
}

class _Assert extends _St {
  const _Assert(super.line, this.test, this.message);
  final _Ex test;
  final _Ex? message;
}

class _If extends _St {
  const _If(super.line, this.test, this.body, this.orElse);
  final _Ex test;
  final List<_St> body;
  final List<_St> orElse;
}

class _While extends _St {
  const _While(super.line, this.test, this.body, this.orElse);
  final _Ex test;
  final List<_St> body;
  final List<_St> orElse;
}

class _For extends _St {
  const _For(super.line, this.target, this.over, this.body, this.orElse);
  final _Ex target;
  final _Ex over;
  final List<_St> body;
  final List<_St> orElse;
}

class _Def extends _St {
  const _Def(super.line, this.name, this.params, this.body, this.decorators);
  final String name;
  final _Params params;
  final List<_St> body;
  final List<_Ex> decorators;
}

class _Class extends _St {
  const _Class(super.line, this.name, this.base, this.body, this.decorators);
  final String name;
  final _Ex? base;
  final List<_St> body;
  final List<_Ex> decorators;
}

class _Handler {
  const _Handler(this.line, this.type, this.name, this.body);
  final int line;
  final _Ex? type;
  final String? name;
  final List<_St> body;
}

class _Try extends _St {
  const _Try(super.line, this.body, this.handlers, this.orElse, this.last);
  final List<_St> body;
  final List<_Handler> handlers;
  final List<_St> orElse;
  final List<_St>? last;
}

class _With extends _St {
  const _With(super.line, this.context, this.target, this.body);
  final _Ex context;
  final _Ex? target;
  final List<_St> body;
}

// =============================================================================
// Parser
// =============================================================================

class _PythonParser {
  _PythonParser(this._tokens);

  final List<_Tok> _tokens;
  var _i = 0;
  var _functions = 0;
  var _loops = 0;

  /// In a `try` whose handlers take an ImportError (or in one of those handlers): a module that is not there is
  /// that error as it runs, as the script expects.
  var _importTried = 0;

  _Tok get _cur => _tokens[_i < _tokens.length ? _i : _tokens.length - 1];
  _Tok _peek(int offset) => _tokens[(_i + offset).clamp(0, _tokens.length - 1)];
  _Tok _next() => _tokens[_i < _tokens.length ? _i++ : _tokens.length - 1];

  Never _bad(String message, {int? line, String code = 'SyntaxError'}) =>
      throw PythonTranspileError(code, message, line: line ?? _cur.line);

  bool _at(_TokKind kind, [String? text]) => _cur.kind == kind && (text == null || _cur.text == text);
  bool _op(String text) => _at(_TokKind.op, text);
  bool _word(String text) => _at(_TokKind.ident, text);

  bool _matchOp(String text) {
    if (!_op(text)) return false;
    _i++;
    return true;
  }

  bool _matchWord(String text) {
    if (!_word(text)) return false;
    _i++;
    return true;
  }

  void _expectOp(String text) {
    if (!_matchOp(text)) _bad("expected '$text', found ${_cur.shown}");
  }

  String _name() {
    if (!_at(_TokKind.ident) || _kKeywords.contains(_cur.text)) _bad('expected a name, found ${_cur.shown}');
    return _next().text;
  }

  // ---- Statements ----

  List<_St> parseProgram() {
    final out = <_St>[];
    while (!_at(_TokKind.eof)) {
      if (_at(_TokKind.newline)) {
        _i++;
        continue;
      }
      if (_at(_TokKind.indent)) _bad('unexpected indent', code: 'IndentationError');
      _statement(out);
    }
    return out;
  }

  List<_St> _suite() {
    _expectOp(':');
    final out = <_St>[];
    if (_at(_TokKind.newline)) {
      final line = _cur.line;
      _i++;
      if (!_at(_TokKind.indent)) _bad('expected an indented block after line $line', code: 'IndentationError');
      _i++;
      while (!_at(_TokKind.dedent) && !_at(_TokKind.eof)) {
        if (_at(_TokKind.indent)) _bad('unexpected indent', code: 'IndentationError');
        _statement(out);
      }
      if (_at(_TokKind.dedent)) _i++;
      return out;
    }
    // Single-line suite (e.g. `if x: return 1`)
    _simpleStatements(out);
    return out;
  }

  void _statement(List<_St> out) {
    final line = _cur.line;
    if (_at(_TokKind.ident)) {
      switch (_cur.text) {
        case 'if':
          _i++;
          out.add(_ifRest(line));
          return;
        case 'while':
          _i++;
          final test = _namedExpr();
          final body = _loopBody();
          out.add(_While(line, test, body, _elseSuite()));
          return;
        case 'for':
          _i++;
          final target = _targetList();
          if (!_matchWord('in')) _bad("expected 'in', found ${_cur.shown}");
          final over = _exprList();
          final body = _loopBody();
          out.add(_For(line, target, over, body, _elseSuite()));
          return;
        case 'def':
          out.add(_def(const []));
          return;
        case 'class':
          out.add(_class(const []));
          return;
        case 'try':
          out.add(_try());
          return;
        case 'with':
          _i++;
          out.add(_with(line));
          return;
        case 'async':
          _bad('async/await syntax is not supported in ZestSSH Python scripts; crt.* calls block synchronously.',
              code: 'not_supported');
        case 'match' when _startsMatch():
          _bad('match statements are not supported in this Python subset; use if and elif.', code: 'not_supported');
      }
    }
    if (_op('@')) {
      final decorators = <_Ex>[];
      while (_matchOp('@')) {
        decorators.add(_namedExpr());
        if (!_at(_TokKind.newline)) _bad('invalid syntax: ${_cur.shown} is not expected here');
        _i++;
      }
      if (_word('def')) {
        out.add(_def(decorators));
      } else if (_word('class')) {
        out.add(_class(decorators));
      } else {
        _bad('expected a function or a class after a decorator, found ${_cur.shown}');
      }
      return;
    }
    _simpleStatements(out);
  }

  /// `match subject:` (match is a name everywhere else).
  bool _startsMatch() {
    final next = _peek(1);
    if (next.kind == _TokKind.newline || next.kind == _TokKind.op && !const {'(', '[', '{', '-'}.contains(next.text)) {
      return false;
    }
    var at = _i + 1;
    while (_tokens[at].kind != _TokKind.newline && _tokens[at].kind != _TokKind.eof) {
      at++;
    }
    return _tokens[at - 1].text == ':' && _tokens[at - 1].kind == _TokKind.op;
  }

  List<_St> _loopBody() {
    _loops++;
    final body = _suite();
    _loops--;
    return body;
  }

  List<_St> _elseSuite() => _matchWord('else') ? _suite() : const [];

  _If _ifRest(int line) {
    final test = _namedExpr();
    final body = _suite();
    final next = _cur.line;
    if (_matchWord('elif')) return _If(line, test, body, [_ifRest(next)]);
    return _If(line, test, body, _elseSuite());
  }

  void _simpleStatements(List<_St> out) {
    while (true) {
      _small(out);
      if (!_matchOp(';')) break;
      if (_at(_TokKind.newline)) break;
    }
    if (_at(_TokKind.newline)) {
      _i++;
      return;
    }
    if (_at(_TokKind.eof)) return;
    final before = _tokens[_i - 1];
    if (before.kind == _TokKind.ident && before.text == 'print') _printStatement();
    if (before.kind == _TokKind.ident && before.text == 'exec') {
      _bad('Python 2 exec statement is not supported.', code: 'not_supported');
    }
    _bad('invalid syntax: ${_cur.shown} is not expected here');
  }

  Never _printStatement() =>
      _bad('Python 2 print statement is not supported; use print(...) (Python 3).', code: 'not_supported');

  bool get _statementEnds => _at(_TokKind.newline) || _at(_TokKind.eof) || _op(';');

  void _small(List<_St> out) {
    final line = _cur.line;
    if (_at(_TokKind.ident)) {
      switch (_cur.text) {
        case 'pass':
          _i++;
          out.add(_Pass(line));
          return;
        case 'break' || 'continue':
          final word = _next().text;
          if (_loops == 0) _bad("'$word' outside loop", line: line);
          out.add(_Jump(line, word));
          return;
        case 'return':
          _i++;
          if (_functions == 0) _bad("'return' outside function", line: line);
          out.add(_Return(line, _statementEnds ? null : _exprList()));
          return;
        case 'raise':
          _i++;
          if (_statementEnds) {
            out.add(_Raise(line, null, null));
            return;
          }
          final value = _expr();
          if (_op(',')) {
            _bad('Python 2 syntax "raise Type, message" is not supported; use raise Type(message).', code: 'not_supported');
          }
          out.add(_Raise(line, value, _matchWord('from') ? _expr() : null));
          return;
        case 'assert':
          _i++;
          final test = _expr();
          out.add(_Assert(line, test, _matchOp(',') ? _expr() : null));
          return;
        case 'import':
          _i++;
          do {
            _importOne(out, line);
          } while (_matchOp(','));
          return;
        case 'from':
          _i++;
          _fromImport(out, line);
          return;
        case 'global' || 'nonlocal':
          final global = _next().text == 'global';
          final names = <String>[];
          do {
            names.add(_name());
          } while (_matchOp(','));
          out.add(_Outer(line, names, global: global));
          return;
        case 'del':
          _i++;
          final targets = <_Ex>[];
          do {
            if (_statementEnds) break;
            targets.add(_target(_postfix(), del: true));
          } while (_matchOp(','));
          if (targets.isEmpty) _bad('expected what to delete');
          out.add(_Del(line, targets));
          return;
        case 'print' when _peek(1).kind == _TokKind.newline || _peek(1).kind == _TokKind.eof:
          _printStatement();
      }
    }

    final first = _exprList(stars: true);
    if (_matchOp(':')) {
      // An annotation: `x: int = 1`. (What it says is for readers and tools: it is not run.)
      _expr();
      if (_matchOp('=')) {
        out.add(_Assign(line, [_target(first)], _exprList(stars: true)));
      } else {
        out.add(_Declared(line, _target(first)));
      }
      return;
    }
    if (_op('=')) {
      final targets = <_Ex>[];
      var value = first;
      while (_matchOp('=')) {
        targets.add(_target(value));
        value = _exprList(stars: true);
      }
      out.add(_Assign(line, targets, value));
      return;
    }
    // Augmented assignment (+=, -=, *=, /=, //=, %=, **=, |=, &=, ^=, <<=, >>=)
    const augOps = {
      '+=': 'add',
      '-=': 'sub',
      '*=': 'mul',
      '/=': 'truediv',
      '//=': 'floordiv',
      '%=': 'mod',
      '**=': 'pow',
      '|=': 'bitOr',
      '&=': 'bitAnd',
      '^=': 'bitXor',
      '<<=': 'lshift',
      '>>=': 'rshift',
    };
    if (_at(_TokKind.op) && augOps.containsKey(_cur.text)) {
      final fn = augOps[_next().text]!;
      if (first is! _Name && first is! _Attr && first is! _Sub) {
        _bad('illegal expression for augmented assignment', line: line);
      }
      out.add(_Aug(line, first, fn, _exprList()));
      return;
    }
    _noStars(first);
    out.add(_ExprSt(line, first));
  }

  void _noStars(_Ex ex) {
    if (ex is _Star) _bad("can't use starred expression here", line: ex.line);
  }

  Never _yieldRefused() => _bad('Generators (yield) are not supported in this Python subset; build a list and return it.',
      code: 'not_supported');

  /// [ex] as something assigned to (or deleted).
  _Ex _target(_Ex ex, {bool del = false}) {
    switch (ex) {
      case _Name() || _Attr() || _Sub():
        return ex;
      case _Seq(kind: _SeqKind.list || _SeqKind.tuple, :final items):
        if (items.whereType<_Star>().length > (del ? 0 : 1)) {
          _bad(del ? 'cannot delete starred' : 'multiple starred expressions in assignment', line: ex.line);
        }
        for (final item in items) {
          _target(item is _Star ? item.value : item, del: del);
        }
        return ex;
      case _Star():
        _bad('starred assignment target must be in a list or tuple', line: ex.line);
      default:
        _bad('cannot ${del ? 'delete' : 'assign to'} this expression', line: ex.line);
    }
  }

  String _dotted() {
    final parts = [_name()];
    while (_matchOp('.')) {
      parts.add(_name());
    }
    return parts.join('.');
  }

  void _allowed(String module, int line) {
    if (kAllowedPythonModules.contains(module) || _importTried > 0) return;
    throw PythonTranspileError(
      'ImportError',
      "Module '$module' is not allowed in the ZestSSH Python sandbox (allowed: ${kAllowedPythonModules.join(', ')}).",
      line: line,
    );
  }

  void _importOne(List<_St> out, int line) {
    final module = _dotted();
    _allowed(module, line);
    if (_matchWord('as')) {
      out.add(_Import(line, module, _name()));
      return;
    }
    final top = module.split('.').first;
    out.add(_Import(line, kAllowedPythonModules.contains(module) ? top : module, top));
  }

  void _fromImport(List<_St> out, int line) {
    if (_op('.') || _op('...')) _bad('Relative imports are not supported: a script is one file.', code: 'not_supported');
    final module = _dotted();
    if (module != '__future__') _allowed(module, line);
    if (!_matchWord('import')) _bad("expected 'import', found ${_cur.shown}");
    if (_op('*')) {
      _bad('from $module import * is not supported; import the names you use.', code: 'not_supported');
    }
    final names = <(String, String)>[];
    final parens = _matchOp('(');
    do {
      if (parens && _op(')')) break;
      final name = _name();
      if (module == 'os' && _importTried == 0 && !_kAllowedOsExports.contains(name)) {
        throw PythonTranspileError(
          'ImportError',
          "os.$name is not allowed in the ZestSSH Python sandbox (allowed os exports: ${_kAllowedOsExports.join(', ')}).",
          line: line,
        );
      }
      names.add((name, _matchWord('as') ? _name() : name));
    } while (_matchOp(','));
    if (parens) _expectOp(')');
    if (module == '__future__') {
      // What these turn on is how Python 3 is.
      const known = {
        'print_function', 'division', 'absolute_import', 'unicode_literals', 'annotations', 'generators', //
        'generator_stop', 'nested_scopes', 'with_statement',
      };
      for (final (name, _) in names) {
        if (!known.contains(name)) _bad('future feature $name is not defined', line: line);
      }
      return;
    }
    out.add(_FromImport(line, module, names));
  }

  _Params _params(String close, {required bool annotated}) {
    final p = _Params();
    var starred = false;
    String one() {
      final name = _name();
      if (p.all.contains(name)) _bad("duplicate argument '$name' in function definition");
      if (annotated && _matchOp(':')) _expr();
      return name;
    }

    while (!_op(close)) {
      if (_matchOp('**')) {
        p.doubleStar = one();
        _matchOp(',');
        if (!_op(close)) _bad('arguments cannot follow var-keyword argument');
        break;
      } else if (_matchOp('*')) {
        if (starred) _bad('* argument may appear only once');
        starred = true;
        if (!_op(',')) p.star = one();
      } else if (_matchOp('/')) {
        if (starred || p.positionalOnly > 0 || p.names.isEmpty) _bad('/ is not expected here');
        p.positionalOnly = p.names.length;
      } else {
        final name = one();
        final value = _matchOp('=') ? _expr() : null;
        if (starred) {
          p.keywordOnly.add((name, value));
        } else {
          if (value == null && p.defaults.isNotEmpty) _bad('non-default argument follows default argument');
          p.names.add(name);
          if (value != null) p.defaults.add(value);
        }
      }
      if (!_matchOp(',')) break;
    }
    return p;
  }

  _Def _def(List<_Ex> decorators) {
    final line = _next().line;
    final name = _name();
    _expectOp('(');
    final params = _params(')', annotated: true);
    _expectOp(')');
    if (_matchOp('->')) _expr();
    final loops = _loops;
    _loops = 0;
    _functions++;
    final body = _suite();
    _functions--;
    _loops = loops;
    return _Def(line, name, params, body, decorators);
  }

  _Class _class(List<_Ex> decorators) {
    final line = _next().line;
    final name = _name();
    _Ex? base;
    if (_matchOp('(')) {
      while (!_op(')')) {
        if (_at(_TokKind.ident) && _peek(1).kind == _TokKind.op && _peek(1).text == '=') {
          _bad(
              _cur.text == 'metaclass'
                  ? 'Custom metaclasses are not supported in the ZestSSH Python sandbox.'
                  : 'Class arguments are not supported in the ZestSSH Python sandbox.',
              code: 'not_supported');
        }
        if (base != null) {
          _bad('A class with more than one base is not supported in this Python subset.', code: 'not_supported');
        }
        base = _expr();
        if (!_matchOp(',')) break;
      }
      _expectOp(')');
    }
    final (loops, functions) = (_loops, _functions);
    _loops = 0;
    _functions = 0;
    final body = _suite();
    _loops = loops;
    _functions = functions;
    return _Class(line, name, base, body, decorators);
  }

  _Try _try() {
    final line = _next().line;
    // (Whether a handler takes an ImportError is known only once they are read: the body is read again where
    // none does.)
    final start = _i;
    _importTried++;
    final result = _tryRest(line);
    _importTried--;
    if (_importTried > 0 || result.handlers.any((h) => _takesImportError(h.type))) return result;
    _i = start;
    return _tryRest(line);
  }

  _Try _tryRest(int line) {
    final body = _suite();
    final handlers = <_Handler>[];
    while (_word('except')) {
      final at = _next().line;
      if (_op('*')) _bad('except* is not supported in this Python subset.', code: 'not_supported');
      _Ex? type;
      String? name;
      if (!_op(':')) {
        type = _expr();
        if (_op(',')) {
          _bad('Python 2 syntax "except Type, e:" is not supported; use "except Type as e:".', code: 'not_supported');
        }
        if (_matchWord('as')) name = _name();
      }
      if (handlers.isNotEmpty && handlers.last.type == null) _bad("default 'except:' must be last", line: at);
      handlers.add(_Handler(at, type, name, _suite()));
    }
    final orElse = handlers.isEmpty ? const <_St>[] : _elseSuite();
    final last = _matchWord('finally') ? _suite() : null;
    if (handlers.isEmpty && last == null) _bad("expected 'except' or 'finally' block");
    return _Try(line, body, handlers, orElse, last);
  }

  static bool _takesImportError(_Ex? type) => switch (type) {
        null => true,
        _Name(:final id) => const {'ImportError', 'ModuleNotFoundError', 'Exception', 'BaseException'}.contains(id),
        _Seq(:final items) => items.any(_takesImportError),
        _ => false,
      };

  _St _with(int line) {
    final items = <(_Ex, _Ex?)>[];
    // `with (open(a) as f, open(b) as g):`
    final parens = _op('(') && _parensHoldItems();
    if (parens) _i++;
    do {
      if (parens && _op(')')) break;
      final context = _expr();
      items.add((context, _matchWord('as') ? _target(_postfix()) : null));
    } while (_matchOp(','));
    if (parens) _expectOp(')');
    var inner = _suite();
    for (final (context, target) in items.reversed) {
      inner = [_With(line, context, target, inner)];
    }
    return inner.single;
  }

  bool _parensHoldItems() {
    var depth = 0;
    for (var at = _i; at < _tokens.length; at++) {
      final t = _tokens[at];
      if (t.kind == _TokKind.ident && t.text == 'as' && depth == 1) return true;
      if (t.kind != _TokKind.op) continue;
      if (const {'(', '[', '{'}.contains(t.text)) depth++;
      if (const {')', ']', '}'}.contains(t.text) && --depth == 0) return false;
    }
    return false;
  }

  // ---- Expressions ----

  bool get _listEnds => _statementEnds || _at(_TokKind.op) && const {'=', ')', ']', '}', ':'}.contains(_cur.text);

  _Ex _starOr(_Ex Function() next) {
    if (!_op('*')) return next();
    final line = _next().line;
    return _Star(line, _bitOr());
  }

  /// `a` or `a, b` (a tuple).
  _Ex _exprList({bool stars = false}) {
    final line = _cur.line;
    final first = _starOr(_namedExpr);
    if (!_op(',')) {
      if (first is _Star && !(stars && _op('='))) _noStars(first);
      return first;
    }
    final items = [first];
    while (_matchOp(',')) {
      if (_listEnds || _at(_TokKind.eof)) break;
      items.add(_starOr(_namedExpr));
    }
    return _Seq(line, _SeqKind.tuple, items);
  }

  /// A `for`'s targets.
  _Ex _targetList() {
    final line = _cur.line;
    final first = _starOr(_postfix);
    if (!_op(',')) return _target(first);
    final items = [first];
    while (_matchOp(',')) {
      if (_word('in')) break;
      items.add(_starOr(_postfix));
    }
    return _target(_Seq(line, _SeqKind.tuple, items));
  }

  _Ex _namedExpr() {
    final value = _expr();
    if (_op(':=')) {
      if (value is! _Name) _bad('cannot use assignment expressions with this expression');
      _i++;
      return _Walrus(value.line, value.id, _expr());
    }
    return value;
  }

  _Ex _expr() {
    if (_word('lambda')) {
      final line = _next().line;
      final params = _params(':', annotated: false);
      _expectOp(':');
      return _Lambda(line, params, _expr());
    }
    if (_word('yield')) _yieldRefused();
    final line = _cur.line;
    final value = _or();
    if (_matchWord('if')) {
      final test = _or();
      if (!_matchWord('else')) _bad("expected 'else' after 'if' expression");
      return _Cond(line, test, value, _expr());
    }
    return value;
  }

  _Ex _or() {
    var left = _and();
    while (_matchWord('or')) {
      left = _Logic(left.line, left, _and(), and: false);
    }
    return left;
  }

  _Ex _and() {
    var left = _not();
    while (_matchWord('and')) {
      left = _Logic(left.line, left, _not(), and: true);
    }
    return left;
  }

  _Ex _not() {
    final line = _cur.line;
    if (_matchWord('not')) return _Un(line, 'not', _not());
    return _comparison();
  }

  _Ex _comparison() {
    final first = _bitOr();
    final rest = <(String, _Ex)>[];
    while (true) {
      String op;
      if (_at(_TokKind.op) && const {'==', '!=', '<', '<=', '>', '>='}.contains(_cur.text)) {
        op = _next().text;
      } else if (_matchWord('in')) {
        op = 'in';
      } else if (_word('not') && _peek(1).kind == _TokKind.ident && _peek(1).text == 'in') {
        _i += 2;
        op = 'not in';
      } else if (_matchWord('is')) {
        op = _matchWord('not') ? 'is not' : 'is';
      } else {
        break;
      }
      rest.add((op, _bitOr()));
    }
    return rest.isEmpty ? first : _Cmp(first.line, first, rest);
  }

  _Ex _binary(_Ex Function() next, Map<String, String> ops) {
    var left = next();
    while (_at(_TokKind.op) && ops.containsKey(_cur.text)) {
      final fn = ops[_next().text]!;
      left = _Bin(left.line, fn, left, next());
    }
    return left;
  }

  _Ex _bitOr() => _binary(_bitXor, const {'|': 'bitOr'});
  _Ex _bitXor() => _binary(_bitAnd, const {'^': 'bitXor'});
  _Ex _bitAnd() => _binary(_shift, const {'&': 'bitAnd'});
  _Ex _shift() => _binary(_sum, const {'<<': 'lshift', '>>': 'rshift'});
  _Ex _sum() => _binary(_term, const {'+': 'add', '-': 'sub'});
  _Ex _term() => _binary(_unary, const {'*': 'mul', '/': 'truediv', '//': 'floordiv', '%': 'mod', '@': 'matmul'});

  _Ex _unary() {
    final line = _cur.line;
    if (_matchOp('-')) return _Un(line, 'neg', _unary());
    if (_matchOp('+')) return _Un(line, 'pos', _unary());
    if (_matchOp('~')) return _Un(line, 'invert', _unary());
    if (_word('await')) _bad('await is not supported in ZestSSH Python scripts.', code: 'not_supported');
    final base = _postfix();
    if (_matchOp('**')) return _Bin(base.line, 'pow', base, _unary());
    return base;
  }

  _Ex _postfix() {
    var ex = _primary();
    while (true) {
      final line = _cur.line;
      if (_matchOp('.')) {
        final attr = _name();
        if (attr == 'constructor' || attr == '__proto__' || attr == 'prototype') {
          _bad("Access to '$attr' is restricted in the ZestSSH sandbox.", line: line, code: 'AttributeError');
        }
        ex = _Attr(line, ex, attr);
      } else if (_matchOp('[')) {
        ex = _Sub(line, ex, _subscript());
      } else if (_matchOp('(')) {
        ex = _callRest(ex);
      } else {
        return ex;
      }
    }
  }

  _Call _callRest(_Ex fn) {
    final args = <_Ex>[];
    final named = <(String?, _Ex)>[];
    while (!_op(')')) {
      final line = _cur.line;
      if (_matchOp('**')) {
        named.add((null, _expr()));
      } else if (_matchOp('*')) {
        args.add(_Star(line, _expr()));
      } else if (_at(_TokKind.ident) && _peek(1).kind == _TokKind.op && _peek(1).text == '=') {
        final name = _name();
        _i++;
        if (named.any((n) => n.$1 == name)) _bad('keyword argument repeated: $name');
        named.add((name, _expr()));
      } else {
        final arg = _namedExpr();
        if (_word('for')) {
          if (args.isNotEmpty || named.isNotEmpty) _bad('Generator expression must be parenthesized');
          args.add(_comprehension(_CompKind.generator, arg, null));
          break;
        }
        if (named.isNotEmpty) _bad('positional argument follows keyword argument');
        args.add(arg);
      }
      if (!_matchOp(',')) break;
    }
    if (_op('=')) _bad('expression cannot contain assignment, perhaps you meant "=="?');
    _expectOp(')');
    return _Call(fn.line, fn, args, named);
  }

  _Ex _subscript() {
    final line = _cur.line;
    _Ex one() {
      _Ex? start;
      if (!_op(':')) start = _namedExpr();
      if (!_matchOp(':')) return start!;
      _Ex? stop;
      _Ex? step;
      if (!_op(':') && !_op(']') && !_op(',')) stop = _expr();
      if (_matchOp(':') && !_op(']') && !_op(',')) step = _expr();
      return _SliceEx(line, start, stop, step);
    }

    final first = one();
    if (_matchOp(']')) return first;
    final items = [first];
    while (_matchOp(',')) {
      if (_op(']')) break;
      items.add(one());
    }
    _expectOp(']');
    if (items.any((i) => i is _SliceEx)) {
      _bad('Slices of several dimensions are not supported.', line: line, code: 'not_supported');
    }
    return _Seq(line, _SeqKind.tuple, items);
  }

  _Ex _primary() {
    final tok = _cur;
    final line = tok.line;
    switch (tok.kind) {
      case _TokKind.number:
        _i++;
        return _Lit(line, _numberJs(tok.text));
      case _TokKind.string || _TokKind.fstring:
        final parts = <Object>[];
        while (_at(_TokKind.string) || _at(_TokKind.fstring)) {
          final t = _next();
          parts.addAll(t.parts == null ? [t.text] : [for (final p in t.parts!) p is _FieldSrc ? _fieldOf(p) : p]);
        }
        return _StrEx(line, parts);
      case _TokKind.ident:
        switch (tok.text) {
          case 'True':
            _i++;
            return _Lit(line, 'true');
          case 'False':
            _i++;
            return _Lit(line, 'false');
          case 'None':
            _i++;
            return _Lit(line, 'null');
          case 'yield':
            _yieldRefused();
        }
        if (_kKeywords.contains(tok.text)) _bad('invalid syntax: ${tok.shown} is not expected here');
        _i++;
        return _Name(line, tok.text);
      case _TokKind.op:
        break;
      default:
        _bad('invalid syntax: ${tok.shown} is not expected here');
    }
    if (_matchOp('(')) {
      if (_matchOp(')')) return _Seq(line, _SeqKind.tuple, const []);
      final inside = _items(')', _CompKind.generator);
      if (inside is! _Items) return inside;
      if (inside.comma) return _Seq(line, _SeqKind.tuple, inside.items);
      _noStars(inside.items.single);
      return inside.items.single;
    }
    if (_matchOp('[')) {
      if (_matchOp(']')) return _Seq(line, _SeqKind.list, const []);
      final inside = _items(']', _CompKind.list);
      return inside is _Items ? _Seq(line, _SeqKind.list, inside.items) : inside;
    }
    if (_matchOp('{')) return _braces(line);
    if (_op('...')) _bad('... (Ellipsis) is not supported; use pass.', code: 'not_supported');
    _bad('invalid syntax: ${tok.shown} is not expected here');
  }

  /// What stands between brackets: a comprehension, or its items ([_Items]).
  _Ex _items(String close, _CompKind kind, [_Ex? read]) {
    final line = _cur.line;
    final first = read ?? _starOr(_namedExpr);
    if (_word('for') || _word('async')) {
      _noStars(first);
      final comp = _comprehension(kind, first, null);
      _expectOp(close);
      return comp;
    }
    final items = [first];
    var comma = false;
    while (_matchOp(',')) {
      comma = true;
      if (_op(close)) break;
      items.add(_starOr(_namedExpr));
    }
    _expectOp(close);
    return _Items(line, items, comma);
  }

  _Ex _braces(int line) {
    if (_matchOp('}')) return _DictEx(line, const []);
    final pairs = <(_Ex?, _Ex)>[];
    if (_matchOp('**')) {
      pairs.add((null, _bitOr()));
    } else {
      final first = _starOr(_namedExpr);
      if (first is _Star || !_matchOp(':')) {
        final inside = _items('}', _CompKind.set, first);
        return inside is _Items ? _Seq(line, _SeqKind.set, inside.items) : inside;
      }
      final value = _expr();
      if (_word('for') || _word('async')) {
        final comp = _comprehension(_CompKind.dict, first, value);
        _expectOp('}');
        return comp;
      }
      pairs.add((first, value));
    }
    while (_matchOp(',')) {
      if (_op('}')) break;
      if (_matchOp('**')) {
        pairs.add((null, _bitOr()));
        continue;
      }
      final key = _expr();
      _expectOp(':');
      pairs.add((key, _expr()));
    }
    _expectOp('}');
    return _DictEx(line, pairs);
  }

  _Comp _comprehension(_CompKind kind, _Ex element, _Ex? value) {
    final line = _cur.line;
    final clauses = <_CompFor>[];
    while (true) {
      if (_word('async')) _bad('async comprehensions are not supported.', code: 'not_supported');
      if (!_matchWord('for')) break;
      final target = _targetList();
      if (!_matchWord('in')) _bad("expected 'in', found ${_cur.shown}");
      final over = _or();
      final ifs = <_Ex>[];
      while (_matchWord('if')) {
        ifs.add(_or());
      }
      clauses.add(_CompFor(target, over, ifs));
    }
    return _Comp(line, kind, element, value, clauses);
  }

  _Field _fieldOf(_FieldSrc f) {
    final parser = _PythonParser(_PythonLexer.field(f.source, f.line).tokenize());
    final value = parser._exprList();
    if (!parser._at(_TokKind.eof)) parser._bad('f-string: invalid syntax: ${parser._cur.shown} is not expected here');
    final spec = f.spec;
    return _Field(value, f.conversion,
        spec == null ? null : _StrEx(f.line, [for (final p in spec) p is _FieldSrc ? _fieldOf(p) : p]));
  }

  static String _numberJs(String raw) {
    final low = raw.toLowerCase();
    BigInt value;
    if (low.startsWith('0x')) {
      value = BigInt.parse(low.substring(2), radix: 16);
    } else if (low.startsWith('0o')) {
      value = BigInt.parse(low.substring(2), radix: 8);
    } else if (low.startsWith('0b')) {
      value = BigInt.parse(low.substring(2), radix: 2);
    } else if (low.contains('.') || low.contains('e')) {
      final whole = low.replaceFirst(RegExp(r'\.(?=e|$)'), '').replaceFirst(RegExp(r'^\.'), '0.');
      return '__py.float(${double.parse(whole)})';
    } else {
      value = BigInt.parse(low);
    }
    return value > BigInt.from(9007199254740991) ? '${value}n' : '$value';
  }
}

// =============================================================================
// Emitter
// =============================================================================

enum _ScopeKind { module, function, comprehension, classBody }

/// One scope of names: the module, a function (or lambda), a comprehension or a class.
class _Scope {
  _Scope(this.parent, this.id, this.kind);
  final _Scope? parent;
  final int id;
  final _ScopeKind kind;

  /// The names it assigns, and those it says are the module's or an outer function's.
  final names = <String>{};
  final globals = <String>{};
  final nonlocals = <String>{};

  /// A function's own parameters, and a method's first one (for `super()`).
  Set<String> params = const {};
  String? first;

  /// A class's JavaScript name in its body.
  String get cls => '__c$id';

  String variable(String name) => kind == _ScopeKind.module ? 'g_$name' : 'l${id}_$name';
}

class _Emitter {
  var _out = StringBuffer();
  final _module = _Scope(null, 0, _ScopeKind.module);
  late _Scope _scope = _module;
  var _ids = 0;

  /// The temporaries of the JavaScript function the emitted code stands in, declared at its top.
  var _temps = <String>[];

  /// The loops the code stands in, each with the flag its `break` sets (one with an `else`), and the caught
  /// exceptions a bare `raise` raises again.
  var _loops = <String?>[];
  var _caught = <String>[];

  Never _bad(int line, String message, {String code = 'SyntaxError'}) =>
      throw PythonTranspileError(code, message, line: line);

  String _temp() {
    final name = '__t${++_ids}';
    _temps.add(name);
    return name;
  }

  static final _mark = RegExp('\x01(\\d+)\x02');

  PythonProgram program(List<_St> body) {
    _collect(body, _module);
    _globalsOf(body);
    _block(body);
    final declared = [for (final n in _module.names) _module.variable(n), ..._temps];
    final whole = '${declared.isEmpty ? '' : 'let ${declared.join(', ')};\n'}'
        'try {\n${_out}void 0;\n} catch (__e) { throw __py.ended(__e); } finally { __py.flush(); }';
    // The marks of the script's own lines, one at the start of each statement, become the line map.
    final js = StringBuffer();
    final lines = <int>[];
    var at = 0;
    for (final line in whole.split('\n')) {
      final m = _mark.firstMatch(line);
      if (m != null) at = int.parse(m[1]!);
      lines.add(at);
      js.writeln(line.replaceAll(_mark, ''));
    }
    return PythonProgram(js.toString(), lines);
  }

  // ---- Names ----

  /// Every name some function says is the module's is one of the module's.
  void _globalsOf(List<_St> body) {
    for (final st in body) {
      switch (st) {
        case _Outer(global: true, :final names):
          _module.names.addAll(names);
        case _Def(:final body) || _Class(:final body) || _With(:final body):
          _globalsOf(body);
        case _If(:final body, :final orElse) || _While(:final body, :final orElse) || _For(:final body, :final orElse):
          _globalsOf(body);
          _globalsOf(orElse);
        case _Try(:final body, :final handlers, :final orElse, :final last):
          _globalsOf(body);
          for (final h in handlers) {
            _globalsOf(h.body);
          }
          _globalsOf(orElse);
          _globalsOf(last ?? const []);
        default:
      }
    }
  }

  /// Puts the names [body] assigns in [scope] (never those of the functions and classes in it).
  void _collect(List<_St> body, _Scope scope) {
    _collectInto(body, scope);
    if (scope.kind != _ScopeKind.module) {
      scope.names.removeWhere((n) => scope.globals.contains(n) || scope.nonlocals.contains(n));
    }
  }

  void _collectInto(List<_St> body, _Scope scope) {
    final into = scope.names;
    void target(_Ex ex) {
      switch (ex) {
        case _Name(:final id):
          into.add(id);
        case _Seq(:final items):
          items.forEach(target);
        case _Star(:final value):
          target(value);
        default:
          _walrus(ex, into);
      }
    }

    void ex(_Ex? e) => _walrus(e, into);
    void rest(List<_St> body) => _collectInto(body, scope);

    for (final st in body) {
      switch (st) {
        case _ExprSt(:final value):
          ex(value);
        case _Assign(:final targets, :final value):
          targets.forEach(target);
          ex(value);
        case _Declared(target: final t):
          target(t);
        case _Aug(target: final t, :final value):
          target(t);
          ex(value);
        case _Del(:final targets):
          targets.forEach(target);
        case _Return(:final value):
          ex(value);
        case _Raise(:final value, :final cause):
          ex(value);
          ex(cause);
        case _Outer(:final names, :final global):
          if (scope.kind == _ScopeKind.module && !global) _bad(st.line, 'nonlocal declaration not allowed at module level');
          (global ? scope.globals : scope.nonlocals).addAll(names);
        case _Import(:final name):
          into.add(name);
        case _FromImport(:final names):
          into.addAll([for (final (_, alias) in names) alias]);
        case _Assert(:final test, :final message):
          ex(test);
          ex(message);
        case _If(:final test, :final body, :final orElse) || _While(:final test, :final body, :final orElse):
          ex(test);
          rest(body);
          rest(orElse);
        case _For(target: final t, :final over, :final body, :final orElse):
          target(t);
          ex(over);
          rest(body);
          rest(orElse);
        case _Def(:final name, :final params):
          into.add(name);
          params.defaults.forEach(ex);
        case _Class(:final name):
          into.add(name);
        case _Try(:final body, :final handlers, :final orElse, :final last):
          rest(body);
          for (final h in handlers) {
            if (h.name != null) into.add(h.name!);
            rest(h.body);
          }
          rest(orElse);
          rest(last ?? const []);
        case _With(:final context, target: final t, :final body):
          ex(context);
          if (t != null) target(t);
          rest(body);
        case _Jump() || _Pass():
      }
    }
  }

  /// The names `:=` gives a value in [ex] (a comprehension's too: they are the function's around it).
  void _walrus(_Ex? ex, Set<String> into) {
    void all(Iterable<_Ex?> list) {
      for (final e in list) {
        _walrus(e, into);
      }
    }

    void parts(_StrEx s) {
      for (final p in s.parts) {
        if (p is _Field) {
          _walrus(p.value, into);
          if (p.spec != null) parts(p.spec!);
        }
      }
    }

    switch (ex) {
      case _Walrus(:final name, :final value):
        into.add(name);
        _walrus(value, into);
      case _StrEx():
        parts(ex);
      case _Seq(:final items):
        all(items);
      case _DictEx(:final pairs):
        for (final (k, v) in pairs) {
          all([k, v]);
        }
      case _Star(:final value):
        _walrus(value, into);
      case _Bin(:final a, :final b) || _Logic(:final a, :final b):
        all([a, b]);
      case _Un(:final a):
        _walrus(a, into);
      case _Cmp(:final first, :final rest):
        all([first, for (final (_, e) in rest) e]);
      case _Cond(:final test, :final yes, :final no):
        all([test, yes, no]);
      case _Attr(:final of):
        _walrus(of, into);
      case _Sub(:final of, :final index):
        all([of, index]);
      case _SliceEx(:final start, :final stop, :final step):
        all([start, stop, step]);
      case _Call(:final fn, :final args, :final named):
        all([fn, ...args, for (final (_, e) in named) e]);
      case _Comp(:final element, :final value, :final clauses):
        all([element, value]);
        for (final c in clauses) {
          all([c.over, ...c.ifs]);
        }
      case _Items() || _Name() || _Lit() || _Lambda() || null:
    }
  }

  /// The scope [name] belongs to where it is used now: null where none assigns it.
  _Scope? _owner(String name, int line) {
    for (_Scope? s = _scope; s != null; s = s.parent) {
      if (s.globals.contains(name)) return _module;
      if (s.nonlocals.contains(name)) {
        for (var o = s.parent; o != null; o = o.parent) {
          if (o.kind == _ScopeKind.function && o.names.contains(name)) return o;
        }
        _bad(line, "no binding for nonlocal '$name' found");
      }
      // A class's own names are seen in its body, never in its methods.
      if (s.names.contains(name) && (s.kind != _ScopeKind.classBody || s == _scope)) return s;
    }
    return null;
  }

  /// What [name] is where nothing (or nothing yet) assigns it.
  String _unassigned(String name, int line, {required bool assignedSomewhere}) {
    if (_kPyBuiltins.contains(name) || _kPyExceptions.contains(name)) return '__py.b.$name';
    if (name == 'crt') return name;
    if (name == 'zest' && !assignedSomewhere) {
      _bad(line, 'zest.* answers later (await), which a Python script cannot wait for: use crt.* in Python, or write the '
          'script in JavaScript.', code: 'not_supported');
    }
    if (!assignedSomewhere && _kRefusedBuiltins.contains(name)) {
      _bad(
          line,
          switch (name) {
            'raw_input' || 'input' =>
              'Python builtin "$name" is not there in the ZestSSH sandbox; ask with crt.Dialog.Prompt(...).',
            'xrange' => 'Python 2 "xrange" is not supported; use range(...) (Python 3).',
            _ => 'Python builtin "$name" is not allowed in the ZestSSH sandbox.',
          },
          code: 'not_supported');
    }
    return '__py.noName(${jsonEncode(name)})';
  }

  String _load(String name, int line) {
    final owner = _owner(name, line);
    if (owner == null) return _unassigned(name, line, assignedSomewhere: false);
    if (owner.kind == _ScopeKind.classBody) {
      final scope = _scope;
      _scope = owner.parent!;
      final outer = _load(name, line);
      _scope = scope;
      final d = '${owner.cls}.d';
      return '($d.has(${jsonEncode(name)}) ? $d.get(${jsonEncode(name)}) : $outer)';
    }
    final v = owner.variable(name);
    final otherwise = owner.kind == _ScopeKind.module
        ? _unassigned(name, line, assignedSomewhere: true)
        : '__py.unbound(${jsonEncode(name)}, ${owner == _scope})';
    return '($v === undefined ? $otherwise : $v)';
  }

  String _storeName(String name, String value, int line) {
    final owner = _owner(name, line);
    if (owner == null) _bad(line, "cannot assign to '$name' here", code: 'not_supported');
    if (owner.kind == _ScopeKind.classBody) return '${owner.cls}.d.set(${jsonEncode(name)}, $value)';
    return '${owner.variable(name)} = $value';
  }

  /// The statement(s) that give [target] the [value] (JavaScript that is evaluated once).
  String _store(_Ex target, String value) {
    switch (target) {
      case _Name(:final id, :final line):
        return '${_storeName(id, value, line)};';
      case _Attr(:final of, :final name):
        return '__py.setattr(${_ex(of)}, ${jsonEncode(name)}, $value);';
      case _Sub(:final of, index: _SliceEx(:final start, :final stop, :final step)):
        return '__py.setslice(${_ex(of)}, ${_orNull(start)}, ${_orNull(stop)}, ${_orNull(step)}, $value);';
      case _Sub(:final of, :final index):
        return '__py.setitem(${_ex(of)}, ${_ex(index)}, $value);';
      case _Seq(:final items):
        final t = _temp();
        final star = items.indexWhere((i) => i is _Star);
        final buf = StringBuffer('$t = __py.unpack($value, ${items.length}, $star);');
        for (var i = 0; i < items.length; i++) {
          final item = items[i];
          buf.write(' ${_store(item is _Star ? item.value : item, '$t[$i]')}');
        }
        return buf.toString();
      default:
        _bad(target.line, 'cannot assign to this expression');
    }
  }

  // ---- Statements ----

  void _block(List<_St> body) {
    for (final st in body) {
      _out.write('\x01${st.line}\x02');
      _statement(st);
    }
  }

  void _line(String js) => _out.writeln(js);

  void _statement(_St st) {
    switch (st) {
      case _ExprSt(:final value):
        // (A docstring, or a string used as a comment, is nothing to run.)
        _line(value is _StrEx && value.parts.every((p) => p is String) ? ';' : '${_ex(value)};');
      case _Assign(:final targets, :final value):
        if (targets.length == 1 && targets.single is _Name) {
          _line(_store(targets.single, _ex(value)));
        } else {
          final js = _ex(value);
          final t = _temp();
          _line('$t = $js; ${[for (final target in targets) _store(target, t)].join(' ')}');
        }
      case _Outer(:final names, :final global):
        if (!global) {
          for (final n in names) {
            _owner(n, st.line);
          }
        }
        _line(';');
      case _Declared() || _Pass():
        _line(';');
      case _Aug():
        _aug(st);
      case _Del(:final targets):
        _line([for (final t in targets) _delete(t)].join(' '));
      case _Return(:final value):
        _line('return ${_orNull(value)};');
      case _Raise(:final value, :final cause):
        if (value != null) {
          _line('throw __py.raised(${_ex(value)}${cause == null ? '' : ', ${_ex(cause)}'});');
        } else if (_caught.isEmpty) {
          _bad(st.line, 'raise with nothing after it is supported only inside an except block.', code: 'not_supported');
        } else {
          _line('throw ${_caught.last};');
        }
      case _Jump(:final word):
        final flag = _loops.last;
        _line(word == 'break' && flag != null ? '{ $flag = true; break; }' : '$word;');
      case _Import(:final module, :final name):
        _line('${_storeName(name, '__py.importModule(${jsonEncode(module)})', st.line)};');
      case _FromImport(:final module, :final names):
        final t = _temp();
        _line([
          '$t = __py.importModule(${jsonEncode(module)});',
          for (final (name, alias) in names)
            '${_storeName(alias, '__py.importName($t, ${jsonEncode(name)})', st.line)};',
        ].join(' '));
      case _Assert(:final test, :final message):
        _line('if (!__py.bool(${_ex(test)})) throw __py.asserted(${message == null ? '' : _ex(message)});');
      case _If(:final test, :final body, :final orElse):
        _line('if (__py.bool(${_ex(test)})) {');
        _block(body);
        if (orElse.isNotEmpty) {
          _line('} else {');
          _block(orElse);
        }
        _line('}');
      case _While(:final test, :final body, :final orElse):
        final flag = _flag(orElse);
        _line('while (__py.bool(${_ex(test)})) {');
        _loop(body, flag, orElse);
      case _For(:final target, :final over, :final body, :final orElse):
        final flag = _flag(orElse);
        final item = '__i${++_ids}';
        _line('for (const $item of __py.iter(${_ex(over)})) { ${_store(target, item)}');
        _loop(body, flag, orElse);
      case _Def():
        _def(st);
      case _Class():
        _class(st);
      case _Try():
        _try(st);
      case _With(:final context, :final target, :final body):
        final id = ++_ids;
        final (cm, ok, e) = ('__w$id', '__k$id', '__e$id');
        _line('{ const $cm = ${_ex(context)}; let $ok = __py.enter($cm); '
            '${target == null ? '' : _store(target, ok)} $ok = true; try {');
        _block(body);
        _line('} catch ($e) { $ok = false; if (!__py.exitWith($cm, $e)) throw $e; } finally { if ($ok) __py.exit($cm); } }');
    }
  }

  String? _flag(List<_St> orElse) {
    if (orElse.isEmpty) return null;
    final flag = _temp();
    _out.write('$flag = false; ');
    return flag;
  }

  void _loop(List<_St> body, String? flag, List<_St> orElse) {
    _loops.add(flag);
    _block(body);
    _loops.removeLast();
    _line('}');
    if (flag != null) {
      _line('if (!$flag) {');
      _block(orElse);
      _line('}');
    }
  }

  void _aug(_Aug st) {
    final fn = jsonEncode(st.fn);
    switch (st.target) {
      case _Name(:final id):
        _line('${_storeName(id, '__py.aug($fn, ${_load(id, st.line)}, ${_ex(st.value)})', st.line)};');
      case _Attr(:final of, :final name):
        final o = _temp();
        final key = jsonEncode(name);
        _line('$o = ${_ex(of)}; __py.setattr($o, $key, __py.aug($fn, __py.getattr($o, $key), ${_ex(st.value)}));');
      case _Sub(index: _SliceEx()):
        _bad(st.line, 'An augmented assignment to a slice is not supported.', code: 'not_supported');
      case _Sub(:final of, :final index):
        final (o, k) = (_temp(), _temp());
        _line('$o = ${_ex(of)}; $k = ${_ex(index)}; '
            '__py.setitem($o, $k, __py.aug($fn, __py.getitem($o, $k), ${_ex(st.value)}));');
      default:
        _bad(st.line, 'illegal expression for augmented assignment');
    }
  }

  String _delete(_Ex target) {
    switch (target) {
      case _Name(:final id, :final line):
        final owner = _owner(id, line)!;
        if (owner.kind == _ScopeKind.classBody) return '${owner.cls}.d.delete(${jsonEncode(id)});';
        return '${_load(id, line)}; ${owner.variable(id)} = undefined;';
      case _Attr(:final of, :final name):
        return '__py.delattr(${_ex(of)}, ${jsonEncode(name)});';
      case _Sub(:final of, index: _SliceEx(:final start, :final stop, :final step)):
        return '__py.delslice(${_ex(of)}, ${_orNull(start)}, ${_orNull(stop)}, ${_orNull(step)});';
      case _Sub(:final of, :final index):
        return '__py.delitem(${_ex(of)}, ${_ex(index)});';
      case _Seq(:final items):
        return items.map(_delete).join(' ');
      default:
        _bad(target.line, 'cannot delete this expression');
    }
  }

  void _try(_Try st) {
    if (st.last != null) _line('try {');
    if (st.handlers.isEmpty) {
      _block(st.body);
    } else {
      final ok = st.orElse.isEmpty ? null : _temp();
      final e = '__e${++_ids}';
      _line('${ok == null ? '' : '$ok = false; '}try {');
      _block(st.body);
      if (ok != null) _line('$ok = true;');
      _line('} catch ($e) {');
      _caught.add(e);
      for (final h in st.handlers) {
        _out.write('\x01${h.line}\x02');
        _line('if (__py.catches($e, ${h.type == null ? 'null' : _ex(h.type!)})) {');
        final name = h.name;
        if (name == null) {
          _block(h.body);
        } else {
          _line('${_storeName(name, '__py.caught($e)', h.line)}; try {');
          _block(h.body);
          _line('} finally { ${_storeName(name, 'undefined', h.line)}; }');
        }
        _line('} else {');
      }
      _line('throw $e;${' }' * st.handlers.length}');
      _caught.removeLast();
      _line('}');
      if (ok != null) {
        _line('if ($ok) {');
        _block(st.orElse);
        _line('}');
      }
    }
    if (st.last != null) {
      _line('} finally {');
      _block(st.last!);
      _line('}');
    }
  }

  /// What [emit] writes as the body of a new JavaScript function, with its variables declared.
  String _function(_Scope scope, void Function() emit) {
    final outer = (_out, _scope, _temps, _loops, _caught);
    _out = StringBuffer();
    _scope = scope;
    _temps = [];
    _loops = [];
    _caught = [];
    emit();
    final declared = [
      for (final n in scope.names)
        if (!scope.params.contains(n)) scope.variable(n),
      ..._temps,
    ];
    final body = _out;
    _out = outer.$1;
    _scope = outer.$2;
    _temps = outer.$3;
    _loops = outer.$4;
    _caught = outer.$5;
    return '${declared.isEmpty ? '' : 'let ${declared.join(', ')}; '}$body';
  }

  /// `__py.def(...` up to its body's `{`, for a function named [name] with [p] in [scope].
  String _head(String name, _Params p, _Scope scope) {
    scope.params = p.all.toSet();
    scope.names.addAll(p.all);
    return '__py.def(${[
      jsonEncode(name),
      jsonEncode(p.names),
      p.positionalOnly,
      '[${p.defaults.map(_ex).join(', ')}]',
      jsonEncode(p.star),
      jsonEncode([for (final (n, _) in p.keywordOnly) n]),
      '[${[for (final (_, v) in p.keywordOnly) v == null ? 'undefined' : _ex(v)].join(', ')}]',
      jsonEncode(p.doubleStar),
    ].join(', ')}, (${p.all.map(scope.variable).join(', ')}) => {';
  }

  /// [made], given to each decorator, the last first; what they are is worked out before it is made.
  String _decorated(List<_Ex> decorators, String made) {
    var out = made;
    for (final d in decorators.reversed) {
      out = '__py.call(${_ex(d)}, [$out])';
    }
    return out;
  }

  void _def(_Def st) {
    final scope = _Scope(_scope, ++_ids, _ScopeKind.function);
    if (_scope.kind == _ScopeKind.classBody && st.params.names.isNotEmpty) scope.first = st.params.names.first;
    final head = _head(st.name, st.params, scope);
    _collect(st.body, scope);
    for (final n in st.params.all) {
      if (scope.globals.contains(n) || scope.nonlocals.contains(n)) {
        _bad(st.line, "name '$n' is parameter and ${scope.globals.contains(n) ? 'global' : 'nonlocal'}");
      }
    }
    final body = _function(scope, () {
      _line('');
      _block(st.body);
      _line('return null;');
    });
    _line('${_storeName(st.name, _decorated(st.decorators, '$head$body})'), st.line)};');
  }

  void _class(_Class st) {
    final scope = _Scope(_scope, ++_ids, _ScopeKind.classBody);
    final base = _orNull(st.base);
    _collect(st.body, scope);
    _line('{ const ${scope.cls} = __py.cls(${jsonEncode(st.name)}, $base);');
    final outer = (_scope, _loops, _caught);
    _scope = scope;
    _loops = [];
    _caught = [];
    _block(st.body);
    _scope = outer.$1;
    _loops = outer.$2;
    _caught = outer.$3;
    _line('${_storeName(st.name, _decorated(st.decorators, '__py.clsDone(${scope.cls})'), st.line)}; }');
  }

  // ---- Expressions ----

  String _orNull(_Ex? ex) => ex == null ? 'null' : _ex(ex);

  String _list(List<_Ex> items) =>
      '[${[for (final i in items) i is _Star ? '...__py.iter(${_ex(i.value)})' : _ex(i)].join(', ')}]';

  String _ex(_Ex ex) {
    switch (ex) {
      case _Name(:final id, :final line):
        return _load(id, line);
      case _Lit(:final js):
        return js;
      case _StrEx(:final parts):
        return _string(parts);
      case _Seq(:final kind, :final items):
        return switch (kind) {
          _SeqKind.list => _list(items),
          _SeqKind.tuple => '__py.tuple(${_list(items)})',
          _SeqKind.set => '__py.set(${_list(items)})',
        };
      case _DictEx(:final pairs):
        return '__py.dict([${[
          for (final (k, v) in pairs) k == null ? '...__py.pairs(${_ex(v)})' : '[${_ex(k)}, ${_ex(v)}]',
        ].join(', ')}])';
      case _Star():
        _bad(ex.line, "can't use starred expression here");
      case _Bin(:final fn, :final a, :final b):
        if (fn == 'matmul') _bad(ex.line, 'The @ operator is not supported.', code: 'not_supported');
        return '__py.$fn(${_ex(a)}, ${_ex(b)})';
      case _Un(:final fn, :final a):
        return fn == 'not' ? '(!__py.bool(${_ex(a)}))' : '__py.$fn(${_ex(a)})';
      case _Logic(:final and, :final a, :final b):
        final left = _ex(a);
        final t = _temp();
        final first = '($t = $left, __py.bool($t))';
        return and ? '($first ? ${_ex(b)} : $t)' : '($first ? $t : ${_ex(b)})';
      case _Cmp(:final first, :final rest):
        if (rest.length == 1) return _cmp(rest.single.$1, _ex(first), _ex(rest.single.$2));
        // Each side is worked out once, left to right, and nothing after the first that is false.
        final firstJs = _ex(first);
        var left = _temp();
        final buf = StringBuffer('(');
        for (var i = 0; i < rest.length; i++) {
          final (op, value) = rest[i];
          final js = _ex(value);
          final right = _temp();
          if (i > 0) buf.write(' && ');
          buf.write('(${i == 0 ? '$left = $firstJs, ' : ''}$right = $js, ${_cmp(op, left, right)})');
          left = right;
        }
        return (buf..write(')')).toString();
      case _Cond(:final test, :final yes, :final no):
        return '(__py.bool(${_ex(test)}) ? ${_ex(yes)} : ${_ex(no)})';
      case _Attr(:final of, :final name):
        return '__py.getattr(${_ex(of)}, ${jsonEncode(name)})';
      case _Sub(:final of, index: _SliceEx(:final start, :final stop, :final step)):
        return '__py.slice(${_ex(of)}, ${_orNull(start)}, ${_orNull(stop)}, ${_orNull(step)})';
      case _Sub(:final of, :final index):
        return '__py.getitem(${_ex(of)}, ${_ex(index)})';
      case _SliceEx():
        _bad(ex.line, 'a slice is not expected here');
      case _Call():
        return _call(ex);
      case _Lambda(:final params, :final body):
        final scope = _Scope(_scope, ++_ids, _ScopeKind.function);
        final head = _head('<lambda>', params, scope);
        _walrus(body, scope.names);
        return '$head ${_function(scope, () => _out.write('return ${_ex(body)};'))} })';
      case _Walrus(:final name, :final value, :final line):
        for (_Scope? s = _scope; s != null && s.kind != _ScopeKind.function; s = s.parent) {
          if (s.kind == _ScopeKind.classBody) {
            _bad(line, 'An assignment (:=) in a class body is not supported.', code: 'not_supported');
          }
          if (s.kind == _ScopeKind.comprehension && s.names.contains(name)) {
            _bad(line, "assignment expression cannot rebind comprehension iteration variable '$name'");
          }
        }
        return '(${_storeName(name, _ex(value), line)})';
      case _Comp():
        return _comp(ex);
      case _Items():
        throw StateError('items outside brackets');
    }
  }

  String _string(List<Object> parts) {
    final out = <String>[];
    final text = StringBuffer();
    void endText() {
      if (text.isNotEmpty) out.add(jsonEncode(text.toString()));
      text.clear();
    }

    for (final p in parts) {
      if (p is String) {
        text.write(p);
        continue;
      }
      endText();
      final f = p as _Field;
      final value = switch (f.conversion) {
        'r' => '__py.repr(${_ex(f.value)})',
        's' => '__py.str(${_ex(f.value)})',
        _ => _ex(f.value),
      };
      out.add('__py.format($value, ${f.spec == null ? '""' : _string(f.spec!.parts)})');
    }
    endText();
    if (out.isEmpty) return '""';
    return out.length == 1 ? out.single : '(${out.join(' + ')})';
  }

  String _cmp(String op, String a, String b) => switch (op) {
        '==' => '__py.eq($a, $b)',
        '!=' => '__py.ne($a, $b)',
        '<' => '__py.lt($a, $b)',
        '<=' => '__py.le($a, $b)',
        '>' => '__py.gt($a, $b)',
        '>=' => '__py.ge($a, $b)',
        'in' => '__py.isIn($a, $b)',
        'not in' => '(!__py.isIn($a, $b))',
        'is' => '__py.is($a, $b)',
        _ => '(!__py.is($a, $b))',
      };

  String _call(_Call ex) {
    final fn = ex.fn;
    if (fn is _Name && fn.id == 'super' && ex.args.isEmpty && _owner('super', ex.line) == null) {
      final scope = _scope;
      if (scope.kind != _ScopeKind.function || scope.first == null) {
        _bad(ex.line, 'super() is supported only in a method itself.', code: 'not_supported');
      }
      return '__py.superOf(${scope.parent!.cls}, ${_load(scope.first!, ex.line)})';
    }
    String rest() => '${_list(ex.args)}${ex.named.isEmpty ? '' : ', [${[
        for (final (n, v) in ex.named) n == null ? '...__py.kws(${_ex(v)})' : '[${jsonEncode(n)}, ${_ex(v)}]',
      ].join(', ')}]'}';
    if (fn is _Attr) return '__py.callMethod(${_ex(fn.of)}, ${jsonEncode(fn.name)}, ${rest()})';
    return '__py.call(${_ex(fn)}, ${rest()})';
  }

  String _comp(_Comp ex) {
    // The first list it goes over is the outer scope's; everything else is its own.
    final first = _ex(ex.clauses.first.over);
    final scope = _Scope(_scope, ++_ids, _ScopeKind.comprehension);
    void target(_Ex t) {
      switch (t) {
        case _Name(:final id):
          scope.names.add(id);
        case _Seq(:final items):
          items.forEach(target);
        case _Star(:final value):
          target(value);
        default:
          _bad(t.line, 'This target of a comprehension is not supported.', code: 'not_supported');
      }
    }

    for (final c in ex.clauses) {
      target(c.target);
    }
    final (source, out) = ('__s${scope.id}', '__o${scope.id}');
    final generator = ex.kind == _CompKind.generator;
    final body = _function(scope, () {
      if (!generator) {
        final made = switch (ex.kind) {
          _CompKind.dict => '__py.dict([])',
          _CompKind.set => '__py.set([])',
          _ => '[]',
        };
        _out.write('const $out = $made; ');
      }
      for (var i = 0; i < ex.clauses.length; i++) {
        final c = ex.clauses[i];
        final item = '__i${++_ids}';
        _out.write('for (const $item of ${i == 0 ? source : '__py.iter(${_ex(c.over)})'}) { ${_store(c.target, item)} ');
        for (final test in c.ifs) {
          _out.write('if (!__py.bool(${_ex(test)})) continue; ');
        }
      }
      _out.write(switch (ex.kind) {
        _CompKind.list => '$out.push(${_ex(ex.element)});',
        _CompKind.set => '$out.add(${_ex(ex.element)});',
        _CompKind.dict => '$out.set(${_ex(ex.element)}, ${_ex(ex.value!)});',
        _CompKind.generator => 'yield ${_ex(ex.element)};',
      });
      _out.write(' }' * ex.clauses.length);
      if (!generator) _out.write(' return $out;');
    });
    if (generator) return '__py.generator((function* ($source) { $body })(__py.iter($first)))';
    return '(($source) => { $body })(__py.iter($first))';
  }
}
