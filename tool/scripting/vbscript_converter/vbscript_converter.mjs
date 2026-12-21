// Deterministic VBScript -> JavaScript / TypeScript / Python 3 converter (ZestSSH 6.0, A6).
// Single source of truth used identically by:
//   1. Node.js CLI & A13 corpus tests
//   2. ZestSSH app (inside QuickJS-ng sandbox on all platforms)
//   3. ZestSSH website free client-side browser converter (A12, zero upload)
//
// Zero external dependencies. Never guesses on unsupported constructs: refuses with exact
// line numbers and migration hints.

const ALLOWED_PROGIDS = new Set([
  'scripting.filesystemobject',
  'scripting.dictionary',
]);

const VBS_CONSTANTS = {
  vbcr: { js: '"\\r"', py: '"\\r"' },
  vblf: { js: '"\\n"', py: '"\\n"' },
  vbcrlf: { js: '"\\r\\n"', py: '"\\r\\n"' },
  vbnewline: { js: '"\\r\\n"', py: '"\\r\\n"' },
  vbtab: { js: '"\\t"', py: '"\\t"' },
  vbnullstring: { js: '""', py: '""' },
  vbok: { js: '1', py: '1' },
  vbcancel: { js: '2', py: '2' },
  vbabort: { js: '3', py: '3' },
  vbretry: { js: '4', py: '4' },
  vbignore: { js: '5', py: '5' },
  vbyes: { js: '6', py: '6' },
  vbno: { js: '7', py: '7' },
  vbokonly: { js: '0', py: '0' },
  vbokcancel: { js: '1', py: '1' },
  vbyesnocancel: { js: '3', py: '3' },
  vbyesno: { js: '4', py: '4' },
  vbcritical: { js: '16', py: '16' },
  vbquestion: { js: '32', py: '32' },
  vbexclamation: { js: '48', py: '48' },
  vbinformation: { js: '64', py: '64' },
  forreading: { js: '1', py: '1' },
  forwriting: { js: '2', py: '2' },
  forappending: { js: '8', py: '8' },
};

const KEYWORDS = new Set([
  'option', 'explicit', 'dim', 'redim', 'preserve', 'const', 'set', 'call',
  'if', 'then', 'else', 'elseif', 'end', 'select', 'case',
  'for', 'to', 'step', 'next', 'each', 'in',
  'do', 'while', 'until', 'loop', 'wend',
  'sub', 'function', 'byval', 'byref', 'exit',
  'on', 'error', 'resume', 'goto',
  'and', 'or', 'not', 'xor', 'mod', 'is',
  'true', 'false', 'nothing', 'empty', 'null',
  'class', 'withevents', 'private', 'public', 'property', 'new',
]);

// Reserved identifiers in JavaScript / TypeScript / Python 3 that must be safely renamed when used
// as VBScript variable or procedure names (e.g. Dim pass, default, new).
const TARGET_RESERVED = new Set([
  'pass', 'default', 'new', 'class', 'return', 'import', 'from', 'in', 'is', 'def', 'lambda',
  'try', 'catch', 'finally', 'throw', 'delete', 'typeof', 'void', 'var', 'let', 'const', 'switch',
  'break', 'continue', 'yield', 'await', 'async', 'with', 'global', 'nonlocal', 'assert', 'del',
  'raise', 'elif', 'none', 'true', 'false', 'null', 'undefined', 'this', 'super', 'eval', 'arguments',
  'package', 'interface', 'implements', 'extends', 'export', 'static', 'enum', 'debugger', 'instanceof',
]);

function safeIdent(name) {
  const low = name.toLowerCase();
  if (TARGET_RESERVED.has(low) || TARGET_RESERVED.has(name)) return `_v_${name}`;
  return name;
}

const VBS_BUILTINS = new Set([
  'msgbox', 'inputbox', 'len', 'left', 'right', 'mid', 'instr', 'trim', 'ltrim', 'rtrim',
  'ucase', 'lcase', 'split', 'join', 'replace', 'cint', 'clng', 'cdbl', 'cstr', 'cbool',
  'isnumeric', 'isempty', 'isnull', 'isarray', 'ubound', 'lbound', 'array', 'chr', 'asc',
  'space', 'string', 'createobject', 'abs', 'int', 'fix', 'sgn', 'round', 'hex', 'oct',
]);

// ============================================================================
// Lexer
// ============================================================================

function tokenize(source) {
  const src = source.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
  const tokens = [];
  let pos = 0;
  let line = 1;

  while (pos < src.length) {
    const ch = src[pos];

    if (ch === ' ' || ch === '\t') {
      pos++;
      continue;
    }

    // Line continuation: space/_ followed by newline
    if (ch === '_') {
      let j = pos + 1;
      while (j < src.length && (src[j] === ' ' || src[j] === '\t')) j++;
      if (j < src.length && src[j] === '\n') {
        pos = j + 1;
        line++;
        continue;
      }
    }

    if (ch === '\n') {
      if (tokens.length > 0 && tokens[tokens.length - 1].kind !== 'newline') {
        tokens.push({ kind: 'newline', text: '\n', line });
      }
      pos++;
      line++;
      continue;
    }

    // Statement separator ':'
    if (ch === ':') {
      if (tokens.length > 0 && tokens[tokens.length - 1].kind !== 'newline') {
        tokens.push({ kind: 'newline', text: ':', line });
      }
      pos++;
      continue;
    }

    // Comments: ' or SecureCRT header # $language / # $interface at line start
    if (ch === "'" || (ch === '#' && (tokens.length === 0 || tokens[tokens.length - 1].kind === 'newline') && src.slice(pos, pos + 15).toLowerCase().includes('$'))) {
      while (pos < src.length && src[pos] !== '\n') pos++;
      continue;
    }

    // String literal with "" escape
    if (ch === '"') {
      const startLine = line;
      pos++;
      let val = '';
      let closed = false;
      while (pos < src.length) {
        if (src[pos] === '"') {
          if (src[pos + 1] === '"') {
            val += '"';
            pos += 2;
          } else {
            pos++;
            closed = true;
            break;
          }
        } else if (src[pos] === '\n') {
          break;
        } else {
          val += src[pos++];
        }
      }
      if (!closed) {
        throw { line: startLine, code: 'SyntaxError', message: 'Unterminated VBScript string literal.', hint: 'Close the string with a matching double quote.' };
      }
      tokens.push({ kind: 'string', text: val, line: startLine });
      continue;
    }

    // Hex literal &H...
    if (ch === '&' && (src[pos + 1] === 'H' || src[pos + 1] === 'h')) {
      const start = pos;
      pos += 2;
      while (pos < src.length && /[0-9a-fA-F]/.test(src[pos])) pos++;
      const hex = src.slice(start + 2, pos);
      tokens.push({ kind: 'number', text: String(parseInt(hex || '0', 16)), line });
      continue;
    }

    // Number literal
    if (/[0-9]/.test(ch) || (ch === '.' && /[0-9]/.test(src[pos + 1] || ''))) {
      const start = pos;
      while (pos < src.length && /[0-9]/.test(src[pos])) pos++;
      if (src[pos] === '.') {
        pos++;
        while (pos < src.length && /[0-9]/.test(src[pos])) pos++;
      }
      if (src[pos] === 'e' || src[pos] === 'E') {
        pos++;
        if (src[pos] === '+' || src[pos] === '-') pos++;
        while (pos < src.length && /[0-9]/.test(src[pos])) pos++;
      }
      tokens.push({ kind: 'number', text: src.slice(start, pos), line });
      continue;
    }

    // Identifier or keyword (or Rem comment)
    if (/[A-Za-z_]/.test(ch)) {
      const start = pos;
      while (pos < src.length && /[A-Za-z0-9_]/.test(src[pos])) pos++;
      const word = src.slice(start, pos);
      const lower = word.toLowerCase();
      if (lower === 'rem' && (tokens.length === 0 || tokens[tokens.length - 1].kind === 'newline')) {
        while (pos < src.length && src[pos] !== '\n') pos++;
        continue;
      }
      tokens.push({
        kind: KEYWORDS.has(lower) ? 'kw' : 'ident',
        text: word,
        lower,
        line,
      });
      continue;
    }

    // Operators
    const two = src.slice(pos, pos + 2);
    if (two === '<>' || two === '<=' || two === '>=') {
      tokens.push({ kind: 'op', text: two, line });
      pos += 2;
      continue;
    }
    if ('=<>+-*/\\^&().,'.includes(ch)) {
      tokens.push({ kind: 'op', text: ch, line });
      pos++;
      continue;
    }

    throw { line, code: 'SyntaxError', message: `Unexpected character "${ch}" in VBScript.`, hint: 'Check for unsupported syntax or stray punctuation.' };
  }

  tokens.push({ kind: 'eof', text: '', line });
  return tokens;
}

// ============================================================================
// Recursive-Descent AST Parser
// ============================================================================

class Parser {
  constructor(tokens) {
    this.tokens = tokens;
    this.i = 0;
    this.errors = [];
    this.warnings = [];
    this.usesFso = false;
    this.usesDict = false;
  }

  cur() { return this.tokens[Math.min(this.i, this.tokens.length - 1)]; }
  peek(offset) { return this.tokens[Math.min(this.i + offset, this.tokens.length - 1)]; }
  next() { return this.tokens[Math.min(this.i++, this.tokens.length - 1)]; }

  atKw(w) { return this.cur().kind === 'kw' && this.cur().lower === w; }
  matchKw(w) { if (this.atKw(w)) { this.i++; return true; } return false; }
  atOp(o) { return this.cur().kind === 'op' && this.cur().text === o; }
  matchOp(o) { if (this.atOp(o)) { this.i++; return true; } return false; }
  atNl() { return this.cur().kind === 'newline' || this.cur().kind === 'eof'; }
  skipNl() { while (this.cur().kind === 'newline') this.i++; }

  refuse(line, code, message, hint) {
    this.errors.push({ line, code, message, hint });
    // Skip to end of line to collect any additional refusal diagnostics cleanly.
    while (!this.atNl() && this.cur().kind !== 'eof') this.i++;
    this.skipNl();
  }

  parseProgram() {
    const body = [];
    this.skipNl();
    while (this.cur().kind !== 'eof') {
      const stmt = this.parseStatement();
      if (stmt) body.push(stmt);
      this.skipNl();
    }
    return { type: 'Program', body };
  }

  parseBlockUntil(stopPred) {
    const body = [];
    this.skipNl();
    while (this.cur().kind !== 'eof' && !stopPred()) {
      const stmt = this.parseStatement();
      if (stmt) body.push(stmt);
      this.skipNl();
    }
    return body;
  }

