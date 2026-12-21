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

/// Dangerous builtins explicitly refused at compile time.
const Set<String> _kRefusedBuiltins = {
  'eval',
  'exec',
  'compile',
  '__import__',
  'breakpoint',
  'raw_input',
  'xrange',
  'execfile',
};

/// Builtin functions routed to `__py.<name>`.
const Set<String> _kPyBuiltins = {
  'print',
  'len',
  'range',
  'enumerate',
  'zip',
  'sorted',
  'reversed',
  'map',
  'filter',
  'sum',
  'min',
  'max',
  'any',
  'all',
  'abs',
  'round',
  'divmod',
  'pow',
  'int',
  'float',
  'str',
  'bool',
  'list',
  'dict',
  'tuple',
  'set',
  'chr',
  'ord',
  'hex',
  'bin',
  'oct',
  'isinstance',
  'issubclass',
  'type',
  'repr',
  'open',
};

/// Allowed member names for `from os import ...` (refuse `system`, `popen`, `exec*`, etc. at compile time).
const Set<String> _kAllowedOsExports = {
  'path',
  'sep',
  'linesep',
  'environ',
  'getcwd',
  'listdir',
  'makedirs',
  'remove',
  'unlink',
};

/// Built-in Python exception classes routed to `__py.<name>` (supporting inheritance & `except`).
const Set<String> _kPyExceptions = {
  'BaseException',
  'SystemExit',
  'KeyboardInterrupt',
  'Exception',
  'LookupError',
  'KeyError',
  'IndexError',
  'ArithmeticError',
  'ZeroDivisionError',
  'ValueError',
  'TypeError',
  'RuntimeError',
  'NotImplementedError',
  'OSError',
  'FileNotFoundError',
  'PermissionError',
  'AttributeError',
  'NameError',
  'StopIteration',
  'AssertionError',
  'ImportError',
  'UnsupportedOperation',
};

/// Transpiles a Python 3 script (supported subset) into strict JavaScript targeting
/// `__py` ([pythonRuntimeLayer]) plus `crt` and `zest`.
///
/// Refuses Python 2 syntax, disallowed stdlib/third-party modules, and unsupported dynamic
/// primitives (`eval`, `exec`, `compile`, `__import__`) with line numbers before execution.
String transpilePythonToJs(String source) {
  final tokens = _PythonLexer(source).tokenize();
  final parser = _PythonParser(tokens);
  return parser.parseProgram();
}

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
  const _Tok(this.kind, this.text, this.line);
  final _TokKind kind;
  final String text;
  final int line;

  @override
  String toString() => '$kind("$text"@$line)';
}

class _PythonLexer {
  _PythonLexer(String raw) : _src = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

  final String _src;
  var _pos = 0;
  var _line = 1;
  var _parenDepth = 0;
  var _atLineStart = true;
  final _indentStack = <int>[0];
  final _tokens = <_Tok>[];

