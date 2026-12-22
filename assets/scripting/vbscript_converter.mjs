// VBScript to JavaScript, TypeScript and Python 3 converter for SecureCRT scripts (6.0).
//
// One source for the app (it runs inside the scripting sandbox), for Node.js (the tests) and for the
// offline web page (build_web_html.mjs). It uses nothing but the language.
//
// What it converts does what VBScript does: its comparisons, its rounding, its text of a number, its ByRef,
// the names a Sub shares with the script. What is not certain, or not there, is refused with the line it
// stands on and what to write instead; it never guesses.

const VB_CONSTANTS = {
  vbcr: '\r',
  vblf: '\n',
  vbcrlf: '\r\n',
  vbnewline: '\r\n',
  vbtab: '\t',
  vbback: '\b',
  vbformfeed: '\f',
  vbverticaltab: '\v',
  vbnullchar: '\0',
  vbnullstring: '',
  vbtrue: -1,
  vbfalse: 0,
  vbbinarycompare: 0,
  vbtextcompare: 1,
  vbobjecterror: -2147221504,
  vbok: 1,
  vbcancel: 2,
  vbabort: 3,
  vbretry: 4,
  vbignore: 5,
  vbyes: 6,
  vbno: 7,
  vbokonly: 0,
  vbokcancel: 1,
  vbabortretryignore: 2,
  vbyesnocancel: 3,
  vbyesno: 4,
  vbretrycancel: 5,
  vbcritical: 16,
  vbquestion: 32,
  vbexclamation: 48,
  vbinformation: 64,
  vbdefaultbutton1: 0,
  vbdefaultbutton2: 256,
  vbdefaultbutton3: 512,
};

const KEYWORDS = new Set([
  'option', 'dim', 'redim', 'const', 'set', 'call',
  'if', 'then', 'else', 'elseif', 'end', 'select', 'case',
  'for', 'to', 'next', 'each', 'in',
  'do', 'while', 'until', 'loop', 'wend', 'with',
  'sub', 'function', 'byval', 'byref', 'exit', 'on', 'resume', 'goto',
  'and', 'or', 'not', 'xor', 'eqv', 'imp', 'mod', 'is',
  'true', 'false', 'nothing', 'empty', 'null',
  'class', 'private', 'public', 'new', 'stop',
]);

// Names that mean something in JavaScript, TypeScript or Python 3, or that the helpers below use there: a
// VBScript name spelled so is written with "_v_" before it (no VBScript name can begin so).
const TARGET_RESERVED = new Set([
  'pass', 'default', 'new', 'class', 'return', 'import', 'from', 'in', 'is', 'def', 'lambda', 'if', 'else', 'elif',
  'try', 'catch', 'finally', 'throw', 'delete', 'typeof', 'void', 'var', 'let', 'const', 'switch', 'case', 'for',
  'break', 'continue', 'yield', 'await', 'async', 'with', 'global', 'nonlocal', 'assert', 'del', 'while', 'do',
  'raise', 'none', 'true', 'false', 'null', 'undefined', 'this', 'super', 'eval', 'arguments', 'function', 'and',
  'package', 'interface', 'implements', 'extends', 'export', 'static', 'enum', 'debugger', 'instanceof', 'or', 'not',
  'private', 'public', 'protected', 'except', 'as', 'match', 'type', 'get', 'set', 'of', 'declare', 'namespace',
  'abstract', 'module', 'any', 'string', 'number', 'boolean', 'symbol', 'object', 'array', 'math', 'json', 'map',
  'error', 'infinity', 'nan', 'date', 'promise', 'proxy', 'reflect', 'regexp', 'globalthis', 'console', 'zest',
  'activexobject', 'isnan', 'isfinite', 'parseint', 'parsefloat', 'exports', 'require', 'self', 'os', 'property',
  'str', 'int', 'float', 'bool', 'list', 'dict', 'tuple', 'len', 'range', 'ord', 'chr', 'print', 'open', 'repr',
  'abs', 'min', 'max', 'round', 'isinstance', 'runtimeerror', 'valueerror', 'exception', 'enumerate', 'sorted',
]);

const safeName = (name) => (TARGET_RESERVED.has(name.toLowerCase()) ? '_v_' + name : name);

function problem(line, code, message, hint) {
  return { line, code, message, hint };
}

// ============================================================================
// Words
// ============================================================================

function tokenize(source) {
  const src = source.replace(/^\ufeff/, '').replace(/\r\n?/g, '\n');
  const tokens = [];
  let pos = 0;
  let line = 1;
  const push = (kind, text, more) => tokens.push({ kind, text, line, ...more });
  const atStart = () => tokens.length === 0 || tokens[tokens.length - 1].kind === 'newline';
  const read = (pattern) => { pattern.lastIndex = pos; const m = pattern.exec(src); if (m) pos += m[0].length; return m; };

  while (pos < src.length) {
    const ch = src[pos];

    if (ch === ' ' || ch === '\t') {
      pos++;
      continue;
    }

    // A line that goes on in the next one.
    if (ch === '_') {
      if (read(/_[ \t]*(\n|$)/y)) {
        line++;
        continue;
      }
      throw problem(line, 'SyntaxError', 'A name cannot begin with "_" in VBScript.', 'Check this line for a stray character.');
    }

    if (ch === '\n') {
      if (!atStart()) push('newline', '\n');
      else if (tokens.length > 0) tokens[tokens.length - 1].text = '\n';
      pos++;
      line++;
      continue;
    }

    if (ch === ':') {
      if (!atStart()) push('newline', ':');
      pos++;
      continue;
    }

    // A comment, or the "# $language" and "# $interface" lines SecureCRT scripts begin with.
    if (ch === "'" || (ch === '#' && atStart() && /^#[ \t]*\$/.test(src.slice(pos, pos + 20)))) {
      read(/[^\n]*/y);
      continue;
    }
    if (ch === '#') {
      throw problem(line, 'unsupported_date', 'Dates (#1/31/2026#) are not converted.', 'Write the date as text, or work it out in the converted script.');
    }

    if (ch === '"') {
      const m = read(/"((?:[^"\n]|"")*)"/y);
      if (!m) {
        throw problem(line, 'SyntaxError', 'This text has no closing quote.', 'Close it with a double quote on the same line.');
      }
      push('string', m[1].replace(/""/g, '"'));
      continue;
    }

    if (ch === '&' && /^&[hHoO][0-9a-fA-F]/.test(src.slice(pos, pos + 3))) {
      const m = read(/&(?:[hH]([0-9a-fA-F]+)|[oO]([0-7]+))(&?)/y);
      if (!m || /[A-Za-z0-9_.]/.test(src[pos] || '')) {
        throw problem(line, 'SyntaxError', 'This is not a number VBScript knows.', 'A hexadecimal number is written &H1F.');
      }
      const v = parseInt(m[1] || m[2], m[1] ? 16 : 8);
      if (v > 0xffffffff) throw problem(line, 'SyntaxError', 'This number is too large.', 'A hexadecimal number has at most eight digits.');
      // Four digits from &H8000 on are below zero there, and so are eight from &H80000000 on.
      const signed = v > 0x7fffffff ? v - 0x100000000 : v >= 0x8000 && v <= 0xffff && !m[3] ? v - 0x10000 : v;
      push('number', '', { value: signed });
      continue;
    }

    if (/[0-9]/.test(ch) || (ch === '.' && /[0-9]/.test(src[pos + 1] || ''))) {
      const m = read(/(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?/y);
      const after = src[pos] || '';
      if (/[A-Za-z_0-9.]/.test(after)) throw problem(line, 'SyntaxError', `"${m[0] + after}" is not a number VBScript knows.`, 'Check this number.');
      if (after === '&') throw problem(line, 'SyntaxError', `"${m[0]}&" is not joined with what follows it in VBScript.`, 'Put a space before the "&".');
      if (!Number.isFinite(Number(m[0]))) throw problem(line, 'SyntaxError', 'This number is too large.', 'The largest is about 1.79E+308.');
      push('number', '', { value: Number(m[0]) });
      continue;
    }

    if (/[A-Za-z]/.test(ch)) {
      const word = read(/[A-Za-z0-9_]+/y)[0];
      const low = word.toLowerCase();
      if (low === 'rem' && atStart()) {
        read(/[^\n]*/y);
        continue;
      }
      // (After a dot any word is a name.)
      const last = tokens[tokens.length - 1];
      const member = last !== undefined && last.kind === 'op' && last.text === '.';
      push(!member && KEYWORDS.has(low) ? 'kw' : 'ident', word, { low });
      continue;
    }

    const spaced = pos > 0 && /[ \t]/.test(src[pos - 1]);
    const op = read(/<>|<=|>=|=<|=>|><|[=<>+\-*/\\^&().,]/y);
    if (op) {
      push('op', { '=<': '<=', '=>': '>=', '><': '<>' }[op[0]] || op[0], { spaced });
      continue;
    }

    if (ch === '[') {
      throw problem(line, 'unsupported_name', 'Names in square brackets are not converted.', 'Give it a plain name.');
    }
    throw problem(line, 'SyntaxError', `"${ch}" has no meaning here in VBScript.`, 'Check this line for a stray character.');
  }

  push('eof', '');
  return tokens;
}

// ============================================================================
// Statements and expressions
// ============================================================================

class Parser {
  constructor(tokens) {
    this.tokens = tokens;
    this.i = 0;
    this.errors = [];
    this.inline = 0; // how many one-line Ifs are open
    this.withs = []; // the With blocks around
    this.withSeq = 0;
  }

  get cur() { return this.tokens[this.i]; }
  ahead(n) { return this.tokens[Math.min(this.i + n, this.tokens.length - 1)]; }
  next() { const t = this.tokens[this.i]; if (t.kind !== 'eof') this.i++; return t; }
  atKw(w) { return this.cur.kind === 'kw' && this.cur.low === w; }
  takeKw(w) { if (this.atKw(w)) { this.i++; return true; } return false; }
  // Words that are names wherever they are not looked for (Step, Preserve, Explicit).
  atWord(w) { return this.cur.kind === 'ident' && this.cur.low === w; }
  atOp(o) { return this.cur.kind === 'op' && this.cur.text === o; }
  takeOp(o) { if (this.atOp(o)) { this.i++; return true; } return false; }
  // A dot that belongs to what is before it: inside With, one after a space begins a new value.
  takeDot() { return !(this.withs.length > 0 && this.cur.spaced) && this.takeOp('.'); }
  atEnd() { return this.cur.kind === 'newline' || this.cur.kind === 'eof'; }
  atLineEnd() { return (this.cur.kind === 'newline' && this.cur.text === '\n') || this.cur.kind === 'eof'; }
  atEndOf(w) { return this.atKw('end') && this.ahead(1).kind === 'kw' && this.ahead(1).low === w; }
  atInlineEnd() { return this.inline > 0 && (this.atKw('else') || this.atEndOf('if')); }
  skipNl() { while (this.cur.kind === 'newline') this.i++; }
  shown() { const t = this.cur; return this.atEnd() ? 'the end of the line' : t.kind === 'number' ? 'a number' : `"${t.text}"`; }

  bad(message, hint, line = this.cur.line) { throw problem(line, 'SyntaxError', message, hint || 'Check this line.'); }
  refuse(line, code, message, hint) { this.errors.push(problem(line, code, message, hint)); }

  needKw(w) { if (!this.takeKw(w.toLowerCase())) this.bad(`Expected "${w}", found ${this.shown()}.`); }
  needOp(o) { if (!this.takeOp(o)) this.bad(`Expected "${o}", found ${this.shown()}.`); }
  needName() {
    if (this.cur.kind !== 'ident') this.bad(`Expected a name, found ${this.shown()}.`);
    return this.next().text;
  }

  program() {
    const body = [];
    this.skipNl();
    while (this.cur.kind !== 'eof') {
      const line = this.cur.line;
      const second = this.ahead(1);
      if ((this.atKw('public') || this.atKw('private')) && second.kind === 'kw' && ['sub', 'function'].includes(second.low)) this.next();
      if (this.takeKw('sub')) body.push(this.proc('Sub', line));
      else if (this.takeKw('function')) body.push(this.proc('Function', line));
      else this.statement(body);
      this.endStatement();
      this.skipNl();
    }
    return body;
  }

  endStatement() {
    if (!this.atEnd() && !this.atInlineEnd()) this.bad(`Expected the end of the statement, found ${this.shown()}.`);
  }

  // The statements up to [done], which "[what]" writes.
  block(done, what) {
    const line = this.cur.line;
    const body = [];
    const inline = this.inline;
    this.inline = 0;
    this.skipNl();
    while (!done()) {
      if (this.cur.kind === 'eof') this.bad(`"${what}" is missing.`, `Close the block that is open here with "${what}".`, line);
      this.statement(body);
      if (!done()) this.endStatement();
      this.skipNl();
    }
    this.inline = inline;
    return body;
  }

  statement(out) {
    const line = this.cur.line;
    const t = this.cur;
    if (t.kind === 'kw') {
      this.next();
      switch (t.low) {
        case 'on':
          this.refuse(line, 'unsupported_on_error', 'On Error Resume Next and On Error GoTo are not converted.',
            'Take it out, and look at what each step gave (WaitForString says False when its time is up).');
          while (!this.atLineEnd()) this.i++;
          return;
        case 'class':
          this.refuse(line, 'unsupported_class', 'Classes are not converted.', 'Write it with Subs and Functions, or convert the class by hand.');
          while (this.cur.kind !== 'eof' && !this.atEndOf('class')) this.i++;
          this.next();
          this.next();
          return;
        case 'public':
        case 'private':
          if (this.takeKw('const')) this.constant(out, line);
          else this.dim(out, line);
          return;
        case 'option':
          if (!this.atWord('explicit')) this.bad('Only Option Explicit is known.');
          this.next();
          out.push({ type: 'OptionExplicit', line });
          return;
        case 'dim': this.dim(out, line); return;
        case 'redim': this.redim(out, line); return;
        case 'const': this.constant(out, line); return;
        case 'sub':
        case 'function':
          this.bad('A Sub or a Function stands on its own, not inside another block.', undefined, line);
          return;
        case 'if': out.push(this.ifStatement(line)); return;
        case 'select': out.push(this.select(line)); return;
        case 'for': out.push(this.forLoop(line)); return;
        case 'do': out.push(this.doLoop(line)); return;
        case 'while': {
          const test = this.expr();
          const body = this.block(() => this.atKw('wend'), 'Wend');
          this.next();
          out.push({ type: 'Loop', wend: true, pre: { until: false, test }, post: null, body, line });
          return;
        }
        case 'with': {
          const id = ++this.withSeq;
          const object = this.expr();
          this.withs.push(id);
          const body = this.block(() => this.atEndOf('with'), 'End With');
          this.withs.pop();
          this.next();
          this.next();
          out.push({ type: 'With', id, object, body, line });
          return;
        }
        case 'exit': {
          const what = this.next().low;
          if (!['sub', 'function', 'for', 'do'].includes(what)) this.bad('Exit is followed by Sub, Function, For or Do.', undefined, line);
          out.push({ type: 'Exit', what, line });
          return;
        }
        case 'set': {
          const target = this.postfix(this.primary());
          this.needOp('=');
          out.push({ type: 'Assign', set: true, target, value: this.expr(), line });
          return;
        }
        case 'call': {
          const e = this.postfix(this.primary());
          out.push({ type: 'Run', call: e.type === 'Call' ? e : { type: 'Call', callee: e, args: [], line }, line });
          return;
        }
        default:
          this.bad(`A statement cannot begin with "${t.text}".`, undefined, line);
      }
    }
    if (t.kind !== 'ident' && !this.atOp('.')) this.bad(`A statement cannot begin with ${this.shown()}.`);

    // An assignment, or a call: `Send "x"`, `Send ("x") & vbCr` (its parentheses belong to the argument).
    const start = this.i;
    const errors = this.errors.length;
    const target = this.postfix(this.primary());
    if (this.takeOp('=')) {
      out.push({ type: 'Assign', set: false, target, value: this.expr(), line });
      return;
    }
    this.i = start;
    this.errors.length = errors;
    const callee = this.callee();
    const args = [];
    if (this.atOp('(') && this.ahead(1).kind === 'op' && this.ahead(1).text === ')') {
      this.next();
      this.next();
    } else if (!this.atEnd() && !this.atInlineEnd()) {
      do {
        if (this.atOp(',')) args.push({ type: 'Omitted', line });
        else if (this.atEnd()) this.bad('An argument is missing after the comma.');
        else args.push(this.expr());
      } while (this.takeOp(','));
    }
    out.push({ type: 'Run', call: { type: 'Call', callee, args, line }, line });
  }

  // What a statement calls: parentheses with nothing after them hold its argument, not what it is called with.
  callee() {
    let e = this.primary();
    for (;;) {
      if (this.takeDot()) {
        e = { type: 'Member', object: e, name: this.needName(), line: e.line };
        continue;
      }
      if (!this.atOp('(')) return e;
      const start = this.i;
      let depth = 0;
      let commas = 0;
      do {
        const t = this.next();
        if (t.kind === 'newline' || t.kind === 'eof') this.bad('A parenthesis is not closed.', undefined, t.line);
        if (t.kind !== 'op') continue;
        if (t.text === '(') depth++;
        else if (t.text === ')') depth--;
        else if (t.text === ',' && depth === 1) commas++;
      } while (depth > 0);
      const more = (this.atOp('.') && !(this.withs.length > 0 && this.cur.spaced)) || this.atOp('(');
      if (!more && commas > 0 && (this.atEnd() || this.atInlineEnd())) {
        this.bad('A call that stands alone takes its arguments without parentheses in VBScript.', 'Write Call before it, or take the parentheses out.');
      }
      this.i = start;
      if (!more) return e;
      e = { type: 'Call', callee: e, args: this.args(), line: e.line };
    }
  }