  parseStatement() {
    const t = this.cur();
    const line = t.line;

    // Optional Public / Private prefix
    if (this.matchKw('public') || this.matchKw('private')) {
      return this.parseStatement();
    }

    // Refused constructs
    if (this.atKw('on') && this.peek(1).kind === 'kw' && this.peek(1).lower === 'error') {
      this.refuse(
        line,
        'unsupported_on_error',
        'On Error Resume Next / On Error GoTo is not converted automatically.',
        'Replace On Error with explicit return-value checks (e.g. WaitForString timeout) or try/catch around the failing step.'
      );
      return null;
    }
    if (this.atKw('class')) {
      this.refuse(line, 'unsupported_class', 'VBScript Class definitions are not converted automatically.', 'Convert VBScript classes to plain objects or JS/Python classes manually.');
      return null;
    }
    if (this.atKw('withevents')) {
      this.refuse(line, 'unsupported_withevents', 'WithEvents COM bindings are not supported.', 'Use ZestSSH scripting events or crt.* calls instead.');
      return null;
    }

    // Option Explicit
    if (this.matchKw('option')) {
      this.matchKw('explicit');
      return { type: 'OptionExplicit', line };
    }

    // Dim / ReDim
    if (this.matchKw('dim')) return this.parseDim(line, false);
    if (this.matchKw('redim')) {
      const preserve = this.matchKw('preserve');
      return this.parseDim(line, true, preserve);
    }

    // Const
    if (this.matchKw('const')) {
      const name = this.expectIdent();
      this.expectOp('=');
      const value = this.parseExpr();
      return { type: 'Const', name, value, line };
    }

    // Sub / Function
    if (this.matchKw('sub')) return this.parseProc('Sub', line);
    if (this.matchKw('function')) return this.parseProc('Function', line);

    // If
    if (this.matchKw('if')) return this.parseIf(line);

    // Select Case
    if (this.matchKw('select')) return this.parseSelect(line);

    // For / For Each
    if (this.matchKw('for')) return this.parseFor(line);

    // Do ... Loop
    if (this.matchKw('do')) return this.parseDo(line);

    // While ... Wend
    if (this.matchKw('while')) return this.parseWhile(line);

    // Exit Sub / Function / For / Do
    if (this.matchKw('exit')) {
      const what = this.next().lower || '';
      return { type: 'Exit', what, line };
    }

    // Set x = expr
    if (this.matchKw('set')) {
      const target = this.parseLValue();
      this.expectOp('=');
      const value = this.parseExpr();
      return { type: 'Assign', target, value, isSet: true, line };
    }

    // Call foo(a, b)
    if (this.matchKw('call')) {
      const expr = this.parsePrimaryAndPostfix();
      return { type: 'ExprStmt', expr, line };
    }

    // Dynamic code execution refusal: Execute, ExecuteGlobal, Eval
    if (t.kind === 'ident' && ['execute', 'executeglobal', 'eval'].includes(t.lower)) {
      this.refuse(
        line,
        'unsupported_dynamic_exec',
        `${t.text} is refused for sandbox security.`,
        'Replace dynamic code execution with normal functions or lookup tables.'
      );
      return null;
    }

    // Assignment or bare/parenthesized procedure call
    const lhs = this.parseLValue();
    if (this.matchOp('=')) {
      const value = this.parseExpr();
      return { type: 'Assign', target: lhs, value, isSet: false, line };
    }

    // Bare procedure call without parens: `crt.Screen.Send "show ver" & vbCr` or `MsgBox "Hi", vbOKOnly, "Title"`
    if (!this.atNl() && !this.atKw('else') && !this.atKw('endif')) {
      const args = [this.parseExpr()];
      while (this.matchOp(',')) {
        if (this.atOp(',') || this.atNl()) {
          args.push({ type: 'Literal', value: null, kind: 'empty', line });
        } else {
          args.push(this.parseExpr());
        }
      }
      return { type: 'ExprStmt', expr: { type: 'Call', callee: lhs, args, line }, line };
    }

    if (lhs.type === 'Call') {
      // VBScript rule: statement-level `SubName (arg)` or `SubName(arg)` without `Call` passes single arg ByVal!
      if (lhs.args.length === 1 && lhs.args[0].type === 'Ident') {
        lhs.args[0] = { type: 'Paren', expr: lhs.args[0], line: lhs.args[0].line };
      }
      return { type: 'ExprStmt', expr: lhs, line };
    }
    // Zero-arg bare sub call like `Main`
    return { type: 'ExprStmt', expr: { type: 'Call', callee: lhs, args: [], line }, line };
  }

  parseDim(line, isRedim, preserve = false) {
    const decls = [];
    do {
      const name = this.expectIdent();
      let size = null;
      if (this.matchOp('(')) {
        if (!this.atOp(')')) {
          size = this.parseExpr();
        }
        this.expectOp(')');
      }
      decls.push({ name, size });
    } while (this.matchOp(','));
    return { type: isRedim ? 'ReDim' : 'Dim', decls, preserve, line };
  }

  parseProc(kind, line) {
    const name = this.expectIdent();
    const params = [];
    if (this.matchOp('(')) {
      while (!this.atOp(')') && this.cur().kind !== 'eof') {
        let mode = 'byref'; // VBScript default is ByRef!
        if (this.matchKw('byval')) mode = 'byval';
        else if (this.matchKw('byref')) mode = 'byref';
        const pName = this.expectIdent();
        if (this.matchOp('(')) this.expectOp(')'); // array param syntax `arr()`
        params.push({ name: pName, mode });
        if (!this.matchOp(',')) break;
      }
      this.expectOp(')');
    }
    const endKw = kind.toLowerCase();
    const body = this.parseBlockUntil(() => this.atKw('end') && this.peek(1).kind === 'kw' && this.peek(1).lower === endKw);
    this.expectKw('end');
    this.expectKw(endKw);
    return { type: 'Proc', kind, name, params, body, line };
  }

  parseIf(line) {
    const test = this.parseExpr();
    this.expectKw('then');
    // Single-line If: `If cond Then stmt [Else stmt]`
    if (!this.atNl()) {
      const cons = [this.parseStatement()];
      let alt = [];
      if (this.matchKw('else')) {
        alt = [this.parseStatement()];
      }
      return { type: 'If', test, consequent: cons, elseIfs: [], alternate: alt, line };
    }
    const consequent = this.parseBlockUntil(() =>
      this.atKw('elseif') || this.atKw('else') || (this.atKw('end') && this.peek(1).lower === 'if')
    );
    const elseIfs = [];
    while (this.matchKw('elseif')) {
      const eLine = this.cur().line;
      const eTest = this.parseExpr();
      this.expectKw('then');
      const eBody = this.parseBlockUntil(() =>
        this.atKw('elseif') || this.atKw('else') || (this.atKw('end') && this.peek(1).lower === 'if')
      );
      elseIfs.push({ test: eTest, body: eBody, line: eLine });
    }
    let alternate = [];
    if (this.matchKw('else')) {
      alternate = this.parseBlockUntil(() => this.atKw('end') && this.peek(1).lower === 'if');
    }
    this.expectKw('end');
    this.expectKw('if');
    return { type: 'If', test, consequent, elseIfs, alternate, line };
  }

  parseSelect(line) {
    this.expectKw('case');
    const expr = this.parseExpr();
    this.skipNl();
    const cases = [];
    let elseBody = null;
    while (this.matchKw('case')) {
      if (this.matchKw('else')) {
        elseBody = this.parseBlockUntil(() => this.atKw('end') && this.peek(1).lower === 'select');
        break;
      }
      const values = [this.parseExpr()];
      while (this.matchOp(',')) values.push(this.parseExpr());
      const body = this.parseBlockUntil(() => this.atKw('case') || (this.atKw('end') && this.peek(1).lower === 'select'));
      cases.push({ values, body });
    }
    this.expectKw('end');
    this.expectKw('select');
    return { type: 'Select', expr, cases, elseBody, line };
  }

  parseFor(line) {
    if (this.matchKw('each')) {
      const variable = this.expectIdent();
      this.expectKw('in');
      const iterable = this.parseExpr();
      const body = this.parseBlockUntil(() => this.atKw('next'));
      this.expectKw('next');
      if (this.cur().kind === 'ident') this.next();
      return { type: 'ForEach', variable, iterable, body, line };
    }
    const variable = this.expectIdent();
    this.expectOp('=');
    const start = this.parseExpr();
    this.expectKw('to');
    const end = this.parseExpr();
    let step = null;
    if (this.matchKw('step')) step = this.parseExpr();
    const body = this.parseBlockUntil(() => this.atKw('next'));
    this.expectKw('next');
    if (this.cur().kind === 'ident') this.next();
    return { type: 'For', variable, start, end, step, body, line };
  }

  parseDo(line) {
    let preKind = null;
    let preTest = null;
    if (this.matchKw('while')) { preKind = 'while'; preTest = this.parseExpr(); }
    else if (this.matchKw('until')) { preKind = 'until'; preTest = this.parseExpr(); }
    const body = this.parseBlockUntil(() => this.atKw('loop'));
    this.expectKw('loop');
    let postKind = null;
    let postTest = null;
    if (this.matchKw('while')) { postKind = 'while'; postTest = this.parseExpr(); }
    else if (this.matchKw('until')) { postKind = 'until'; postTest = this.parseExpr(); }
    return { type: 'DoLoop', preKind, preTest, postKind, postTest, body, line };
  }

  parseWhile(line) {
    const test = this.parseExpr();
    const body = this.parseBlockUntil(() => this.atKw('wend'));
    this.expectKw('wend');
    return { type: 'DoLoop', preKind: 'while', preTest: test, postKind: null, postTest: null, body, line };
  }

  // ---- Expressions ----

  parseExpr() { return this.parseOr(); }

  parseOr() {
    let left = this.parseXor();
    while (this.matchKw('or')) left = { type: 'Binary', op: 'Or', left, right: this.parseXor(), line: left.line };
    return left;
  }
  parseXor() {
    let left = this.parseAnd();
    while (this.matchKw('xor')) left = { type: 'Binary', op: 'Xor', left, right: this.parseAnd(), line: left.line };
    return left;
  }
  parseAnd() {
    let left = this.parseNot();
    while (this.matchKw('and')) left = { type: 'Binary', op: 'And', left, right: this.parseNot(), line: left.line };
    return left;
  }
  parseNot() {
    if (this.matchKw('not')) {
      const line = this.cur().line;
      return { type: 'Unary', op: 'Not', arg: this.parseNot(), line };
    }
    return this.parseCmp();
  }
  parseCmp() {
    let left = this.parseConcat();
    while (true) {
      if (this.matchKw('is')) {
        left = { type: 'Binary', op: 'Is', left, right: this.parseConcat(), line: left.line };
      } else if (this.cur().kind === 'op' && ['=', '<>', '<', '<=', '>', '>='].includes(this.cur().text)) {
        const op = this.next().text;
        left = { type: 'Binary', op, left, right: this.parseConcat(), line: left.line };
      } else break;
    }
    return left;
  }
  parseConcat() {
    let left = this.parseAdd();
    while (this.matchOp('&')) left = { type: 'Binary', op: '&', left, right: this.parseAdd(), line: left.line };
    return left;
  }
  parseAdd() {
    let left = this.parseMod();
    while (this.cur().kind === 'op' && (this.cur().text === '+' || this.cur().text === '-')) {
      const op = this.next().text;
      left = { type: 'Binary', op, left, right: this.parseMod(), line: left.line };
    }
    return left;
  }
  parseMod() {
    let left = this.parseIntDiv();
    while (this.matchKw('mod')) left = { type: 'Binary', op: 'Mod', left, right: this.parseIntDiv(), line: left.line };
    return left;
  }
  parseIntDiv() {
    let left = this.parseMul();
    while (this.matchOp('\\')) left = { type: 'Binary', op: '\\', left, right: this.parseMul(), line: left.line };
    return left;
  }
  parseMul() {
    let left = this.parseUnary();
    while (this.cur().kind === 'op' && (this.cur().text === '*' || this.cur().text === '/')) {
      const op = this.next().text;
      left = { type: 'Binary', op, left, right: this.parseUnary(), line: left.line };
    }
    return left;
  }
  parseUnary() {
    if (this.matchOp('-')) return { type: 'Unary', op: '-', arg: this.parseUnary(), line: this.cur().line };
    if (this.matchOp('+')) return { type: 'Unary', op: '+', arg: this.parseUnary(), line: this.cur().line };
    return this.parsePow();
  }
  parsePow() {
    let left = this.parsePrimaryAndPostfix();
    while (this.matchOp('^')) left = { type: 'Binary', op: '^', left, right: this.parseUnary(), line: left.line };
    return left;
  }