  List<_Tok> tokenize() {
    while (_pos < _src.length) {
      if (_atLineStart) {
        _handleIndentation();
        continue;
      }
      final ch = _src[_pos];
      if (ch == ' ' || ch == '\t') {
        _pos++;
        continue;
      }
      if (ch == '#') {
        while (_pos < _src.length && _src[_pos] != '\n') {
          _pos++;
        }
        continue;
      }
      if (ch == '\\' && _pos + 1 < _src.length && _src[_pos + 1] == '\n') {
        _pos += 2;
        _line++;
        continue;
      }
      if (ch == '\n') {
        _pos++;
        final nlLine = _line;
        _line++;
        if (_parenDepth == 0) {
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
      if (_isIdentStart(ch)) {
        _readIdent();
        continue;
      }
      _readOperator();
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
    while (_pos < _src.length) {
      final ch = _src[_pos];
      if (ch == ' ') {
        col++;
        _pos++;
      } else if (ch == '\t') {
        col = ((col ~/ 8) + 1) * 8;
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
    final top = _indentStack.last;
    if (col > top) {
      _indentStack.add(col);
      _tokens.add(_Tok(_TokKind.indent, '', _line));
    } else if (col < top) {
      while (_indentStack.length > 1 && _indentStack.last > col) {
        _indentStack.removeLast();
        _tokens.add(_Tok(_TokKind.dedent, '', _line));
      }
      if (_indentStack.last != col) {
        throw PythonTranspileError('IndentationError', 'unindent does not match any outer indentation level', line: _line);
      }
    }
  }

  bool _startsString() {
    final ch = _src[_pos];
    if (ch == '"' || ch == "'") return true;
    final rem = _src.length - _pos;
    if (rem >= 2 && 'rRfFuUbB'.contains(ch)) {
      final c1 = _src[_pos + 1];
      if (c1 == '"' || c1 == "'") return true;
      if (rem >= 3 && 'rRfF'.contains(c1)) {
        final c2 = _src[_pos + 2];
        if (c2 == '"' || c2 == "'") return true;
      }
    }
    return false;
  }

  void _readString() {
    final startLine = _line;
    var prefix = '';
    while (_pos < _src.length && _src[_pos] != '"' && _src[_pos] != "'") {
      prefix += _src[_pos].toLowerCase();
      _pos++;
    }
    if (prefix.contains('b')) {
      throw PythonTranspileError(
        'not_supported',
        'Python bytes literals (b"...") are not supported in the ZestSSH sandbox; use str.',
        line: startLine,
      );
    }
    final isRaw = prefix.contains('r');
    final isF = prefix.contains('f');
    final quote = _src[_pos];
    final isTriple = _pos + 2 < _src.length && _src[_pos + 1] == quote && _src[_pos + 2] == quote;
    _pos += isTriple ? 3 : 1;

    final buf = StringBuffer();
    while (_pos < _src.length) {
      if (isTriple) {
        if (_pos + 2 < _src.length && _src[_pos] == quote && _src[_pos + 1] == quote && _src[_pos + 2] == quote) {
          _pos += 3;
          _tokens.add(_Tok(isF ? _TokKind.fstring : _TokKind.string, buf.toString(), startLine));
          return;
        }
      } else {
        if (_src[_pos] == quote) {
          _pos++;
          _tokens.add(_Tok(isF ? _TokKind.fstring : _TokKind.string, buf.toString(), startLine));
          return;
        }
        if (_src[_pos] == '\n') {
          throw PythonTranspileError('SyntaxError', 'unterminated string literal', line: startLine);
        }
      }

      final c = _src[_pos++];
      if (c == '\n') _line++;
      if (c == '\\' && _pos < _src.length) {
        final next = _src[_pos++];
        if (next == '\n') {
          _line++;
          if (isRaw) {
            buf.write('\\\n');
          }
          continue;
        }
        if (isRaw) {
          buf
            ..write('\\')
            ..write(next);
          continue;
        }
        switch (next) {
          case 'n':
            buf.write('\n');
          case 'r':
            buf.write('\r');
          case 't':
            buf.write('\t');
          case '\\':
            buf.write('\\');
          case "'":
            buf.write("'");
          case '"':
            buf.write('"');
          case '0':
            buf.write('\x00');
          case 'x':
            if (_pos + 2 <= _src.length) {
              final hex = _src.substring(_pos, _pos + 2);
              final code = int.tryParse(hex, radix: 16);
              if (code != null) {
                buf.writeCharCode(code);
                _pos += 2;
                break;
              }
            }
            buf.write('\\x');
          case 'u':
            if (_pos + 4 <= _src.length) {
              final hex = _src.substring(_pos, _pos + 4);
              final code = int.tryParse(hex, radix: 16);
              if (code != null) {
                buf.writeCharCode(code);
                _pos += 4;
                break;
              }
            }
            buf.write('\\u');
          case 'U':
            if (_pos + 8 <= _src.length) {
              final hex = _src.substring(_pos, _pos + 8);
              final code = int.tryParse(hex, radix: 16);
              if (code != null && code <= 0x10FFFF) {
                buf.writeCharCode(code);
                _pos += 8;
                break;
              }
            }
            buf.write('\\U');
          default:
            buf
              ..write('\\')
              ..write(next);
        }
      } else {
        buf.write(c);
      }
    }
    throw PythonTranspileError('SyntaxError', 'unterminated string literal', line: startLine);
  }

  void _readNumber() {
    final start = _pos;
    final startLine = _line;
    if (_src[_pos] == '0' && _pos + 1 < _src.length && 'xXoObB'.contains(_src[_pos + 1])) {
      _pos += 2;
      while (_pos < _src.length && RegExp(r'[0-9a-fA-F_]').hasMatch(_src[_pos])) {
        _pos++;
      }
      _tokens.add(_Tok(_TokKind.number, _src.substring(start, _pos).replaceAll('_', ''), startLine));
      return;
    }
    while (_pos < _src.length && (_isDigit(_src[_pos]) || _src[_pos] == '_')) {
      _pos++;
    }
    if (_pos < _src.length && _src[_pos] == '.' && (_pos + 1 >= _src.length || _src[_pos + 1] != '.')) {
      _pos++;
      while (_pos < _src.length && (_isDigit(_src[_pos]) || _src[_pos] == '_')) {
        _pos++;
      }
    }
    if (_pos < _src.length && (_src[_pos] == 'e' || _src[_pos] == 'E')) {
      _pos++;
      if (_pos < _src.length && (_src[_pos] == '+' || _src[_pos] == '-')) _pos++;
      while (_pos < _src.length && (_isDigit(_src[_pos]) || _src[_pos] == '_')) {
        _pos++;
      }
    }
    _tokens.add(_Tok(_TokKind.number, _src.substring(start, _pos).replaceAll('_', ''), startLine));
  }

  void _readIdent() {
    final start = _pos;
    final startLine = _line;
    while (_pos < _src.length && _isIdentPart(_src[_pos])) {
      _pos++;
    }
    _tokens.add(_Tok(_TokKind.ident, _src.substring(start, _pos), startLine));
  }

  void _readOperator() {
    final startLine = _line;
    final rem = _src.length - _pos;
    if (rem >= 3) {
      final t3 = _src.substring(_pos, _pos + 3);
      if (const {'//=', '**=', '<<=', '>>=', '...'}.contains(t3)) {
        _pos += 3;
        _tokens.add(_Tok(_TokKind.op, t3, startLine));
        return;
      }
    }
    if (rem >= 2) {
      final t2 = _src.substring(_pos, _pos + 2);
      if (t2 == '<>') {
        throw PythonTranspileError(
          'not_supported',
          'Python 2 operator "<>" is not supported; use "!=" (Python 3).',
          line: startLine,
        );
      }
      if (const {'//', '**', '==', '!=', '<=', '>=', '+=', '-=', '*=', '/=', '%=', '|=', '&=', '^=', '<<', '>>', '->', ':='}
          .contains(t2)) {
        _pos += 2;
        _tokens.add(_Tok(_TokKind.op, t2, startLine));
        return;
      }
    }
    final c = _src[_pos++];
    if (c == '(' || c == '[' || c == '{') _parenDepth++;
    if (c == ')' || c == ']' || c == '}') _parenDepth = _parenDepth > 0 ? _parenDepth - 1 : 0;
    _tokens.add(_Tok(_TokKind.op, c, startLine));
  }

  static bool _isDigit(String c) => c.codeUnitAt(0) >= 0x30 && c.codeUnitAt(0) <= 0x39;
  static bool _isIdentStart(String c) {
    final u = c.codeUnitAt(0);
    return (u >= 0x41 && u <= 0x5a) || (u >= 0x61 && u <= 0x7a) || u == 0x5f || u > 0x7f;
  }

  static bool _isIdentPart(String c) => _isIdentStart(c) || _isDigit(c);
}

// =============================================================================
// Parser & JavaScript Emitter
// =============================================================================

class _Scope {
  _Scope(this.parent);
  final _Scope? parent;
  final declared = <String>{};
  final globals = <String>{};
  final nonlocals = <String>{};
}

class _PythonParser {
  _PythonParser(this._tokens);

  final List<_Tok> _tokens;
  var _i = 0;
  var _tmpId = 0;
  _Scope _scope = _Scope(null);

  _Tok get _cur => _tokens[_i < _tokens.length ? _i : _tokens.length - 1];
  _Tok _peek(int offset) => _tokens[(_i + offset).clamp(0, _tokens.length - 1)];
  _Tok _next() => _tokens[_i < _tokens.length ? _i++ : _tokens.length - 1];

  bool _at(_TokKind kind, [String? text]) =>
      _cur.kind == kind && (text == null || _cur.text == text);

  bool _match(_TokKind kind, [String? text]) {
    if (_at(kind, text)) {
      _i++;
      return true;
    }
    return false;
  }

  _Tok _expect(_TokKind kind, [String? text]) {
    if (!_at(kind, text)) {
      throw PythonTranspileError(
        'SyntaxError',
        'expected ${text ?? kind.name}, found "${_cur.text}"',
        line: _cur.line,
      );
    }
    return _next();
  }

  String _fresh(String prefix) => '__py_${prefix}_${++_tmpId}';

  String parseProgram() {
    final stmts = <String>[];
    while (!_at(_TokKind.eof)) {
      if (_match(_TokKind.newline)) continue;
      stmts.add(_parseStatement());
    }
    final decls = _scope.declared.isEmpty ? '' : 'let ${_scope.declared.join(', ')};\n';
    return '$decls${stmts.join('\n')}';
  }

  String _parseSuite() {
    if (_match(_TokKind.newline)) {
      _expect(_TokKind.indent);
      final stmts = <String>[];
      while (!_at(_TokKind.dedent) && !_at(_TokKind.eof)) {
        if (_match(_TokKind.newline)) continue;
        stmts.add(_parseStatement());
      }
      _match(_TokKind.dedent);
      return stmts.join('\n');
    }
    // Single-line suite (e.g. `if x: return 1`)
    return _parseSimpleStatement();
  }

  String _parseStatement() {
    if (_at(_TokKind.ident, 'if')) return _parseIf();
    if (_at(_TokKind.ident, 'while')) return _parseWhile();
    if (_at(_TokKind.ident, 'for')) return _parseFor();
    if (_at(_TokKind.ident, 'def')) return _parseDef();
    if (_at(_TokKind.ident, 'class')) return _parseClass();
    if (_at(_TokKind.ident, 'try')) return _parseTry();
    if (_at(_TokKind.ident, 'with')) return _parseWith();
    if (_at(_TokKind.ident, 'async')) {
      throw PythonTranspileError(
        'not_supported',
        'async/await syntax is not supported in ZestSSH Python scripts; crt.* calls block synchronously.',
        line: _cur.line,
      );
    }
    if (_at(_TokKind.op, '@')) {
      throw PythonTranspileError('not_supported', 'Decorators (@...) are not supported in this Python subset.', line: _cur.line);
    }
    return _parseSimpleStatement();
  }

  String _parseSimpleStatement() {
    final parts = <String>[];
    while (!_at(_TokKind.newline) && !_at(_TokKind.eof) && !_at(_TokKind.dedent)) {
      parts.add(_parseSmallStatement());
      if (!_match(_TokKind.op, ';')) break;
    }
    _match(_TokKind.newline);
    return parts.join('\n');
  }

  String _parseSmallStatement() {
    final line = _cur.line;
    if (_match(_TokKind.ident, 'pass')) return ';';
    if (_match(_TokKind.ident, 'break')) return 'break;';
    if (_match(_TokKind.ident, 'continue')) return 'continue;';
    if (_match(_TokKind.ident, 'return')) {
      if (_at(_TokKind.newline) || _at(_TokKind.op, ';') || _at(_TokKind.eof)) {
        return 'return null;';
      }
      return 'return ${_parseExprList()};';
    }
    if (_match(_TokKind.ident, 'raise')) {
      if (_at(_TokKind.newline) || _at(_TokKind.op, ';') || _at(_TokKind.eof)) {
        return 'throw __py_active_exc;';
      }
      final exc = _parseExpr();
      return 'throw $exc;';
    }
    if (_match(_TokKind.ident, 'assert')) {
      final cond = _parseExpr();
      String? msg;
      if (_match(_TokKind.op, ',')) msg = _parseExpr();
      return 'if (!__py.bool($cond)) throw new __py.PyError("AssertionError", ${msg ?? '""'});';
    }
    if (_match(_TokKind.ident, 'import')) return _parseImport();
    if (_match(_TokKind.ident, 'from')) return _parseFromImport();
    if (_match(_TokKind.ident, 'global')) {
      do {
        final name = _expect(_TokKind.ident).text;
        _scope.globals.add(name);
      } while (_match(_TokKind.op, ','));
      return ';';
    }
    if (_match(_TokKind.ident, 'nonlocal')) {
      do {
        final name = _expect(_TokKind.ident).text;
        _scope.nonlocals.add(name);
      } while (_match(_TokKind.op, ','));
      return ';';
    }
    if (_match(_TokKind.ident, 'del')) {
      return _parseDel();
    }

    // Detect Python 2 `print "hello"` (print statement without parens).
    if (_at(_TokKind.ident, 'print') && !_peek(1).text.startsWith('(') && _peek(1).kind != _TokKind.op) {
      throw PythonTranspileError(
        'not_supported',
        'Python 2 print statement is not supported; use print(...) (Python 3).',
        line: line,
      );
    }

    // Parse LHS expression (possibly tuple target) then check for assignment or augmented assignment.
    final lhsStart = _i;
    final first = _parseExpr();

    // Tuple assignment target `a, b = ...`
    if (_at(_TokKind.op, ',')) {
      final targets = <String>[first];
      while (_match(_TokKind.op, ',')) {
        if (_at(_TokKind.op, '=') || _at(_TokKind.newline) || _at(_TokKind.eof)) break;
        targets.add(_parseExpr());
      }
      if (_match(_TokKind.op, '=')) {
        final rhs = _parseExprList();
        return _emitUnpackAssign(targets, rhs);
      }
      return '__py.tuple([${targets.join(', ')}]);';
    }

    // Optional type annotation: `x: int = 1`
    if (_match(_TokKind.op, ':')) {
      _parseExpr(); // discard annotation
      if (_match(_TokKind.op, '=')) {
        final rhs = _parseExprList();
        _declareIfLocal(first);
        return '$first = $rhs;';
      }
      return ';';
    }

    // Chained assignment `a = b = val`
    if (_match(_TokKind.op, '=')) {
      final targets = <String>[first];
      var rhs = _parseExprList();
      while (_match(_TokKind.op, '=')) {
        targets.add(rhs);
        rhs = _parseExprList();
      }
      if (targets.length == 1) {
        return _emitSingleAssign(targets.single, rhs);
      }
      final tmp = _fresh('val');
      final assigns = [for (final t in targets) _emitSingleAssign(t, tmp)];
      return '{ const $tmp = $rhs; ${assigns.join(' ')} }';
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
    if (_cur.kind == _TokKind.op && augOps.containsKey(_cur.text)) {
      final opFn = augOps[_next().text]!;
      final rhs = _parseExprList();
      return _emitAugAssign(first, lhsStart, opFn, rhs);
    }

    return '$first;';
  }

  String _emitSingleAssign(String target, String rhs) {
    final sub = _tryExtractSubscript(target);
    if (sub != null) {
      return '__py.setitem(${sub.$1}, ${sub.$2}, $rhs);';
    }
    _declareIfLocal(target);
    return '$target = $rhs;';
  }

  String _emitAugAssign(String target, int lhsStart, String opFn, String rhs) {
    final sub = _tryExtractSubscript(target);
    if (sub != null) {
      final obj = _fresh('obj');
      final key = _fresh('key');
      return '{ const $obj = ${sub.$1}; const $key = ${sub.$2}; __py.setitem($obj, $key, __py.$opFn(__py.getitem($obj, $key), $rhs)); }';
    }
    return '$target = __py.$opFn($target, $rhs);';
  }

  String _emitUnpackAssign(List<String> targets, String rhs) {
    final tmp = _fresh('seq');
    final buf = StringBuffer()..write('{ const $tmp = Array.from(__py.iter($rhs)); ');
    for (var idx = 0; idx < targets.length; idx++) {
      buf.write(_emitSingleAssign(targets[idx], '$tmp[$idx]'));
      buf.write(' ');
    }
    buf.write('}');
    return buf.toString();
  }

  (String, String)? _tryExtractSubscript(String expr) {
    if (!expr.startsWith('__py.getitem(') || !expr.endsWith(')')) return null;
    final inner = expr.substring('__py.getitem('.length, expr.length - 1);
    var depth = 0;
    var inStr = false;
    var quote = '';
    for (var i = 0; i < inner.length; i++) {
      final c = inner[i];
      if (inStr) {
        if (c == '\\') {
          i++;
        } else if (c == quote) {
          inStr = false;
        }
        continue;
      }
      if (c == '"' || c == "'") {
        inStr = true;
        quote = c;
      } else if (c == '(' || c == '[' || c == '{') {
        depth++;
      } else if (c == ')' || c == ']' || c == '}') {
        depth--;
      } else if (c == ',' && depth == 0) {
        return (inner.substring(0, i).trim(), inner.substring(i + 1).trim());
      }
    }
    return null;
  }

  void _declareIfLocal(String target) {
    if (!RegExp(r'^[A-Za-z_]\w*$').hasMatch(target)) return;
    if (_scope.globals.contains(target) || _scope.nonlocals.contains(target)) return;
    _scope.declared.add(target);
  }

  String _parseDel() {
    final expr = _parseExpr();
    final sub = _tryExtractSubscript(expr);
    if (sub != null) {
      return '__py.delitem(${sub.$1}, ${sub.$2});';
    }
    return '$expr = undefined;';
  }

  String _parseImport() {
    final out = <String>[];
    do {
      final line = _cur.line;
      final modParts = <String>[_expect(_TokKind.ident).text];
      while (_match(_TokKind.op, '.')) {
        modParts.add(_expect(_TokKind.ident).text);
      }
      final modName = modParts.join('.');
      if (!kAllowedPythonModules.contains(modName)) {
        throw PythonTranspileError(
          'ImportError',
          "Module '$modName' is not allowed in the ZestSSH Python sandbox (allowed: ${kAllowedPythonModules.join(', ')}).",
          line: line,
        );
      }
      String alias;
      if (_match(_TokKind.ident, 'as')) {
        alias = _expect(_TokKind.ident).text;
        _declareIfLocal(alias);
        out.add('$alias = __py.importModule(${jsonEncode(modName)});');
      } else {
        alias = modParts.first;
        _declareIfLocal(alias);
        out.add('$alias = __py.importModule(${jsonEncode(alias)});');
      }
    } while (_match(_TokKind.op, ','));
    return out.join('\n');
  }

  String _parseFromImport() {
    final line = _cur.line;
    final modParts = <String>[_expect(_TokKind.ident).text];
    while (_match(_TokKind.op, '.')) {
      modParts.add(_expect(_TokKind.ident).text);
    }
    final modName = modParts.join('.');
    if (!kAllowedPythonModules.contains(modName)) {
      throw PythonTranspileError(
        'ImportError',
        "Module '$modName' is not allowed in the ZestSSH Python sandbox (allowed: ${kAllowedPythonModules.join(', ')}).",
        line: line,
      );
    }
    _expect(_TokKind.ident, 'import');
    final modVar = _fresh('mod');
    final lines = <String>['const $modVar = __py.importModule(${jsonEncode(modName)});'];
    final parens = _match(_TokKind.op, '(');
    do {
      if (parens && _at(_TokKind.op, ')')) break;
      final name = _expect(_TokKind.ident).text;
      if (modName == 'os' && !_kAllowedOsExports.contains(name)) {
        throw PythonTranspileError(
          'ImportError',
          "os.$name is not allowed in the ZestSSH Python sandbox (allowed os exports: ${_kAllowedOsExports.join(', ')}).",
          line: line,
        );
      }
      final alias = _match(_TokKind.ident, 'as') ? _expect(_TokKind.ident).text : name;
      _declareIfLocal(alias);
      lines.add('$alias = $modVar[${jsonEncode(name)}];');
    } while (_match(_TokKind.op, ','));
    if (parens) _expect(_TokKind.op, ')');
    return lines.join('\n');
  }

  String _parseIf() {
    _expect(_TokKind.ident, 'if');
    final cond = _parseExpr();
    _expect(_TokKind.op, ':');
    final body = _parseSuite();
    final buf = StringBuffer()..write('if (__py.bool($cond)) {\n$body\n}');
    while (_match(_TokKind.ident, 'elif')) {
      final ec = _parseExpr();
      _expect(_TokKind.op, ':');
      final eb = _parseSuite();
      buf.write(' else if (__py.bool($ec)) {\n$eb\n}');
    }
    if (_match(_TokKind.ident, 'else')) {
      _expect(_TokKind.op, ':');
      final eb = _parseSuite();
      buf.write(' else {\n$eb\n}');
    }
    return buf.toString();
  }

  String _parseWhile() {
    _expect(_TokKind.ident, 'while');
    final cond = _parseExpr();
    _expect(_TokKind.op, ':');
    final body = _parseSuite();
    if (_match(_TokKind.ident, 'else')) {
      _expect(_TokKind.op, ':');
      final elseBody = _parseSuite();
      final broke = _fresh('broke');
      return '{ let $broke = false; while (__py.bool($cond)) {\n$body\n} if (!$broke) {\n$elseBody\n} }';
    }
    return 'while (__py.bool($cond)) {\n$body\n}';
  }

  String _parseFor() {
    _expect(_TokKind.ident, 'for');
    final targets = <String>[];
    do {
      targets.add(_expect(_TokKind.ident).text);
    } while (_match(_TokKind.op, ','));
    _expect(_TokKind.ident, 'in');
    final iterExpr = _parseExprList();
    _expect(_TokKind.op, ':');
    for (final t in targets) {
      _declareIfLocal(t);
    }
    final body = _parseSuite();
    final itemVar = targets.length == 1 ? targets.single : _fresh('item');
    final unpack = targets.length == 1 ? '' : '${_emitUnpackAssign(targets, itemVar)}\n';
    return 'for (const $itemVar of __py.iter($iterExpr)) {\n$unpack$body\n}';
  }

  String _parseDef({bool isMethod = false}) {
    _expect(_TokKind.ident, 'def');
    final name = _expect(_TokKind.ident).text;
    _expect(_TokKind.op, '(');
    final params = <String>[];
    final defaults = <(String, String)>[];
    String? varArg;
    String? kwArg;
    while (!_at(_TokKind.op, ')')) {
      if (_match(_TokKind.op, '**')) {
        kwArg = _expect(_TokKind.ident).text;
        if (_match(_TokKind.op, ':')) _parseExpr();
      } else if (_match(_TokKind.op, '*')) {
        varArg = _expect(_TokKind.ident).text;
        if (_match(_TokKind.op, ':')) _parseExpr();
      } else {
        final pName = _expect(_TokKind.ident).text;
        if (_match(_TokKind.op, ':')) _parseExpr();
        String? defVal;
        if (_match(_TokKind.op, '=')) {
          defVal = _parseExpr();
        }
        params.add(pName);
        if (defVal != null) defaults.add((pName, defVal));
      }
      if (!_match(_TokKind.op, ',')) break;
    }
    _expect(_TokKind.op, ')');
    if (_match(_TokKind.op, '->')) _parseExpr();
    _expect(_TokKind.op, ':');

    final outerScope = _scope;
    _scope = _Scope(outerScope);
    final fnBody = _parseSuite();
    final innerDecls = _scope.declared
        .where((n) => !params.contains(n) && n != varArg && n != kwArg)
        .toList();
    _scope = outerScope;

    if (!isMethod) _declareIfLocal(name);

    final effectiveParams = isMethod && params.isNotEmpty && params.first == 'self' ? params.sublist(1) : params;
    final rawArgs = _fresh('args');
    final buf = StringBuffer();
    if (isMethod) {
      buf.writeln('$name(...$rawArgs) {');
      if (params.isNotEmpty && params.first == 'self') {
        buf.writeln('const self = this;');
      }
    } else {
      buf.writeln('$name = function $name(...$rawArgs) {');
    }
    buf.writeln('let __kw = {};');
    buf.writeln('if ($rawArgs.length > 0 && $rawArgs[$rawArgs.length - 1] && typeof $rawArgs[$rawArgs.length - 1] === "object" && $rawArgs[$rawArgs.length - 1].__kw) {');
    buf.writeln('  __kw = $rawArgs.pop().__kw;');
    buf.writeln('}');
    for (var idx = 0; idx < effectiveParams.length; idx++) {
      final p = effectiveParams[idx];
      final def = defaults.where((d) => d.$1 == p).firstOrNull;
      final fallback = def != null ? def.$2 : 'undefined';
      buf.writeln('let $p = $idx < $rawArgs.length ? $rawArgs[$idx] : (Object.prototype.hasOwnProperty.call(__kw, ${jsonEncode(p)}) ? __kw[${jsonEncode(p)}] : $fallback);');
    }
    if (varArg != null) {
      buf.writeln('let $varArg = __py.tuple($rawArgs.slice(${effectiveParams.length}));');
    }
    if (kwArg != null) {
      buf.writeln('let $kwArg = __py.dict(__kw);');
    }
    if (innerDecls.isNotEmpty) {
      buf.writeln('let ${innerDecls.join(', ')};');
    }
    buf.writeln(fnBody);
    buf.writeln('return null;');
    buf.writeln(isMethod ? '}' : '}; $name.__pyKw = true;');
    return buf.toString();
  }

  String _parseClass() {
    _expect(_TokKind.ident, 'class');
    final name = _expect(_TokKind.ident).text;
    String? base;
    if (_match(_TokKind.op, '(')) {
      if (!_at(_TokKind.op, ')')) {
        if (_cur.kind == _TokKind.ident && _cur.text == 'metaclass' && _peek(1).kind == _TokKind.op && _peek(1).text == '=') {
          throw PythonTranspileError(
            'not_supported',
            'Custom metaclasses are not supported in the ZestSSH Python sandbox.',
            line: _cur.line,
          );
        }
        base = _parseExpr();
        if (_match(_TokKind.op, ',')) {
          while (!_at(_TokKind.op, ')') && !_at(_TokKind.eof)) {
            if (_cur.kind == _TokKind.ident && _cur.text == 'metaclass') {
              throw PythonTranspileError(
                'not_supported',
                'Custom metaclasses are not supported in the ZestSSH Python sandbox.',
                line: _cur.line,
              );
            }
            _next();
          }
        }
      }
      _expect(_TokKind.op, ')');
    }
    _expect(_TokKind.op, ':');
    _expect(_TokKind.newline);
    _expect(_TokKind.indent);

    final methods = <String>[];
    while (!_at(_TokKind.dedent) && !_at(_TokKind.eof)) {
      if (_match(_TokKind.newline)) continue;
      if (_match(_TokKind.ident, 'pass')) {
        _match(_TokKind.newline);
        continue;
      }
      if (_at(_TokKind.ident, 'def')) {
        methods.add(_parseDef(isMethod: true));
      } else {
        // Class attribute assignment or docstring
        _parseSimpleStatement();
      }
    }
    _match(_TokKind.dedent);
    _declareIfLocal(name);

    final clsName = _fresh('Cls_$name');
    final ext = base != null ? ' extends $base.__cls' : '';
    final buf = StringBuffer()
      ..writeln('class $clsName$ext {')
      ..writeln(methods.join('\n'))
      ..writeln('}')
      ..writeln('$clsName.__pyName = ${jsonEncode(name)};')
      ..writeln('$name = function(...args) { const inst = new $clsName(...args); if (typeof inst.__init__ === "function") inst.__init__(...args); return inst; };')
      ..writeln('$name.__cls = $clsName;')
      ..writeln('$clsName.__pyFactory = $name;');
    return buf.toString();
  }

  String _parseTry() {
    _expect(_TokKind.ident, 'try');
    _expect(_TokKind.op, ':');
    final tryBody = _parseSuite();
    final handlers = <(List<String>?, String?, String)>[];
    while (_match(_TokKind.ident, 'except')) {
      List<String>? excTypes;
      String? alias;
      if (!_at(_TokKind.op, ':')) {
        if (_match(_TokKind.op, '(')) {
          excTypes = <String>[];
          while (!_at(_TokKind.op, ')')) {
            excTypes.add(_expect(_TokKind.ident).text);
            if (!_match(_TokKind.op, ',')) break;
          }
          _expect(_TokKind.op, ')');
        } else {
          excTypes = <String>[_expect(_TokKind.ident).text];
        }
        if (_at(_TokKind.op, ',')) {
          throw PythonTranspileError(
            'not_supported',
            'Python 2 syntax "except Type, e:" is not supported; use "except Type as e:".',
            line: _cur.line,
          );
        }
        if (_match(_TokKind.ident, 'as')) {
          alias = _expect(_TokKind.ident).text;
          _declareIfLocal(alias);
        }
      }
      _expect(_TokKind.op, ':');
      final body = _parseSuite();
      handlers.add((excTypes, alias, body));
    }
    String? elseBody;
    if (_match(_TokKind.ident, 'else')) {
      _expect(_TokKind.op, ':');
      elseBody = _parseSuite();
    }
    String? finallyBody;
    if (_match(_TokKind.ident, 'finally')) {
      _expect(_TokKind.op, ':');
      finallyBody = _parseSuite();
    }

    final okFlag = _fresh('tryOk');
    final buf = StringBuffer()
      ..writeln('{')
      ..writeln('let $okFlag = false;')
      ..writeln('try {')
      ..writeln(tryBody)
      ..writeln('$okFlag = true;');
    if (handlers.isNotEmpty) {
      buf.writeln('} catch (__py_active_exc) {');
      var first = true;
      for (final (excTypes, alias, body) in handlers) {
        final String cond;
        if (excTypes == null) {
          cond = 'true';
        } else {
          final typeExprs = [
            for (final t in excTypes)
              (_kPyExceptions.contains(t) && !_isLocalShadowed(t)) ? '__py.$t' : t,
          ];
          cond = '__py.excMatches(__py_active_exc, [${typeExprs.join(', ')}])';
        }
        buf.writeln('${first ? 'if' : 'else if'} ($cond) {');
        if (alias != null) buf.writeln('$alias = __py_active_exc;');
        buf.writeln(body);
        buf.writeln('}');
        first = false;
      }
      buf.writeln('else { throw __py_active_exc; }');
    }
    if (finallyBody != null) {
      buf.writeln('} finally {\n$finallyBody\n}');
    } else {
      buf.writeln('}');
    }
    if (elseBody != null) {
      buf.writeln('if ($okFlag) {\n$elseBody\n}');
    }
    buf.writeln('}');
    return buf.toString();
  }

  String _parseWith() {
    _expect(_TokKind.ident, 'with');
    final expr = _parseExpr();
    String? alias;
    if (_match(_TokKind.ident, 'as')) {
      alias = _expect(_TokKind.ident).text;
      _declareIfLocal(alias);
    }
    _expect(_TokKind.op, ':');
    final body = _parseSuite();
    final ctx = _fresh('ctx');
    return '{\nconst $ctx = $expr;\n${alias != null ? '$alias = $ctx.__enter__();' : '$ctx.__enter__();'}\ntry {\n$body\n} finally { $ctx.__exit__(null, null, null); }\n}';
  }

  // ---- Expressions ----

  String _parseExprList() {
    final first = _parseExpr();
    if (!_at(_TokKind.op, ',')) return first;
    final items = <String>[first];
    while (_match(_TokKind.op, ',')) {
      if (_at(_TokKind.newline) || _at(_TokKind.op, ';') || _at(_TokKind.op, '=') || _at(_TokKind.eof)) break;
      items.add(_parseExpr());
    }
    return '__py.tuple([${items.join(', ')}])';
  }

  String _parseExpr() {
    if (_at(_TokKind.ident, 'lambda')) return _parseLambda();
    final expr = _parseOr();
    if (_match(_TokKind.ident, 'if')) {
      final cond = _parseOr();
      _expect(_TokKind.ident, 'else');
      final otherwise = _parseExpr();
      return '(__py.bool($cond) ? ($expr) : ($otherwise))';
    }
    return expr;
  }

  String _parseLambda() {
    _expect(_TokKind.ident, 'lambda');
    final params = <String>[];
    while (!_at(_TokKind.op, ':')) {
      params.add(_expect(_TokKind.ident).text);
      if (!_match(_TokKind.op, ',')) break;
    }
    _expect(_TokKind.op, ':');
    final body = _parseExpr();
    return '((${params.join(', ')}) => ($body))';
  }

  String _parseOr() {
    var left = _parseAnd();
    while (_match(_TokKind.ident, 'or')) {
      final right = _parseAnd();
      final tmp = _fresh('or');
      left = '((($tmp) => __py.bool($tmp) ? $tmp : ($right))($left))';
    }
    return left;
  }

  String _parseAnd() {
    var left = _parseNot();
    while (_match(_TokKind.ident, 'and')) {
      final right = _parseNot();
      final tmp = _fresh('and');
      left = '((($tmp) => !__py.bool($tmp) ? $tmp : ($right))($left))';
    }
    return left;
  }

  String _parseNot() {
    if (_match(_TokKind.ident, 'not')) {
      return '(!__py.bool(${_parseNot()}))';
    }
    return _parseComparison();
  }

  String _parseComparison() {
    final operands = <String>[_parseBitOr()];
    final ops = <String>[];
    while (true) {
      if (_at(_TokKind.op) && const {'==', '!=', '<', '<=', '>', '>='}.contains(_cur.text)) {
        ops.add(_next().text);
        operands.add(_parseBitOr());
      } else if (_match(_TokKind.ident, 'in')) {
        ops.add('in');
        operands.add(_parseBitOr());
      } else if (_at(_TokKind.ident, 'not') && _peek(1).kind == _TokKind.ident && _peek(1).text == 'in') {
        _i += 2;
        ops.add('not in');
        operands.add(_parseBitOr());
      } else if (_match(_TokKind.ident, 'is')) {
        if (_match(_TokKind.ident, 'not')) {
          ops.add('is not');
        } else {
          ops.add('is');
        }
        operands.add(_parseBitOr());
      } else {
        break;
      }
    }
    if (ops.isEmpty) return operands.single;
    if (ops.length == 1) return _emitCmp(ops.single, operands[0], operands[1]);

    // Chained comparison: `a < b < c` evaluates operands lazily left-to-right and short-circuits
    // as soon as any comparison is false (matching CPython exact side-effect order).
    final steps = StringBuffer();
    final t0 = _fresh('c');
    steps.write('const $t0 = ${operands[0]}; ');
    var prev = t0;
    for (var k = 0; k < ops.length; k++) {
      final nextVar = _fresh('c');
      steps.write('const $nextVar = ${operands[k + 1]}; ');
      steps.write('if (!(${_emitCmp(ops[k], prev, nextVar)})) return false; ');
      prev = nextVar;
    }
    return '(() => { ${steps.toString()}return true; })()';
  }

  String _emitCmp(String op, String a, String b) => switch (op) {
        '==' => '__py.eq($a, $b)',
        '!=' => '(!__py.eq($a, $b))',
        '<' => '__py.lt($a, $b)',
        '<=' => '__py.le($a, $b)',
        '>' => '__py.gt($a, $b)',
        '>=' => '__py.ge($a, $b)',
        'in' => '__py.contains($b, $a)',
        'not in' => '(!__py.contains($b, $a))',
        'is' => '($a === $b)',
        'is not' => '($a !== $b)',
        _ => throw StateError('Unknown comparison op $op'),
      };

  String _parseBitOr() {
    var left = _parseBitXor();
    while (_match(_TokKind.op, '|')) {
      left = '__py.bitOr($left, ${_parseBitXor()})';
    }
    return left;
  }

  String _parseBitXor() {
    var left = _parseBitAnd();
    while (_match(_TokKind.op, '^')) {
      left = '__py.bitXor($left, ${_parseBitAnd()})';
    }
    return left;
  }

  String _parseBitAnd() {
    var left = _parseShift();
    while (_match(_TokKind.op, '&')) {
      left = '__py.bitAnd($left, ${_parseShift()})';
    }
    return left;
  }

  String _parseShift() {
    var left = _parseAdd();
    while (true) {
      if (_match(_TokKind.op, '<<')) {
        left = '__py.lshift($left, ${_parseAdd()})';
      } else if (_match(_TokKind.op, '>>')) {
        left = '__py.rshift($left, ${_parseAdd()})';
      } else {
        break;
      }
    }
    return left;
  }

  String _parseAdd() {
    var left = _parseMul();
    while (true) {
      if (_match(_TokKind.op, '+')) {
        left = '__py.add($left, ${_parseMul()})';
      } else if (_match(_TokKind.op, '-')) {
        left = '__py.sub($left, ${_parseMul()})';
      } else {
        break;
      }
    }
    return left;
  }

  String _parseMul() {
    var left = _parseUnary();
    while (true) {
      if (_match(_TokKind.op, '*')) {
        left = '__py.mul($left, ${_parseUnary()})';
      } else if (_match(_TokKind.op, '/')) {
        left = '__py.truediv($left, ${_parseUnary()})';
      } else if (_match(_TokKind.op, '//')) {
        left = '__py.floordiv($left, ${_parseUnary()})';
      } else if (_match(_TokKind.op, '%')) {
        left = '__py.mod($left, ${_parseUnary()})';
      } else {
        break;
      }
    }
    return left;
  }

  String _parseUnary() {
    if (_match(_TokKind.op, '-')) return '__py.sub(0, ${_parseUnary()})';
    if (_match(_TokKind.op, '+')) return '__py.add(0, ${_parseUnary()})';
    if (_match(_TokKind.op, '~')) return '__py.sub(-1, ${_parseUnary()})';
    return _parsePower();
  }

  String _parsePower() {
    final base = _parsePostfix();
    if (_match(_TokKind.op, '**')) {
      return '__py.pow($base, ${_parseUnary()})';
    }
    return base;
  }

  String _parsePostfix() {
    var expr = _parsePrimary();
    while (true) {
      if (_match(_TokKind.op, '.')) {
        final attr = _expect(_TokKind.ident).text;
        if (_match(_TokKind.op, '(')) {
          final (posArgs, kwArgs) = _parseCallArgs();
          if (attr == 'constructor' || attr == '__proto__' || attr == 'prototype') {
            throw PythonTranspileError('AttributeError', "Access to '$attr' is restricted in the ZestSSH sandbox.", line: _cur.line);
          }
          expr = '__py.callMethod($expr, ${jsonEncode(attr)}, [${posArgs.join(', ')}], {${kwArgs.join(', ')}})';
        } else {
          if (attr == 'constructor' || attr == '__proto__' || attr == 'prototype') {
            expr = '__py.getattr($expr, ${jsonEncode(attr)})';
          } else {
            expr = '$expr.$attr';
          }
        }
      } else if (_match(_TokKind.op, '[')) {
        expr = _parseSubscriptOrSlice(expr);
      } else if (_match(_TokKind.op, '(')) {
        final (posArgs, kwArgs) = _parseCallArgs();
        if (kwArgs.isNotEmpty) {
          posArgs.add('{ __kw: { ${kwArgs.join(', ')} } }');
        }
        expr = '$expr(${posArgs.join(', ')})';
      } else {
        break;
      }
    }
    return expr;
  }

  (List<String>, List<String>) _parseCallArgs() {
    final pos = <String>[];
    final kw = <String>[];
    while (!_at(_TokKind.op, ')') && !_at(_TokKind.eof)) {
      if (_match(_TokKind.op, '**')) {
        // Spread dict into kwargs
        final d = _parseExpr();
        kw.add('...Object.fromEntries($d.items())');
      } else if (_match(_TokKind.op, '*')) {
        pos.add('...__py.iter(${_parseExpr()})');
      } else if (_cur.kind == _TokKind.ident && _peek(1).kind == _TokKind.op && _peek(1).text == '=') {
        final k = _next().text;
        _next(); // '='
        final v = _parseExpr();
        kw.add('${jsonEncode(k)}: $v');
      } else {
        final arg = _parseExpr();
        // Generator expression as sole argument: `sum(x*2 for x in items)`
        if (_at(_TokKind.ident, 'for')) {
          pos.add(_parseComprehensionTail(arg, 'list'));
        } else {
          pos.add(arg);
        }
      }
      if (!_match(_TokKind.op, ',')) break;
    }
    _expect(_TokKind.op, ')');
    return (pos, kw);
  }

  String _parseSubscriptOrSlice(String target) {
    String? start;
    String? stop;
    String? step;
    var isSlice = false;

    if (!_at(_TokKind.op, ':')) {
      start = _parseExpr();
    }
    if (_match(_TokKind.op, ':')) {
      isSlice = true;
      if (!_at(_TokKind.op, ':') && !_at(_TokKind.op, ']')) {
        stop = _parseExpr();
      }
      if (_match(_TokKind.op, ':')) {
        if (!_at(_TokKind.op, ']')) {
          step = _parseExpr();
        }
      }
    }
    _expect(_TokKind.op, ']');
    if (isSlice) {
      return '__py.slice($target, ${start ?? 'null'}, ${stop ?? 'null'}, ${step ?? 'null'})';
    }
    return '__py.getitem($target, ${start ?? 'null'})';
  }

  String _parsePrimary() {
    final tok = _cur;
    if (tok.kind == _TokKind.number) {
      _next();
      return _emitNumber(tok.text);
    }
    if (tok.kind == _TokKind.string) {
      _next();
      // Implicit adjacent string concatenation ("a" "b")
      var combined = tok.text;
      while (_at(_TokKind.string)) {
        combined += _next().text;
      }
      return jsonEncode(combined);
    }
    if (tok.kind == _TokKind.fstring) {
      _next();
      return _emitFString(tok.text, tok.line);
    }
    if (tok.kind == _TokKind.ident) {
      _next();
      final name = tok.text;
      if (name == 'True') return 'true';
      if (name == 'False') return 'false';
      if (name == 'None') return 'null';
      if (_kRefusedBuiltins.contains(name)) {
        throw PythonTranspileError(
          'not_supported',
          'Python builtin "$name" is not allowed in the ZestSSH sandbox.',
          line: tok.line,
        );
      }
      // Route built-in names ONLY if not shadowed by a local variable.
      if (_kPyBuiltins.contains(name) && !_isLocalShadowed(name)) {
        if (name == 'sorted') {
          // Handle sorted(it, key=..., reverse=...) cleanly via helper wrapper
          return '((it, opt) => __py.sorted(it, opt && opt.__kw ? opt.__kw : opt))';
        }
        return '__py.$name';
      }
      if (_kPyExceptions.contains(name) && !_isLocalShadowed(name)) {
        return '__py.$name';
      }
      if (!_isLocalShadowed(name) &&
          const {'Reflect', 'Proxy', 'Function', 'eval', 'globalThis', '__py', '__zestCallSync', '__zestCall'}
              .contains(name)) {
        throw PythonTranspileError('NameError', "name '$name' is not defined", line: _cur.line);
      }
      return name;
    }
    if (_match(_TokKind.op, '(')) {
      if (_match(_TokKind.op, ')')) return '__py.tuple([])';
      final first = _parseExpr();
      if (_at(_TokKind.ident, 'for')) {
        final comp = _parseComprehensionTail(first, 'list');
        _expect(_TokKind.op, ')');
        return comp;
      }
      if (_match(_TokKind.op, ',')) {
        final items = <String>[first];
        while (!_at(_TokKind.op, ')')) {
          items.add(_parseExpr());
          if (!_match(_TokKind.op, ',')) break;
        }
        _expect(_TokKind.op, ')');
        return '__py.tuple([${items.join(', ')}])';
      }
      _expect(_TokKind.op, ')');
      return '($first)';
    }
    if (_match(_TokKind.op, '[')) {
      if (_match(_TokKind.op, ']')) return '[]';
      final first = _parseExpr();
      if (_at(_TokKind.ident, 'for')) {
        final comp = _parseComprehensionTail(first, 'list');
        _expect(_TokKind.op, ']');
        return comp;
      }
      final items = <String>[first];
      while (_match(_TokKind.op, ',')) {
        if (_at(_TokKind.op, ']')) break;
        items.add(_parseExpr());
      }
      _expect(_TokKind.op, ']');
      return '[${items.join(', ')}]';
    }
    if (_match(_TokKind.op, '{')) {
      if (_match(_TokKind.op, '}')) return '__py.dict()';
      final firstKey = _parseExpr();
      if (_match(_TokKind.op, ':')) {
        final firstVal = _parseExpr();
        if (_at(_TokKind.ident, 'for')) {
          final comp = _parseComprehensionTail('[$firstKey, $firstVal]', 'dict');
          _expect(_TokKind.op, '}');
          return comp;
        }
        final pairs = <String>['[$firstKey, $firstVal]'];
        while (_match(_TokKind.op, ',')) {
          if (_at(_TokKind.op, '}')) break;
          final k = _parseExpr();
          _expect(_TokKind.op, ':');
          final v = _parseExpr();
          pairs.add('[$k, $v]');
        }
        _expect(_TokKind.op, '}');
        return '__py.dict([${pairs.join(', ')}])';
      } else {
        // Set literal or comprehension
        if (_at(_TokKind.ident, 'for')) {
          final comp = _parseComprehensionTail(firstKey, 'set');
          _expect(_TokKind.op, '}');
          return comp;
        }
        final items = <String>[firstKey];
        while (_match(_TokKind.op, ',')) {
          if (_at(_TokKind.op, '}')) break;
          items.add(_parseExpr());
        }
        _expect(_TokKind.op, '}');
        return '__py.set([${items.join(', ')}])';
      }
    }
    throw PythonTranspileError('SyntaxError', 'unexpected token "${tok.text}"', line: tok.line);
  }

  String _parseComprehensionTail(String elemExpr, String kind) {
    final outVar = _fresh('comp');
    final clauses = <String>[];
    while (_match(_TokKind.ident, 'for')) {
      final targets = <String>[];
      do {
        targets.add(_expect(_TokKind.ident).text);
      } while (_match(_TokKind.op, ','));
      _expect(_TokKind.ident, 'in');
      final iterExpr = _parseOr();
      final itemVar = targets.length == 1 ? targets.single : _fresh('ci');
      final unpack = targets.length == 1
          ? ''
          : 'const [${targets.join(', ')}] = Array.from(__py.iter($itemVar)); ';
      final ifs = <String>[];
      while (_match(_TokKind.ident, 'if')) {
        ifs.add('if (__py.bool(${_parseOr()}))');
      }
      clauses.add('for (const $itemVar of __py.iter($iterExpr)) { $unpack${ifs.join(' ')} ');
    }
    final init = switch (kind) {
      'dict' => 'const $outVar = __py.dict();',
      'set' => 'const $outVar = __py.set();',
      _ => 'const $outVar = [];',
    };
    final push = switch (kind) {
      'dict' => '{ const __kv = $elemExpr; $outVar.set(__kv[0], __kv[1]); }',
      'set' => '$outVar.add($elemExpr);',
      _ => '$outVar.push($elemExpr);',
    };
    final closes = List.filled(clauses.length, '}').join(' ');
    return '(() => { $init ${clauses.join(' ')} $push $closes return $outVar; })()';
  }

  bool _isLocalShadowed(String name) {
    _Scope? s = _scope;
    while (s != null) {
      if (s.declared.contains(name)) return true;
      s = s.parent;
    }
    return false;
  }

  String _emitNumber(String raw) {
    if (raw.contains('.') || raw.contains('e') || raw.contains('E')) {
      return '__py.float($raw)';
    }
    BigInt? parsed;
    if (raw.startsWith('0x') || raw.startsWith('0X')) {
      parsed = BigInt.tryParse(raw.substring(2), radix: 16);
    } else if (raw.startsWith('0o') || raw.startsWith('0O')) {
      parsed = BigInt.tryParse(raw.substring(2), radix: 8);
    } else if (raw.startsWith('0b') || raw.startsWith('0B')) {
      parsed = BigInt.tryParse(raw.substring(2), radix: 2);
    } else {
      parsed = BigInt.tryParse(raw);
    }
    if (parsed != null && (parsed > BigInt.from(9007199254740991) || parsed < BigInt.from(-9007199254740991))) {
      return '${parsed}n';
    }
    return raw;
  }

  String _emitFString(String template, int line) {
    final parts = <String>[];
    final lit = StringBuffer();
    var idx = 0;
    while (idx < template.length) {
      final ch = template[idx];
      if (ch == '{') {
        if (idx + 1 < template.length && template[idx + 1] == '{') {
          lit.write('{');
          idx += 2;
          continue;
        }
        if (lit.isNotEmpty) {
          parts.add(jsonEncode(lit.toString()));
          lit.clear();
        }
        // Find matching closing brace, respecting nested braces and quotes.
        var depth = 1;
        var j = idx + 1;
        var inQ = '';
        while (j < template.length && depth > 0) {
          final c = template[j];
          if (inQ.isNotEmpty) {
            if (c == '\\') {
              j += 2;
              continue;
            }
            if (c == inQ) inQ = '';
          } else {
            if (c == '"' || c == "'") {
              inQ = c;
            } else if (c == '{') {
              depth++;
            } else if (c == '}') {
              depth--;
              if (depth == 0) break;
            }
          }
          j++;
        }
        if (depth != 0) {
          throw PythonTranspileError('SyntaxError', 'f-string: expecting "}"', line: line);
        }
        final inner = template.substring(idx + 1, j);
        idx = j + 1;
        // Split top-level format specifier after ':'
        var colonAt = -1;
        var d2 = 0;
        var q2 = '';
        for (var k = 0; k < inner.length; k++) {
          final c = inner[k];
          if (q2.isNotEmpty) {
            if (c == '\\') {
              k++;
            } else if (c == q2) {
              q2 = '';
            }
          } else {
            if (c == '"' || c == "'") {
              q2 = c;
            } else if (c == '(' || c == '[' || c == '{') {
              d2++;
            } else if (c == ')' || c == ']' || c == '}') {
              d2--;
            } else if (c == ':' && d2 == 0) {
              colonAt = k;
              break;
            }
          }
        }
        var exprSrc = colonAt >= 0 ? inner.substring(0, colonAt) : inner;
        final spec = colonAt >= 0 ? inner.substring(colonAt + 1) : '';
        var conv = '';
        if (exprSrc.endsWith('!r') || exprSrc.endsWith('!s')) {
          conv = exprSrc.substring(exprSrc.length - 2);
          exprSrc = exprSrc.substring(0, exprSrc.length - 2);
        }
        final subTokens = _PythonLexer(exprSrc).tokenize();
        final subExpr = _PythonParser(subTokens)._parseExpr();
        final converted = conv == '!r' ? '__py.repr($subExpr)' : subExpr;
        if (spec.isEmpty) {
          parts.add('__py.str($converted)');
        } else {
          parts.add('__py.formatSpec($converted, ${jsonEncode(spec)})');
        }
      } else if (ch == '}' && idx + 1 < template.length && template[idx + 1] == '}') {
        lit.write('}');
        idx += 2;
      } else {
        lit.write(ch);
        idx++;
      }
    }
    if (lit.isNotEmpty) parts.add(jsonEncode(lit.toString()));
    if (parts.isEmpty) return '""';
    return '(${parts.join(' + ')})';
  }
}