  dim(out, line) {
    const decls = [];
    do {
      const name = this.needName();
      let size = null;
      let array = false;
      if (this.takeOp('(')) {
        array = true;
        if (!this.atOp(')')) {
          if (this.cur.kind !== 'number' || this.cur.value < 0 || !Number.isInteger(this.cur.value)) {
            this.bad('The size of an array in Dim is a plain number in VBScript.', 'Use ReDim for a size that is worked out.');
          }
          size = this.next().value;
          if (this.atOp(',')) this.manyDimensions();
        }
        this.needOp(')');
      }
      decls.push({ name, size, array });
    } while (this.takeOp(','));
    out.push({ type: 'Dim', decls, line });
  }

  manyDimensions() {
    throw problem(this.cur.line, 'unsupported_array', 'Arrays of more than one dimension are not converted.', 'Use an array of arrays, or a Scripting.Dictionary.');
  }

  redim(out, line) {
    let preserve = false;
    if (this.atWord('preserve') && this.ahead(1).kind === 'ident') { this.next(); preserve = true; }
    do {
      const name = this.needName();
      this.needOp('(');
      const size = this.expr();
      if (this.atOp(',')) this.manyDimensions();
      this.needOp(')');
      out.push({ type: 'ReDim', target: { type: 'Ident', name, line }, size, preserve, line });
    } while (this.takeOp(','));
  }

  constant(out, line) {
    do {
      const name = this.needName();
      this.needOp('=');
      const minus = this.takeOp('-');
      const value = this.primary();
      if (value.type !== 'Literal' || !['number', 'string', 'bool'].includes(value.kind) || (minus && value.kind !== 'number')) {
        this.bad('A Const is a plain number, a text, True or False in VBScript.', 'Use Dim and an assignment for anything worked out.', line);
      }
      if (minus) value.value = -value.value;
      out.push({ type: 'Const', name, value, line });
    } while (this.takeOp(','));
  }

  proc(kind, line) {
    const name = this.needName();
    const params = [];
    if (this.takeOp('(')) {
      if (!this.atOp(')')) {
        do {
          const byval = this.takeKw('byval');
          if (!byval) this.takeKw('byref');
          params.push({ name: this.needName(), byval });
          if (this.takeOp('(')) this.needOp(')');
        } while (this.takeOp(','));
      }
      this.needOp(')');
    }
    const body = this.block(() => this.atEndOf(kind.toLowerCase()), 'End ' + kind);
    this.next();
    this.next();
    return { type: 'Proc', kind, name, params, body, line };
  }

  ifStatement(line) {
    const test = this.expr();
    this.needKw('Then');
    if (this.cur.kind !== 'newline') {
      // On one line: everything up to the Else, or to the end of the line, belongs to it.
      this.inline++;
      const part = () => {
        const body = [];
        while (!this.atLineEnd() && !this.atInlineEnd()) {
          if (this.cur.kind === 'newline') { this.next(); continue; }
          this.statement(body);
          this.endStatement();
        }
        return body;
      };
      const branches = [{ test, body: part() }];
      const otherwise = this.takeKw('else') ? part() : [];
      if (this.atEndOf('if')) { this.next(); this.next(); }
      this.inline--;
      return { type: 'If', branches, otherwise, line };
    }
    const done = () => this.atKw('elseif') || this.atKw('else') || this.atEndOf('if');
    const branches = [{ test, body: this.block(done, 'End If') }];
    while (this.takeKw('elseif')) {
      const also = this.expr();
      this.needKw('Then');
      branches.push({ test: also, body: this.block(done, 'End If') });
    }
    const otherwise = this.takeKw('else') ? this.block(() => this.atEndOf('if'), 'End If') : [];
    this.next();
    this.next();
    return { type: 'If', branches, otherwise, line };
  }

  select(line) {
    this.needKw('Case');
    const value = this.expr();
    this.skipNl();
    const cases = [];
    let otherwise = null;
    const done = () => this.atKw('case') || this.atEndOf('select');
    while (this.takeKw('case')) {
      if (otherwise !== null) this.bad('Case Else is the last one.');
      if (this.takeKw('else')) { otherwise = this.block(done, 'End Select'); continue; }
      const values = [];
      do values.push(this.expr()); while (this.takeOp(','));
      if (this.atKw('to')) this.bad('Case with To is not VBScript.', 'Use Select Case True with whole comparisons, or ElseIf.');
      cases.push({ values, body: this.block(done, 'End Select') });
    }
    if (!this.atEndOf('select')) this.bad(`Expected "Case" or "End Select", found ${this.shown()}.`);
    this.next();
    this.next();
    return { type: 'Select', value, cases, otherwise: otherwise || [], line };
  }

  forLoop(line) {
    const each = this.takeKw('each');
    const name = this.needName();
    const target = { type: 'Ident', name, line };
    const body = () => {
      const found = this.block(() => this.atKw('next'), 'Next');
      this.next();
      if (this.cur.kind === 'ident' && this.cur.low === name.toLowerCase()) this.next();
      return found;
    };
    if (each) {
      this.needKw('In');
      const list = this.expr();
      return { type: 'ForEach', target, list, body: body(), line };
    }
    if (this.atOp('(') || this.atOp('.')) this.bad('A For loop counts in a plain variable in VBScript.');
    this.needOp('=');
    const from = this.expr();
    this.needKw('To');
    const to = this.expr();
    let step = null;
    if (this.atWord('step')) { this.next(); step = this.expr(); }
    return { type: 'For', target, from, to, step, body: body(), line };
  }

  doLoop(line) {
    const condition = () => {
      if (this.takeKw('while')) return { until: false, test: this.expr() };
      if (this.takeKw('until')) return { until: true, test: this.expr() };
      return null;
    };
    const pre = condition();
    const body = this.block(() => this.atKw('loop'), 'Loop');
    this.next();
    const post = condition();
    if (pre && post) this.bad('A Do loop has one condition, at its Do or at its Loop.');
    return { type: 'Loop', pre, post, body, line };
  }

  // ---- Expressions, from what binds least to what binds most. ----

  expr() {
    const e = this.binary(['Xor'], this.or);
    if (this.atKw('eqv') || this.atKw('imp')) this.bad(`${this.cur.text} is not converted.`, 'Write it with And, Or and Not.');
    return e;
  }
  binary(ops, next) {
    let left = next.call(this);
    for (;;) {
      const op = ops.find((o) => (/^[a-z]/i.test(o) ? this.atKw(o.toLowerCase()) : this.atOp(o)));
      if (op === undefined) return left;
      const line = this.next().line;
      left = { type: 'Binary', op, left, right: next.call(this), line };
    }
  }
  or() { return this.binary(['Or'], this.and); }
  and() { return this.binary(['And'], this.not); }
  not() {
    if (!this.atKw('not')) return this.binary(['=', '<>', '<', '<=', '>', '>=', 'Is'], this.concat);
    const line = this.next().line;
    return { type: 'Not', arg: this.not(), line };
  }
  concat() { return this.binary(['&'], this.add); }
  add() { return this.binary(['+', '-'], this.mod); }
  mod() { return this.binary(['Mod'], this.intdiv); }
  intdiv() { return this.binary(['\\'], this.mul); }
  mul() { return this.binary(['*', '/'], this.pow); }
  pow() { return this.binary(['^'], this.unary); }
  // (A minus binds more than ^ there: -2^2 is 4.)
  unary() {
    const line = this.cur.line;
    if (this.takeOp('-')) return { type: 'Minus', arg: this.unary(), line };
    if (this.takeOp('+')) return this.unary();
    if (this.atKw('not')) this.bad('Not in the middle of a calculation is not converted.', 'Put parentheses around Not and what it belongs to.');
    return this.postfix(this.primary());
  }

  postfix(start) {
    let e = start;
    for (;;) {
      if (this.takeDot()) e = { type: 'Member', object: e, name: this.needName(), line: e.line };
      else if (this.atOp('(')) e = { type: 'Call', callee: e, args: this.args(), line: e.line };
      else return e;
    }
  }

  args() {
    const line = this.cur.line;
    this.needOp('(');
    const args = [];
    if (this.takeOp(')')) return args;
    do {
      if (this.atOp(',') || this.atOp(')')) args.push({ type: 'Omitted', line });
      else args.push(this.expr());
    } while (this.takeOp(','));
    this.needOp(')');
    return args;
  }

  primary() {
    const t = this.cur;
    const line = t.line;
    const literal = (kind, value) => { this.next(); return { type: 'Literal', kind, value, line }; };
    if (t.kind === 'number') return literal('number', t.value);
    if (t.kind === 'string') return literal('string', t.text);
    if (t.kind === 'ident') { this.next(); return { type: 'Ident', name: t.text, line }; }
    if (t.kind === 'kw') {
      switch (t.low) {
        case 'true': return literal('bool', true);
        case 'false': return literal('bool', false);
        case 'empty': return literal('empty', undefined);
        case 'nothing': return literal('nothing', null);
        case 'null':
          this.refuse(line, 'unsupported_null', 'Null is not converted.', 'Use Empty, "" or a value of your own that says there is none.');
          return literal('empty', undefined);
        case 'new': {
          this.next();
          const what = this.cur.kind === 'ident' ? this.next().text : '';
          this.refuse(line, 'unsupported_new_object', `New ${what} is not converted.`,
            what.toLowerCase() === 'regexp' ? 'Use InStr, Split and Mid, or write that part again with the regular expressions of the new language.' : 'Write that part again in the new language.');
          return { type: 'Literal', kind: 'nothing', value: null, line };
        }
      }
    }
    if (this.takeOp('(')) {
      const e = this.expr();
      this.needOp(')');
      return { type: 'Paren', expr: e, line };
    }
    if (this.atOp('.')) {
      if (this.withs.length === 0) this.bad('A name is missing before the dot.', 'Only inside With ... End With may it be left out.');
      this.next();
      return { type: 'Member', object: { type: 'WithObject', id: this.withs[this.withs.length - 1], line }, name: this.needName(), line };
    }
    return this.bad(`Expected a value, found ${this.shown()}.`);
  }
}

// ============================================================================
// What there is to call
// ============================================================================

// What is given to each parameter: s text, n a number, l a whole number, b True or False, v any value,
// * whatever is given, as it is; "?" may be left out, "..." any number of them.
// p a property, w one that can be set, m a method; then what it gives (a type of object, or a kind of value).
const MEMBERS = {
  crt: {
    Screen: ['p', '', 'screen'], Session: ['p', '', 'session'], Dialog: ['p', '', 'dialog'],
    Arguments: ['p', '', 'args'], Clipboard: ['p', '', 'clip'],
    Version: ['p', '', 'str'], ScriptFullName: ['p', '', 'str'],
    Sleep: ['m', 'l'], Quit: ['m', ''],
    GetScriptTab: ['m', '', 'tab'], GetActiveTab: ['m', '', 'tab'], GetTabCount: ['m', '', 'int'], GetTab: ['m', 'l', 'tab'],
  },
  tab: {
    Index: ['p', '', 'int'], Caption: ['w', 's', 'str'], Screen: ['p', '', 'screen'], Session: ['p', '', 'session'],
    Activate: ['m', ''], Close: ['m', ''],
  },
  screen: {
    Synchronous: ['w', 'b', 'bool'], IgnoreCase: ['w', 'b', 'bool'], IgnoreEscape: ['w', 'b', 'bool'],
    MatchIndex: ['p', '', 'int'], Rows: ['p', '', 'int'], Columns: ['p', '', 'int'],
    CurrentRow: ['p', '', 'int'], CurrentColumn: ['p', '', 'int'],
    Send: ['m', 's'], SendKeys: ['m', 's'], SendSpecial: ['m', 's'],
    WaitForString: ['m', 's n? b?', 'bool'], WaitForStrings: ['m', '*...', 'int'], ReadString: ['m', '*...', 'str'],
    WaitForCursor: ['m', 'n?', 'bool'],
    Get: ['m', 'l l l l', 'str'], Get2: ['m', 'l l l l', 'str'], Clear: ['m', ''],
  },
  session: {
    Connected: ['p', '', 'bool'], RemoteAddress: ['p', '', 'str'], RemotePort: ['p', '', 'int'],
    Username: ['p', '', 'str'], Path: ['p', '', 'str'], Logging: ['p', '', 'bool'], LogFileName: ['w', 's', 'str'],
    Connect: ['m', 's'], ConnectInTab: ['m', 's', 'tab'], Disconnect: ['m', ''], Log: ['m', 'b b? b?'],
  },
  dialog: {
    MessageBox: ['m', 's s? l?', 'int'], Prompt: ['m', 's s? s? b?', 'str'], FileOpenDialog: ['m', 's? s? s? s?', 'str'],
  },
  args: { Count: ['p', '', 'int'], GetArg: ['m', 'l', 'str'] },
  clip: { Format: ['p', '', 'str'], Text: ['w', 's', 'str'] },
  dict: {
    Count: ['p', '', 'int'], CompareMode: ['w', 'l', 'int'],
    Add: ['m', 'v v'], Exists: ['m', 'v', 'bool'], Item: ['m', 'v'], Keys: ['m', '', 'arr'], Items: ['m', '', 'arr'],
    Remove: ['m', 'v'], RemoveAll: ['m', ''],
  },
  files: {
    OpenTextFile: ['m', 's l? b?', 'stream'], CreateTextFile: ['m', 's b?', 'stream'],
    FileExists: ['m', 's', 'bool'], FolderExists: ['m', 's', 'bool'],
  },
  stream: {
    AtEndOfStream: ['p', '', 'bool'], ReadLine: ['m', '', 'str'], ReadAll: ['m', '', 'str'],
    Write: ['m', 's'], WriteLine: ['m', 's?'], Close: ['m', ''],
  },
};
const isObjectKind = (k) => k !== undefined && Object.hasOwn(MEMBERS, k);

// Name of a member in lower case -> { name, how, args, gives }, for each type and for an object of any type.
const memberOf = (() => {
  const by = { any: new Map() };
  for (const type of Object.keys(MEMBERS)) {
    by[type] = new Map();
    for (const name of Object.keys(MEMBERS[type])) {
      const [how, args, gives] = MEMBERS[type][name];
      const m = { name, how, args, gives: gives || 'any' };
      by[type].set(name.toLowerCase(), m);
      by.any.set(name.toLowerCase(), m);
    }
  }
  return (type, name) => by[type || 'any'].get(name.toLowerCase());
})();

// VBScript's own functions: what they are given, and the kind of value they give.
const BUILTINS = {
  msgbox: ['s l? s?', 'int'], inputbox: ['s s? s?', 'str'],
  len: ['s', 'int'], left: ['s l', 'str'], right: ['s l', 'str'], mid: ['s l l?', 'str'],
  trim: ['s', 'str'], ltrim: ['s', 'str'], rtrim: ['s', 'str'], ucase: ['s', 'str'], lcase: ['s', 'str'],
  instr: ['* * *? *?', 'int'], instrrev: ['s s l? l?', 'int'], strcomp: ['s s l?', 'int'], strreverse: ['s', 'str'],
  replace: ['s s s l? l? l?', 'str'], split: ['s s? l? l?', 'arr'], join: ['* s?', 'str'], filter: ['* s b? l?', 'arr'],
  space: ['l', 'str'], string: ['l *', 'str'], chr: ['l', 'str'], asc: ['s', 'int'],
  cint: ['n', 'int'], clng: ['n', 'int'], cdbl: ['n', 'num'], cstr: ['s', 'str'], cbool: ['*', 'bool'],
  abs: ['n', 'num'], int: ['n', 'num'], fix: ['n', 'num'], sgn: ['n', 'int'], round: ['n l?', 'num'],
  hex: ['l', 'str'], oct: ['l', 'str'],
  isnumeric: ['*', 'bool'], isempty: ['*', 'bool'], isnull: ['*', 'bool'], isarray: ['*', 'bool'], isobject: ['*', 'bool'],
  ubound: ['* l?', 'int'], lbound: ['* l?', 'int'], array: ['v...', 'arr'],
  createobject: ['*', 'any'],
};