  parseLValue() {
    return this.parsePrimaryAndPostfix();
  }

  parsePrimaryAndPostfix() {
    let expr = this.parsePrimary();
    while (true) {
      if (this.matchOp('.')) {
        const prop = this.expectIdentOrKw();
        expr = { type: 'Member', object: expr, property: prop, line: expr.line };
      } else if (this.matchOp('(')) {
        const args = [];
        if (!this.atOp(')')) {
          do {
            if (this.atOp(',') || this.atOp(')')) {
              args.push({ type: 'Literal', value: null, kind: 'empty', line: expr.line });
            } else {
              args.push(this.parseExpr());
            }
          } while (this.matchOp(','));
        }
        this.expectOp(')');
        expr = this._checkSpecialCall({ type: 'Call', callee: expr, args, line: expr.line });
      } else break;
    }
    return expr;
  }

  _checkSpecialCall(node) {
    if (node.callee.type === 'Member' && node.callee.object.type === 'Ident' &&
        node.callee.object.name.toLowerCase() === 'wscript') {
      this.refuse(
        node.line,
        'unsupported_wscript',
        `WScript.${node.callee.property}() is not supported in ZestSSH.`,
        'Use crt.Sleep / crt.Arguments / CreateObject("Scripting.FileSystemObject") instead of WScript.'
      );
      return node;
    }
    if (node.callee.type === 'Ident') {
      const low = node.callee.name.toLowerCase();
      if (low === 'eval' || low === 'execute' || low === 'executeglobal') {
        this.refuse(node.line, 'unsupported_dynamic_exec', `${node.callee.name}() is refused for sandbox security.`, 'Replace dynamic code execution with explicit code.');
      } else if (low === 'getobject') {
        this.refuse(node.line, 'unsupported_getobject', 'GetObject() COM binding is not supported in ZestSSH.', 'Remove external COM automation or pass data via files.');
      } else if (low === 'createobject') {
        const arg0 = node.args[0];
        if (!arg0 || arg0.type !== 'Literal' || arg0.kind !== 'string') {
          this.refuse(node.line, 'unsupported_createobject', 'CreateObject() with a dynamic ProgID cannot be verified safely.', 'Pass a literal "Scripting.FileSystemObject" or "Scripting.Dictionary".');
        } else {
          const progId = String(arg0.value).trim().toLowerCase();
          if (!ALLOWED_PROGIDS.has(progId)) {
            this.refuse(
              node.line,
              'unsupported_createobject',
              `CreateObject("${arg0.value}") is not supported in ZestSSH.`,
              'Only Scripting.FileSystemObject (scoped to granted folder) and Scripting.Dictionary are supported.'
            );
          } else {
            if (progId === 'scripting.filesystemobject') this.usesFso = true;
            if (progId === 'scripting.dictionary') this.usesDict = true;
          }
        }
      }
    }
    return node;
  }

  parsePrimary() {
    const t = this.cur();
    if (t.kind === 'number') { this.next(); return { type: 'Literal', value: Number(t.text), kind: 'number', line: t.line }; }
    if (t.kind === 'string') { this.next(); return { type: 'Literal', value: t.text, kind: 'string', line: t.line }; }
    if (t.kind === 'kw') {
      if (t.lower === 'true') { this.next(); return { type: 'Literal', value: true, kind: 'bool', line: t.line }; }
      if (t.lower === 'false') { this.next(); return { type: 'Literal', value: false, kind: 'bool', line: t.line }; }
      if (t.lower === 'nothing') { this.next(); return { type: 'Literal', value: null, kind: 'nothing', line: t.line }; }
      if (t.lower === 'empty') { this.next(); return { type: 'Literal', value: undefined, kind: 'empty', line: t.line }; }
      if (t.lower === 'null') { this.next(); return { type: 'Literal', value: null, kind: 'null', line: t.line }; }
      if (t.lower === 'new') {
        this.next();
        const cls = this.cur().text || '';
        if (this.cur().kind === 'ident') this.next();
        this.refuse(
          t.line,
          'unsupported_new_object',
          `"New ${cls}" is not supported in the VBScript converter.`,
          'Use standard JS/Python RegExp or classes directly after conversion.'
        );
        return { type: 'Literal', value: null, kind: 'null', line: t.line };
      }
    }
    if (t.kind === 'ident') {
      this.next();
      return { type: 'Ident', name: t.text, line: t.line };
    }
    if (this.matchOp('(')) {
      const inner = this.parseExpr();
      this.expectOp(')');
      return { type: 'Paren', expr: inner, line: t.line };
    }
    throw { line: t.line, code: 'SyntaxError', message: `Unexpected token "${t.text}" in expression.`, hint: 'Check VBScript syntax near this line.' };
  }

  expectIdent() {
    const t = this.cur();
    if (t.kind !== 'ident') {
      throw { line: t.line, code: 'SyntaxError', message: `Expected identifier, found "${t.text}".`, hint: 'Check variable or procedure name.' };
    }
    this.next();
    return t.text;
  }

  expectIdentOrKw() {
    const t = this.cur();
    if (t.kind !== 'ident' && t.kind !== 'kw') {
      throw { line: t.line, code: 'SyntaxError', message: `Expected property name, found "${t.text}".`, hint: 'Check member access syntax.' };
    }
    this.next();
    return t.text;
  }

  expectKw(w) {
    if (!this.matchKw(w)) {
      const t = this.cur();
      throw { line: t.line, code: 'SyntaxError', message: `Expected "${w}", found "${t.text}".`, hint: `Check matching "${w}" keyword.` };
    }
  }

  expectOp(o) {
    if (!this.matchOp(o)) {
      const t = this.cur();
      throw { line: t.line, code: 'SyntaxError', message: `Expected "${o}", found "${t.text}".`, hint: `Check matching "${o}".` };
    }
  }
}

// ============================================================================
// ByRef, Scope, Builtin Whitelist & Option Explicit Analysis Pass
// ============================================================================

function analyzeByRef(program, errors) {
  const procMap = new Map(); // lowerName -> { proc, mutated: Set<lowerName>, locals: Set<lowerName>, localArrays: Set<lowerName>, explicitLocals: Set<lowerName> }
  const globalArrays = new Set();
  const topLevelVars = new Map(); // lowerName -> canonicalName (all hoisted top-level vars)
  const explicitGlobals = new Set();
  let optionExplicit = false;

  for (const s of program.body) {
    if (s && s.type === 'OptionExplicit') optionExplicit = true;
    if (s && s.type === 'Proc') {
      const localMap = new Map();
      for (const p of s.params) localMap.set(p.name.toLowerCase(), p.name);
      procMap.set(s.name.toLowerCase(), {
        proc: s,
        mutated: new Set(),
        locals: localMap, // lowerName -> canonicalName
        localArrays: new Set(),
        explicitLocals: new Set(s.params.map((p) => p.name.toLowerCase())),
      });
    }
  }

  const knownGlobals = new Set(['crt', 'wscript', ...Object.keys(VBS_CONSTANTS)]);

  function collectExprReads(node, isTop, info) {
    if (!node || typeof node !== 'object') return;
    if (Array.isArray(node)) { for (const x of node) collectExprReads(x, isTop, info); return; }
    if (node.type === 'Member') { collectExprReads(node.object, isTop, info); return; }
    if (node.type === 'Call') {
      if (node.callee.type !== 'Ident') collectExprReads(node.callee, isTop, info);
      for (const a of node.args) collectExprReads(a, isTop, info);
      return;
    }
    if (node.type === 'Ident') {
      const low = node.name.toLowerCase();
      if (knownGlobals.has(low) || VBS_BUILTINS.has(low) || procMap.has(low)) return;
      if (isTop) {
        if (!topLevelVars.has(low)) topLevelVars.set(low, node.name);
      } else {
        const isRet = info.proc.kind === 'Function' && low === info.proc.name.toLowerCase();
        if (!isRet && !topLevelVars.has(low) && !info.locals.has(low)) {
          info.locals.set(low, node.name);
        }
      }
      return;
    }
    for (const k of Object.keys(node)) {
      if (k === 'line' || k === 'type' || k === 'kind' || k === 'op' || k === 'name') continue;
      collectExprReads(node[k], isTop, info);
    }
  }

  function collectScopeVars(stmts, isTop, info) {
    for (const s of stmts) {
      if (!s || s.type === 'Proc') continue;
      if (s.type === 'Dim' || s.type === 'ReDim') {
        for (const d of s.decls) {
          const low = d.name.toLowerCase();
          if (isTop) {
            if (!topLevelVars.has(low)) topLevelVars.set(low, d.name);
            explicitGlobals.add(low);
            if (d.size !== null) globalArrays.add(low);
          } else {
            if (!info.locals.has(low)) info.locals.set(low, d.name);
            info.explicitLocals.add(low);
            if (d.size !== null) info.localArrays.add(low);
          }
          if (d.size) collectExprReads(d.size, isTop, info);
        }
      } else if (s.type === 'Const') {
        const low = s.name.toLowerCase();
        if (isTop) {
          if (!topLevelVars.has(low)) topLevelVars.set(low, s.name);
          explicitGlobals.add(low);
        } else {
          if (!info.locals.has(low)) info.locals.set(low, s.name);
          info.explicitLocals.add(low);
        }
        collectExprReads(s.value, isTop, info);
      } else if (s.type === 'For' || s.type === 'ForEach') {
        const low = s.variable.toLowerCase();
        if (isTop) {
          if (!topLevelVars.has(low)) topLevelVars.set(low, s.variable);
        } else {
          if (!topLevelVars.has(low) && !info.locals.has(low)) info.locals.set(low, s.variable);
        }
        if (s.start) collectExprReads(s.start, isTop, info);
        if (s.end) collectExprReads(s.end, isTop, info);
        if (s.step) collectExprReads(s.step, isTop, info);
        if (s.iterable) collectExprReads(s.iterable, isTop, info);
      } else if (s.type === 'Assign') {
        if (s.target.type === 'Ident') {
          const low = s.target.name.toLowerCase();
          if (isTop) {
            if (!procMap.has(low) && !topLevelVars.has(low)) topLevelVars.set(low, s.target.name);
          } else {
            const isReturn = info.proc.kind === 'Function' && low === info.proc.name.toLowerCase();
            if (!isReturn && !topLevelVars.has(low) && !procMap.has(low) && !info.locals.has(low)) {
              info.locals.set(low, s.target.name);
            }
          }
        } else {
          collectExprReads(s.target, isTop, info);
        }
        collectExprReads(s.value, isTop, info);
      } else if (s.type === 'ExprStmt') {
        collectExprReads(s.expr, isTop, info);
      } else if (s.type === 'If') {
        collectExprReads(s.test, isTop, info);
        if (s.elseIfs) for (const e of s.elseIfs) collectExprReads(e.test, isTop, info);
      } else if (s.type === 'Select') {
        collectExprReads(s.expr, isTop, info);
      } else if (s.type === 'DoLoop') {
        if (s.preTest) collectExprReads(s.preTest, isTop, info);
        if (s.postTest) collectExprReads(s.postTest, isTop, info);
      }
      if (s.body) collectScopeVars(s.body, isTop, info);
      if (s.consequent) collectScopeVars(s.consequent, isTop, info);
      if (s.alternate) collectScopeVars(s.alternate, isTop, info);
      if (s.elseIfs) for (const e of s.elseIfs) collectScopeVars(e.body, isTop, info);
      if (s.cases) for (const c of s.cases) collectScopeVars(c.body, isTop, info);
      if (s.elseBody) collectScopeVars(s.elseBody, isTop, info);
    }
  }
  collectScopeVars(program.body, true, null);
  for (const info of procMap.values()) {
    collectScopeVars(info.proc.body, false, info);
  }

  // Fixed-point ByRef mutation propagation (handles ByRef forwarding: Sub A(x): B x: End Sub).
  for (const info of procMap.values()) {
    const byrefSet = new Set(info.proc.params.filter((p) => p.mode === 'byref').map((p) => p.name.toLowerCase()));
    function walkDirect(stmts) {
      for (const st of stmts) {
        if (!st) continue;
        if (st.type === 'Assign' && st.target.type === 'Ident') {
          const low = st.target.name.toLowerCase();
          if (byrefSet.has(low)) info.mutated.add(low);
        }
        if (st.body) walkDirect(st.body);
        if (st.consequent) walkDirect(st.consequent);
        if (st.alternate) walkDirect(st.alternate);
        if (st.elseIfs) for (const e of st.elseIfs) walkDirect(e.body);
        if (st.cases) for (const c of st.cases) walkDirect(c.body);
        if (st.elseBody) walkDirect(st.elseBody);
      }
    }
    walkDirect(info.proc.body);
  }
  let changed = true;
  while (changed) {
    changed = false;
    for (const info of procMap.values()) {
      const byrefSet = new Set(info.proc.params.filter((p) => p.mode === 'byref').map((p) => p.name.toLowerCase()));
      function walkFwd(node) {
        if (!node || typeof node !== 'object') return;
        if (Array.isArray(node)) { for (const x of node) walkFwd(x); return; }
        if (node.type === 'Call' && node.callee.type === 'Ident') {
          const calleeInfo = procMap.get(node.callee.name.toLowerCase());
          if (calleeInfo) {
            for (let idx = 0; idx < calleeInfo.proc.params.length; idx++) {
              const cp = calleeInfo.proc.params[idx];
              const arg = node.args[idx];
              if (calleeInfo.mutated.has(cp.name.toLowerCase()) && arg && arg.type === 'Ident') {
                const al = arg.name.toLowerCase();
                if (byrefSet.has(al) && !info.mutated.has(al)) {
                  info.mutated.add(al);
                  changed = true;
                }
              }
            }
          }
        }
        for (const k of Object.keys(node)) walkFwd(node[k]);
      }
      walkFwd(info.proc.body);
    }
  }

  // Validate calls, ByRef targets, builtin whitelist, and Option Explicit declarations.
  function validateNode(node, curInfo) {
    if (!node || typeof node !== 'object') return;
    if (Array.isArray(node)) { for (const x of node) validateNode(x, curInfo); return; }

    if (node.type === 'Proc') {
      validateNode(node.body, procMap.get(node.name.toLowerCase()));
      return;
    }
    if (node.type === 'Dim' || node.type === 'ReDim') {
      for (const d of node.decls) if (d.size) validateNode(d.size, curInfo);
      return;
    }
    if (node.type === 'Const') {
      validateNode(node.value, curInfo);
      return;
    }
    if (node.type === 'For') {
      if (optionExplicit) {
        const low = node.variable.toLowerCase();
        const isDecl = explicitGlobals.has(low) || (curInfo && curInfo.explicitLocals.has(low));
        if (!isDecl) {
          errors.push({
            line: node.line,
            code: 'undeclared_variable',
            message: `Option Explicit: loop variable "${node.variable}" is not declared.`,
            hint: `Add "Dim ${node.variable}" before the loop.`,
          });
        }
      }
      validateNode(node.start, curInfo);
      validateNode(node.end, curInfo);
      if (node.step) validateNode(node.step, curInfo);
      validateNode(node.body, curInfo);
      return;
    }
    if (node.type === 'ForEach') {
      if (optionExplicit) {
        const low = node.variable.toLowerCase();
        const isDecl = explicitGlobals.has(low) || (curInfo && curInfo.explicitLocals.has(low));
        if (!isDecl) {
          errors.push({
            line: node.line,
            code: 'undeclared_variable',
            message: `Option Explicit: loop variable "${node.variable}" is not declared.`,
            hint: `Add "Dim ${node.variable}" before the loop.`,
          });
        }
      }
      validateNode(node.iterable, curInfo);
      validateNode(node.body, curInfo);
      return;
    }
    if (node.type === 'Member') {
      validateNode(node.object, curInfo);
      return;
    }
    if (node.type === 'Ident') {
      const low = node.name.toLowerCase();
      if (low === 'wscript') {
        errors.push({
          line: node.line,
          code: 'unsupported_wscript',
          message: 'WScript host object is not supported in ZestSSH.',
          hint: 'Use crt.Sleep / crt.Arguments / CreateObject("Scripting.FileSystemObject") instead.',
        });
        return;
      }
      if (optionExplicit) {
        const isFuncRet = curInfo && curInfo.proc.kind === 'Function' && low === curInfo.proc.name.toLowerCase();
        const isDecl = knownGlobals.has(low) || VBS_BUILTINS.has(low) || procMap.has(low) ||
          explicitGlobals.has(low) || (curInfo && curInfo.explicitLocals.has(low)) || isFuncRet;
        if (!isDecl) {
          errors.push({
            line: node.line,
            code: 'undeclared_variable',
            message: `Option Explicit: variable "${node.name}" is not declared.`,
            hint: `Declare "${node.name}" with Dim before using it.`,
          });
        }
      }
      return;
    }
    if (node.type === 'Call') {
      if (node.callee.type === 'Ident') {
        const low = node.callee.name.toLowerCase();
        const info = procMap.get(low);
        if (info) {
          for (let idx = 0; idx < info.proc.params.length; idx++) {
            const p = info.proc.params[idx];
            if (info.mutated.has(p.name.toLowerCase())) {
              const arg = node.args[idx];
              // Plain Ident = ByRef; Paren = explicit ByVal (allowed); array element/member/expr = refused!
              if (arg && arg.type !== 'Ident' && arg.type !== 'Paren') {
                errors.push({
                  line: node.line,
                  code: 'unsupported_byref_target',
                  message: `ByRef parameter "${p.name}" of ${info.proc.name} is mutated, but call passes a non-variable target.`,
                  hint: 'Assign the array element or expression to a local variable first, pass that variable, then assign back.'
                });
              }
            }
          }
        } else if (!VBS_BUILTINS.has(low) && !topLevelVars.has(low) && !(curInfo && curInfo.locals.has(low)) && !globalArrays.has(low)) {
          errors.push({
            line: node.line,
            code: 'unsupported_builtin',
            message: `VBScript function "${node.callee.name}()" is not supported in the converter.`,
            hint: 'Rewrite this call using supported VBScript functions or convert the surrounding logic manually.',
          });
        }
      } else {
        validateNode(node.callee, curInfo);
      }
      for (const a of node.args) validateNode(a, curInfo);
      return;
    }
    for (const k of Object.keys(node)) {
      if (k === 'line' || k === 'type' || k === 'kind' || k === 'op' || k === 'name') continue;
      validateNode(node[k], curInfo);
    }
  }
  validateNode(program.body, null);

  return { procMap, globalArrays, topLevelVars, optionExplicit };
}

// ============================================================================
// JS / TS Emitter
// ============================================================================

const JS_VBS_RUNTIME = `const __vbs = {
  cstr: (x) => x === undefined || x === null ? "" : (x === true ? "True" : (x === false ? "False" : String(x))),
  num: (x) => x === undefined || x === null || x === "" ? 0 : (x === true ? -1 : (x === false ? 0 : Number(x))),
  cint: (x) => { const n = __vbs.num(x); const fl = Math.floor(n); const d = n - fl; return Math.abs(d - 0.5) < 1e-12 ? (fl % 2 === 0 ? fl : fl + 1) : Math.round(n); },
  concat: (a, b) => __vbs.cstr(a) + __vbs.cstr(b),
  add: (a, b) => {
    if (typeof a === "string" && typeof b === "string") return a + b;
    if ((a === undefined || a === null) && typeof b === "string") return b;
    if (typeof a === "string" && (b === undefined || b === null)) return a;
    return __vbs.num(a) + __vbs.num(b);
  },
  sub: (a, b) => __vbs.num(a) - __vbs.num(b),
  mul: (a, b) => __vbs.num(a) * __vbs.num(b),
  div: (a, b) => __vbs.num(a) / __vbs.num(b),
  intDiv: (a, b) => Math.trunc(__vbs.cint(a) / __vbs.cint(b)),
  mod: (a, b) => { const ai = __vbs.cint(a), bi = __vbs.cint(b); return ai - Math.trunc(ai / bi) * bi; },
  and: (a, b) => (typeof a === "boolean" && typeof b === "boolean") ? (a && b) : ((__vbs.cint(a) | 0) & (__vbs.cint(b) | 0)),
  or: (a, b) => (typeof a === "boolean" && typeof b === "boolean") ? (a || b) : ((__vbs.cint(a) | 0) | (__vbs.cint(b) | 0)),
  xor: (a, b) => (typeof a === "boolean" && typeof b === "boolean") ? (a !== b) : ((__vbs.cint(a) | 0) ^ (__vbs.cint(b) | 0)),
  not: (a) => typeof a === "boolean" ? !a : ~(__vbs.cint(a) | 0),
  eq: (a, b) => {
    if (a === b) return true;
    if ((a === undefined || a === null) && (b === undefined || b === null || b === 0 || b === "" || b === false)) return true;
    if ((b === undefined || b === null) && (a === 0 || a === "" || a === false)) return true;
    if (typeof a === "boolean" || typeof b === "boolean") return __vbs.num(a) === __vbs.num(b);
    if ((typeof a === "number" && typeof b === "string" && b.trim() !== "" && !Number.isNaN(Number(b))) ||
        (typeof b === "number" && typeof a === "string" && a.trim() !== "" && !Number.isNaN(Number(a)))) {
      return Number(a) === Number(b);
    }
    return a === b;
  },
  bool: (x) => x === true || (x !== false && x !== undefined && x !== null && x !== 0 && x !== ""),
  indexOrCall: (target, ...args) => Array.isArray(target) ? target[__vbs.cint(args[0])] : target(...args),
  left: (s, n) => __vbs.cstr(s).slice(0, Math.max(0, __vbs.cint(n))),
  right: (s, n) => { const t = __vbs.cstr(s); const k = Math.max(0, __vbs.cint(n)); return k === 0 ? "" : t.slice(-k); },
  mid: (s, start, len) => { const t = __vbs.cstr(s); const i = Math.max(0, __vbs.cint(start) - 1); return len === undefined ? t.slice(i) : t.slice(i, i + Math.max(0, __vbs.cint(len))); },
  instr: (...a) => {
    let start = 1, hay = "", ned = "", cmp = 0;
    if (a.length >= 3 && typeof a[0] === "number") { start = a[0]; hay = __vbs.cstr(a[1]); ned = __vbs.cstr(a[2]); if (a.length >= 4) cmp = __vbs.cint(a[3]); }
    else { hay = __vbs.cstr(a[0]); ned = __vbs.cstr(a[1]); if (a.length >= 3) cmp = __vbs.cint(a[2]); }
    if (cmp === 1) { hay = hay.toLowerCase(); ned = ned.toLowerCase(); }
    const idx = hay.indexOf(ned, Math.max(0, start - 1));
    return idx < 0 ? 0 : idx + 1;
  },
  split: (s, d = " ") => __vbs.cstr(s).split(__vbs.cstr(d)),
  join: (arr, d = " ") => (arr || []).map(__vbs.cstr).join(__vbs.cstr(d)),
  replace: (s, f, r) => __vbs.cstr(s).split(__vbs.cstr(f)).join(__vbs.cstr(r)),
  dim: (n) => new Array(__vbs.cint(n) + 1).fill(undefined),
  redim: (arr, n, preserve) => { const next = new Array(__vbs.cint(n) + 1).fill(undefined); if (preserve && Array.isArray(arr)) { for (let i = 0; i < Math.min(arr.length, next.length); i++) next[i] = arr[i]; } return next; },
  ubound: (arr) => Array.isArray(arr) ? arr.length - 1 : -1,
};`;