// The rest of its functions and objects, with what to do instead.
const TIME = 'Work the date or the time out in the converted script, with what its language has for it.';
const REFUSED_NAMES = {
  err: ['unsupported_on_error', 'Err is not converted.', 'Look at what each step gave instead (WaitForString says False when its time is up).'],
  wscript: ['unsupported_wscript', 'WScript is not there in SecureCRT scripts, nor in ZestSSH.', 'Use crt.Sleep, crt.Arguments, MsgBox and CreateObject instead.'],
  execute: ['unsupported_dynamic_exec', 'Execute runs text as a script, which is not converted.', 'Write that code as a Sub.'],
  executeglobal: ['unsupported_dynamic_exec', 'ExecuteGlobal runs text as a script, which is not converted.', 'Write that code as a Sub.'],
  eval: ['unsupported_dynamic_exec', 'Eval runs text as a script, which is not converted.', 'Write that calculation out.'],
  getref: ['unsupported_dynamic_exec', 'GetRef is not converted.', 'Call the Sub or Function by its name.'],
  getobject: ['unsupported_getobject', 'GetObject reaches other programs, which ZestSSH scripts cannot.', 'Take that part out of the script.'],
  randomize: ['unsupported_builtin', 'Randomize is not converted.', 'Use the random numbers of the new language.'],
  rnd: ['unsupported_builtin', 'Rnd is not converted.', 'Use the random numbers of the new language.'],
};
for (const name of ['now', 'date', 'time', 'timer', 'year', 'month', 'day', 'weekday', 'hour', 'minute', 'second', 'dateadd', 'datediff',
  'datepart', 'dateserial', 'datevalue', 'timeserial', 'timevalue', 'monthname', 'weekdayname', 'formatdatetime', 'cdate', 'isdate']) {
  REFUSED_NAMES[name] = ['unsupported_builtin', '% is not converted.', TIME];
}
for (const name of ['typename', 'vartype', 'formatnumber', 'formatcurrency', 'formatpercent', 'cbyte', 'ccur', 'csng', 'chrb', 'chrw', 'ascb', 'ascw',
  'leftb', 'rightb', 'midb', 'lenb', 'instrb', 'atn', 'cos', 'sin', 'tan', 'exp', 'log', 'sqr', 'rgb', 'loadpicture', 'escape', 'unescape',
  'getlocale', 'setlocale', 'scriptengine', 'scriptenginemajorversion', 'scriptengineminorversion', 'scriptenginebuildversion', 'erase', 'regexp']) {
  REFUSED_NAMES[name] = ['unsupported_builtin', '% is not converted.', 'Write that step again in the converted script.'];
}
for (const name of ['forreading', 'forwriting', 'forappending', 'tristatefalse', 'tristatetrue', 'tristateusedefault']) {
  REFUSED_NAMES[name] = ['undefined_name', 'VBScript has no constant of this name: it is empty there unless the script sets it.', 'Set it with Const, for example Const ForReading = 1.'];
}

// ============================================================================
// Names: which variable each one is, what may change it, and what is refused
// ============================================================================

const kids = (e) => {
  switch (e.type) {
    case 'Paren': return [e.expr];
    case 'Not': case 'Minus': return [e.arg];
    case 'Binary': return [e.left, e.right];
    case 'Member': return [e.object];
    case 'Call': return [e.callee, ...e.args];
    default: return [];
  }
};
const bodiesOf = (s) => {
  switch (s.type) {
    case 'If': return [...s.branches.map((b) => b.body), s.otherwise];
    case 'Select': return [...s.cases.map((c) => c.body), s.otherwise];
    case 'Loop': case 'With': case 'For': case 'ForEach': case 'Proc': return [s.body];
    default: return [];
  }
};
// The expressions of a statement itself, as they are worked out ([target] of an assignment too).
const exprsOf = (s) => {
  switch (s.type) {
    case 'Assign': return [s.value, s.target];
    case 'Run': return [s.call];
    case 'If': return s.branches.map((b) => b.test);
    case 'Select': return [s.value, ...s.cases.flatMap((c) => c.values)];
    case 'For': return [s.from, s.to, ...(s.step ? [s.step] : []), s.target];
    case 'ForEach': return [s.list, s.target];
    case 'Loop': return [s.pre || s.post].filter(Boolean).map((c) => c.test);
    case 'With': return [s.object];
    case 'ReDim': return [s.size, s.target];
    default: return [];
  }
};
const eachExpr = (e, f) => { f(e); for (const k of kids(e)) eachExpr(k, f); };
const eachStatement = (body, f) => { for (const s of body) { f(s); for (const b of bodiesOf(s)) eachStatement(b, f); } };
const plain = (e) => (e.type === 'Paren' ? plain(e.expr) : e);

class Names {
  constructor(program, errors) {
    this.program = program;
    this.errors = errors;
    this.procs = new Map();
    this.explicit = program.some((s) => s.type === 'OptionExplicit');
    this.top = this.scope(null);
    this.withs = new Map();
    this.fromInputBox = new Set();
  }

  scope(proc) { return { proc, vars: new Map(), writes: new Set(), wrote: [], calls: [], changed: new Set(), touched: new Set() }; }
  refuse(line, code, message, hint) { this.errors.push(problem(line, code, message, hint)); }

  declare(scope, name, line, more) {
    const low = name.toLowerCase();
    if (scope.vars.has(low) || (scope.proc === null && this.procs.has(low))) {
      this.refuse(line, 'SyntaxError', `${name} is there twice.`, 'Give one of them another name.');
    }
    const v = { name, low, scope, line, sets: [], ...more };
    scope.vars.set(low, v);
    return v;
  }

  run() {
    for (const s of this.program) {
      if (s.type !== 'Proc') continue;
      const low = s.name.toLowerCase();
      if (this.procs.has(low)) this.refuse(s.line, 'SyntaxError', `${s.name} is there twice.`, 'Take out the one that is not used.');
      this.procs.set(low, s);
    }
    this.declarations(this.program, this.top);
    for (const s of this.program) {
      if (s.type !== 'Proc') continue;
      s.scope = this.scope(s);
      if (s.kind === 'Function') s.ret = this.declare(s.scope, s.name, s.line, { ret: true });
      s.vars = s.params.map((p) => this.declare(s.scope, p.name, s.line, { param: true, byref: !p.byval }));
      this.declarations(s.body, s.scope);
    }
    // The names the script itself uses first: what a Sub shares with it depends on them.
    this.names(this.program, this.top);
    this.order();
    for (const s of this.program) if (s.type === 'Proc') this.names(s.body, s.scope);
    if (this.errors.length > 0) return;
    this.changes();
    this.objects();
    this.check(this.program, this.top, []);
    for (const s of this.program) if (s.type === 'Proc') this.check(s.body, s.scope, []);
  }

  declarations(body, scope, inLoop = false) {
    for (const s of body) {
      if (s.type === 'Proc') continue;
      if (s.type === 'Dim') {
        for (const d of s.decls) {
          if (d.array && inLoop) {
            this.refuse(s.line, 'unsupported_array', 'An array made with Dim inside a loop is an error in VBScript the second time.', 'Put the Dim before the loop, or use ReDim.');
          }
          d.v = this.declare(scope, d.name, s.line, { fixed: d.size !== null, dynamic: d.array && d.size === null });
        }
      } else if (s.type === 'Const') {
        this.declare(scope, s.name, s.line, { constant: s.value });
      } else if (s.type === 'ReDim' && scope.proc !== null && this.explicit) {
        // (ReDim declares a name that is not there yet, also under Option Explicit.)
        const low = s.target.name.toLowerCase();
        if (!scope.vars.has(low) && !this.top.vars.has(low)) this.declare(scope, s.target.name, s.line);
      }
      const loops = inLoop || s.type === 'For' || s.type === 'ForEach' || s.type === 'Loop';
      for (const b of bodiesOf(s)) this.declarations(b, scope, loops);
    }
  }

  // Which variable, Sub, function or constant each name is.
  find(e, scope, writes) {
    const low = e.name.toLowerCase();
    const own = scope.vars.get(low);
    if (own) return own;
    const global = this.top.vars.get(low);
    if (global && !global.implicit) return global;
    if (this.procs.has(low)) return { proc: this.procs.get(low) };
    if (low === 'crt') return { crt: true };
    if (Object.hasOwn(REFUSED_NAMES, low)) {
      const [code, message, hint] = REFUSED_NAMES[low];
      this.refuse(e.line, code, message.replace('%', e.name), hint);
      return {};
    }
    if (Object.hasOwn(BUILTINS, low)) return { builtin: low };
    if (Object.hasOwn(VB_CONSTANTS, low)) return { value: VB_CONSTANTS[low] };
    if (/^vb/.test(low)) {
      this.refuse(e.line, 'unsupported_constant', `The converter does not know the constant ${e.name}.`, 'Write its value in its place.');
      return {};
    }
    if (global) return global;
    if (this.explicit && !(writes === 'redim')) {
      this.refuse(e.line, 'undeclared_variable', `${e.name} is not declared, and the script says Option Explicit.`, `Add Dim ${e.name}.`);
      return {};
    }
    return this.declare(scope, e.name, e.line, { implicit: true });
  }

  names(body, scope) {
    const visit = (e, writes, called) => {
      if (e.type === 'Ident') {
        if (e.res) return;
        e.res = this.find(e, scope, writes);
        // (A Function's own name with parentheses calls it again; without them it is what it gives.)
        if (called && e.res.ret) e.res = { proc: scope.proc };
        const r = e.res;
        if (r.proc && !called) scope.calls.push({ callee: e, args: [], line: e.line });
        if (writes && r.scope === undefined && (r.proc || r.builtin || r.crt || r.value !== undefined)) {
          this.refuse(e.line, 'illegal_assignment', `${e.name} cannot be set: it is ${r.proc ? 'a ' + r.proc.kind : r.crt ? 'SecureCRT\'s object' : 'part of VBScript'}.`, 'Give the variable another name.');
        } else if (writes && r.constant) {
          this.refuse(e.line, 'illegal_assignment', `${e.name} is a Const, which cannot be set.`, 'Declare it with Dim if it changes.');
        } else if (writes && r.scope) {
          r.written = true;
          scope.writes.add(r);
          scope.wrote.push([r, e.line]);
        }
        return;
      }
      if (e.type === 'Call') scope.calls.push(e);
      for (const k of kids(e)) visit(k, false, e.type === 'Call' && k === e.callee);
    };
    for (const s of body) {
      if (s.type === 'Proc') continue;
      for (const e of exprsOf(s)) {
        const target = (s.type === 'Assign' || s.type === 'For' || s.type === 'ForEach' || s.type === 'ReDim') && e === s.target;
        visit(e, target && e.type === 'Ident' ? (s.type === 'ReDim' ? 'redim' : 'set') : false);
        if (target && s.type === 'Assign' && e.type === 'Call') {
          const base = plain(e.callee);
          if (base.type === 'Ident' && base.res.scope) scope.touched.add(base.res);
        }
      }
      for (const b of bodiesOf(s)) this.names(b, scope);
    }
  }

  // Whether each variable the script itself does not declare is there before any Sub runs: a Sub that sets a
  // name which is not there yet sets one of its own.
  order() {
    const callsProc = (s) => {
      let found = 0;
      const look = (e) => { if (e.type === 'Ident' && e.res && e.res.proc) found++; };
      for (const e of exprsOf(s)) eachExpr(e, look);
      for (const b of bodiesOf(s)) eachStatement(b, (x) => { for (const e of exprsOf(x)) eachExpr(e, look); });
      return found;
    };
    let called = false;
    for (const s of this.program) {
      if (s.type === 'Proc') continue;
      const calls = callsProc(s);
      const bare = s.type === 'Run' && calls === 1 && plain(s.call.callee).type === 'Ident' && plain(s.call.callee).res.proc !== undefined;
      if (calls > 0 && !bare) called = true;
      const first = s.type === 'If' ? [s.branches[0].test] : s.type === 'Select' ? [s.value] : s.type === 'Loop' && !s.pre ? [] : exprsOf(s);
      if (!called) for (const e of first) eachExpr(e, (x) => { if (x.type === 'Ident' && x.res.scope) x.res.early = true; });
      if (calls > 0) called = true;
    }
  }

  // What a call may change: the variables given to it ByRef, and those of the script its Subs set. Such a
  // variable is kept in a box, so that both see each change at once, as in VBScript.
  changes() {
    const params = (call) => {
      const c = plain(call.callee);
      return c.type === 'Ident' && c.res.proc ? c.res.proc : null;
    };
    const scopes = [this.top, ...this.program.filter((s) => s.type === 'Proc').map((s) => s.scope)];
    for (const scope of scopes) {
      for (const v of scope.writes) {
        if (v.param && v.byref) v.boxed = true;
        if (v.scope === this.top) scope.changed.add(v);
      }
      for (const v of scope.touched) if (v.param) v.inside = true;
      scope.runs = scope.calls.map((call) => ({ call, proc: params(call) })).filter((c) => c.proc);
    }
    const all = (scope) => { for (const v of scope.vars.values()) if (v.param && v.byref && v.boxed) return true; return false; };
    for (let again = true; again;) {
      again = false;
      const mark = (o, key) => { if (!o[key]) { o[key] = true; again = true; } };
      const add = (set, v) => { if (!set.has(v)) { set.add(v); again = true; } };
      for (const scope of scopes) {
        for (const { call, proc } of scope.runs) {
          for (const v of proc.scope.changed) add(scope.changed, v);
          for (const v of proc.scope.touched) if (v.scope === this.top) add(scope.touched, v);
          proc.vars.forEach((p, i) => {
            const arg = call.args[i];
            if (!arg || !p.byref) return;
            if (arg.type === 'Call') {
              const base = plain(arg.callee);
              if (base.type === 'Ident' && base.res.scope) {
                if (proc.scope.changed.has(base.res) || proc.scope.touched.has(base.res)) mark(p, 'boxed');
                if (p.boxed) { add(scope.touched, base.res); if (base.res.param) mark(base.res, 'inside'); }
              }
            }
            if (arg.type !== 'Ident' || !arg.res.scope || arg.res.constant) return;
            const v = arg.res;
            if (p.inside) { add(scope.touched, v); if (v.param) mark(v, 'inside'); }
            if (p.boxed) {
              mark(v, 'boxed');
              mark(v, 'written');
              if (!scope.writes.has(v)) { scope.writes.add(v); scope.wrote.push([v, call.line]); again = true; }
              if (v.scope === this.top) add(scope.changed, v);
              return;
            }
            // The Sub only reads it: does anything it does change the variable meanwhile?
            const twice = proc.vars.some((q, j) => q.boxed && call.args[j] && call.args[j].type === 'Ident' && call.args[j].res === v);
            const alias = v.param && v.byref && v.boxed && (proc.scope.changed.size > 0 || all(proc.scope));
            if (proc.scope.changed.has(v) || twice || alias) mark(p, 'boxed');
          });
        }
      }
    }
  }

  // The type of object each variable holds, where every Set says it.
  typeOf(e) {
    e = plain(e);
    if (e.type === 'WithObject') return this.withs.get(e.id);
    if (e.type === 'Ident') {
      const r = e.res;
      if (r.crt) return 'crt';
      if (r.proc) return r.proc.kind === 'Function' && r.proc.params.length === 0 ? r.proc.ret.object : undefined;
      return r.scope ? r.object : undefined;
    }
    if (e.type === 'Member') {
      const on = this.typeOf(e.object);
      const m = memberOf(on, e.name);
      return m && isObjectKind(m.gives) ? m.gives : undefined;
    }
    if (e.type === 'Call') {
      const c = plain(e.callee);
      if (c.type === 'Ident') {
        if (c.res.builtin === 'createobject') return this.created(e);
        if (c.res.proc && c.res.proc.kind === 'Function') return c.res.proc.ret.object;
        return undefined;
      }
      if (c.type === 'Member') return this.typeOf(c);
    }
    return undefined;
  }

  created(e) {
    const a = e.args[0];
    const id = a && a.type === 'Literal' && a.kind === 'string' ? a.value.trim().toLowerCase() : null;
    return { 'scripting.dictionary': 'dict', 'scripting.filesystemobject': 'files' }[id];
  }

  objects() {
    const sets = [];
    const collect = (body) => eachStatement(body, (s) => {
      if (s.type === 'Assign' && s.target.type === 'Ident' && s.target.res.scope) {
        if (s.set) sets.push(s);
        else {
          const c = s.value.type === 'Call' ? plain(s.value.callee) : null;
          if (c && ((c.type === 'Ident' && c.res.builtin === 'inputbox') || (c.type === 'Member' && c.name.toLowerCase() === 'prompt'))) this.fromInputBox.add(s.target.res);
        }
      }
      if (s.target && s.target.type === 'Ident' && !s.set) s.target.res.mixed = true;
    });
    collect(this.program);
    for (let round = 0; round < 6; round++) {
      eachStatement(this.program, (s) => { if (s.type === 'With') this.withs.set(s.id, this.typeOf(s.object)); });
      const found = new Map();
      for (const s of sets) {
        const v = s.target.res;
        if (s.value.type === 'Literal' && s.value.kind === 'nothing') continue;
        const t = this.typeOf(s.value);
        found.set(v, found.has(v) && found.get(v) !== t ? undefined : t);
      }
      for (const [v, t] of found) v.object = v.mixed || v.param || v.boxed ? undefined : t;
    }
  }

  // ---- What an expression may change, and what that would change of another one. ----

  changedBy(e, scope) {
    const out = new Set();
    let calls = false;
    const add = (v) => {
      out.add(v);
      calls = true;
    };
    const proc = (p, args) => {
      for (const v of p.scope.changed) add(v);
      for (const v of p.scope.touched) if (v.scope === this.top) add(v);
      p.vars.forEach((q, i) => {
        const a = args[i];
        if (!a || !q.byref || !(q.boxed || q.inside)) return;
        const base = a.type === 'Call' ? plain(a.callee) : a;
        if (base.type === 'Ident' && base.res.scope && !base.res.constant && (a.type === 'Ident' || q.boxed)) add(base.res);
      });
    };
    const visit = (x, called) => {
      if (x.type === 'Ident') {
        if (x.res.proc && !called) proc(x.res.proc, []);
        return;
      }
      if (x.type === 'Call') {
        const c = plain(x.callee);
        if (c.type === 'Ident' && c.res.proc) proc(c.res.proc, x.args);
        visit(x.callee, true);
        for (const a of x.args) visit(a, false);
        return;
      }
      for (const k of kids(x)) visit(k, false);
    };
    visit(e, false);
    // (A ByRef parameter may be any variable from outside.)
    if (calls) for (const v of scope.vars.values()) if (v.param && v.byref && [...out].some((o) => o !== v && (o.scope === this.top || o.param))) out.add(v);
    if (scope.proc && [...out].some((o) => o.param && o.byref)) for (const v of this.top.vars.values()) out.add(v);
    return out;
  }

  // Values worked out together, one after the other: VBScript looks a plain variable up last.
  together(list, scope) {
    for (let i = 0; i < list.length - 1; i++) {
      const e = list[i];
      const base = e.type === 'Ident' ? e : e.type === 'Call' ? plain(e.callee) : null;
      if (!base || base.type !== 'Ident' || !base.res.scope || base.res.constant) continue;
      for (let j = i + 1; j < list.length; j++) {
        if (!this.changedBy(list[j], scope).has(base.res)) continue;
        this.refuse(e.line, 'unclear_order', `${base.name} is read here and changed by a call in the same expression.`, 'Put the call on a line of its own, into a variable, and use that.');
        return;
      }
    }
  }

  // ---- The rest of what is refused. ----

  check(body, scope, loops) {
    const own = (v) => v.implicit && v.scope === this.top && !v.early;
    for (const [v, line] of loops.length === 0 && scope.proc && body === scope.proc.body ? scope.wrote : []) {
      if (own(v)) {
        this.refuse(line, 'unclear_variable', `Whether ${v.name} is the script's variable or this ${scope.proc.kind}'s own depends on what ran before.`, `Add Dim ${v.name} at the top of the script, or in this ${scope.proc.kind}.`);
        v.early = true;
      }
    }
    for (const s of body) {
      if (s.type === 'Proc') continue;
      for (const e of exprsOf(s)) this.expression(e, scope, s);
      switch (s.type) {
        case 'Assign': {
          const t = s.target;
          if (t.type === 'Ident' && (t.res.fixed || t.res.dynamic)) {
            this.refuse(s.line, 'illegal_assignment', `${t.name} is declared as an array, which VBScript cannot set as a whole.`, `Declare it without parentheses: Dim ${t.name}.`);
          }
          break;
        }
        case 'For':
          this.together([s.from, s.to, ...(s.step ? [s.step] : [])], scope);
          // falls through
        case 'ForEach':
          if (loops.some((l) => l.target && l.target.res === s.target.res)) {
            this.refuse(s.line, 'SyntaxError', `${s.target.name} is already the variable of the loop around this one.`, 'Use another variable.');
          }
          if (s.target.res.fixed || s.target.res.dynamic) this.refuse(s.line, 'illegal_assignment', `${s.target.name} is declared as an array.`, 'Use another variable.');
          break;
        case 'ReDim': {
          const v = s.target.res;
          if (v.fixed) this.refuse(s.line, 'illegal_assignment', `${v.name} has a fixed size: ReDim is an error there.`, `Declare it as Dim ${v.name}().`);
          if (loops.some((l) => l.type === 'ForEach' && plain(l.list).type === 'Ident' && plain(l.list).res === v)) {
            this.refuse(s.line, 'illegal_assignment', `${v.name} cannot be resized while For Each goes through it.`, 'Resize it after the loop.');
          }
          break;
        }
        case 'Exit':
          if (s.what === 'for' || s.what === 'do') {
            const inside = loops.some((l) => (s.what === 'do' ? l.type === 'Loop' && !l.wend : l.type !== 'Loop'));
            if (!inside) this.refuse(s.line, 'SyntaxError', `Exit ${s.what === 'do' ? 'Do' : 'For'} stands in no such loop.`, 'Take it out.');
          } else if (!scope.proc || scope.proc.kind.toLowerCase() !== s.what) {
            this.refuse(s.line, 'SyntaxError', `Exit ${s.what === 'sub' ? 'Sub' : 'Function'} does not stand in one.`, 'Take it out; crt.Quit ends the script.');
          }
          break;
      }
      const inner = ['For', 'ForEach', 'Loop'].includes(s.type) ? [...loops, s] : loops;
      for (const b of bodiesOf(s)) this.check(b, scope, inner);
    }
  }

  expression(e, scope, s) {
    const target = s.type === 'Assign' && e === s.target;
    const statement = s.type === 'Run' && e === s.call;
    if (e.type === 'Call') {
      const c = plain(e.callee);
      if (target && c.type === 'Ident' && !c.res.scope) this.refuse(e.line, 'illegal_assignment', `${c.name} is no array.`, 'Check the name.');
      else if (c.type === 'Ident' && !c.res.scope) this.called(e, c, scope, statement);
      else if (c.type === 'Member') { if (this.member(c, e.args, scope, statement, target)) this.expression(c.object, scope, s); }
      else {
        if (statement && c.type === 'Ident' && c.res.implicit && !c.res.written) this.unknown(e.line, c.name);
        else if (statement) this.refuse(e.line, 'SyntaxError', 'This is no Sub to call.', 'Check the name of the Sub.');
        else if (e.args.length !== 1) this.refuse(e.line, e.args.length > 1 ? 'unsupported_array' : 'SyntaxError', 'One index is expected here.', 'Arrays of more than one dimension are not converted.');
        else if (c.type === 'Ident' && c.res.implicit && !c.res.written) {
          this.unknown(e.line, c.name);
        } else this.expression(c, scope, s);
      }
      for (const a of e.args) if (a.type !== 'Omitted') this.expression(a, scope, s);
      this.together(e.args, scope);
      return;
    }
    if (e.type === 'Member') {
      if (this.member(e, [], scope, false, target)) this.expression(e.object, scope, s);
      return;
    }
    if (e.type === 'Ident') {
      if (e.res.proc) this.called({ args: [], line: e.line }, e, scope, false);
      else if (e.res.builtin) this.refuse(e.line, 'SyntaxError', `${e.name} is a function, and is given nothing here.`, 'Check what it is called with.');
      return;
    }
    for (const k of kids(e)) this.expression(k, scope, s);
    if (e.type === 'Binary') this.together([e.left, e.right], scope);
  }

  count(line, name, args, spec) {
    const all = spec === '' ? [] : spec.split(' ');
    if (all.length > 0 && all[all.length - 1].endsWith('...')) {
      if (args.some((a) => a.type === 'Omitted')) this.refuse(line, 'wrong_arguments', `${name} is missing a value.`, 'Give every value.');
      return;
    }
    const needed = all.filter((a) => !a.endsWith('?')).length;
    if (args.length <= all.length && args.some((a, i) => a.type === 'Omitted' && !all[i].endsWith('?'))) {
      this.refuse(line, 'wrong_arguments', `${name} is missing a value.`, 'Give every value; Empty is one.');
    } else if (args.length > all.length || args.length < needed) {
      const takes = needed === all.length ? `${needed}` : `${needed} to ${all.length}`;
      this.refuse(line, 'wrong_arguments', `${name} takes ${takes} ${takes === '1' ? 'value' : 'values'} here, and is given ${args.length}.`, 'What more VBScript or SecureCRT would take is not converted.');
    }
  }

  called(e, c, scope, statement) {
    const r = c.res;
    if (r.proc) {
      if (r.proc.kind === 'Sub' && !statement) this.refuse(e.line, 'sub_in_expression', `${c.name} is a Sub, which gives no value.`, 'Make it a Function, or call it on a line of its own.');
      this.count(e.line, c.name, e.args, r.proc.params.map(() => 'v').join(' '));
      r.proc.vars.forEach((p, i) => {
        const a = e.args[i];
        if (a && a.type === 'Ident' && a.res.fixed && p.byref && p.written) {
          this.refuse(e.line, 'illegal_assignment', `${a.name} is an array of a fixed size, and ${c.name} sets it as a whole.`, `Declare it as Dim ${a.name} and give it its size with ReDim.`);
        }
      });
      return;
    }
    if (r.crt) { this.refuse(e.line, 'SyntaxError', 'crt cannot be called.', 'Name what of it is meant, crt.Screen for example.'); return; }
    if (!r.builtin) { this.refuse(e.line, 'SyntaxError', `${c.name} cannot be called.`, 'Check the name.'); return; }
    this.count(e.line, c.name, e.args, BUILTINS[r.builtin][0]);
    const isLiteral = (a, ok) => !a || a.type === 'Omitted' || (plain(a).type === 'Literal' && ok(plain(a).value));
    if (r.builtin === 'createobject' && this.created(e) === undefined) {
      this.refuse(e.line, 'unsupported_createobject', `CreateObject(${e.args[0] && e.args[0].type === 'Literal' ? JSON.stringify(e.args[0].value) : '...'}) is not converted: that object is not there for a ZestSSH script.`, 'Of all objects only Scripting.Dictionary and Scripting.FileSystemObject are converted, named as plain text.');
    } else if ((r.builtin === 'ubound' || r.builtin === 'lbound') && !isLiteral(e.args[1], (v) => v === 1)) {
      this.refuse(e.line, 'unsupported_array', 'Arrays of more than one dimension are not converted.', 'Use an array of arrays, or a Scripting.Dictionary.');
    } else if (r.builtin === 'isempty' && e.args[0]) {
      const a = plain(e.args[0]);
      const c2 = a.type === 'Call' ? plain(a.callee) : a;
      if (this.fromInputBox.has(a.res) || (c2.type === 'Ident' && c2.res.builtin === 'inputbox')) {
        this.refuse(e.line, 'unclear_cancel', 'A dialog that is cancelled gives "" here, not Empty, so IsEmpty cannot tell.', 'Compare it with "" instead.');
      }
    }
  }

  unknown(line, name) {
    this.refuse(line, 'undefined_name', `There is no ${name} in this script or in what the converter knows.`, 'Check the name, or write that step again in the converted script.');
  }

  // Says whether there is such a member (what it is a member of is looked at then).
  member(e, args, scope, statement, target) {
    const object = plain(e.object);
    if (object.type === 'Ident' && object.res.implicit && !object.res.written) {
      this.unknown(e.line, object.name);
      return false;
    }
    if (object.type === 'Literal') { this.refuse(e.line, 'SyntaxError', 'This value has no members.', 'Check this line.'); return false; }
    const type = this.typeOf(object);
    const m = memberOf(type, e.name);
    const path = (x) => (x.type === 'Ident' ? x.name + '.' : x.type === 'Member' ? path(plain(x.object)) + x.name + '.' : '');
    const shown = path(object) + e.name;
    if (!m) {
      this.refuse(e.line, 'unsupported_member', `${shown} is not there in ZestSSH, or not converted.`, 'Take that step out, or write it another way.');
      return false;
    }
    if (target && args.length === 0) {
      if (m.how !== 'w') this.refuse(e.line, 'illegal_assignment', `${shown} cannot be set.`, 'Take that line out, or write it another way.');
      return true;
    }
    if (target && m.name !== 'Item') { this.refuse(e.line, 'illegal_assignment', `${shown} cannot be set.`, 'Write that step another way.'); return true; }
    if (m.name === 'Arguments' && args.length > 0) { this.count(e.line, shown, args, 'l'); return true; }
    if (m.how !== 'm' && (args.length > 0 || statement)) {
      this.refuse(e.line, 'SyntaxError', `${shown} is a value, and cannot be called.`, 'Check this line.');
      return true;
    }
    if (m.how === 'm') this.count(e.line, shown, args, m.args);
    if (m.args === '*...' && args.length === 0) this.refuse(e.line, 'wrong_arguments', `${shown} needs at least one text to wait for.`, 'Give it one.');
    return true;
  }
}

// ============================================================================
// What a converted script brings along: VBScript's own arithmetic, comparisons and functions
// ============================================================================
//
// Only the parts a script uses are written into it. They are the same in both, one after the other: the
// JavaScript ones are methods of _vbs, the Python ones functions that begin with _vbs_.