function emitJsOrTs(program, analysis, target, usesFsoOrDict) {
  const isTs = target === 'typescript';
  const lines = [];
  if (isTs) {
    lines.push('// zest-language: typescript');
  } else if (usesFsoOrDict) {
    lines.push('// zest-language: jscript');
  }
  lines.push('// zest-api: 1');
  lines.push(JS_VBS_RUNTIME);
  lines.push('');

  // Hoist ALL top-level variables before procedures so there is zero TDZ or block-scope ReferenceError.
  const declared = new Set();
  for (const [low, origName] of analysis.topLevelVars.entries()) {
    const sName = safeIdent(origName);
    lines.push(`let ${sName}${isTs ? ': any' : ''} = undefined;`);
    declared.add(low);
  }
  if (analysis.topLevelVars.size > 0) lines.push('');

  let curProc = null;
  let loopSeq = 0;
  const doLabelStack = [];
  const forLabelStack = [];
  const procNames = new Set(Array.from(analysis.procMap.keys()));

  function resolveVarName(name) {
    const low = name.toLowerCase();
    if (curProc && curProc.locals.has(low)) return safeIdent(curProc.locals.get(low));
    if (analysis.topLevelVars.has(low)) return safeIdent(analysis.topLevelVars.get(low));
    if (analysis.procMap.has(low)) return safeIdent(analysis.procMap.get(low).proc.name);
    return safeIdent(name);
  }

  function emitIdent(name) {
    const low = name.toLowerCase();
    if (VBS_CONSTANTS[low]) return VBS_CONSTANTS[low].js;
    if (curProc && curProc.proc.kind === 'Function' && low === curProc.proc.name.toLowerCase()) {
      return '__ret';
    }
    if (curProc && curProc.mutated.has(low)) return `${resolveVarName(name)}.$`;
    return resolveVarName(name);
  }

  function emitExpr(e) {
    switch (e.type) {
      case 'Paren':
        return `(${emitExpr(e.expr)})`;
      case 'Literal':
        if (e.kind === 'string') return JSON.stringify(e.value);
        if (e.kind === 'number') return String(e.value);
        if (e.kind === 'bool') return e.value ? 'true' : 'false';
        if (e.kind === 'empty') return 'undefined';
        return 'null';
      case 'Ident':
        return emitIdent(e.name);
      case 'Member':
        return `${emitExpr(e.object)}.${e.property}`;
      case 'Unary':
        if (e.op === 'Not') return `__vbs.not(${emitExpr(e.arg)})`;
        if (e.op === '-') return `(-__vbs.num(${emitExpr(e.arg)}))`;
        return `(+__vbs.num(${emitExpr(e.arg)}))`;
      case 'Binary': {
        const l = emitExpr(e.left), r = emitExpr(e.right);
        switch (e.op) {
          case '&': return `__vbs.concat(${l}, ${r})`;
          case '+': return `__vbs.add(${l}, ${r})`;
          case '-': return `__vbs.sub(${l}, ${r})`;
          case '*': return `__vbs.mul(${l}, ${r})`;
          case '/': return `__vbs.div(${l}, ${r})`;
          case '\\': return `__vbs.intDiv(${l}, ${r})`;
          case 'Mod': return `__vbs.mod(${l}, ${r})`;
          case '^': return `Math.pow(__vbs.num(${l}), __vbs.num(${r}))`;
          case '=': return `__vbs.eq(${l}, ${r})`;
          case '<>': return `(!__vbs.eq(${l}, ${r}))`;
          case 'Is': return `(${l} === ${r})`;
          case 'And': return `__vbs.and(${l}, ${r})`;
          case 'Or': return `__vbs.or(${l}, ${r})`;
          case 'Xor': return `__vbs.xor(${l}, ${r})`;
          default: return `(${l} ${e.op} ${r})`;
        }
      }
      case 'Call':
        return emitCall(e);
    }
    return 'null';
  }

  function emitCall(e) {
    if (e.callee.type === 'Ident') {
      const name = e.callee.name;
      const sName = safeIdent(name);
      const low = name.toLowerCase();
      // Known declared array indexing
      if (analysis.globalArrays.has(low) || (curProc && curProc.localArrays.has(low))) {
        return `${sName}[__vbs.cint(${e.args.map(emitExpr).join(', ')})]`;
      }
      // Builtin VBScript functions
      const a = e.args.map(emitExpr);
      switch (low) {
        case 'msgbox': {
          const msg = a[0] || '""';
          const btns = a[1] || '0';
          const title = a[2] || '"ZestSSH"';
          return `crt.Dialog.MessageBox(${msg}, ${title}, ${btns})`;
        }
        case 'inputbox': return `crt.Dialog.Prompt(${a.join(', ')})`;
        case 'len': return `__vbs.cstr(${a[0]}).length`;
        case 'left': return `__vbs.left(${a.join(', ')})`;
        case 'right': return `__vbs.right(${a.join(', ')})`;
        case 'mid': return `__vbs.mid(${a.join(', ')})`;
        case 'instr': return `__vbs.instr(${a.join(', ')})`;
        case 'trim': return `__vbs.cstr(${a[0]}).trim()`;
        case 'ltrim': return `__vbs.cstr(${a[0]}).trimStart()`;
        case 'rtrim': return `__vbs.cstr(${a[0]}).trimEnd()`;
        case 'ucase': return `__vbs.cstr(${a[0]}).toUpperCase()`;
        case 'lcase': return `__vbs.cstr(${a[0]}).toLowerCase()`;
        case 'split': return `__vbs.split(${a.join(', ')})`;
        case 'join': return `__vbs.join(${a.join(', ')})`;
        case 'replace': return `__vbs.replace(${a.join(', ')})`;
        case 'cint': case 'clng': return `__vbs.cint(${a[0]})`;
        case 'cdbl': return `__vbs.num(${a[0]})`;
        case 'cstr': return `__vbs.cstr(${a[0]})`;
        case 'cbool': return `__vbs.bool(${a[0]})`;
        case 'isnumeric': return `(${a[0]} !== "" && ${a[0]} !== undefined && ${a[0]} !== null && !Number.isNaN(Number(${a[0]})))`;
        case 'isempty': return `(${a[0]} === undefined)`;
        case 'isnull': return `(${a[0]} === null)`;
        case 'isarray': return `Array.isArray(${a[0]})`;
        case 'ubound': return `__vbs.ubound(${a[0]})`;
        case 'lbound': return '0';
        case 'array': return `[${a.join(', ')}]`;
        case 'chr': return `String.fromCharCode(__vbs.cint(${a[0]}))`;
        case 'asc': return `__vbs.cstr(${a[0]}).charCodeAt(0)`;
        case 'space': return `" ".repeat(Math.max(0, __vbs.cint(${a[0]})))`;
        case 'string': return `__vbs.cstr(${a[1]}).charAt(0).repeat(Math.max(0, __vbs.cint(${a[0]})))`;
        case 'abs': return `Math.abs(__vbs.num(${a[0]}))`;
        case 'int': return `Math.floor(__vbs.num(${a[0]}))`;
        case 'fix': return `Math.trunc(__vbs.num(${a[0]}))`;
        case 'sgn': return `Math.sign(__vbs.num(${a[0]}))`;
        case 'round': return a.length >= 2 ? `Number(__vbs.num(${a[0]}).toFixed(__vbs.cint(${a[1]})))` : `__vbs.cint(${a[0]})`;
        case 'hex': return `(__vbs.cint(${a[0]}) >>> 0).toString(16).toUpperCase()`;
        case 'oct': return `(__vbs.cint(${a[0]}) >>> 0).toString(8)`;
        case 'createobject': return `new ActiveXObject(${a[0]})`;
      }
      // User procedure call with ByRef boxing (supports forwarding + Paren ByVal)
      const info = analysis.procMap.get(low);
      if (info && info.mutated.size > 0) {
        const callArgs = [];
        const boxes = [];
        for (let idx = 0; idx < e.args.length; idx++) {
          const p = info.proc.params[idx];
          const arg = e.args[idx];
          if (p && info.mutated.has(p.name.toLowerCase())) {
            if (arg.type === 'Ident') {
              const aLow = arg.name.toLowerCase();
              if (curProc && curProc.mutated.has(aLow)) {
                // Forward existing ByRef box directly!
                callArgs.push(safeIdent(arg.name));
              } else {
                const vName = safeIdent(arg.name);
                const boxName = `__box_${vName}_${idx}`;
                boxes.push({ boxName, vName });
                callArgs.push(boxName);
              }
            } else {
              // Paren forced ByVal: pass throwaway box, no writeback
              callArgs.push(`{ $: ${emitExpr(arg)} }`);
            }
          } else {
            callArgs.push(emitExpr(arg));
          }
        }
        if (boxes.length > 0) {
          const setup = boxes.map((b) => `const ${b.boxName} = { $: ${b.vName} };`).join(' ');
          const commit = boxes.map((b) => `${b.vName} = ${b.boxName}.$;`).join(' ');
          return `(() => { ${setup} const __r = ${sName}(${callArgs.join(', ')}); ${commit} return __r; })()`;
        }
        return `${sName}(${callArgs.join(', ')})`;
      }
      if (info) {
        return `${sName}(${a.join(', ')})`;
      }
      // Variable holding a dynamic array from Split() or Array()
      return `__vbs.indexOrCall(${emitIdent(name)}${a.length ? ', ' + a.join(', ') : ''})`;
    }
    // Special handling for crt.Screen.Send / SendKeys: ensure VBScript booleans format as "True"/"False"
    if (e.callee.type === 'Member' && e.callee.property.toLowerCase() === 'send' && e.args.length === 1) {
      return `${emitExpr(e.callee)}(__vbs.cstr(${emitExpr(e.args[0])}))`;
    }
    return `${emitExpr(e.callee)}(${e.args.map(emitExpr).join(', ')})`;
  }

  function emitStmt(s, indent = '') {
    if (!s) return;
    switch (s.type) {
      case 'OptionExplicit':
        return;
      case 'Dim':
        for (const d of s.decls) {
          const sName = safeIdent(d.name);
          const init = d.size !== null ? `__vbs.dim(${emitExpr(d.size)})` : 'undefined';
          if (curProc) {
            if (d.size !== null) curProc.localArrays.add(d.name.toLowerCase());
            lines.push(`${indent}${sName} = ${init};`);
          } else {
            lines.push(`${indent}${sName} = ${init};`);
          }
        }
        return;
      case 'ReDim':
        for (const d of s.decls) {
          const sName = safeIdent(d.name);
          if (curProc) curProc.localArrays.add(d.name.toLowerCase());
          lines.push(`${indent}${sName} = __vbs.redim(${sName}, ${emitExpr(d.size)}, ${s.preserve});`);
        }
        return;
      case 'Const':
        lines.push(`${indent}${safeIdent(s.name)} = ${emitExpr(s.value)};`);
        return;
      case 'Assign': {
        if (curProc && curProc.proc.kind === 'Function' && s.target.type === 'Ident' &&
            s.target.name.toLowerCase() === curProc.proc.name.toLowerCase()) {
          lines.push(`${indent}__ret = ${emitExpr(s.value)};`);
          return;
        }
        if (s.target.type === 'Call' && s.target.callee.type === 'Ident') {
          const arrName = emitIdent(s.target.callee.name);
          lines.push(`${indent}${arrName}[__vbs.cint(${s.target.args.map(emitExpr).join(', ')})] = ${emitExpr(s.value)};`);
          return;
        }
        lines.push(`${indent}${emitExpr(s.target)} = ${emitExpr(s.value)};`);
        return;
      }
      case 'ExprStmt':
        lines.push(`${indent}${emitExpr(s.expr)};`);
        return;
      case 'If':
        lines.push(`${indent}if (__vbs.bool(${emitExpr(s.test)})) {`);
        for (const st of s.consequent) emitStmt(st, indent + '  ');
        for (const ei of s.elseIfs) {
          lines.push(`${indent}} else if (__vbs.bool(${emitExpr(ei.test)})) {`);
          for (const st of ei.body) emitStmt(st, indent + '  ');
        }
        if (s.alternate.length > 0) {
          lines.push(`${indent}} else {`);
          for (const st of s.alternate) emitStmt(st, indent + '  ');
        }
        lines.push(`${indent}}`);
        return;
      case 'Select': {
        const tmp = `__sel_${s.line}_${++loopSeq}`;
        lines.push(`${indent}const ${tmp} = ${emitExpr(s.expr)};`);
        s.cases.forEach((c, idx) => {
          const cond = c.values.map((v) => `__vbs.eq(${tmp}, ${emitExpr(v)})`).join(' || ');
          lines.push(`${indent}${idx === 0 ? 'if' : '} else if'} (${cond}) {`);
          for (const st of c.body) emitStmt(st, indent + '  ');
        });
        if (s.elseBody) {
          lines.push(`${indent}} else {`);
          for (const st of s.elseBody) emitStmt(st, indent + '  ');
        }
        if (s.cases.length > 0) lines.push(`${indent}}`);
        return;
      }
      case 'For': {
        const lid = ++loopSeq;
        const label = `__for_${lid}`;
        const endV = `__end_${lid}`;
        const stepV = `__step_${lid}`;
        const v = emitIdent(s.variable);
        forLabelStack.push(label);
        lines.push(`${indent}const ${endV} = __vbs.num(${emitExpr(s.end)}), ${stepV} = ${s.step ? `__vbs.num(${emitExpr(s.step)})` : '1'};`);
        lines.push(`${indent}${label}: for (${v} = __vbs.num(${emitExpr(s.start)}); ${stepV} >= 0 ? ${v} <= ${endV} : ${v} >= ${endV}; ${v} += ${stepV}) {`);
        for (const st of s.body) emitStmt(st, indent + '  ');
        lines.push(`${indent}}`);
        forLabelStack.pop();
        return;
      }
      case 'ForEach': {
        const lid = ++loopSeq;
        const label = `__for_${lid}`;
        const v = emitIdent(s.variable);
        forLabelStack.push(label);
        lines.push(`${indent}${label}: for (const __it_${lid} of ${emitExpr(s.iterable)}) {`);
        lines.push(`${indent}  ${v} = __it_${lid};`);
        for (const st of s.body) emitStmt(st, indent + '  ');
        lines.push(`${indent}}`);
        forLabelStack.pop();
        return;
      }
      case 'DoLoop': {
        const lid = ++loopSeq;
        const label = `__do_${lid}`;
        doLabelStack.push(label);
        if (s.preKind) {
          const cond = s.preKind === 'while' ? `__vbs.bool(${emitExpr(s.preTest)})` : `!__vbs.bool(${emitExpr(s.preTest)})`;
          lines.push(`${indent}${label}: while (${cond}) {`);
          for (const st of s.body) emitStmt(st, indent + '  ');
          lines.push(`${indent}}`);
        } else if (s.postKind) {
          const cond = s.postKind === 'while' ? `__vbs.bool(${emitExpr(s.postTest)})` : `!__vbs.bool(${emitExpr(s.postTest)})`;
          lines.push(`${indent}${label}: do {`);
          for (const st of s.body) emitStmt(st, indent + '  ');
          lines.push(`${indent}} while (${cond});`);
        } else {
          lines.push(`${indent}${label}: while (true) {`);
          for (const st of s.body) emitStmt(st, indent + '  ');
          lines.push(`${indent}}`);
        }
        doLabelStack.pop();
        return;
      }
      case 'Exit':
        if (s.what === 'for') {
          const lbl = forLabelStack[forLabelStack.length - 1];
          lines.push(`${indent}break${lbl ? ' ' + lbl : ''};`);
        } else if (s.what === 'do') {
          const lbl = doLabelStack[doLabelStack.length - 1];
          lines.push(`${indent}break${lbl ? ' ' + lbl : ''};`);
        } else if (s.what === 'function') {
          lines.push(`${indent}return __ret;`);
        } else {
          lines.push(`${indent}return;`);
        }
        return;
      case 'Proc': {
        const info = analysis.procMap.get(s.name.toLowerCase());
        const prev = curProc;
        curProc = {
          proc: s,
          mutated: info.mutated,
          locals: new Map(info.locals),
          localArrays: new Set(info.localArrays),
        };
        const pList = s.params.map((p) => isTs ? `${safeIdent(p.name)}: any` : safeIdent(p.name)).join(', ');
        lines.push(`${indent}function ${safeIdent(s.name)}(${pList})${isTs ? ': any' : ''} {`);
        if (s.kind === 'Function') lines.push(`${indent}  let __ret${isTs ? ': any' : ''} = undefined;`);
        // Hoist local variables of this procedure (excluding params).
        const paramLows = new Set(s.params.map((p) => p.name.toLowerCase()));
        for (const [locLow, locOrig] of info.locals.entries()) {
          if (!paramLows.has(locLow) && !declared.has(locLow)) {
            lines.push(`${indent}  let ${safeIdent(locOrig)}${isTs ? ': any' : ''} = undefined;`);
          }
        }
        for (const st of s.body) emitStmt(st, indent + '  ');
        if (s.kind === 'Function') lines.push(`${indent}  return __ret;`);
        lines.push(`${indent}}`);
        curProc = prev;
        return;
      }
    }
  }

  for (const st of program.body) emitStmt(st, '');
  if (analysis.procMap.has('main') && !program.body.some((s) => s.type === 'ExprStmt' && s.expr.type === 'Call' && s.expr.callee.type === 'Ident' && s.expr.callee.name.toLowerCase() === 'main')) {
    lines.push('Main();');
  }
  return lines.join('\n') + '\n';
}