const HELPERS = {
  fail: [String.raw`
  fail(number, text) {
    throw new Error('VBScript error ' + number + ': ' + text);
  },`, String.raw`
def _vbs_fail(number, text):
    raise RuntimeError('VBScript error ' + str(number) + ': ' + text)
`],

  digits: [String.raw`
  // The text of a number: fifteen digits, as VBScript writes it.
  digits(n) {
    if (Number.isInteger(n) && Math.abs(n) < 1e15) return Object.is(n, -0) ? '-0' : String(n);
    const parts = Math.abs(n).toExponential(14).split('e');
    const digits = parts[0].replace('.', '').replace(/0+$/, '');
    const exp = Number(parts[1]);
    const sign = n < 0 ? '-' : '';
    if (exp >= 0 && exp < 15) return sign + digits.slice(0, exp + 1).padEnd(exp + 1, '0') + (digits.length > exp + 1 ? '.' + digits.slice(exp + 1) : '');
    if (exp < 0 && digits.length - 1 - exp <= 15) return sign + '0.' + '0'.repeat(-exp - 1) + digits;
    const by = String(Math.abs(exp)).padStart(2, '0');
    return sign + digits[0] + (digits.length > 1 ? '.' + digits.slice(1) : '') + 'E' + (exp < 0 ? '-' : '+') + by;
  },`, String.raw`
def _vbs_digits(n):
    # The text of a number: fifteen digits, as VBScript writes it.
    if n == int(n) and abs(n) < 1e15:
        return '-0' if str(n) == '-0.0' else str(int(n))
    parts = ('%.40e' % abs(n)).split('e')
    exp = int(parts[1])
    raw = parts[0].replace('.', '')
    kept = int(raw[:15])
    if raw[15] >= '5':
        kept += 1
    digits = str(kept)
    if len(digits) > 15:
        exp += 1
    digits = digits.rstrip('0')
    sign = '-' if n < 0 else ''
    if exp >= 0 and exp < 15:
        whole = digits[:exp + 1]
        whole = whole + '0' * (exp + 1 - len(whole))
        return sign + whole + ('.' + digits[exp + 1:] if len(digits) > exp + 1 else '')
    if exp < 0 and len(digits) - 1 - exp <= 15:
        return sign + '0.' + '0' * (-exp - 1) + digits
    by = str(abs(exp))
    if len(by) < 2:
        by = '0' + by
    return sign + digits[0] + ('.' + digits[1:] if len(digits) > 1 else '') + 'E' + ('-' if exp < 0 else '+') + by
`],

  str: [String.raw`
  str(x) {
    if (typeof x === 'string') return x;
    if (x === undefined) return '';
    if (typeof x === 'boolean') return x ? 'True' : 'False';
    if (typeof x === 'number') return _vbs.digits(x);
    if (x === null) return _vbs.fail(91, 'this object is not set.');
    return _vbs.fail(13, Array.isArray(x) ? 'an array is not text.' : 'an object is not text.');
  },`, String.raw`
def _vbs_str(x):
    if isinstance(x, str):
        return x
    if x is None:
        return ''
    if isinstance(x, bool):
        return 'True' if x else 'False'
    if isinstance(x, (int, float)):
        return _vbs_digits(x)
    if x is _vbs_nothing:
        return _vbs_fail(91, 'this object is not set.')
    return _vbs_fail(13, 'an array is not text.' if isinstance(x, list) else 'an object is not text.')
`],

  num: [String.raw`
  num(x) {
    if (typeof x === 'number') return x;
    if (x === undefined) return 0;
    if (typeof x === 'boolean') return x ? -1 : 0;
    if (typeof x === 'string') {
      const t = x.replace(/^[ \t\r\n]+|[ \t\r\n]+$/g, '');
      if (!/^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?$/.test(t)) return _vbs.fail(13, JSON.stringify(x) + ' is not a plain number.');
      return _vbs.fit(Number(t));
    }
    if (x === null) return _vbs.fail(91, 'this object is not set.');
    return _vbs.fail(13, Array.isArray(x) ? 'an array is not a number.' : 'an object is not a number.');
  },`, String.raw`
def _vbs_num(x):
    if isinstance(x, bool):
        return -1 if x else 0
    if isinstance(x, (int, float)):
        return x
    if x is None:
        return 0
    if isinstance(x, str):
        t = x.strip(' \t\r\n')
        if re.fullmatch(r'[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?', t) is None:
            return _vbs_fail(13, json.dumps(x) + ' is not a plain number.')
        if re.fullmatch(r'[+-]?[0-9]+', t) is not None:
            return _vbs_fit(int(t))
        return _vbs_fit(float(t))
    if x is _vbs_nothing:
        return _vbs_fail(91, 'this object is not set.')
    return _vbs_fail(13, 'an array is not a number.' if isinstance(x, list) else 'an object is not a number.')
`],

  fit: [String.raw`
  fit(n) {
    if (!Number.isFinite(n)) return _vbs.fail(6, 'the number is too large.');
    return n;
  },`, String.raw`
def _vbs_fit(n):
    if n != n or n > 1.7976931348623157e308 or n < -1.7976931348623157e308:
        return _vbs_fail(6, 'the number is too large.')
    if isinstance(n, int) and abs(n) > 9007199254740992:
        return float(n)
    return n
`],

  even: [String.raw`
  // The nearest whole number; from the middle, the even one.
  even(n) {
    const low = Math.floor(n);
    const over = n - low;
    return (over > 0.5 || (over === 0.5 && low % 2 !== 0) ? low + 1 : low) + 0;
  },`, String.raw`
def _vbs_even(n):
    # The nearest whole number; from the middle, the even one.
    if isinstance(n, int):
        return n
    low = math.floor(n)
    over = n - low
    return low + 1 if over > 0.5 or (over == 0.5 and low % 2 != 0) else low
`],

  long: [String.raw`
  long(x) {
    const n = _vbs.even(_vbs.num(x));
    if (n > 2147483647 || n < -2147483648) return _vbs.fail(6, _vbs.digits(n) + ' is too large here.');
    return n;
  },`, String.raw`
def _vbs_long(x):
    n = _vbs_even(_vbs_num(x))
    if n > 2147483647 or n < -2147483648:
        return _vbs_fail(6, _vbs_digits(n) + ' is too large here.')
    return n
`],

  cint: [String.raw`
  cint(x) {
    const n = _vbs.even(_vbs.num(x));
    if (n > 32767 || n < -32768) return _vbs.fail(6, _vbs.digits(n) + ' is too large for CInt; CLng takes it.');
    return n;
  },`, String.raw`
def _vbs_cint(x):
    n = _vbs_even(_vbs_num(x))
    if n > 32767 or n < -32768:
        return _vbs_fail(6, _vbs_digits(n) + ' is too large for CInt; CLng takes it.')
    return n
`],

  test: [String.raw`
  test(x) {
    if (typeof x === 'boolean') return x;
    if (typeof x === 'string' && /^(true|false)$/i.test(x)) return x.length === 4;
    return _vbs.num(x) !== 0;
  },`, String.raw`
def _vbs_test(x):
    if isinstance(x, bool):
        return x
    if isinstance(x, str) and x.lower() in ('true', 'false'):
        return len(x) == 4
    return _vbs_num(x) != 0
`],

  add: [String.raw`
  add(a, b) {
    if (typeof a === 'string' && (typeof b === 'string' || b === undefined)) return a + (b === undefined ? '' : b);
    if (typeof b === 'string' && a === undefined) return b;
    return _vbs.fit(_vbs.num(a) + _vbs.num(b));
  },`, String.raw`
def _vbs_add(a, b):
    if isinstance(a, str) and (isinstance(b, str) or b is None):
        return a + ('' if b is None else b)
    if isinstance(b, str) and a is None:
        return b
    return _vbs_fit(_vbs_num(a) + _vbs_num(b))
`],

  sub: [String.raw`
  sub(a, b) {
    return _vbs.fit(_vbs.num(a) - _vbs.num(b));
  },`, String.raw`
def _vbs_sub(a, b):
    return _vbs_fit(_vbs_num(a) - _vbs_num(b))
`],

  mul: [String.raw`
  mul(a, b) {
    const x = _vbs.num(a);
    const y = _vbs.num(b);
    // (Zero has a sign there, but not among whole numbers.)
    const whole = (v) => Number.isInteger(v) && !Object.is(v, -0);
    return x * y === 0 && whole(x) && whole(y) ? 0 : _vbs.fit(x * y);
  },`, String.raw`
def _vbs_mul(a, b):
    return _vbs_fit(_vbs_num(a) * _vbs_num(b))
`],

  neg: [String.raw`
  neg(a) {
    return 0 - _vbs.num(a);
  },`, String.raw`
def _vbs_neg(a):
    return 0 - _vbs_num(a)
`],

  div: [String.raw`
  div(a, b) {
    const x = _vbs.num(a);
    const y = _vbs.num(b);
    if (y === 0) return x === 0 ? _vbs.fail(6, 'zero divided by zero.') : _vbs.fail(11, 'division by zero.');
    return _vbs.fit(x / y);
  },`, String.raw`
def _vbs_div(a, b):
    x = _vbs_num(a)
    y = _vbs_num(b)
    if y == 0:
        return _vbs_fail(6, 'zero divided by zero.') if x == 0 else _vbs_fail(11, 'division by zero.')
    return _vbs_fit(float(x) / float(y))
`],

  idiv: [String.raw`
  idiv(a, b) {
    const x = _vbs.long(a);
    const y = _vbs.long(b);
    if (y === 0) return _vbs.fail(11, 'division by zero.');
    return _vbs.long(Math.trunc(x / y) + 0);
  },`, String.raw`
def _vbs_idiv(a, b):
    x = _vbs_long(a)
    y = _vbs_long(b)
    if y == 0:
        return _vbs_fail(11, 'division by zero.')
    n = abs(x) // abs(y)
    return _vbs_long(n if (x < 0) == (y < 0) else -n)
`],

  mod: [String.raw`
  mod(a, b) {
    const x = _vbs.long(a);
    const y = _vbs.long(b);
    if (y === 0) return _vbs.fail(11, 'division by zero.');
    return (x % y) + 0;
  },`, String.raw`
def _vbs_mod(a, b):
    x = _vbs_long(a)
    y = _vbs_long(b)
    if y == 0:
        return _vbs_fail(11, 'division by zero.')
    n = abs(x) % abs(y)
    return -n if x < 0 else n
`],

  pow: [String.raw`
  pow(a, b) {
    const x = _vbs.num(a);
    const y = _vbs.num(b);
    if ((x < 0 && !Number.isInteger(y)) || (x === 0 && y < 0)) return _vbs.fail(5, 'this power has no value.');
    return _vbs.fit(Math.pow(x, y));
  },`, String.raw`
def _vbs_pow(a, b):
    x = float(_vbs_num(a))
    y = float(_vbs_num(b))
    if (x < 0 and y != int(y)) or (x == 0 and y < 0):
        return _vbs_fail(5, 'this power has no value.')
    try:
        return _vbs_fit(x ** y)
    except OverflowError:
        return _vbs_fail(6, 'the number is too large.')
`],

  and: [String.raw`
  and(a, b) {
    if (typeof a === 'boolean' && typeof b === 'boolean') return a && b;
    return _vbs.long(a) & _vbs.long(b);
  },`, String.raw`
def _vbs_and(a, b):
    if isinstance(a, bool) and isinstance(b, bool):
        return a and b
    return _vbs_long(a) & _vbs_long(b)
`],

  or: [String.raw`
  or(a, b) {
    if (typeof a === 'boolean' && typeof b === 'boolean') return a || b;
    return _vbs.long(a) | _vbs.long(b);
  },`, String.raw`
def _vbs_or(a, b):
    if isinstance(a, bool) and isinstance(b, bool):
        return a or b
    return _vbs_long(a) | _vbs_long(b)
`],

  xor: [String.raw`
  xor(a, b) {
    if (typeof a === 'boolean' && typeof b === 'boolean') return a !== b;
    return _vbs.long(a) ^ _vbs.long(b);
  },`, String.raw`
def _vbs_xor(a, b):
    if isinstance(a, bool) and isinstance(b, bool):
        return a != b
    return _vbs_long(a) ^ _vbs_long(b)
`],

  not: [String.raw`
  not(a) {
    return typeof a === 'boolean' ? !a : ~_vbs.long(a);
  },`, String.raw`
def _vbs_not(a):
    return (not a) if isinstance(a, bool) else ~_vbs_long(a)
`],

  cmp: [String.raw`
  // Two values as VBScript puts them in order: a number is never equal to a text, and comes before it.
  cmp(a, b) {
    if (typeof a === 'string' || typeof b === 'string') {
      if (typeof a !== 'string' && a !== undefined) { _vbs.num(a); return -1; }
      if (typeof b !== 'string' && b !== undefined) { _vbs.num(b); return 1; }
      const x = a === undefined ? '' : a;
      const y = b === undefined ? '' : b;
      return x < y ? -1 : x > y ? 1 : 0;
    }
    const x = _vbs.num(a);
    const y = _vbs.num(b);
    return x < y ? -1 : x > y ? 1 : 0;
  },`, String.raw`
def _vbs_cmp(a, b):
    # Two values as VBScript puts them in order: a number is never equal to a text, and comes before it.
    if isinstance(a, str) or isinstance(b, str):
        if not isinstance(a, str) and a is not None:
            _vbs_num(a)
            return -1
        if not isinstance(b, str) and b is not None:
            _vbs_num(b)
            return 1
        x = '' if a is None else a
        y = '' if b is None else b
    else:
        x = _vbs_num(a)
        y = _vbs_num(b)
    return -1 if x < y else (1 if x > y else 0)
`],

  isobject: [String.raw`
  isobject(x) {
    return x === null || (typeof x === 'object' && !Array.isArray(x));
  },`, String.raw`
def _vbs_isobject(x):
    return not (x is None or isinstance(x, (str, bool, int, float, list)))
`],

  is: [String.raw`
  is(a, b) {
    if (!_vbs.isobject(a) || !_vbs.isobject(b)) return _vbs.fail(424, 'Is compares two objects.');
    return a === b;
  },`, String.raw`
def _vbs_is(a, b):
    if not _vbs_isobject(a) or not _vbs_isobject(b):
        return _vbs_fail(424, 'Is compares two objects.')
    return a is b
`],

  val: [String.raw`
  // A value of its own: a list is copied, as VBScript does wherever one is handed on.
  val(x) {
    return Array.isArray(x) && x !== _vbs.unsized ? x.map((v) => _vbs.val(v)) : x;
  },`, String.raw`
def _vbs_val(x):
    # A value of its own: a list is copied, as VBScript does wherever one is handed on.
    return [_vbs_val(v) for v in x] if isinstance(x, list) and x is not _vbs_unsized else x
`],

  let: [String.raw`
  let(x) {
    if (x === null) return _vbs.fail(91, 'this object is not set.');
    if (_vbs.isobject(x)) return _vbs.fail(450, 'an object is given to a variable with Set.');
    return _vbs.val(x);
  },`, String.raw`
def _vbs_let(x):
    if x is _vbs_nothing:
        return _vbs_fail(91, 'this object is not set.')
    if _vbs_isobject(x):
        return _vbs_fail(450, 'an object is given to a variable with Set.')
    return _vbs_val(x)
`],

  set: [String.raw`
  set(x) {
    return _vbs.isobject(x) ? x : _vbs.fail(424, 'Set takes an object.');
  },`, String.raw`
def _vbs_set(x):
    return x if _vbs_isobject(x) else _vbs_fail(424, 'Set takes an object.')
`],

  obj: [String.raw`
  obj(x, name) {
    if (x === null) return _vbs.fail(91, 'this object is not set.');
    if (!_vbs.isobject(x)) return _vbs.fail(424, 'this is no object.');
    return name in x ? x : _vbs.fail(438, 'this object has no ' + name + '.');
  },`, String.raw`
def _vbs_obj(x, name):
    if x is _vbs_nothing:
        return _vbs_fail(91, 'this object is not set.')
    if not _vbs_isobject(x):
        return _vbs_fail(424, 'this is no object.')
    return x if hasattr(x, name) else _vbs_fail(438, 'this object has no ' + name + '.')
`],

  unsized: [String.raw`
  unsized: [],`, String.raw`
_vbs_unsized = []
`],

  sized: [String.raw`
  sized(last) {
    return new Array(last + 1).fill(undefined);
  },`, String.raw`
def _vbs_sized(last):
    return [None] * (last + 1)
`],

  redim: [String.raw`
  redim(old, last, keep) {
    const n = _vbs.long(last);
    if (n < -1) return _vbs.fail(9, 'an array cannot be that small.');
    const made = _vbs.sized(n);
    if (!keep || old === undefined) return made;
    if (!Array.isArray(old)) return _vbs.fail(13, 'this is no array.');
    for (let i = 0; i < old.length && i <= n; i++) made[i] = old[i];
    return made;
  },`, String.raw`
def _vbs_redim(old, last, keep):
    n = _vbs_long(last)
    if n < -1:
        return _vbs_fail(9, 'an array cannot be that small.')
    made = _vbs_sized(n)
    if not keep or old is None:
        return made
    if not isinstance(old, list):
        return _vbs_fail(13, 'this is no array.')
    for i in range(min(len(old), n + 1)):
        made[i] = old[i]
    return made
`],

  at: [String.raw`
  at(list, index) {
    const i = _vbs.long(index);
    if (i < 0 || i >= list.length) return _vbs.fail(9, 'there is no ' + i + ' in this array.');
    return i;
  },`, String.raw`
def _vbs_at(list_, index):
    i = _vbs_long(index)
    if i < 0 or i >= len(list_):
        return _vbs_fail(9, 'there is no ' + str(i) + ' in this array.')
    return i
`],

  item: [String.raw`
  item(x, index) {
    if (Array.isArray(x)) return x[_vbs.at(x, index)];
    if (x instanceof _VbsDictionary) return x.Item(index);
    return _vbs.fail(13, 'this is no array.');
  },`, String.raw`
def _vbs_item(x, index):
    if isinstance(x, list):
        return x[_vbs_at(x, index)]
    if isinstance(x, _VbsDictionary):
        return x.Item(index)
    return _vbs_fail(13, 'this is no array.')
`],

  put: [String.raw`
  put(x, index, value) {
    if (Array.isArray(x)) x[_vbs.at(x, index)] = value;
    else if (x instanceof _VbsDictionary) x.Put(index, value);
    else _vbs.fail(13, 'this is no array.');
  },`, String.raw`
def _vbs_put(x, index, value):
    if isinstance(x, list):
        x[_vbs_at(x, index)] = value
    elif isinstance(x, _VbsDictionary):
        x.Put(index, value)
    else:
        _vbs_fail(13, 'this is no array.')
`],

  box: [String.raw`
  // What is given ByRef: a Sub that sets it sets it for whoever gave it.
  box(value) {
    return { value: value };
  },`, String.raw`
class _VbsBox:
    # What is given ByRef: a Sub that sets it sets it for whoever gave it.
    def __init__(self, value):
        self.value = value

def _vbs_box(value=None):
    return _VbsBox(value)
`],

  ref: [String.raw`
  ref(x, index) {
    if (!Array.isArray(x)) return _vbs.box(_vbs.item(x, index));
    const i = _vbs.at(x, index);
    return { get value() { return x[i]; }, set value(v) { x[i] = v; } };
  },`, String.raw`
class _VbsPlace:
    def __init__(self, list_, i):
        self._list = list_
        self._i = i

    def _get(self):
        return self._list[self._i]

    def _put(self, v):
        self._list[self._i] = v

    value = property(_get, _put)

def _vbs_ref(x, index):
    if not isinstance(x, list):
        return _vbs_box(_vbs_item(x, index))
    return _VbsPlace(x, _vbs_at(x, index))
`],

  each: [String.raw`
  each(x) {
    if (Array.isArray(x)) return x;
    if (x instanceof _VbsDictionary) return x.Keys();
    return _vbs.fail(451, 'For Each goes through an array or a Dictionary.');
  },`, String.raw`
def _vbs_each(x):
    if isinstance(x, list):
        return x
    if isinstance(x, _VbsDictionary):
        return x.Keys()
    return _vbs_fail(451, 'For Each goes through an array or a Dictionary.')
`],

  ubound: [String.raw`
  ubound(x) {
    if (!Array.isArray(x)) return _vbs.fail(13, 'this is no array.');
    return x === _vbs.unsized ? _vbs.fail(9, 'this array has no size yet.') : x.length - 1;
  },`, String.raw`
def _vbs_ubound(x):
    if not isinstance(x, list):
        return _vbs_fail(13, 'this is no array.')
    return _vbs_fail(9, 'this array has no size yet.') if x is _vbs_unsized else len(x) - 1
`],

  lbound: [String.raw`
  lbound(x) {
    _vbs.ubound(x);
    return 0;
  },`, String.raw`
def _vbs_lbound(x):
    _vbs_ubound(x)
    return 0
`],

  lower: [String.raw`
  lower(s) {
    return Array.from(s, (c) => (c.toLowerCase().length === c.length ? c.toLowerCase() : c)).join('');
  },`, String.raw`
def _vbs_lower(s):
    return ''.join([c.lower() if len(c.lower()) == 1 else c for c in s])
`],

  upper: [String.raw`
  upper(s) {
    return Array.from(s, (c) => (c.toUpperCase().length === c.length ? c.toUpperCase() : c)).join('');
  },`, String.raw`
def _vbs_upper(s):
    return ''.join([c.upper() if len(c.upper()) == 1 else c for c in s])
`],

  fold: [String.raw`
  // 0 tells capitals from small letters, 1 does not.
  fold(s, how) {
    if (how !== 0 && how !== 1) return _vbs.fail(5, 'texts are compared with vbBinaryCompare or vbTextCompare.');
    return how === 1 ? _vbs.lower(s) : s;
  },`, String.raw`
def _vbs_fold(s, how):
    # 0 tells capitals from small letters, 1 does not.
    if how not in (0, 1):
        return _vbs_fail(5, 'texts are compared with vbBinaryCompare or vbTextCompare.')
    return _vbs_lower(s) if how == 1 else s
`],

  strcomp: [String.raw`
  strcomp(a, b, how) {
    const x = _vbs.fold(a, how);
    const y = _vbs.fold(b, how);
    if (x === y) return 0;
    if (how === 1 && !/^[a-z0-9 ]*$/.test(x + y)) return _vbs.fail(5, 'which of these comes first with vbTextCompare is not certain.');
    return x < y ? -1 : 1;
  },`, String.raw`
def _vbs_strcomp(a, b, how):
    x = _vbs_fold(a, how)
    y = _vbs_fold(b, how)
    if x == y:
        return 0
    if how == 1 and re.fullmatch(r'[a-z0-9 ]*', x + y) is None:
        return _vbs_fail(5, 'which of these comes first with vbTextCompare is not certain.')
    return -1 if x < y else 1
`],

  sametext: [String.raw`
  sametext(a, b) {
    return _vbs.lower(a) === _vbs.lower(b);
  },`, String.raw`
def _vbs_sametext(a, b):
    return _vbs_lower(a) == _vbs_lower(b)
`],

  instr: [String.raw`
  instr(from, a, b, how) {
    const start = _vbs.long(from);
    if (start < 1) return _vbs.fail(5, 'InStr counts from 1.');
    const text = _vbs.fold(_vbs.str(a), how);
    const find = _vbs.fold(_vbs.str(b), how);
    if (text.length === 0 || start > text.length) return 0;
    return text.indexOf(find, start - 1) + 1;
  },`, String.raw`
def _vbs_instr(from_, a, b, how):
    start = _vbs_long(from_)
    if start < 1:
        return _vbs_fail(5, 'InStr counts from 1.')
    text = _vbs_fold(_vbs_str(a), how)
    find = _vbs_fold(_vbs_str(b), how)
    if len(text) == 0 or start > len(text):
        return 0
    return text.find(find, start - 1) + 1
`],

  instrrev: [String.raw`
  instrrev(a, b, from, how) {
    const text = _vbs.fold(a, how);
    const find = _vbs.fold(b, how);
    if (from === 0 || from < -1) return _vbs.fail(5, 'InStrRev counts from 1.');
    const start = from === -1 ? text.length : from;
    if (text.length === 0 || start > text.length) return 0;
    if (find.length === 0) return start;
    return start < find.length ? 0 : text.lastIndexOf(find, start - find.length) + 1;
  },`, String.raw`
def _vbs_instrrev(a, b, from_, how):
    text = _vbs_fold(a, how)
    find = _vbs_fold(b, how)
    if from_ == 0 or from_ < -1:
        return _vbs_fail(5, 'InStrRev counts from 1.')
    start = len(text) if from_ == -1 else from_
    if len(text) == 0 or start > len(text):
        return 0
    if len(find) == 0:
        return start
    return text.rfind(find, 0, start) + 1
`],

  left: [String.raw`
  left(s, n) {
    return n < 0 ? _vbs.fail(5, 'Left takes 0 or more.') : s.slice(0, n);
  },`, String.raw`
def _vbs_left(s, n):
    return _vbs_fail(5, 'Left takes 0 or more.') if n < 0 else s[:n]
`],

  right: [String.raw`
  right(s, n) {
    return n < 0 ? _vbs.fail(5, 'Right takes 0 or more.') : s.slice(Math.max(0, s.length - n));
  },`, String.raw`
def _vbs_right(s, n):
    return _vbs_fail(5, 'Right takes 0 or more.') if n < 0 else s[max(0, len(s) - n):]
`],

  mid: [String.raw`
  mid(s, from, n) {
    if (from < 1 || n < 0) return _vbs.fail(5, 'Mid counts from 1, and takes 0 or more.');
    return s.slice(from - 1, from - 1 + n);
  },`, String.raw`
def _vbs_mid(s, from_, n):
    if from_ < 1 or n < 0:
        return _vbs_fail(5, 'Mid counts from 1, and takes 0 or more.')
    return s[from_ - 1:from_ - 1 + n]
`],

  replace: [String.raw`
  replace(s, find, by, from, count, how) {
    if (from < 1 || count < -1) return _vbs.fail(5, 'Replace counts from 1.');
    const text = s.slice(from - 1);
    if (find.length === 0) return text;
    const where = _vbs.fold(text, how);
    const what = _vbs.fold(find, how);
    let out = '';
    let at = 0;
    for (let left = count; left !== 0; left--) {
      const i = where.indexOf(what, at);
      if (i < 0) break;
      out += text.slice(at, i) + by;
      at = i + find.length;
    }
    return out + text.slice(at);
  },`, String.raw`
def _vbs_replace(s, find, by, from_, count, how):
    if from_ < 1 or count < -1:
        return _vbs_fail(5, 'Replace counts from 1.')
    text = s[from_ - 1:]
    if len(find) == 0:
        return text
    where = _vbs_fold(text, how)
    what = _vbs_fold(find, how)
    out = ''
    at = 0
    left = count
    while left != 0:
        i = where.find(what, at)
        if i < 0:
            break
        out += text[at:i] + by
        at = i + len(find)
        left -= 1
    return out + text[at:]
`],

  split: [String.raw`
  split(s, by, count, how) {
    if (count < -1) return _vbs.fail(5, 'Split takes -1 or more.');
    if (s.length === 0 || count === 0) return [];
    if (by.length === 0) return [s];
    const where = _vbs.fold(s, how);
    const what = _vbs.fold(by, how);
    const out = [];
    let at = 0;
    while (out.length + 1 !== count) {
      const i = where.indexOf(what, at);
      if (i < 0) break;
      out.push(s.slice(at, i));
      at = i + by.length;
    }
    out.push(s.slice(at));
    return out;
  },`, String.raw`
def _vbs_split(s, by, count, how):
    if count < -1:
        return _vbs_fail(5, 'Split takes -1 or more.')
    if len(s) == 0 or count == 0:
        return []
    if len(by) == 0:
        return [s]
    where = _vbs_fold(s, how)
    what = _vbs_fold(by, how)
    out = []
    at = 0
    while len(out) + 1 != count:
        i = where.find(what, at)
        if i < 0:
            break
        out.append(s[at:i])
        at = i + len(by)
    out.append(s[at:])
    return out
`],

  join: [String.raw`
  join(list, by) {
    if (!Array.isArray(list)) return _vbs.fail(13, 'Join takes an array.');
    return list.map((v) => _vbs.str(v)).join(by);
  },`, String.raw`
def _vbs_join(list_, by):
    if not isinstance(list_, list):
        return _vbs_fail(13, 'Join takes an array.')
    return by.join([_vbs_str(v) for v in list_])
`],

  filter: [String.raw`
  filter(list, find, keep, how) {
    if (!Array.isArray(list)) return _vbs.fail(13, 'Filter takes an array.');
    const what = _vbs.fold(find, how);
    return list.map((v) => _vbs.str(v)).filter((v) => _vbs.fold(v, how).includes(what) === keep);
  },`, String.raw`
def _vbs_filter(list_, find, keep, how):
    if not isinstance(list_, list):
        return _vbs_fail(13, 'Filter takes an array.')
    what = _vbs_fold(find, how)
    return [v for v in [_vbs_str(v) for v in list_] if (what in _vbs_fold(v, how)) == keep]
`],

  chr: [String.raw`
  chr(n) {
    if (n < 0 || n > 255) return _vbs.fail(5, 'Chr takes 0 to 255.');
    if (n > 127) return _vbs.fail(5, 'which character Chr(' + n + ') is depends on the PC.');
    return String.fromCharCode(n);
  },`, String.raw`
def _vbs_chr(n):
    if n < 0 or n > 255:
        return _vbs_fail(5, 'Chr takes 0 to 255.')
    if n > 127:
        return _vbs_fail(5, 'which character Chr(' + str(n) + ') is depends on the PC.')
    return chr(n)
`],

  asc: [String.raw`
  asc(s) {
    if (s.length === 0) return _vbs.fail(5, 'Asc takes a text that is not empty.');
    const n = s.charCodeAt(0);
    return n > 127 ? _vbs.fail(5, 'which number Asc gives for this character depends on the PC.') : n;
  },`, String.raw`
def _vbs_asc(s):
    if len(s) == 0:
        return _vbs_fail(5, 'Asc takes a text that is not empty.')
    n = ord(s[0])
    return _vbs_fail(5, 'which number Asc gives for this character depends on the PC.') if n > 127 else n
`],

  times: [String.raw`
  times(n, what) {
    if (n < 0) return _vbs.fail(5, 'String and Space take 0 or more.');
    const c = typeof what === 'string' ? what.slice(0, 1) : _vbs.chr(_vbs.long(what));
    return c === '' ? _vbs.fail(5, 'String takes a text that is not empty.') : c.repeat(n);
  },`, String.raw`
def _vbs_times(n, what):
    if n < 0:
        return _vbs_fail(5, 'String and Space take 0 or more.')
    c = what[:1] if isinstance(what, str) else _vbs_chr(_vbs_long(what))
    return _vbs_fail(5, 'String takes a text that is not empty.') if c == '' else c * n
`],

  trim: [String.raw`
  trim(s, left, right) {
    let from = 0;
    let to = s.length;
    while (left && from < to && s[from] === ' ') from++;
    while (right && to > from && s[to - 1] === ' ') to--;
    return s.slice(from, to);
  },`, String.raw`
def _vbs_trim(s, left, right):
    if left:
        s = s.lstrip(' ')
    return s.rstrip(' ') if right else s
`],

  reverse: [String.raw`
  reverse(s) {
    return s.split('').reverse().join('');
  },`, String.raw`
def _vbs_reverse(s):
    return s[::-1]
`],

  round: [String.raw`
  round(n, digits) {
    if (digits < 0 || digits > 15) return _vbs.fail(5, 'Round takes 0 to 15 digits.');
    const by = Math.pow(10, digits);
    const big = n * by;
    if (Math.abs(big) >= 4503599627370496) return n;
    return digits > 0 && n < 0 && _vbs.even(big) === 0 ? -0 : _vbs.even(big) / by;
  },`, String.raw`
def _vbs_round(n, digits):
    if digits < 0 or digits > 15:
        return _vbs_fail(5, 'Round takes 0 to 15 digits.')
    by = 10 ** digits
    big = float(n) * by
    if abs(big) >= 4503599627370496:
        return n
    return -0.0 if digits > 0 and n < 0 and _vbs_even(big) == 0 else _vbs_even(big) / by
`],

  whole: [String.raw`
  whole(n, down) {
    return down ? Math.floor(n) : Math.trunc(n);
  },`, String.raw`
def _vbs_whole(n, down):
    return n if isinstance(n, int) else _vbs_fit(math.floor(n) if down else (-0.0 if -1 < n < 0 else math.trunc(n)))
`],

  base: [String.raw`
  base(n, by) {
    return n < 0 ? _vbs.fail(5, 'how Hex and Oct write a number below zero is not certain here.') : n.toString(by).toUpperCase();
  },`, String.raw`
def _vbs_base(n, by):
    if n < 0:
        return _vbs_fail(5, 'how Hex and Oct write a number below zero is not certain here.')
    return ('%X' % n) if by == 16 else ('%o' % n)
`],

  isnumeric: [String.raw`
  isnumeric(x) {
    if (typeof x !== 'string') return x === undefined || typeof x === 'number' || typeof x === 'boolean';
    const t = x.replace(/^[ \t\r\n]+|[ \t\r\n]+$/g, '');
    if (/^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?$/.test(t)) return Number.isFinite(Number(t));
    // (VBScript takes some of these for numbers, by the region the PC is set to.)
    if (/[0-9]/.test(t) && /^[\s\0+\-($\u00a3\u20ac\u00a5]*(&[hHoO][0-9a-fA-F]+&?|[0-9][0-9,]*\.?[0-9]*([eEdD][+-]?[0-9]+)?|\.[0-9]+([eEdD][+-]?[0-9]+)?)[\s\0+\-)$\u00a3\u20ac\u00a5]*$/.test(t)) {
      return _vbs.fail(13, 'whether ' + JSON.stringify(x) + ' is a number depends on the PC.');
    }
    return false;
  },`, String.raw`
def _vbs_isnumeric(x):
    if not isinstance(x, str):
        return x is None or isinstance(x, (int, float, bool))
    t = x.strip(' \t\r\n')
    if re.fullmatch(r'[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?', t) is not None:
        return abs(float(t)) <= 1.7976931348623157e308
    # (VBScript takes some of these for numbers, by the region the PC is set to.)
    if re.search(r'[0-9]', t) is not None and re.fullmatch(r'[ \t\r\n\0+\-($\u00a3\u20ac\u00a5]*(&[hHoO][0-9a-fA-F]+&?|[0-9][0-9,]*\.?[0-9]*([eEdD][+-]?[0-9]+)?|\.[0-9]+([eEdD][+-]?[0-9]+)?)[ \t\r\n\0+\-)$\u00a3\u20ac\u00a5]*', t) is not None:
        return _vbs_fail(13, 'whether ' + json.dumps(x) + ' is a number depends on the PC.')
    return False
`],

  dictionary: [String.raw`
  dictionary() {
    return new _VbsDictionary();
  },`, String.raw`
def _vbs_dictionary():
    return _VbsDictionary()
`],

  files: [String.raw`
  files() {
    if (typeof ActiveXObject === 'undefined') throw new Error('ZestSSH does not let a script read or write files.');
    return new ActiveXObject('Scripting.FileSystemObject');
  },`, String.raw`
class _VbsStream:
    def __init__(self, path, mode, create):
        if mode not in (1, 2, 8):
            _vbs_fail(5, 'a file is opened with 1, 2 or 8.')
        if mode != 1 and not create and not os.path.isfile(path):
            _vbs_fail(53, 'there is no file ' + path + '.')
        self._f = open(path, {1: 'r', 2: 'w', 8: 'a'}[mode])
        self._lines = self._f.read().split('\n') if mode == 1 else []
        if len(self._lines) > 0 and self._lines[-1] == '':
            self._lines.pop()
        self.AtEndOfStream = len(self._lines) == 0

    def ReadLine(self):
        if len(self._lines) == 0:
            return ''
        line = self._lines.pop(0)
        self.AtEndOfStream = len(self._lines) == 0
        return line

    def ReadAll(self):
        rest = '\n'.join(self._lines)
        self._lines = []
        self.AtEndOfStream = True
        return rest

    def Write(self, text):
        self._f.write(text)

    def WriteLine(self, text=''):
        self._f.write(text + '\n')

    def Close(self):
        self._f.close()

class _VbsFiles:
    def OpenTextFile(self, path, mode=1, create=False):
        return _VbsStream(path, mode, create)

    def CreateTextFile(self, path, overwrite=True):
        if not overwrite and os.path.isfile(path):
            _vbs_fail(58, 'there is a file ' + path + ' already.')
        return _VbsStream(path, 2, True)

    def FileExists(self, path):
        return os.path.isfile(path)

    def FolderExists(self, path):
        return os.path.isdir(path)

def _vbs_files():
    return _VbsFiles()
`],
};