// ============================================================================
// Python 3 Emitter
// ============================================================================

const PY_VBS_RUNTIME = `def _vbs_cstr(x):
    if x is None:
        return ""
    if x is True:
        return "True"
    if x is False:
        return "False"
    return str(x)

def _vbs_num(x):
    if x is None or x == "":
        return 0
    if x is True:
        return -1
    if x is False:
        return 0
    if isinstance(x, (int, float)):
        return x
    s = str(x).strip()
    try:
        return int(s)
    except ValueError:
        return float(s)

def _vbs_cint(x):
    n = _vbs_num(x)
    return int(round(float(n)))

def _vbs_concat(a, b):
    return _vbs_cstr(a) + _vbs_cstr(b)

def _vbs_add(a, b):
    if isinstance(a, str) and isinstance(b, str):
        return a + b
    if a is None and isinstance(b, str):
        return b
    if isinstance(a, str) and b is None:
        return a
    return _vbs_num(a) + _vbs_num(b)

def _vbs_sub(a, b):
    return _vbs_num(a) - _vbs_num(b)

def _vbs_mul(a, b):
    return _vbs_num(a) * _vbs_num(b)

def _vbs_div(a, b):
    return _vbs_num(a) / _vbs_num(b)

def _vbs_intdiv(a, b):
    ai = _vbs_cint(a)
    bi = _vbs_cint(b)
    return int(ai / bi)

def _vbs_mod(a, b):
    ai = _vbs_cint(a)
    bi = _vbs_cint(b)
    return ai - int(ai / bi) * bi

def _vbs_and(a, b):
    if isinstance(a, bool) and isinstance(b, bool):
        return a and b
    return _vbs_cint(a) & _vbs_cint(b)

def _vbs_or(a, b):
    if isinstance(a, bool) and isinstance(b, bool):
        return a or b
    return _vbs_cint(a) | _vbs_cint(b)

def _vbs_xor(a, b):
    if isinstance(a, bool) and isinstance(b, bool):
        return a != b
    return _vbs_cint(a) ^ _vbs_cint(b)

def _vbs_not(a):
    if isinstance(a, bool):
        return not a
    return ~_vbs_cint(a)

def _vbs_eq(a, b):
    if a is None and (b is None or b == 0 or b == "" or b is False):
        return True
    if b is None and (a == 0 or a == "" or a is False):
        return True
    if isinstance(a, bool) or isinstance(b, bool):
        return _vbs_num(a) == _vbs_num(b)
    if (isinstance(a, (int, float)) and isinstance(b, str)) or (isinstance(b, (int, float)) and isinstance(a, str)):
        try:
            return _vbs_num(a) == _vbs_num(b)
        except ValueError:
            return False
    return a == b

def _vbs_bool(x):
    return x is True or (x is not False and x is not None and x != 0 and x != "")

def _vbs_isnumeric(x):
    if x is None or x == "" or isinstance(x, bool):
        return False
    if isinstance(x, (int, float)):
        return True
    try:
        float(str(x).strip())
        return True
    except ValueError:
        return False

def _vbs_isempty(x):
    return x is None

def _vbs_index_or_call(target, *args):
    if isinstance(target, list):
        return target[_vbs_cint(args[0])]
    return target(*args)

def _vbs_left(s, n):
    return _vbs_cstr(s)[:max(0, _vbs_cint(n))]

def _vbs_right(s, n):
    t = _vbs_cstr(s)
    k = max(0, _vbs_cint(n))
    return "" if k == 0 else t[-k:]

def _vbs_mid(s, start, length=None):
    t = _vbs_cstr(s)
    i = max(0, _vbs_cint(start) - 1)
    return t[i:] if length is None else t[i:i + max(0, _vbs_cint(length))]

def _vbs_instr(*a):
    cmp_mode = 0
    if len(a) >= 3 and isinstance(a[0], int):
        start, hay, ned = a[0], _vbs_cstr(a[1]), _vbs_cstr(a[2])
        if len(a) >= 4:
            cmp_mode = _vbs_cint(a[3])
    else:
        start, hay, ned = 1, _vbs_cstr(a[0]), _vbs_cstr(a[1])
        if len(a) >= 3:
            cmp_mode = _vbs_cint(a[2])
    if cmp_mode == 1:
        hay = hay.lower()
        ned = ned.lower()
    idx = hay.find(ned, max(0, start - 1))
    return 0 if idx < 0 else idx + 1

def _vbs_redim(arr, n, preserve):
    nxt = [None] * (_vbs_cint(n) + 1)
    if preserve and isinstance(arr, list):
        for i in range(min(len(arr), len(nxt))):
            nxt[i] = arr[i]
    return nxt

class _VbsTextStream:
    def __init__(self, path, mode):
        self._path = path
        self._mode = mode
        self._f = open(path, "r" if mode == 1 else ("a" if mode == 8 else "w"))
        self._lines = self._f.read().splitlines() if mode == 1 else []
        self._pos = 0
        self.AtEndOfStream = self._pos >= len(self._lines)
    def ReadLine(self):
        if self._pos >= len(self._lines):
            self.AtEndOfStream = True
            return ""
        v = self._lines[self._pos]
        self._pos += 1
        self.AtEndOfStream = self._pos >= len(self._lines)
        return v
    def ReadAll(self):
        rest = "\\n".join(self._lines[self._pos:])
        self._pos = len(self._lines)
        self.AtEndOfStream = True
        return rest
    def Write(self, text):
        self._f.write(_vbs_cstr(text))
    def WriteLine(self, text=""):
        self._f.write(_vbs_cstr(text) + "\\n")
    def Close(self):
        self._f.close()

class _VbsFso:
    def OpenTextFile(self, path, iomode=1, create=False):
        return _VbsTextStream(path, iomode)
    def CreateTextFile(self, path, overwrite=True):
        return _VbsTextStream(path, 2)
    def FileExists(self, path):
        import os
        return os.path.isfile(path)
    def FolderExists(self, path):
        import os
        return os.path.isdir(path)

class _VbsDict:
    def __init__(self):
        self._d = {}
    def Add(self, k, v):
        self._d[k] = v
    def Exists(self, k):
        return k in self._d
    def Item(self, k):
        return self._d.get(k)
    def Keys(self):
        return list(self._d.keys())
    def Items(self):
        return list(self._d.values())
    def Remove(self, k):
        del self._d[k]
    def RemoveAll(self):
        self._d.clear()
`;