const DICTIONARY = [String.raw`
class _VbsDictionary {
  constructor() {
    this.entries = new Map();
    this.text = 0;
  }
  key(k) {
    if (typeof k === 'number') return k;
    if (typeof k !== 'string') return _vbs.fail(5, 'a key of a Dictionary is a text or a number here.');
    return this.text === 1 ? _vbs.lower(k) : k;
  }
  get Count() { return this.entries.size; }
  get CompareMode() { return this.text; }
  set CompareMode(how) {
    if (this.entries.size > 0 || (how !== 0 && how !== 1)) _vbs.fail(5, 'CompareMode is 0 or 1, and is set while the Dictionary is empty.');
    this.text = how;
  }
  Add(k, value) {
    if (this.entries.has(this.key(k))) _vbs.fail(457, 'this key is in the Dictionary already.');
    this.entries.set(this.key(k), [k, value]);
  }
  Exists(k) { return this.entries.has(this.key(k)); }
  // (Reading a key that is not there adds it, as in VBScript.)
  Item(k) {
    if (!this.Exists(k)) this.entries.set(this.key(k), [k, undefined]);
    return _vbs.val(this.entries.get(this.key(k))[1]);
  }
  Put(k, value) {
    if (this.Exists(k)) this.entries.get(this.key(k))[1] = value;
    else this.entries.set(this.key(k), [k, value]);
  }
  Keys() { return Array.from(this.entries.values(), (e) => e[0]); }
  Items() { return Array.from(this.entries.values(), (e) => _vbs.val(e[1])); }
  Remove(k) { if (!this.entries.delete(this.key(k))) _vbs.fail(32811, 'this key is not in the Dictionary.'); }
  RemoveAll() { this.entries.clear(); }
}
`, String.raw`
class _VbsDictionary:
    def __init__(self):
        self._entries = {}
        self._text = 0

    def _key(self, k):
        if isinstance(k, (int, float)) and not isinstance(k, bool):
            return k
        if not isinstance(k, str):
            return _vbs_fail(5, 'a key of a Dictionary is a text or a number here.')
        return _vbs_lower(k) if self._text == 1 else k

    def _count(self):
        return len(self._entries)

    def _get_mode(self):
        return self._text

    def _set_mode(self, how):
        if len(self._entries) > 0 or how not in (0, 1):
            _vbs_fail(5, 'CompareMode is 0 or 1, and is set while the Dictionary is empty.')
        self._text = how

    Count = property(_count)
    CompareMode = property(_get_mode, _set_mode)

    def Add(self, k, value):
        if self._key(k) in self._entries:
            _vbs_fail(457, 'this key is in the Dictionary already.')
        self._entries[self._key(k)] = [k, value]

    def Exists(self, k):
        return self._key(k) in self._entries

    def Item(self, k):
        # (Reading a key that is not there adds it, as in VBScript.)
        if not self.Exists(k):
            self._entries[self._key(k)] = [k, None]
        return _vbs_val(self._entries[self._key(k)][1])

    def Put(self, k, value):
        if self.Exists(k):
            self._entries[self._key(k)][1] = value
        else:
            self._entries[self._key(k)] = [k, value]

    def Keys(self):
        return [e[0] for e in self._entries.values()]

    def Items(self):
        return [_vbs_val(e[1]) for e in self._entries.values()]

    def Remove(self, k):
        if not self.Exists(k):
            _vbs_fail(32811, 'this key is not in the Dictionary.')
        del self._entries[self._key(k)]

    def RemoveAll(self):
        self._entries.clear()
`];