function emitPython(program, analysis, usesFsoOrDict) {
  const lines = ['# zest-language: python', '# zest-api: 1'];
  lines.push(PY_VBS_RUNTIME);

  // Hoist all top-level variables before defs so Python functions can declare `global ...` cleanly.
  const topGlobalNames = [];
  for (const [, origName] of analysis.topLevelVars.entries()) {
    const sName = safeIdent(origName);
    lines.push(`${sName} = None`);
    topGlobalNames.push(sName);
  }
  if (topGlobalNames.length > 0) lines.push('');

  let curProc = null;
  let pySeq = 0;
  const pyLoopStack = []; // { kind: 'do'|'for', exitFlag: string }

  function resolveVarNamePy(name) {
    const low = name.toLowerCase();
    if (curProc && curProc.locals.has(low)) return safeIdent(curProc.locals.get(low));
    if (analysis.topLevelVars.has(low)) return safeIdent(analysis.topLevelVars.get(low));
    if (analysis.procMap.has(low)) return safeIdent(analysis.procMap.get(low).proc.name);
    return safeIdent(name);
  }

  function emitIdent(name) {
    const low = name.toLowerCase();
    if (VBS_CONSTANTS[low]) return VBS_CONSTANTS[low].py;
    if (curProc && curProc.proc.kind === 'Function' && low === curProc.proc.name.toLowerCase()) {
      return '_ret';
    }
    if (curProc && curProc.mutated.has(low)) return `${resolveVarNamePy(name)}[0]`;
    return resolveVarNamePy(name);
  }

  // Hoists any ByRef-mutating call inside an expression into precursor statements in `preLines`.
  function emitExprWithHoist(e, preLines, indent) {
    switch (e.type) {
      case 'Paren':
        return `(${emitExprWithHoist(e.expr, preLines, indent)})`;
      case 'Literal':
        if (e.kind === 'string') return JSON.stringify(e.value);
        if (e.kind === 'number') return String(e.value);
        if (e.kind === 'bool') return e.value ? 'True' : 'False';
        if (e.kind === 'empty') return 'None';
        return 'None';
      case 'Ident':
        return emitIdent(e.name);
      case 'Member':
        return `${emitExprWithHoist(e.object, preLines, indent)}.${e.property}`;
      case 'Unary':
        if (e.op === 'Not') return `_vbs_not(${emitExprWithHoist(e.arg, preLines, indent)})`;
        if (e.op === '-') return `(-_vbs_num(${emitExprWithHoist(e.arg, preLines, indent)}))`;
        return `(+_vbs_num(${emitExprWithHoist(e.arg, preLines, indent)}))`;
      case 'Binary': {
        const l = emitExprWithHoist(e.left, preLines, indent);
        const r = emitExprWithHoist(e.right, preLines, indent);
        switch (e.op) {
          case '&': return `_vbs_concat(${l}, ${r})`;
          case '+': return `_vbs_add(${l}, ${r})`;
          case '-': return `_vbs_sub(${l}, ${r})`;
          case '*': return `_vbs_mul(${l}, ${r})`;
          case '/': return `_vbs_div(${l}, ${r})`;
          case '\\': return `_vbs_intdiv(${l}, ${r})`;
          case 'Mod': return `_vbs_mod(${l}, ${r})`;
          case '^': return `(_vbs_num(${l}) ** _vbs_num(${r}))`;
          case '=': return `_vbs_eq(${l}, ${r})`;
          case '<>': return `(not _vbs_eq(${l}, ${r}))`;
          case 'Is': return `(${l} is ${r})`;
          case 'And': return `_vbs_and(${l}, ${r})`;
          case 'Or': return `_vbs_or(${l}, ${r})`;
          case 'Xor': return `_vbs_xor(${l}, ${r})`;
          default: return `(${l} ${e.op} ${r})`;
        }
      }
      case 'Call':
        return emitCallPy(e, preLines, indent);
    }
    return 'None';
  }

  function emitCallPy(e, preLines, indent) {
    if (e.callee.type === 'Ident') {
      const name = e.callee.name;
      const sName = safeIdent(name);
      const low = name.toLowerCase();
      if (analysis.globalArrays.has(low) || (curProc && curProc.localArrays.has(low))) {
        return `${sName}[_vbs_cint(${e.args.map((x) => emitExprWithHoist(x, preLines, indent)).join(', ')})]`;
      }
      const info = analysis.procMap.get(low);
      if (info && info.mutated.size > 0) {
        const boxes = [];
        const callArgs = [];
        for (let idx = 0; idx < e.args.length; idx++) {
          const p = info.proc.params[idx];
          const arg = e.args[idx];
          if (p && info.mutated.has(p.name.toLowerCase())) {
            if (arg.type === 'Ident') {
              const aLow = arg.name.toLowerCase();
              if (curProc && curProc.mutated.has(aLow)) {
                callArgs.push(safeIdent(arg.name));
              } else {
                const vName = safeIdent(arg.name);
                const bName = `_box_${++pySeq}_${vName}`;
                boxes.push({ bName, vName });
                callArgs.push(bName);
              }
            } else {
              callArgs.push(`[${emitExprWithHoist(arg, preLines, indent)}]`);
            }
          } else {
            callArgs.push(emitExprWithHoist(arg, preLines, indent));
          }
        }
        const resVar = `_byref_r_${++pySeq}`;
        for (const b of boxes) preLines.push(`${indent}${b.bName} = [${b.vName}]`);
        preLines.push(`${indent}${resVar} = ${sName}(${callArgs.join(', ')})`);
        for (const b of boxes) preLines.push(`${indent}${b.vName} = ${b.bName}[0]`);
        return resVar;
      }
      const a = e.args.map((x) => emitExprWithHoist(x, preLines, indent));
      switch (low) {
        case 'msgbox': {
          const msg = a[0] || '""';
          const btns = a[1] || '0';
          const title = a[2] || '"ZestSSH"';
          return `crt.Dialog.MessageBox(${msg}, ${title}, ${btns})`;
        }
        case 'inputbox': return `crt.Dialog.Prompt(${a.join(', ')})`;
        case 'len': return `len(_vbs_cstr(${a[0]}))`;
        case 'left': return `_vbs_left(${a.join(', ')})`;
        case 'right': return `_vbs_right(${a.join(', ')})`;
        case 'mid': return `_vbs_mid(${a.join(', ')})`;
        case 'instr': return `_vbs_instr(${a.join(', ')})`;
        case 'trim': return `_vbs_cstr(${a[0]}).strip()`;
        case 'ltrim': return `_vbs_cstr(${a[0]}).lstrip()`;
        case 'rtrim': return `_vbs_cstr(${a[0]}).rstrip()`;
        case 'ucase': return `_vbs_cstr(${a[0]}).upper()`;
        case 'lcase': return `_vbs_cstr(${a[0]}).lower()`;
        case 'split': return `_vbs_cstr(${a[0]}).split(${a[1] ?? '" "' })`;
        case 'join': return `_vbs_cstr(${a[1] ?? '" "'}).join([_vbs_cstr(_x) for _x in ${a[0]}])`;
        case 'replace': return `_vbs_cstr(${a[0]}).replace(_vbs_cstr(${a[1]}), _vbs_cstr(${a[2]}))`;
        case 'cint': case 'clng': return `_vbs_cint(${a[0]})`;
        case 'cdbl': return `float(_vbs_num(${a[0]}))`;
        case 'cstr': return `_vbs_cstr(${a[0]})`;
        case 'cbool': return `_vbs_bool(${a[0]})`;
        case 'isnumeric': return `_vbs_isnumeric(${a[0]})`;
        case 'isempty': return `_vbs_isempty(${a[0]})`;
        case 'isnull': return `(${a[0]} is None)`;
        case 'isarray': return `isinstance(${a[0]}, list)`;
        case 'ubound': return `(len(${a[0]}) - 1)`;
        case 'lbound': return '0';
        case 'array': return `[${a.join(', ')}]`;
        case 'chr': return `chr(_vbs_cint(${a[0]}))`;
        case 'asc': return `ord(_vbs_cstr(${a[0]})[0])`;
        case 'space': return `(" " * max(0, _vbs_cint(${a[0]})))`;
        case 'string': return `(_vbs_cstr(${a[1]})[0] * max(0, _vbs_cint(${a[0]})))`;
        case 'abs': return `abs(_vbs_num(${a[0]}))`;
        case 'int': return `int(__import_math_floor(${a[0]}))` && `(_vbs_cint(_vbs_num(${a[0]})) if _vbs_num(${a[0]}) == int(_vbs_num(${a[0]})) else (int(_vbs_num(${a[0]})) - (1 if _vbs_num(${a[0]}) < 0 else 0)))`;
        case 'fix': return `int(_vbs_num(${a[0]}))`;
        case 'sgn': return `(1 if _vbs_num(${a[0]}) > 0 else (-1 if _vbs_num(${a[0]}) < 0 else 0))`;
        case 'round': return a.length >= 2 ? `round(float(_vbs_num(${a[0]})), _vbs_cint(${a[1]}))` : `_vbs_cint(${a[0]})`;
        case 'hex': return `hex(_vbs_cint(${a[0]}) & 0xFFFFFFFF)[2:].upper()`;
        case 'oct': return `oct(_vbs_cint(${a[0]}) & 0xFFFFFFFF)[2:]`;
        case 'createobject': {
          const p = String(e.args[0].value).toLowerCase();
          return p === 'scripting.filesystemobject' ? '_VbsFso()' : '_VbsDict()';
        }
      }
      if (info) return `${sName}(${a.join(', ')})`;
      return `_vbs_index_or_call(${emitIdent(name)}${a.length ? ', ' + a.join(', ') : ''})`;
    }
    if (e.callee.type === 'Member' && e.callee.property.toLowerCase() === 'send' && e.args.length === 1) {
      return `${emitExprWithHoist(e.callee, preLines, indent)}(_vbs_cstr(${emitExprWithHoist(e.args[0], preLines, indent)}))`;
    }
    return `${emitExprWithHoist(e.callee, preLines, indent)}(${e.args.map((x) => emitExprWithHoist(x, preLines, indent)).join(', ')})`;
  }

  function emitBody(stmts, indent) {
    const startLen = lines.length;
    for (const st of stmts) emitStmt(st, indent);
    if (lines.length === startLen) lines.push(`${indent}pass`);
  }

  function emitStmt(s, indent = '') {
    if (!s) return;
    const pre = [];
    const flushPre = () => { for (const pl of pre) lines.push(pl); pre.length = 0; };
    switch (s.type) {
      case 'OptionExplicit':
        return;
      case 'Dim':
        for (const d of s.decls) {
          const sName = safeIdent(d.name);
          if (curProc && d.size !== null) curProc.localArrays.add(d.name.toLowerCase());
          const init = d.size !== null ? `[None] * (_vbs_cint(${emitExprWithHoist(d.size, pre, indent)}) + 1)` : 'None';
          flushPre();
          lines.push(`${indent}${sName} = ${init}`);
        }
        return;
      case 'ReDim':
        for (const d of s.decls) {
          const sName = safeIdent(d.name);
          if (curProc) curProc.localArrays.add(d.name.toLowerCase());
          const sz = emitExprWithHoist(d.size, pre, indent);
          flushPre();
          lines.push(`${indent}${sName} = _vbs_redim(${sName}, ${sz}, ${s.preserve ? 'True' : 'False'})`);
        }
        return;
      case 'Const': {
        const val = emitExprWithHoist(s.value, pre, indent);
        flushPre();
        lines.push(`${indent}${safeIdent(s.name)} = ${val}`);
        return;
      }
      case 'Assign': {
        const val = emitExprWithHoist(s.value, pre, indent);
        if (curProc && curProc.proc.kind === 'Function' && s.target.type === 'Ident' &&
            s.target.name.toLowerCase() === curProc.proc.name.toLowerCase()) {
          flushPre();
          lines.push(`${indent}_ret = ${val}`);
          return;
        }
        if (s.target.type === 'Call' && s.target.callee.type === 'Ident') {
          const idxExpr = s.target.args.map((x) => emitExprWithHoist(x, pre, indent)).join(', ');
          flushPre();
          lines.push(`${indent}${emitIdent(s.target.callee.name)}[_vbs_cint(${idxExpr})] = ${val}`);
          return;
        }
        const lhs = emitExprWithHoist(s.target, pre, indent);
        flushPre();
        lines.push(`${indent}${lhs} = ${val}`);
        return;
      }
      case 'ExprStmt': {
        const ex = emitExprWithHoist(s.expr, pre, indent);
        flushPre();
        // If emitExprWithHoist already hoisted a ByRef call into `pre`, don't emit a redundant bare temp ref.
        if (!/^_byref_r_\d+$/.test(ex)) {
          lines.push(`${indent}${ex}`);
        }
        return;
      }
      case 'If': {
        const test = emitExprWithHoist(s.test, pre, indent);
        flushPre();
        lines.push(`${indent}if _vbs_bool(${test}):`);
        emitBody(s.consequent, indent + '    ');
        for (const ei of s.elseIfs) {
          const eiPre = [];
          const eiTest = emitExprWithHoist(ei.test, eiPre, indent);
          if (eiPre.length === 0) {
            lines.push(`${indent}elif _vbs_bool(${eiTest}):`);
            emitBody(ei.body, indent + '    ');
          } else {
            lines.push(`${indent}else:`);
            for (const pl of eiPre) lines.push(`${indent}    ${pl.trimStart()}`);
            lines.push(`${indent}    if _vbs_bool(${eiTest}):`);
            emitBody(ei.body, indent + '        ');
          }
        }
        if (s.alternate.length > 0) {
          lines.push(`${indent}else:`);
          emitBody(s.alternate, indent + '    ');
        }
        return;
      }
      case 'Select': {
        const tmp = `_sel_${++pySeq}`;
        const ex = emitExprWithHoist(s.expr, pre, indent);
        flushPre();
        lines.push(`${indent}${tmp} = ${ex}`);
        s.cases.forEach((c, idx) => {
          const cond = c.values.map((v) => `_vbs_eq(${tmp}, ${emitExprWithHoist(v, pre, indent)})`).join(' or ');
          flushPre();
          lines.push(`${indent}${idx === 0 ? 'if' : 'elif'} ${cond}:`);
          emitBody(c.body, indent + '    ');
        });
        if (s.elseBody) {
          lines.push(`${indent}else:`);
          emitBody(s.elseBody, indent + '    ');
        }
        return;
      }
      case 'For': {
        const lid = ++pySeq;
        const endV = `_end_${lid}`;
        const stepV = `_step_${lid}`;
        const flag = `_exit_for_${lid}`;
        const v = emitIdent(s.variable);
        const startE = emitExprWithHoist(s.start, pre, indent);
        const endE = emitExprWithHoist(s.end, pre, indent);
        const stepE = s.step ? emitExprWithHoist(s.step, pre, indent) : '1';
        flushPre();
        pyLoopStack.push({ kind: 'for', exitFlag: flag });
        lines.push(`${indent}${endV} = _vbs_num(${endE})`);
        lines.push(`${indent}${stepV} = _vbs_num(${stepE})`);
        lines.push(`${indent}${v} = _vbs_num(${startE})`);
        lines.push(`${indent}while (${v} <= ${endV}) if (${stepV} >= 0) else (${v} >= ${endV}):`);
        emitBody(s.body, indent + '    ');
        lines.push(`${indent}    ${v} += ${stepV}`);
        pyLoopStack.pop();
        // Propagate any outer `Exit Do` triggered from inside this `For` loop!
        for (let k = pyLoopStack.length - 1; k >= 0; k--) {
          if (pyLoopStack[k].kind === 'do') {
            lines.push(`${indent}if ${pyLoopStack[k].exitFlag}:`);
            lines.push(`${indent}    break`);
            break;
          }
        }
        return;
      }
      case 'ForEach': {
        const lid = ++pySeq;
        const flag = `_exit_for_${lid}`;
        const v = emitIdent(s.variable);
        const it = emitExprWithHoist(s.iterable, pre, indent);
        flushPre();
        pyLoopStack.push({ kind: 'for', exitFlag: flag });
        lines.push(`${indent}for ${v} in ${it}:`);
        emitBody(s.body, indent + '    ');
        pyLoopStack.pop();
        for (let k = pyLoopStack.length - 1; k >= 0; k--) {
          if (pyLoopStack[k].kind === 'do') {
            lines.push(`${indent}if ${pyLoopStack[k].exitFlag}:`);
            lines.push(`${indent}    break`);
            break;
          }
        }
        return;
      }
      case 'DoLoop': {
        const lid = ++pySeq;
        const flag = `_exit_do_${lid}`;
        pyLoopStack.push({ kind: 'do', exitFlag: flag });
        lines.push(`${indent}${flag} = False`);
        if (s.preKind) {
          const cond = s.preKind === 'while'
            ? `_vbs_bool(${emitExprWithHoist(s.preTest, pre, indent)})`
            : `not _vbs_bool(${emitExprWithHoist(s.preTest, pre, indent)})`;
          flushPre();
          lines.push(`${indent}while ${cond}:`);
          emitBody(s.body, indent + '    ');
        } else if (s.postKind) {
          lines.push(`${indent}while True:`);
          emitBody(s.body, indent + '    ');
          const postPre = [];
          const cond = s.postKind === 'while'
            ? `_vbs_bool(${emitExprWithHoist(s.postTest, postPre, indent + '    ')})`
            : `not _vbs_bool(${emitExprWithHoist(s.postTest, postPre, indent + '    ')})`;
          for (const pl of postPre) lines.push(pl);
          lines.push(`${indent}    if not (${cond}):`);
          lines.push(`${indent}        break`);
        } else {
          lines.push(`${indent}while True:`);
          emitBody(s.body, indent + '    ');
        }
        pyLoopStack.pop();
        return;
      }
      case 'Exit':
        if (s.what === 'do') {
          const top = pyLoopStack[pyLoopStack.length - 1];
          if (top && top.kind !== 'do') {
            for (let k = pyLoopStack.length - 1; k >= 0; k--) {
              if (pyLoopStack[k].kind === 'do') {
                lines.push(`${indent}${pyLoopStack[k].exitFlag} = True`);
                break;
              }
            }
          }
          lines.push(`${indent}break`);
        } else if (s.what === 'for') {
          lines.push(`${indent}break`);
        } else if (s.what === 'function') {
          lines.push(`${indent}return _ret`);
        } else {
          lines.push(`${indent}return None`);
        }
        return;
      case 'Proc': {
        const info = analysis.procMap.get(s.name.toLowerCase());
        const prev = curProc;
        curProc = {
          proc: s,
          mutated: info.mutated,
          locals: new Map(info.locals),
          localArrays: new Set(info.localArrays),
        };
        const pList = s.params.map((p) => safeIdent(p.name)).join(', ');
        lines.push(`${indent}def ${safeIdent(s.name)}(${pList}):`);
        const paramLows = new Set(s.params.map((p) => p.name.toLowerCase()));
        const globalsToBind = [];
        for (const [low, origName] of analysis.topLevelVars.entries()) {
          if (!paramLows.has(low) && !info.explicitLocals.has(low)) {
            globalsToBind.push(safeIdent(origName));
          }
        }
        if (globalsToBind.length > 0) {
          lines.push(`${indent}    global ${globalsToBind.join(', ')}`);
        }
        for (const [locLow, locOrig] of info.locals.entries()) {
          if (!paramLows.has(locLow) && !analysis.topLevelVars.has(locLow)) {
            lines.push(`${indent}    ${safeIdent(locOrig)} = None`);
          }
        }
        if (s.kind === 'Function') lines.push(`${indent}    _ret = None`);
        emitBody(s.body, indent + '    ');
        if (s.kind === 'Function') lines.push(`${indent}    return _ret`);
        curProc = prev;
        return;
      }
    }
  }

  for (const st of program.body) emitStmt(st, '');
  if (analysis.procMap.has('main') && !program.body.some((s) => s.type === 'ExprStmt' && s.expr.type === 'Call' && s.expr.callee.type === 'Ident' && s.expr.callee.name.toLowerCase() === 'main')) {
    lines.push('Main()');
  }
  return lines.join('\n') + '\n';
}