const NOTHING_PY = String.raw`
class _VbsNothing:
    pass

_vbs_nothing = _VbsNothing()
`;

// The helpers [code] uses, with those they use themselves.
function runtimeFor(code, target) {
  const py = target === 'python';
  const used = new Set();
  const dictionary = /\b_vbs[._]dictionary\(/.test(code);
  // (What the helpers say of a Dictionary is left out of a script that has none.)
  const fitted = (text) => (dictionary ? text : py ? text.replace(/^ +(?:el)?if isinstance\(x, _VbsDictionary\):\n.*\n/gm, '') : text.replace(/^ +(?:else )?if \(x instanceof _VbsDictionary\).*\n/gm, ''));
  const look = (text) => {
    for (const m of text.matchAll(py ? /\b_vbs_(\w+)/g : /\b_vbs\.(\w+)/g)) {
      if (used.has(m[1]) || !Object.hasOwn(HELPERS, m[1])) continue;
      used.add(m[1]);
      look(HELPERS[m[1]][py ? 1 : 0]);
    }
  };
  look(code);
  if (dictionary) look(DICTIONARY[py ? 1 : 0]);
  let helpers = Object.keys(HELPERS).filter((n) => used.has(n)).map((n) => fitted(HELPERS[n][py ? 1 : 0].slice(1)));
  if (helpers.length === 0) return '';
  if (!py) {
    let text = 'const _vbs = {\n' + helpers.join('\n') + '\n};\n' + (dictionary ? DICTIONARY[0] : '');
    if (target === 'typescript') text = typed(text);
    return '// ---- What VBScript does its own way ----\n' + text;
  }
  helpers = helpers.map((h) => h.replace(/\n$/, '')).join('\n\n') + '\n';
  if (dictionary) helpers += DICTIONARY[1];
  if (/\b_vbs_nothing\b/.test(helpers + code)) helpers = NOTHING_PY.slice(1) + '\n' + helpers;
  const needs = ['json', 'math', 'os', 're'].filter((m) => new RegExp('\\b' + m + '\\.').test(helpers));
  return '# ---- What VBScript does its own way ----\n' + needs.map((m) => `import ${m}\n`).join('') + (needs.length ? '\n' : '') + helpers;
}

// The same helpers as TypeScript: every value may be anything.
function typed(text) {
  const args = (list) => list.split(', ').map((a) => (a === '' ? '' : a + (a === 'value' || /^(length)$/.test(a) ? '?: any' : ': any'))).join(', ');
  return text
    .replace(/^const _vbs = \{/m, 'const _vbs: any = {')
    .replace(/^( {2}(?:set )?\w+)\(([\w, ]*)\) \{/gm, (m, name, list) => (/^ {2}(if|for|while)$/.test(name) ? m : `${name}(${args(list)}) {`))
    .replace(/set value\(v\)/, 'set value(v: any)')
    .replace(/^class _VbsDictionary \{/m, 'class _VbsDictionary {\n  entries: any;\n  text: any;')
    .replace(/\((v|c|e)\) =>/g, '($1: any) =>')
    .replace(/^( {4}(?:let|const) (?:out|made))(?= =)/gm, '$1: any');
}

// ============================================================================
// Writing it down in the other language
// ============================================================================

class Writer {
  constructor(names, target) {
    this.names = names;
    this.py = target === 'python';
    this.ts = target === 'typescript';
    this.lines = [];
    this.seq = 0;
    this.scope = names.top;
    this.loops = []; // the loops around, the innermost last
    this.withNames = new Map();
  }

  // ---- The small differences between the languages. ----

  use(name, ...args) { return this.py ? `_vbs_${name}(${args.join(', ')})` : `_vbs.${name}(${args.join(', ')})`; }
  constant(name) { return this.py ? '_vbs_' + name : name === 'nothing' ? 'null' : '_vbs.' + name; }
  temp(name) { return `_${name}${++this.seq}`; }
  line(indent, text) { this.lines.push('  '.repeat(this.py ? indent * 2 : indent) + text); }
  let(indent, name, value) { this.line(indent, this.py ? `${name} = ${value}` : `const ${name} = ${value};`); }
  do(indent, text) { this.line(indent, this.py ? text : text + ';'); }
  open(indent, text) { this.line(indent, this.py ? text + ':' : text + ' {'); }
  close(indent) { if (!this.py) this.line(indent, '}'); }
  bool(v) { return this.py ? (v ? 'True' : 'False') : String(v); }
  get none() { return this.py ? 'None' : 'undefined'; }
  whole(e) { return e.raw ? `(${e.c})` : e.c; } // (inside another calculation)
  same(a, b, not = false) { return { c: `${this.whole(a)} ${this.py ? (not ? '!=' : '==') : not ? '!==' : '==='} ${this.whole(b)}`, k: 'bool', raw: true }; }
  no(e) { return this.py ? `not ${this.whole(e)}` : `!${this.whole(e)}`; }

  literal(value) {
    if (value === undefined) return { c: this.none, k: 'empty' };
    if (value === null) return { c: this.constant('nothing'), k: 'nothing' };
    if (typeof value === 'boolean') return { c: this.bool(value), k: 'bool' };
    if (typeof value === 'string') return { c: JSON.stringify(value), k: 'str' };
    const big = Number.isInteger(value) && Math.abs(value) > 9007199254740991;
    return { c: big ? value.toExponential() : String(value + 0), k: Number.isInteger(value) && Math.abs(value) <= 2147483647 ? 'int' : 'num', raw: value < 0, v: value };
  }

  variable(v) { return safeName(v.name) + (v.boxed ? '.value' : ''); }
  get ret() { const v = this.scope.proc.ret; return '_ret' + (v.boxed ? '.value' : ''); }
  place(v) { return v.ret ? this.ret : this.variable(v); }
  boxOf(v) { return v.ret ? '_ret' : safeName(v.name); }

  // ---- Values. ----

  // [e] as what a parameter or an operator takes: s text, n a number, l a whole number, b True or False,
  // v a value of its own, * as it is.
  as(kind, e) {
    const x = this.value(e);
    if (kind === '*') return x;
    if (kind === 's') return x.k === 'str' ? x : { c: this.use('str', x.c), k: 'str' };
    if (kind === 'n') return x.k === 'int' || x.k === 'num' ? x : { c: this.use('num', x.c), k: 'num' };
    if (kind === 'l') return x.k === 'int' ? x : { c: this.use('long', x.c), k: 'int' };
    if (kind === 'b') return x.k === 'bool' ? x : { c: this.use('test', x.c), k: 'bool' };
    return x.k === 'any' ? { c: this.use('val', x.c), k: x.k } : x;
  }

  given(args, spec) {
    const all = spec.split(' ').map((s) => s.replace('?', ''));
    return args.map((a, i) => (a.type === 'Omitted' ? this.none : this.as(all[i], a).c));
  }

  value(e) {
    switch (e.type) {
      case 'Paren': return this.value(e.expr);
      case 'Literal': return this.literal(e.value);
      case 'WithObject': return { c: this.withNames.get(e.id), k: 'any' };
      case 'Ident': {
        const r = e.res;
        if (r.crt) return { c: 'crt', k: 'obj' };
        if (r.value !== undefined) return this.literal(r.value);
        if (r.constant) return { c: safeName(r.name), k: this.literal(r.constant.value).k };
        if (r.proc) return this.callProc(r.proc, []);
        return { c: this.place(r), k: 'any' };
      }
      case 'Member': return this.memberValue(e, []);
      case 'Not': {
        const x = this.value(e.arg);
        return x.k === 'bool' ? { c: this.no(x), k: 'bool', raw: true } : { c: this.use('not', x.c), k: 'one' };
      }
      case 'Minus': {
        if (e.arg.type === 'Literal' && e.arg.kind === 'number') return this.literal(-e.arg.value);
        const x = this.value(e.arg);
        return { c: this.use('neg', x.c), k: x.k === 'int' ? 'int' : 'num' };
      }
      case 'Binary': return this.binary(e);
      case 'Call': return this.call(e);
    }
    throw new Error('no value: ' + e.type);
  }

  binary(e) {
    const { op } = e;
    if (op === '&') {
      const [a, b] = [this.as('s', e.left), this.as('s', e.right)];
      const join = e.left.type === 'Binary' && e.left.op === '&' ? a.c : this.whole(a);
      return { c: `${join} + ${this.whole(b)}`, k: 'str', raw: true };
    }
    if (['=', '<>', '<', '<=', '>', '>='].includes(op)) return this.compare(op, e.left, e.right);
    if (op === 'Is') {
      const [a, b] = [this.value(e.left), this.value(e.right)];
      return { c: this.use('is', a.c, b.c), k: 'bool' };
    }
    const [a, b] = [this.value(e.left), this.value(e.right)];
    if ((op === '+' || op === '-') && a.k === 'int' && b.k === 'int') {
      const v = a.v === undefined || b.v === undefined ? undefined : op === '+' ? a.v + b.v : a.v - b.v;
      return { c: `${this.whole(a)} ${op} ${this.whole(b)}`, k: Math.abs(v) <= 2147483647 ? 'int' : 'num', raw: true, v };
    }
    if (op === '+' && a.k === 'str' && b.k === 'str') return { c: `${this.whole(a)} + ${this.whole(b)}`, k: 'str', raw: true };
    const name = { '+': 'add', '-': 'sub', '*': 'mul', '/': 'div', '\\': 'idiv', '^': 'pow', Mod: 'mod', And: 'and', Or: 'or', Xor: 'xor' }[op];
    const both = a.k === 'bool' && b.k === 'bool';
    const number = (x) => x.k === 'int' || x.k === 'num';
    // ('one': a text, a number or a Boolean, and no array or object.)
    const k = ['And', 'Or', 'Xor'].includes(op) ? (both ? 'bool' : 'one') : op === '+' ? (number(a) || number(b) ? 'num' : 'one') : op === '\\' || op === 'Mod' ? 'int' : 'num';
    return { c: this.use(name, a.c, b.c), k };
  }

  // Written numbers and written texts decide how VBScript compares: a number next to one, a text next to one.
  // Two values that are neither are compared as what they hold.
  compare(op, left, right) {
    const literal = (e, kind) => plain(e).type === 'Literal' && plain(e).kind === kind;
    const sign = (a, b) => (op === '=' ? this.same(a, b) : op === '<>' ? this.same(a, b, true) : { c: `${this.whole(a)} ${op} ${this.whole(b)}`, k: 'bool', raw: true });
    if (op === '=' || op === '<>') {
      // StrComp(a, b, vbTextCompare) = 0 is the way to ask whether two texts are the same but for capitals.
      const [f, zero] = literal(left, 'number') ? [plain(right), plain(left)] : [plain(left), plain(right)];
      if (zero.type === 'Literal' && zero.value === 0 && f.type === 'Call' && plain(f.callee).type === 'Ident' && plain(f.callee).res.builtin === 'strcomp' && f.args.length === 3) {
        const how = this.value(f.args[2]);
        if (how.c === '1') {
          const same = { c: this.use('sametext', ...this.given(f.args.slice(0, 2), 's s')), k: 'bool' };
          return op === '=' ? same : { c: this.no(same), k: 'bool', raw: true };
        }
      }
    }
    if (literal(left, 'number') || literal(right, 'number')) return sign(this.as('n', left), this.as('n', right));
    if (literal(left, 'string') || literal(right, 'string')) return sign(this.as('s', left), this.as('s', right));
    const [a, b] = [this.value(left), this.value(right)];
    const number = (x) => x.k === 'int' || x.k === 'num';
    if ((number(a) && number(b)) || (a.k === 'str' && b.k === 'str')) return sign(a, b);
    return sign({ c: this.use('cmp', a.c, b.c) }, { c: '0' });
  }

  // ---- Calls. ----

  call(e) {
    const c = plain(e.callee);
    if (c.type === 'Member') return this.memberValue(c, e.args);
    if (c.type === 'Ident' && c.res.proc) return this.callProc(c.res.proc, e.args);
    if (c.type === 'Ident' && c.res.builtin) return this.builtin(c.res.builtin, e.args, e);
    return { c: this.use('item', this.value(c).c, this.value(e.args[0]).c), k: 'any' };
  }

  callProc(proc, args) {
    const given = proc.vars.map((p, i) => {
      const a = args[i];
      // (In parentheses it is a value of its own: ByRef does not reach what is in them.)
      if (!p.byref || (!p.boxed && a.type === 'Paren')) return this.as('v', a).c;
      if (!p.boxed) return this.value(a).c;
      if (a.type === 'Ident' && a.res.scope && !a.res.constant) return this.boxOf(a.res);
      if (a.type === 'Call') {
        const base = plain(a.callee);
        if ((base.type === 'Ident' && base.res.scope) || base.type === 'Call') return this.use('ref', this.value(base).c, this.value(a.args[0]).c);
      }
      return this.use('box', this.as('v', a).c);
    });
    return { c: `${safeName(proc.name)}(${given.join(', ')})`, k: 'any' };
  }

  builtin(name, args, e) {
    const [spec, kind] = BUILTINS[name];
    const all = name === 'array' ? args.map((a) => this.as('v', a).c) : this.given(args, spec);
    const or = (i, value) => (all[i] === undefined || args[i].type === 'Omitted' ? value : all[i]);
    const give = (c, raw) => ({ c, k: kind, raw });
    const helper = (...given) => give(this.use(name, ...given));
    switch (name) {
      case 'msgbox': return give(`crt.Dialog.MessageBox(${all[0]}, ${or(2, '""')}, ${or(1, '0')})`);
      case 'inputbox': return give(`crt.Dialog.Prompt(${all[0]}, ${or(1, '""')}, ${or(2, '""')}, ${this.bool(false)})`);
      case 'len': return give(this.py ? `len(${all[0]})` : `${this.whole(this.as('s', args[0]))}.length`);
      case 'mid': return helper(all[0], all[1], or(2, '2147483647'));
      case 'trim': return give(this.use('trim', all[0], this.bool(true), this.bool(true)));
      case 'ltrim': return give(this.use('trim', all[0], this.bool(true), this.bool(false)));
      case 'rtrim': return give(this.use('trim', all[0], this.bool(false), this.bool(true)));
      case 'ucase': return give(this.use('upper', all[0]));
      case 'lcase': return give(this.use('lower', all[0]));
      case 'instr': {
        // (Two values are the two texts; with three the first is where to begin.)
        if (args.length === 2) return helper('1', all[0], all[1], '0');
        return helper(or(0, '1'), all[1], all[2], args.length === 4 ? this.as('l', args[3]).c : '0');
      }
      case 'instrrev': return helper(all[0], all[1], or(2, '-1'), or(3, '0'));
      case 'strcomp': return helper(all[0], all[1], or(2, '0'));
      case 'strreverse': return give(this.use('reverse', all[0]));
      case 'replace': return helper(all[0], all[1], all[2], or(3, '1'), or(4, '-1'), or(5, '0'));
      case 'split': return helper(all[0], or(1, '" "'), or(2, '-1'), or(3, '0'));
      case 'join': return helper(all[0], or(1, '" "'));
      case 'filter': return helper(all[0], all[1], or(2, this.bool(true)), or(3, '0'));
      case 'space': return give(this.use('times', all[0], '" "'));
      case 'string': return give(this.use('times', all[0], all[1]));
      case 'chr': {
        const a = plain(args[0]);
        if (a.type === 'Literal' && a.kind === 'number' && Number.isInteger(a.value) && a.value >= 0 && a.value < 128) return give(JSON.stringify(String.fromCharCode(a.value)));
        return helper(all[0]);
      }
      case 'clng': return give(this.use('long', all[0]));
      case 'cdbl': return this.as('n', args[0]);
      case 'cstr': return this.as('s', args[0]);
      case 'cbool': return this.as('b', args[0]);
      case 'abs': return give(this.py ? `abs(${all[0]})` : `Math.abs(${all[0]})`);
      case 'int': return give(this.use('whole', all[0], this.bool(true)));
      case 'fix': return give(this.use('whole', all[0], this.bool(false)));
      case 'sgn': return give(this.use('cmp', all[0], '0'));
      case 'round': return helper(all[0], or(1, '0'));
      case 'hex': return give(this.use('base', all[0], '16'));
      case 'oct': return give(this.use('base', all[0], '8'));
      case 'isempty': return this.value(args[0]).k !== 'any' ? this.literal(this.value(args[0]).k === 'empty') : give(`${all[0]} ${this.py ? 'is None' : '=== undefined'}`, true);
      // (Null is refused, so nothing here is ever Null.)
      case 'isnull': return plain(args[0]).type === 'Ident' ? this.literal(false) : give(this.use('isobject', all[0]) + (this.py ? ' and False' : ' && false'), true);
      case 'isarray': return give(this.py ? `isinstance(${all[0]}, list)` : `Array.isArray(${all[0]})`);
      case 'array': return give(`[${all.join(', ')}]`);
      case 'ubound': case 'lbound': return helper(all[0]);
      case 'createobject': return { c: this.use(this.names.created(e) === 'dict' ? 'dictionary' : 'files'), k: 'obj' };
      default: return helper(...all);
    }
  }

  object(e, name) {
    const type = this.names.typeOf(e);
    const x = this.value(e);
    return type === undefined ? this.use('obj', x.c, JSON.stringify(name)) : x.c;
  }

  memberValue(e, args) {
    const m = memberOf(this.names.typeOf(e.object), e.name);
    const on = this.object(e.object, m.name);
    const k = isObjectKind(m.gives) ? 'obj' : m.gives;
    if (m.name === 'Arguments' && args.length > 0) return { c: `${on}.Arguments.GetArg(${this.as('l', args[0]).c})`, k: 'str' };
    if (m.how !== 'm') return { c: `${on}.${m.name}`, k };
    const given = m.args === '*...' ? args.map((a) => this.value(a).c) : this.given(args, m.args);
    return { c: `${on}.${m.name}(${given.join(', ')})`, k };
  }

  // ---- Statements. ----

  // Whether working [e] out runs a Sub or Function of the script.
  runs(e) {
    let found = false;
    eachExpr(e, (x) => { if (x.type === 'Ident' && x.res && x.res.proc) found = true; });
    return found;
  }

  assigned(s) {
    const x = this.value(s.value);
    if (s.set) {
      if (['str', 'int', 'num', 'bool', 'arr', 'one', 'empty'].includes(x.k)) this.names.refuse(s.line, 'SyntaxError', 'Set is for objects.', 'Leave Set out for a text, a number or an array.');
      return x.k === 'obj' || x.k === 'nothing' ? x.c : this.use('set', x.c);
    }
    if (x.k === 'obj' || x.k === 'nothing') this.names.refuse(s.line, 'SyntaxError', 'An object is given to a variable with Set.', 'Write Set before it.');
    return x.k === 'any' ? this.use('let', x.c) : x.c;
  }

  assign(s, n) {
    const t = s.target;
    if (t.type === 'Member') {
      const m = memberOf(this.names.typeOf(t.object), t.name);
      if (s.set) this.names.refuse(s.line, 'SyntaxError', 'Set is for objects.', 'Leave Set out.');
      this.do(n, `${this.object(t.object, m.name)}.${m.name} = ${this.as(m.args, s.value).c}`);
      return;
    }
    let value = this.assigned(s);
    if (t.type === 'Ident') { this.do(n, `${this.place(t.res)} = ${value}`); return; }
    // (VBScript works the value out before it looks at where it goes.)
    if (this.runs(s.value) || this.runs(t)) {
      const name = this.temp('value');
      this.let(n, name, value);
      value = name;
    }
    const c = plain(t.callee);
    const on = c.type === 'Member' ? this.value(c.object).c : this.value(c).c;
    this.do(n, this.use('put', on, this.value(t.args[0]).c, value));
  }

  body(body, n) {
    const before = this.lines.length;
    for (const s of body) this.statement(s, n);
    if (this.py && this.lines.length === before) this.line(n, 'pass');
  }

  statement(s, n) {
    switch (s.type) {
      case 'OptionExplicit':
      case 'Const':
      case 'Proc':
        return;
      case 'Dim':
        for (const d of s.decls) if (d.array) this.do(n, `${this.variable(d.v)} = ${d.size === null ? this.constant('unsized') : this.use('sized', d.size)}`);
        return;
      case 'ReDim': {
        const at = this.place(s.target.res);
        this.do(n, `${at} = ${this.use('redim', at, this.value(s.size).c, this.bool(s.preserve))}`);
        return;
      }
      case 'Assign': this.assign(s, n); return;
      case 'Run': this.do(n, this.call(s.call).c); return;
      case 'With': {
        const name = this.temp('with');
        this.let(n, name, this.value(s.object).c);
        this.withNames.set(s.id, name);
        for (const x of s.body) this.statement(x, n);
        return;
      }
      case 'If': {
        s.branches.forEach((b, i) => {
          const test = this.as('b', b.test).c;
          this.when(n, i > 0, test);
          this.body(b.body, n + 1);
        });
        this.otherwise(s.otherwise, n);
        return;
      }
      case 'Select': this.select(s, n); return;
      case 'For': this.count(s, n); return;
      case 'ForEach': this.each(s, n); return;
      case 'Loop': this.loop(s, n); return;
      case 'Exit': this.exit(s, n); return;
    }
  }

  when(n, also, test) {
    if (this.py) this.line(n, `${also ? 'elif' : 'if'} ${test}:`);
    else this.line(n, `${also ? '} else if' : 'if'} (${test}) {`);
  }
  otherwise(body, n) {
    if (body.length > 0) {
      this.line(n, this.py ? 'else:' : '} else {');
      this.body(body, n + 1);
    }
    this.close(n);
  }

  select(s, n) {
    // (A plain value stands in the comparisons itself; anything else is worked out once.)
    let on = s.value;
    if (plain(on).type !== 'Literal') {
      const name = this.temp('case');
      this.let(n, name, this.value(on).c);
      const k = this.value(on).k;
      on = { type: 'Known', c: name, k };
    }
    if (s.cases.length === 0) {
      for (const x of s.otherwise) this.statement(x, n);
      return;
    }
    s.cases.forEach((c, i) => {
      const tests = c.values.map((v) => this.compareKnown(on, v));
      this.when(n, i > 0, tests.map((t) => t.c).join(this.py ? ' or ' : ' || '));
      this.body(c.body, n + 1);
    });
    this.otherwise(s.otherwise, n);
  }

  compareKnown(on, v) {
    if (on.type !== 'Known') return this.compare('=', on, v);
    const value = this.value;
    this.value = (e) => (e === on ? { c: on.c, k: on.k } : value.call(this, e));
    try {
      return this.compare('=', on, v);
    } finally {
      delete this.value;
    }
  }

  // A loop, with what its Exit needs where it stands inside another one.
  around(s, n, write) {
    const loop = { s, label: null };
    this.loops.push(loop);
    const at = this.lines.length;
    write(loop);
    this.loops.pop();
    if (loop.label === null) return;
    const pad = '  '.repeat(this.py ? n * 2 : n);
    if (this.py) this.lines.splice(at, 0, `${pad}${loop.label} = False`);
    else if (!loop.block) this.lines[loop.at] = `${pad}${loop.label}: ${this.lines[loop.at].slice(pad.length)}`;
    // (Leaving a loop from inside others leaves each of them.)
  }

  exit(s, n) {
    if (s.what === 'sub') { this.do(n, 'return'); return; }
    if (s.what === 'function') { this.do(n, `return ${this.ret}`); return; }
    const fits = (l) => (s.what === 'do' ? l.s.type === 'Loop' && !l.s.wend : l.s.type !== 'Loop');
    let i = this.loops.length - 1;
    while (!fits(this.loops[i])) i--;
    const loop = this.loops[i];
    if (i === this.loops.length - 1 && !loop.block) { this.do(n, 'break'); return; }
    if (loop.label === null) loop.label = this.temp(s.what === 'do' ? 'do' : 'for');
    if (!this.py) { this.do(n, `break ${loop.label}`); return; }
    if (i < this.loops.length - 1) {
      this.do(n, `${loop.label} = True`);
      for (const inner of this.loops.slice(i + 1)) (inner.leaves = inner.leaves || new Set()).add(loop.label);
    }
    this.do(n, 'break');
  }

  // After a loop in Python: a flag that was raised inside it leaves the next one as well.
  left(loop, n) {
    if (!this.py || !loop.leaves) return;
    for (const label of loop.leaves) {
      this.line(n, `if ${label}:`);
      this.line(n + 1, 'break');
    }
  }

  count(s, n) {
    const v = s.target.res;
    const at = this.place(v);
    const number = (e) => (e.type === 'Literal' && e.kind === 'number') || (e.type === 'Minus' && e.arg.type === 'Literal' && e.arg.kind === 'number');
    const fixed = (e, name) => {
      const x = this.as('n', e);
      if (number(e)) return x.c;
      const t = this.temp(name);
      this.let(n, t, x.c);
      return t;
    };
    const step = s.step || { type: 'Literal', kind: 'number', value: 1, line: s.line };
    // (All three are worked out before the variable is set, and once.)
    const quiet = number(s.to) && number(step);
    const from = quiet ? this.as('n', s.from).c : fixed(s.from, 'from');
    const to = fixed(s.to, 'to');
    const by = fixed(step, 'step');
    let set = false;
    eachStatement(s.body, (x) => {
      if (x.target && x.target.type === 'Ident' && x.target.res === v) set = true;
      for (const e of exprsOf(x)) if (this.names.changedBy(e, this.scope).has(v)) set = true;
    });
    const now = set ? this.use('num', at) : at;
    const known = number(step) ? (step.type === 'Minus' ? -step.arg.value : step.value) : null;
    const test = known !== null ? `${now} ${known >= 0 ? '<=' : '>='} ${to}`
      : this.py ? `(${now} <= ${to} if ${by} >= 0 else ${now} >= ${to})` : `${by} >= 0 ? ${now} <= ${to} : ${now} >= ${to}`;
    const next = `${at} = ${now} ${known !== null && known < 0 ? '- ' + String(-known) : '+ ' + by}`;
    this.around(s, n, (loop) => {
      if (this.py) this.do(n, `${at} = ${from}`);
      loop.at = this.lines.length;
      if (this.py) this.line(n, `while ${test}:`);
      else this.line(n, `for (${at} = ${from}; ${test}; ${next}) {`);
      this.body(s.body, n + 1);
      if (this.py) this.do(n + 1, next);
      this.close(n);
      this.left(loop, n);
    });
  }

  each(s, n) {
    const v = s.target.res;
    const at = this.place(v);
    const list = this.use('each', this.value(s.list).c);
    // Once it has gone through everything its variable is empty: that matters only where it is looked at.
    let outside = 0;
    const look = (body) => {
      for (const x of body) {
        if (x === s) continue;
        for (const e of exprsOf(x)) if (!(x.type === 'ForEach' && e === x.target)) eachExpr(e, (y) => { if (y.type === 'Ident' && y.res === v) outside++; });
        for (const b of bodiesOf(x)) look(b);
      }
    };
    look(v.scope === this.names.top ? this.names.program : this.scope.proc.body);
    if (v.param || v.ret || v.boxed) outside++;
    const item = this.temp('item');
    this.around(s, n, (loop) => {
      const m = outside > 0 && !this.py ? n + 1 : n;
      if (m > n) {
        loop.block = true;
        loop.label = this.temp('for');
        this.line(n, `${loop.label}: {`);
      }
      loop.at = this.lines.length;
      this.line(m, this.py ? `for ${item} in ${list}:` : `for (const ${item} of ${list}) {`);
      this.do(m + 1, `${at} = ${v.inside || this.scope.touched.has(v) ? this.use('val', item) : item}`);
      this.body(s.body, m + 1);
      this.close(m);
      if (outside > 0) {
        if (this.py) { this.line(n, 'else:'); this.line(n + 1, `${at} = None`); }
        else { this.do(m, `${at} = undefined`); this.close(n); }
      }
      this.left(loop, n);
    });
  }

  loop(s, n) {
    const test = (c) => {
      const x = this.as('b', c.test);
      return c.until ? this.no(x) : x.c;
    };
    this.around(s, n, (loop) => {
      loop.at = this.lines.length;
      if (this.py) {
        this.line(n, `while ${s.pre ? test(s.pre) : 'True'}:`);
        this.body(s.body, n + 1);
        if (s.post) {
          this.line(n + 1, `if ${s.post.until ? this.as('b', s.post.test).c : this.no(this.as('b', s.post.test))}:`);
          this.line(n + 2, 'break');
        }
      } else if (s.post) {
        this.line(n, 'do {');
        this.body(s.body, n + 1);
        this.line(n, `} while (${test(s.post)});`);
      } else {
        this.line(n, `while (${s.pre ? test(s.pre) : 'true'}) {`);
        this.body(s.body, n + 1);
        this.close(n);
      }
      this.left(loop, n);
    });
  }

  // ---- The whole script. ----

  // The constants and variables a scope begins with.
  begin(body, n) {
    const scope = this.scope;
    const any = this.ts ? ': any' : '';
    eachStatement(body, (s) => {
      if (s.type === 'Const' && this.owner(s, scope)) this.let(n, safeName(s.name), this.literal(s.value.value).c);
    });
    for (const v of scope.vars.values()) {
      if (v.constant || v.param) continue;
      const name = v.ret ? '_ret' : safeName(v.name);
      const value = v.boxed ? this.use('box') : this.none;
      this.line(n, this.py ? `${name} = ${value}` : v.boxed ? `const ${name}${any} = ${value};` : `let ${name}${any};`);
    }
  }
  owner(s, scope) { const v = scope.vars.get(s.name.toLowerCase()); return v !== undefined && v.constant === s.value; }

  proc(s) {
    this.scope = s.scope;
    const name = safeName(s.name);
    const params = s.params.map((p) => safeName(p.name) + (this.ts ? ': any' : ''));
    this.line(0, '');
    this.open(0, this.py ? `def ${name}(${params.join(', ')})` : `function ${name}(${params.join(', ')})${this.ts ? ': any' : ''}`);
    if (this.py) {
      const shared = [...s.scope.writes].filter((v) => v.scope === this.names.top && !v.boxed);
      if (shared.length > 0) this.line(1, `global ${shared.map((v) => safeName(v.name)).join(', ')}`);
    }
    const before = this.lines.length;
    for (const v of s.vars) if (!v.byref && v.boxed) this.do(1, `${safeName(v.name)} = ${this.use('box', safeName(v.name))}`);
    this.begin(s.body, 1);
    for (const x of s.body) this.statement(x, 1);
    if (s.kind === 'Function') this.do(1, `return ${this.ret}`);
    else if (this.py && this.lines.length === before) this.line(1, 'pass');
    this.close(0);
    this.scope = this.names.top;
  }

  script(program) {
    this.begin(program.filter((s) => s.type !== 'Proc'), 0);
    for (const s of program) if (s.type === 'Proc') this.proc(s);
    if (program.some((s) => s.type === 'Proc')) this.line(0, '');
    for (const s of program) this.statement(s, 0);
    // SecureCRT runs Sub Main once the script is read, whether or not it calls it: a script that calls it
    // itself is taken at its word.
    const main = this.names.procs.get('main');
    if (main) {
      let called = false;
      eachStatement(program.filter((s) => s.type !== 'Proc'), (s) => {
        for (const e of exprsOf(s)) eachExpr(e, (x) => { if (x.type === 'Ident' && x.res.proc === main) called = true; });
      });
      if (!called) {
        if (main.params.length > 0) this.names.refuse(main.line, 'wrong_arguments', 'Main is run without any value.', 'Take its parameters out, or call it with them.');
        else this.do(0, `${safeName(main.name)}()`);
      }
    }
    return this.lines.join('\n').replace(/^\n+/, '');
  }
}

// ============================================================================
// The whole of it
// ============================================================================

const TARGETS = ['javascript', 'typescript', 'python'];

export function convertVbScript(source, options = {}) {
  const target = String(options.target || 'javascript').toLowerCase();
  const refused = (errors) => ({
    ok: false,
    target,
    code: '',
    warnings: [],
    errors: errors
      .filter((e, i) => errors.findIndex((o) => o.line === e.line && o.message === e.message) === i)
      .sort((a, b) => a.line - b.line),
  });
  if (!TARGETS.includes(target)) {
    return refused([problem(1, 'bad_target', `There is no language "${target}" to convert to.`, 'Choose javascript, typescript or python.')]);
  }
  const errors = [];
  try {
    const parser = new Parser(tokenize(String(source)));
    parser.errors = errors;
    const program = parser.program();
    if (errors.length > 0) return refused(errors);
    const names = new Names(program, errors);
    names.run();
    if (errors.length > 0) return refused(errors);
    const script = new Writer(names, target).script(program);
    if (errors.length > 0) return refused(errors);

    const py = target === 'python';
    const comment = py ? '# ' : '// ';
    const files = /_vbs[._]files\(/.test(script);
    const warnings = [];
    const head = [];
    if (target === 'typescript') head.push('// zest-language: typescript');
    else if (py) head.push('# zest-language: python');
    else if (files) head.push('// zest-language: jscript');
    head.push(comment + 'zest-api: 1');
    if (files) {
      const said = 'This script reads or writes files. ZestSSH does not let a script do that: it stops at the first file.';
      warnings.push(said);
      head.push(comment + said);
    }
    const runtime = runtimeFor(script, target);
    const code = head.join('\n') + '\n\n' + (runtime === '' ? '' : runtime + '\n' + comment + '---- The script ----\n') + script + '\n';
    return { ok: true, target, code, warnings, errors: [] };
  } catch (e) {
    if (e && typeof e.line === 'number' && typeof e.code === 'string') return refused([...errors, e]);
    // (Never a half converted script: what went wrong in here is said instead.)
    return refused([...errors, problem(1, 'converter_failed', 'The converter could not read this script: ' + (e && e.message ? e.message : String(e)), 'Please report this script, without anything private in it.')]);
  }
}

if (typeof globalThis !== 'undefined') {
  globalThis.__zestConvertVbScript = convertVbScript;
}