// ============================================================================
// Public Entry Point
// ============================================================================

export function convertVbScript(source, options = {}) {
  const target = (options.target || 'javascript').toLowerCase();
  if (!['javascript', 'typescript', 'python'].includes(target)) {
    return {
      ok: false,
      target,
      code: '',
      warnings: [],
      errors: [{ line: 1, code: 'bad_target', message: `Unknown target "${target}".`, hint: 'Use javascript, typescript, or python.' }],
    };
  }
  let parser = null;
  try {
    const tokens = tokenize(source);
    parser = new Parser(tokens);
    const program = parser.parseProgram();
    const analysis = analyzeByRef(program, parser.errors);
    if (parser.errors.length > 0) {
      return {
        ok: false,
        target,
        code: '',
        warnings: parser.warnings,
        errors: parser.errors,
      };
    }
    const usesFsoOrDict = parser.usesFso || parser.usesDict;
    const code = target === 'python'
      ? emitPython(program, analysis, usesFsoOrDict)
      : emitJsOrTs(program, analysis, target, usesFsoOrDict);
    return {
      ok: true,
      target,
      code,
      warnings: parser.warnings,
      errors: [],
    };
  } catch (e) {
    if (parser && parser.errors.length > 0) {
      return {
        ok: false,
        target,
        code: '',
        warnings: parser.warnings,
        errors: parser.errors,
      };
    }
    return {
      ok: false,
      target,
      code: '',
      warnings: [],
      errors: [{
        line: e && e.line ? e.line : 1,
        code: e && e.code ? e.code : 'SyntaxError',
        message: e && e.message ? e.message : String(e),
        hint: e && e.hint ? e.hint : 'Check VBScript syntax.',
      }],
    };
  }
}

if (typeof globalThis !== 'undefined') {
  globalThis.__zestConvertVbScript = convertVbScript;
}
